// 锁机状态的纯逻辑：不碰数据库和网络，方便单测。
// 时间一律以 UTC ISO 字符串存储（绝对时刻），时区只用于给人看的文案。

// preset 是这次锁定用的那组白名单预设的 id；旧版 App 没报过预设时为空，手机用当时选中的那组。
// until 为空表示不限时：一直锁到 AI 调 end_lock。
export type Lock = { from: string; until?: string; note?: string; preset?: string };
export type Break = { until: string; reason: string };
export type State = {
  version: number;
  lock: Lock | null;
  break: Break | null;
  /** 通用的网站白名单：没有单独设过网站的预设用它。 */
  allowedSites: string[];
  /** 按预设 id 单独设的网站白名单。 */
  presetSites?: Record<string, string[]>;
  /** 上一次锁定用的预设 id。锁定结束后 lock 清空，它留着，下次 AI 不指定时接着用。 */
  lastPreset?: string;
};

/** 手机上报的一组白名单预设。按 id 对应，改名不会丢掉它的网站和正在用它的锁定；AI 只看得到名字。 */
export type AppPreset = { id: string; name: string };

export const EMPTY_STATE: State = { version: 0, lock: null, break: null, allowedSites: [] };

// 系统上限 50 个例外域名，留一个给 localhost（App 内部加载本地网页要用）。
export const MAX_SITES = 49;

// 锁定最远能排到多久以后。
export const MAX_LOCK_DAYS = 366;
// 备注和理由会同时出现在推送的 state 和 log 里，中文一个字 3 字节，太长会顶破 APNs 的 4 KB 上限。
export const MAX_NOTE = 200;
export const MAX_PRESETS = 20;
export const MAX_PRESET_NAME = 30;
// APNs 整条通知上限 4 KB，aps 部分（标题、loc-key、时间参数）留 300 字节，剩下给 state 和 log。
export const MAX_PUSH_BYTES = 4096 - 300;

/** 一条记录。text 只放语言无关的原始内容（备注、理由、汇报原文、域名），由手机按系统语言拼成句子。 */
export type LogEntry = {
  at: string;
  kind: 'report' | 'lock' | 'break' | 'end' | 'sites';
  text: string;
  until?: string;
  /** 只有预约的锁定（开始时刻晚于 at）才带：手机按它统计锁了多久，没带就从 at 算起。 */
  from?: string;
};

/** 推送文字：手机按 loc-key 查本地化模板，把 loc-args 填进去。 */
export type PushText = { key: string; args: string[] };

/** 一次修改的结果：新状态、写进记录表的一条、推送文字、给 AI 看的一句话。 */
export type Change = { state: State; log: LogEntry; push: PushText; summary: string };

export class InputError extends Error {}

/** 锁定结束的时刻（毫秒），不限时的锁定是 Infinity。 */
export function lockEnd(lock: Lock): number {
  return lock.until ? Date.parse(lock.until) : Infinity;
}

/** 当前是否锁定：在锁定时间段内，且不在通融时间内。 */
export function isLocked(s: State, now: Date): boolean {
  if (!s.lock) return false;
  const t = now.getTime();
  const inLock = Date.parse(s.lock.from) <= t && t < lockEnd(s.lock);
  const onBreak = s.break !== null && t < Date.parse(s.break.until);
  return inLock && !onBreak;
}

/** 解析带时区偏移的 ISO 8601。不带偏移的时间有歧义，直接拒绝。 */
export function parseInstant(input: string, field: string): Date {
  const ms = /(Z|[+-]\d{2}:\d{2})$/i.test(input.trim()) ? Date.parse(input) : NaN;
  if (Number.isNaN(ms)) {
    throw new InputError(`${field} must be an ISO 8601 time with a UTC offset, e.g. 2026-11-28T23:00:00+09:00; got "${input}"`);
  }
  return new Date(ms);
}

