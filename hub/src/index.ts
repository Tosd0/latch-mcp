// 中枢的请求处理：Request → Response，不碰 Node 的 HTTP 细节，测试里直接调用。
// AI 走 /mcp（Bearer AI 钥匙）或 /mcp/<AI 钥匙>，手机走 /api/*（Bearer 手机钥匙），其余一律 404。

import { createMcpHandler, McpServer } from '@modelcontextprotocol/server';
import type { DatabaseSync } from 'node:sqlite';
import * as z from 'zod/v4';
import { type ApnsConfig, type Device, pushState } from './apns.ts';
import {
  addLog, cleanup, createUser, findByKey, getUser, recentLog, resetAiKey, saveDevices, savePresets, saveState, touch, transaction,
} from './db.ts';
import { PRIVACY_HTML } from './privacy.ts';
import {
  type AppPreset, type Change, InputError, type State,
  checkPushSize, defaultPreset, endLock, grantBreak, isLocked, isValidTimeZone, localIso, lock, lockEnd, setAllowedSites,
  MAX_LOCK_DAYS, MAX_NOTE, MAX_PRESET_NAME, MAX_PRESETS,
} from './state.ts';

const INSTRUCTIONS = `This server controls whether the user's iPhone is locked. The user tends to pick up the phone without thinking; you decide when to lock it, until when, and whether to grant a break.
- Call get_status before acting: it tells you the current time (use its time zone), whether the phone is locked, and the reports and break requests from the last 24 hours.
- The user keeps several app presets on the phone (appPresets in get_status). Each is a set of allowed apps plus its allowed websites: its own list, or the general allowedSites when its list is null.
- While locked, every app and website is blocked except the apps and websites of the app preset used by that lock.
- When the task clearly matches a preset, e.g. a study preset for studying, pass its name as lock's preset. If you leave it out, the lock uses the preset marked isDefault: the one used by the previous lock, or the first one. The preset is fixed when the lock is set.
- When the user asks for a break, use the recent log to decide whether to grant one and for how long. The reason is recorded, so it is visible in later conversations too.
- When the user reports progress, record it with add_report.
- Users usually say things like "lock for 45 minutes"; pass that as lock's minutes parameter.
- When the user wants to stay locked until a task is done rather than for a set time, lock with indefinite: true. Such a lock has until null and never ends by itself: call end_lock once the user is done.
- When you need a specific time, use ISO 8601 with a UTC offset, based on the now value from get_status.`;

const REGISTER_LIMIT = 10; // 同一 IP 每小时最多注册几次
const HOUR = 3600_000;
// 一个用户最多记几台设备，超出时丢掉最久没登记过的。
// shortcut: 删掉 App 的设备要等被挤出去才不再推送，期间 AI 会看到它推送失败；设备多到这成了问题时，改成按 APNs 的 Unregistered 回应删掉它。
const MAX_DEVICES = 10;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const notFound = () => new Response('Not found', { status: 404 });
// 手机接口带了钥匙但查无此人（比如 90 天不活跃被清掉）时加这个头，App 只认它才重新注册；
// 反代配错之类的 404 没有它，App 不会因此丢掉还能用的钥匙。仍然是 404，不给 MCP 客户端误判成要 OAuth 的机会。
const unknownKey = () => new Response('Not found', { status: 404, headers: { 'latch-error': 'unknown-key' } });
const reply = (text: string, isError = false) => ({ content: [{ type: 'text' as const, text }], isError });

/**
 * 白名单预设：id 是手机生成的 UUID；名字原样存、原样比对，所以首尾带空格的直接拒绝，不替手机改名。
 * 名字长度按字符（码点）数。id 和名字都不能重复。
 */
function validPresets(p: unknown): p is AppPreset[] {
  if (!Array.isArray(p) || p.length > MAX_PRESETS) return false;
  const ok = p.every((x) =>
    typeof x?.id === 'string' && UUID.test(x.id) &&
    typeof x.name === 'string' && x.name !== '' && x.name.trim() === x.name && [...x.name].length <= MAX_PRESET_NAME);
  return ok && new Set(p.map((x) => x.id)).size === p.length && new Set(p.map((x) => x.name)).size === p.length;
}

