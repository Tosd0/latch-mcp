// 中枢入口：claude.ai 连接器走 /mcp（Bearer MCP_TOKEN），手机走 /api/*（Bearer APP_TOKEN），其余一律 404。

import { createMcpHandler, McpServer } from '@modelcontextprotocol/server';
import * as z from 'zod/v4';
import { type Device, pushState } from './apns.ts';
import {
  type Change, EMPTY_STATE, InputError, type State,
  endLock, grantBreak, isLocked, isValidTimeZone, localDate, localIso, lock, setAllowedSites,
} from './state.ts';

type HubEnv = {
  DB: D1Database;
  DEFAULT_TZ: string;
  MCP_TOKEN?: string; // claude.ai 连接器用，和手机用的 APP_TOKEN 分开
  APP_TOKEN?: string;
  APNS_KEY?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_TOPIC?: string;
};

const INSTRUCTIONS = `这个服务器管理用户 iPhone 的锁机状态。用户容易无意识地刷手机，由你来决定什么时候锁、锁到几点、要不要通融。
- 动手前先调 get_status：看现在几点（时区以它为准）、是否锁定、今天的汇报和求情记录。
- 锁定期间，除了用户在手机上自选的白名单 App 和 allowedSites 里的网站，其他 App 和网站都会被挡住。
- 用户求情时，结合今天的记录判断是否通融、通融多久；理由会被记下，换个对话也能看到。
- 用户汇报进度时，用 add_report 记下来。
- 用户通常说「锁 45 分钟」这样的时长，直接用 lock 的 minutes 参数。
- 需要具体时刻时，用带时区偏移的 ISO 8601，按 get_status 给出的 now 换算。`;

// ---- 存储 ----

async function load<T>(db: D1Database, key: string, fallback: T): Promise<T> {
  const row = await db.prepare('SELECT json FROM kv WHERE key = ?').bind(key).first<{ json: string }>();
  return row ? (JSON.parse(row.json) as T) : fallback;
}

function saveStmt(db: D1Database, key: string, value: unknown): D1PreparedStatement {
  return db
    .prepare('INSERT INTO kv (key, json) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET json = excluded.json')
    .bind(key, JSON.stringify(value));
}

function logStmt(db: D1Database, now: Date, kind: string, text: string): D1PreparedStatement {
  return db.prepare('INSERT INTO log (at, kind, text) VALUES (?, ?, ?)').bind(now.toISOString(), kind, text);
}

async function context(env: HubEnv) {
  const [state, device] = await Promise.all([
    load<State>(env.DB, 'state', EMPTY_STATE),
    load<Device | null>(env.DB, 'device', null),
  ]);
  return { state, device, tz: device?.tz ?? env.DEFAULT_TZ, now: new Date() };
}

// ---- MCP 工具 ----

const reply = (text: string, isError = false) => ({ content: [{ type: 'text' as const, text }], isError });

async function applyChange(env: HubEnv, make: (s: State, now: Date, tz: string) => Change) {
  // shortcut: 读-改-写没有加锁，两个请求同时改会后写覆盖先写；只有一个用户，够用。
  const { state, device, tz, now } = await context(env);
  let change: Change;
  try {
    change = make(state, now, tz);
  } catch (e) {
    if (e instanceof InputError) return reply(e.message, true);
    throw e;
  }
  await env.DB.batch([saveStmt(env.DB, 'state', change.state), logStmt(env.DB, now, change.logKind, change.logText)]);
  const pushError = await pushState(env, device, change.notice, change.state);
  return reply(
    pushError
      ? `${change.notice}。手机推送失败（${pushError}），手机下次打开 App 时会同步。`
      : `${change.notice}。已推送到手机。`,
  );
}

async function status(env: HubEnv) {
  const { state, device, tz, now } = await context(env);
  const t = now.getTime();
  const show = (iso: string) => localIso(new Date(iso), tz);
  // 取 48 小时再按本地日期筛「今天」，不用在 SQL 里算时区。
  const since = new Date(t - 48 * 3600_000).toISOString();
  const { results } = await env.DB.prepare('SELECT at, kind, text FROM log WHERE at >= ? ORDER BY at')
    .bind(since)
    .all<{ at: string; kind: string; text: string }>();
  const today = localDate(now, tz);
  return {
    now: localIso(now, tz),
    timeZone: tz,
    locked: isLocked(state, now),
    lock: state.lock && Date.parse(state.lock.until) > t
      ? { from: show(state.lock.from), until: show(state.lock.until), note: state.lock.note }
      : null,
    break: state.break && Date.parse(state.break.until) > t
      ? { until: show(state.break.until), reason: state.break.reason }
      : null,
    allowedSites: state.allowedSites,
    phoneLastSeen: device?.lastSeenAt ? show(device.lastSeenAt) : '从未同步',
    todayLog: results
      .filter((r) => localDate(new Date(r.at), tz) === today)
      .map((r) => ({ time: show(r.at).slice(11, 16), kind: r.kind, text: r.text })),
  };
}