export function lock(
  s: State,
  args: { minutes?: number; until?: string; indefinite?: boolean; from?: string; note?: string; preset?: string },
  now: Date,
  tz: string,
  presets: AppPreset[] = [], // 手机上报的白名单预设
): Change {
  // 用户习惯说「锁 45 分钟」，所以优先用 minutes，省得 AI 自己做时间换算。
  // 不限时要显式传 indefinite: true，不能靠三个都不传来表示：AI 漏传参数时不该变成一直锁着。
  const given = [args.minutes !== undefined, args.until !== undefined, args.indefinite === true].filter(Boolean).length;
  if (given !== 1) throw new InputError('Give exactly one of minutes, until, or indefinite: true');
  if (args.minutes !== undefined && (!Number.isInteger(args.minutes) || args.minutes <= 0)) {
    throw new InputError('minutes must be a positive integer');
  }
  const from = args.from ? parseInstant(args.from, 'from') : now;
  const until = args.indefinite
    ? undefined
    : args.minutes !== undefined
      ? new Date(from.getTime() + args.minutes * 60_000)
      : parseInstant(args.until as string, 'until');
  if (until && until.getTime() <= Math.max(now.getTime(), from.getTime())) {
    throw new InputError('until must be later than now and later than from');
  }
  // 超大的时间会存成 +192159-… 这种六位年份，手机解析不了，就再也同步不上；用 !(≤) 顺带挡住溢出成 NaN 的情况。
  // 不限时的锁定没有结束时间，就拿开始时间来挡。
  const limit = now.getTime() + MAX_LOCK_DAYS * 86400_000;
  if (!((until ?? from).getTime() <= limit)) {
    throw new InputError(`A lock can ${until ? 'end' : 'start'} at most ${MAX_LOCK_DAYS} days from now`);
  }
  const note = args.note?.trim() || undefined;
  // 用哪组在加锁这一刻就定下来，写进 lock.preset，锁定期间手机上怎么改别的组都不影响这次。
  const preset = args.preset ? findPreset(presets, args.preset) : defaultPreset(s, presets);
  const startsLater = from.getTime() > now.getTime();
  const start = clock(from, now, tz);
  const end = until ? clock(until, now, tz) : '';
  const untilIso = until && { until: until.toISOString() };
  return {
    // 新锁定覆盖旧锁定，并清掉通融：重新锁上就是要立刻生效。
    state: {
      ...s,
      version: s.version + 1,
      lock: { from: from.toISOString(), ...untilIso, note, ...(preset && { preset: preset.id }) },
      break: null,
      ...(preset && { lastPreset: preset.id }),
    },
    log: { at: now.toISOString(), kind: 'lock', text: note ?? '', ...untilIso, ...(startsLater && { from: from.toISOString() }) },
    push: !until
      ? startsLater ? { key: 'lock.scheduled.indefinite', args: [start] } : { key: 'lock.indefinite', args: [] }
      : startsLater
        ? { key: 'lock.scheduled', args: [start, end] }
        : args.minutes !== undefined
          ? { key: 'lock.minutes', args: [String(args.minutes), end] }
          : { key: 'lock.until', args: [end] },
    summary: (!until
      ? `${startsLater ? `Lock scheduled from ${start}` : 'Locked'} with no end time; it stays locked until you call end_lock`
      : startsLater ? `Lock scheduled from ${start} to ${end}` : `Locked until ${end}`)
      + (preset ? ` using app preset "${preset.name}"` : ''),
  };
}

export function grantBreak(s: State, args: { minutes: number; reason: string }, now: Date, tz: string): Change {
  const t = now.getTime();
  if (!s.lock || t < Date.parse(s.lock.from) || t >= lockEnd(s.lock)) {
    throw new InputError('Not inside a lock period, so there is nothing to grant a break from');
  }
  if (!Number.isInteger(args.minutes) || args.minutes <= 0) throw new InputError('minutes must be a positive integer');
  const reason = args.reason.trim();
  if (!reason) throw new InputError('A break needs a reason');
  const until = new Date(Math.min(t + args.minutes * 60_000, lockEnd(s.lock)));
  const end = clock(until, now, tz);
  return {
    state: { ...s, version: s.version + 1, break: { until: until.toISOString(), reason } },
    log: { at: now.toISOString(), kind: 'break', text: reason, until: until.toISOString() },
    push: { key: 'break.until', args: [end] },
    summary: `Break granted until ${end}`,
  };
}

export function endLock(s: State, args: { reason: string }, now: Date): Change {
  if (!s.lock || now.getTime() >= lockEnd(s.lock)) throw new InputError('There is no lock to end');
  const reason = args.reason.trim();
  if (!reason) throw new InputError('Ending a lock early needs a reason');
  return {
    state: { ...s, version: s.version + 1, lock: null, break: null },
    log: { at: now.toISOString(), kind: 'end', text: reason },
    push: { key: 'lock.ended', args: [] },
    summary: 'Lock ended',
  };
}