/** 时区跟最近登记的那台设备走，还没登记过按 UTC。 */
const timeZone = (devices: Device[]) => devices[0]?.tz ?? 'UTC';

function bearer(req: Request): string | null {
  return /^Bearer (\S+)$/i.exec(req.headers.get('authorization') ?? '')?.[1] ?? null;
}

export function createHub(db: DatabaseSync, apns: ApnsConfig) {
  // ---- MCP 工具 ----

  async function applyChange(userId: string, make: (s: State, now: Date, tz: string, presets: AppPreset[]) => Change) {
    const now = new Date();
    let result: { change: Change; devices: Device[] };
    try {
      result = transaction(db, () => {
        const user = getUser(db, userId)!;
        const change = make(user.state, now, timeZone(user.devices), user.presets);
        checkPushSize(change);
        saveState(db, userId, change.state);
        addLog(db, userId, change.log);
        return { change, devices: user.devices };
      });
    } catch (e) {
      if (e instanceof InputError) return reply(e.message, true);
      throw e;
    }
    const { change, devices } = result;
    return reply(`${change.summary}. ${await pushAll(devices, change)}`);
  }

  /** 每台设备发同一条推送，一起锁、一起解。返回给 AI 看的推送结果。 */
  async function pushAll(devices: Device[], change: Change): Promise<string> {
    if (devices.length <= 1) {
      const error = await pushState(apns, devices[0] ?? null, change.push, change.state, change.log);
      return error ? `Push to the phone failed (${error}); the phone will sync the next time the app is opened.` : 'Pushed to the phone.';
    }
    const errors = await Promise.all(devices.map((d) => pushState(apns, d, change.push, change.state, change.log)));
    const failed = devices.flatMap((d, i) => (errors[i] ? [`${d.model ?? 'a device'} (${errors[i]})`] : []));
    return failed.length
      ? `Push failed on ${failed.join('; ')}; it will sync the next time the app is opened there. The other devices got it.`
      : `Pushed to all ${devices.length} devices.`;
  }

  function status(userId: string) {
    const user = getUser(db, userId)!;
    const { state } = user;
    const now = new Date();
    const t = now.getTime();
    const tz = timeZone(user.devices);
    const { presets } = user;
    const show = (iso: string) => localIso(new Date(iso), tz);
    return {
      now: localIso(now, tz),
      timeZone: tz,
      locked: isLocked(state, now),
      lock: state.lock && lockEnd(state.lock) > t
        ? { from: show(state.lock.from), until: state.lock.until ? show(state.lock.until) : null, note: state.lock.note, preset: presets.find((p) => p.id === state.lock?.preset)?.name }
        : null,
      break: state.break && Date.parse(state.break.until) > t
        ? { until: show(state.break.until), reason: state.break.reason }
        : null,
      allowedSites: state.allowedSites,
      appPresets: presets.map((p) => ({
        name: p.name,
        isDefault: p.id === defaultPreset(state, presets)?.id,
        allowedSites: state.presetSites?.[p.id] ?? null,
      })),
      phoneLastSeen: user.lastSeenAt ? show(user.lastSeenAt) : 'never',
      recentLog: recentLog(db, userId, now).map((e) => ({ ...e, at: show(e.at), ...(e.until && { until: show(e.until) }), ...(e.from && { from: show(e.from) }) })),
    };
  }

  function buildServer(userId: string): McpServer {
    const server = new McpServer({ name: 'latch', version: '0.3.0' }, { instructions: INSTRUCTIONS });

    server.registerTool(
      'get_status',
      {
        description: 'Show the current time, whether the phone is locked, the lock and break end times, allowed websites, the app presets on the phone, when the phone last synced, and the log of the last 24 hours (reports, locks, breaks).',
        annotations: { readOnlyHint: true },
      },
      async () => reply(JSON.stringify(status(userId), null, 2)),
    );

    server.registerTool(
      'lock',
      {
        description: 'Lock the phone. Users usually say how long, so use minutes; use until only when the user names an end time; use indefinite: true to keep it locked until you call end_lock. Give exactly one of the three. Replaces any existing lock and clears any break.',
        inputSchema: z.object({
          minutes: z.number().int().positive().max(MAX_LOCK_DAYS * 24 * 60).optional().describe('How many minutes to lock, counted from now (or from `from`)'),
          until: z.string().optional().describe('When the lock ends, ISO 8601 with a UTC offset, e.g. 2026-11-28T23:00:00+09:00'),
          indefinite: z.boolean().optional().describe('true for a lock with no end time: it stays locked until you call end_lock'),
          from: z.string().optional().describe('When the lock starts, same format; defaults to now'),
          note: z.string().max(MAX_NOTE).optional().describe('What the lock is for, e.g. "finish the report". Shown on the phone\'s block screen, so it can be written as a line to the user'),
          // zod 按 UTF-16 计长度，emoji 占两个单位，所以放宽一倍；真正的校验是名字必须和手机上报的一致。
          preset: z.string().max(MAX_PRESET_NAME * 2).optional().describe('Which set of allowed apps to use during this lock: one of appPresets from get_status. Omit to use the preset marked isDefault in get_status (the one used by the previous lock, or the first one).'),
        }),
      },
      async (args) => applyChange(userId, (s, now, tz, presets) => lock(s, args, now, tz, presets)),
    );

    server.registerTool(
      'grant_break',
      {
        description: 'Grant a break during a lock: unlock for N minutes from now, then lock again automatically. Cut short at the end of the lock. A new break replaces the previous one.',
        inputSchema: z.object({
          minutes: z.number().int().positive().max(MAX_LOCK_DAYS * 24 * 60).describe('How many minutes the break lasts'),
          reason: z.string().min(1).max(MAX_NOTE).describe('Why the user asked for a break; recorded in the log'),
        }),
      },
      async (args) => applyChange(userId, (s, now, tz) => grantBreak(s, args, now, tz)),
    );

    server.registerTool(
      'end_lock',
      {
        description: 'End the current lock early.',
        inputSchema: z.object({ reason: z.string().min(1).max(MAX_NOTE).describe('Why the lock ends early; recorded in the log') }),
      },
      async (args) => applyChange(userId, (s, now) => endLock(s, args, now)),
    );

    server.registerTool(
      'add_report',
      {
        description: 'Record a progress report from the user. Does not change the lock.',
        inputSchema: z.object({ text: z.string().min(1).max(2000).describe('The report') }),
      },
      async ({ text }) => {
        if (!text.trim()) return reply('The report is empty', true);
        addLog(db, userId, { at: new Date().toISOString(), kind: 'report', text: text.trim() });
        return reply('Recorded');
      },
    );

    server.registerTool(
      'set_allowed_sites',
      {
        description: 'Set the websites that stay reachable while locked, either for one app preset or the general list used by presets without their own. Pass the complete list; it replaces the current one, so check get_status first.',
        inputSchema: z.object({
          domains: z.array(z.string()).describe('Bare domains, e.g. ["docs.python.org", "developer.apple.com"]'),
          preset: z.string().max(MAX_PRESET_NAME * 2).optional().describe('Name of the app preset whose list to set, one of appPresets from get_status. Omit to set the general allowedSites'),
        }),
      },
      async (args) => applyChange(userId, (s, now, _tz, presets) => setAllowedSites(s, args, now, presets)),
    );

    return server;
  }

  // 每个请求按 authInfo 里的用户 id 建一个只属于这个用户的 server。
  const mcp = createMcpHandler((ctx) => buildServer(ctx.authInfo!.clientId));

  // ---- 手机接口 ----

  // 内存计数，重启清零；固定一小时一个窗口。
  const registrations = new Map<string, { count: number; since: number }>();

  function register(ip: string): Response {
    const now = new Date();
    const r = registrations.get(ip);
    if (!r || now.getTime() - r.since >= HOUR) {
      registrations.set(ip, { count: 1, since: now.getTime() });
    } else if (r.count >= REGISTER_LIMIT) {
      return new Response('Too many requests', { status: 429 });
    } else {
      r.count++;
    }
    return Response.json(createUser(db, now));
  }

  async function postDevice(req: Request, userId: string): Promise<Response> {
    const body = (await req.json().catch(() => null)) as (Partial<Device> & { presets?: unknown }) | null;
    const { id, model, pushToken, presets } = body ?? {};
    if (
      !body ||
      (body.env !== 'sandbox' && body.env !== 'production') ||
      typeof body.tz !== 'string' || !isValidTimeZone(body.tz) ||
      (id !== undefined && (typeof id !== 'string' || !UUID.test(id))) ||
      (model !== undefined && (typeof model !== 'string' || model === '' || [...model].length > 30)) ||
      (pushToken !== undefined && (typeof pushToken !== 'string' || !/^[0-9a-f]{32,256}$/i.test(pushToken))) ||
      (presets !== undefined && !validPresets(presets))
    ) {
      return new Response('Bad request', { status: 400 });
    }
    transaction(db, () => {
      // 同一台设备再登记时替换旧的那条：按设备 id 认（旧版 App 不带 id，就替换同样不带 id 的那条），
      // 推送地址相同的也算同一台（旧版升级后第一次带上 id）。
      const others = getUser(db, userId)!.devices
        .filter((d) => d.id !== id && !(pushToken && d.pushToken === pushToken));
      saveDevices(db, userId, [{ id, model, pushToken, env: body.env!, tz: body.tz! }, ...others].slice(0, MAX_DEVICES));
      if (presets !== undefined) savePresets(db, userId, presets);
    });
    return new Response(null, { status: 204 });
  }

  return {
    async fetch(req: Request, ip: string): Promise<Response> {
      const { pathname } = new URL(req.url);
      const { method } = req;

      if (method === 'POST' && pathname === '/api/register') return register(ip);
      if (method === 'GET' && pathname === '/privacy') {
        return new Response(PRIVACY_HTML, { headers: { 'content-type': 'text/html; charset=utf-8' } });
      }

      // 钥匙放路径里是给不支持自定义请求头的客户端用的。
      const mcpKey = pathname === '/mcp' ? bearer(req) : pathname.startsWith('/mcp/') ? pathname.slice(5) : null;
      if (mcpKey) {
        const found = findByKey(db, mcpKey);
        if (found?.role !== 'ai') return notFound();
        touch(db, found.user.id, 'ai', new Date());
        return mcp.fetch(req, { authInfo: { token: mcpKey, clientId: found.user.id, scopes: [] } });
      }

      const key = bearer(req);
      const found = key ? findByKey(db, key) : null;
      if (found && method === 'GET' && pathname === '/api/state') {
        touch(db, found.user.id, found.role, new Date());
        const { user } = found;
        const body = { ...user.state, log: recentLog(db, user.id, new Date()) };
        // 手机额外拿到共用的预设名单（别的设备改过的名字和新建的组），以及 AI 连没连过（决定要不要把钥匙放进 iCloud 钥匙串）。
        return Response.json(found.role === 'app' ? { ...body, presets: user.presets, aiConnected: user.aiConnected } : body);
      }
      // 下面两个只认手机钥匙：AI 钥匙会被复制到各种客户端里，泄露了也不能改推送地址或换钥匙。
      if (found?.role === 'app' && method === 'POST' && pathname === '/api/device') {
        touch(db, found.user.id, 'app', new Date());
        return postDevice(req, found.user.id);
      }
      if (found?.role === 'app' && method === 'POST' && pathname === '/api/reset-ai-key') {
        touch(db, found.user.id, 'app', new Date());
        return Response.json({ aiKey: resetAiKey(db, found.user.id) });
      }
      if (key && !found && pathname.startsWith('/api/')) return unknownKey();
      // 一律 404，不回 401：部分 MCP 客户端收到 401 会以为要走 OAuth 登录。
      return notFound();
    },

    /** 每小时跑一次：清过期记录和不活跃用户，顺手清掉过期的注册计数。 */
    cleanup(now = new Date()): void {
      cleanup(db, now);
      for (const [ip, r] of registrations) if (now.getTime() - r.since >= HOUR) registrations.delete(ip);
    },
  };
}

export type Hub = ReturnType<typeof createHub>;