function buildServer(env: HubEnv): McpServer {
  const server = new McpServer({ name: 'connect', version: '0.1.0' }, { instructions: INSTRUCTIONS });

  server.registerTool(
    'get_status',
    {
      description: '查看现在几点、是否锁定、锁到几点、通融到几点、白名单网站、手机上次同步时间，以及今天的汇报和求情记录。',
      annotations: { readOnlyHint: true },
    },
    async () => reply(JSON.stringify(await status(env), null, 2)),
  );

  server.registerTool(
    'lock',
    {
      description: '锁定手机。用户通常说「锁多久」，用 minutes；只有用户说「锁到几点」时才用 until，两者只能给一个。会覆盖已有的锁定并清掉通融。',
      inputSchema: z.object({
        minutes: z.number().int().positive().optional().describe('锁多少分钟，从现在（或 from）算起'),
        until: z.string().optional().describe('锁定结束时间，带时区偏移的 ISO 8601，例如 2026-11-28T23:00:00+09:00'),
        from: z.string().optional().describe('锁定开始时间，格式同上；不填就是现在'),
        note: z.string().optional().describe('这次锁定是为了什么，例如「写完报告」。会显示在手机遮罩和电脑提示上，可以写成对用户说的一句话'),
      }),
    },
    async (args) => applyChange(env, (s, now, tz) => lock(s, args, now, tz)),
  );

  server.registerTool(
    'grant_break',
    {
      description: '锁定期间临时通融：从现在起放开 N 分钟，到点自动锁回；超过锁定结束时间则截到结束时间。再次通融会覆盖上一次。',
      inputSchema: z.object({
        minutes: z.number().int().positive().describe('通融多少分钟'),
        reason: z.string().min(1).describe('用户求情的理由，会记进记录'),
      }),
    },
    async (args) => applyChange(env, (s, now, tz) => grantBreak(s, args, now, tz)),
  );

  server.registerTool(
    'end_lock',
    {
      description: '提前结束当前锁定。',
      inputSchema: z.object({ reason: z.string().min(1).describe('为什么提前解锁，会记进记录') }),
    },
    async (args) => applyChange(env, (s, now) => endLock(s, args, now)),
  );

  server.registerTool(
    'add_report',
    {
      description: '记一条用户的进度汇报。不改变锁定状态。',
      inputSchema: z.object({ text: z.string().min(1).describe('汇报内容') }),
    },
    async ({ text }) => {
      await logStmt(env.DB, new Date(), 'report', text.trim()).run();
      return reply('已记下');
    },
  );

  server.registerTool(
    'set_allowed_sites',
    {
      description: '设置锁定期间可以访问的网站。传完整列表，会整体替换；先用 get_status 看现有列表。',
      inputSchema: z.object({
        domains: z.array(z.string()).describe('裸域名列表，例如 ["docs.python.org", "developer.apple.com"]'),
      }),
    },
    async (args) => applyChange(env, (s) => setAllowedSites(s, args)),
  );

  return server;
}

// ---- 手机接口 ----

async function postDevice(req: Request, env: HubEnv): Promise<Response> {
  const body = (await req.json().catch(() => null)) as Partial<Device> | null;
  const pushToken = body?.pushToken;
  if (
    !body ||
    (body.env !== 'sandbox' && body.env !== 'production') ||
    typeof body.tz !== 'string' || !isValidTimeZone(body.tz) ||
    (pushToken !== undefined && !/^[0-9a-f]{32,256}$/i.test(pushToken))
  ) {
    return new Response('Bad request', { status: 400 });
  }
  const device: Device = { pushToken, env: body.env, tz: body.tz, lastSeenAt: new Date().toISOString() };
  await saveStmt(env.DB, 'device', device).run();
  return new Response(null, { status: 204 });
}

let mcp: ReturnType<typeof createMcpHandler> | undefined;

// 密钥没配置时直接关掉对应入口，免得「Bearer undefined」能通过。
const hasBearer = (req: Request, token: string | undefined) =>
  !!token && req.headers.get('authorization') === `Bearer ${token}`;

export default {
  async fetch(req, env) {
    const { pathname } = new URL(req.url);
    if (pathname === '/mcp' && hasBearer(req, env.MCP_TOKEN)) {
      mcp ??= createMcpHandler(() => buildServer(env));
      return mcp.fetch(req);
    }
    if (hasBearer(req, env.APP_TOKEN)) {
      if (req.method === 'GET' && pathname === '/api/state') {
        return Response.json(await load<State>(env.DB, 'state', EMPTY_STATE));
      }
      if (req.method === 'POST' && pathname === '/api/device') return postDevice(req, env);
    }
    // 一律 404，不回 401：claude.ai 收到 401 会以为要走 OAuth 登录。
    return new Response('Not found', { status: 404 });
  },
} satisfies ExportedHandler<HubEnv>;