const DOMAIN = /^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;

export function setAllowedSites(
  s: State,
  args: { domains: string[]; preset?: string },
  now: Date,
  presets: AppPreset[] = [], // 手机上报的白名单预设
): Change {
  const domains = [...new Set(args.domains.map((d) => d.trim().toLowerCase()))].filter(Boolean);
  const bad = domains.filter((d) => !DOMAIN.test(d));
  if (bad.length) throw new InputError(`Only bare domains are accepted (no https:// and no path); invalid: ${bad.join(', ')}`);
  if (domains.length > MAX_SITES) throw new InputError(`At most ${MAX_SITES} allowed sites; got ${domains.length}`);
  const preset = args.preset ? findPreset(presets, args.preset) : undefined;
  // 顺手丢掉手机上已经删掉的预设的网站，它们也占推送的 4 KB。手机还没报过预设时不清，免得把数据清光。
  const presetSites = Object.fromEntries(
    Object.entries(s.presetSites ?? {}).filter(([id]) => !presets.length || presets.some((p) => p.id === id)),
  );
  if (preset) presetSites[preset.id] = domains;
  const list = domains.join(', ') || '(none)';
  return {
    state: { ...s, version: s.version + 1, allowedSites: preset ? s.allowedSites : domains, presetSites },
    log: { at: now.toISOString(), kind: 'sites', text: (preset ? `${preset.name}: ` : '') + domains.join(',') },
    push: { key: 'sites.updated', args: [] },
    summary: preset
      ? `Allowed sites for app preset "${preset.name}" set to: ${list}`
      : `Allowed sites set to: ${list}. App presets without their own list use these`,
  };
}

/** AI 不指定时用哪组：接着用上一次锁定的那组；没锁过或那组已经删了，用手机列表里的第一组（只有一组时就是它）。 */
export function defaultPreset(s: State, presets: AppPreset[]): AppPreset | undefined {
  return presets.find((p) => p.id === s.lastPreset) ?? presets[0];
}

/** 按名字找 AI 指定的预设。对不上就报错，免得锁上之后放行的不是 AI 以为的那组。 */
function findPreset(presets: AppPreset[], name: string): AppPreset {
  const found = presets.find((p) => p.name === name);
  if (found) return found;
  throw new InputError(presets.length
    ? `Unknown app preset "${name}". The phone has: ${presets.map((p) => p.name).join(', ')}`
    : 'The phone has not reported any app presets yet; leave preset out');
}

/** 整个状态和这条记录要随推送下发，超过 APNs 的上限就整条发不出去，所以在写入之前就拒绝。 */
export function checkPushSize(change: Change): void {
  const bytes = new TextEncoder().encode(JSON.stringify({ state: change.state, log: change.log })).length;
  if (bytes > MAX_PUSH_BYTES) {
    throw new InputError('This change would make the push to the phone too large (over 4 KB). There are too many allowed websites across the app presets; remove some first');
  }
}

// ---- 时间显示 ----

function parts(date: Date, tz: string): Record<string, string> {
  const fmt = new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', timeZoneName: 'longOffset',
  });
  return Object.fromEntries(fmt.formatToParts(date).map((p) => [p.type, p.value]));
}

/** 本地时间的 ISO 写法，例如 2026-11-28T23:00:00+09:00。AI 可以直接照这个格式回传。 */
export function localIso(date: Date, tz: string): string {
  const p = parts(date, tz);
  const offset = p.timeZoneName === 'GMT' ? '+00:00' : p.timeZoneName.replace('GMT', '');
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:${p.second}${offset}`;
}

/** 本地日期 YYYY-MM-DD。 */
export function localDate(date: Date, tz: string): string {
  return localIso(date, tz).slice(0, 10);
}

/** 通知里的时间：同一天只写「23:00」，跨天写「11-29 01:00」，中英文通用。 */
export function clock(date: Date, now: Date, tz: string): string {
  const iso = localIso(date, tz);
  const hm = iso.slice(11, 16);
  return localDate(date, tz) === localDate(now, tz) ? hm : `${iso.slice(5, 10)} ${hm}`;
}

export function isValidTimeZone(tz: string): boolean {
  try {
    new Intl.DateTimeFormat('en-US', { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}
