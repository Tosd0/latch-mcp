// 锁机状态的纯逻辑：不碰数据库和网络，方便单测。
// 时间一律以 UTC ISO 字符串存储（绝对时刻），时区只用于给人看的文案。

export type Lock = { from: string; until: string; note?: string };
export type Break = { until: string; reason: string };
export type State = {
  version: number;
  lock: Lock | null;
  break: Break | null;
  allowedSites: string[];
};

export const EMPTY_STATE: State = { version: 0, lock: null, break: null, allowedSites: [] };

// 系统上限 50 个例外域名，留一个给 localhost（App 内部加载本地网页要用）。
export const MAX_SITES = 49;

// 锁定最远能排到多久以后。
export const MAX_LOCK_DAYS = 366;
// 备注和理由会同时出现在推送的 state 和 log 里，中文一个字 3 字节，太长会顶破 APNs 的 4 KB 上限。
export const MAX_NOTE = 200;

/** 一条记录。text 只放语言无关的原始内容（备注、理由、汇报原文、域名），由手机按系统语言拼成句子。 */
export type LogEntry = {
  at: string;
  kind: 'report' | 'lock' | 'break' | 'end' | 'sites';
  text: string;
  until?: string;
};

/** 推送文字：手机按 loc-key 查本地化模板，把 loc-args 填进去。 */
export type PushText = { key: string; args: string[] };

/** 一次修改的结果：新状态、写进记录表的一条、推送文字、给 AI 看的一句话。 */
export type Change = { state: State; log: LogEntry; push: PushText; summary: string };

export class InputError extends Error {}

/** 当前是否锁定：在锁定时间段内，且不在通融时间内。 */
export function isLocked(s: State, now: Date): boolean {
  if (!s.lock) return false;
  const t = now.getTime();
  const inLock = Date.parse(s.lock.from) <= t && t < Date.parse(s.lock.until);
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
  args: { minutes?: number; until?: string; from?: string; note?: string },
  now: Date,
  tz: string,
): Change {
  // 用户习惯说「锁 45 分钟」，所以优先用 minutes，省得 AI 自己做时间换算。
  if ((args.minutes === undefined) === (args.until === undefined)) {
    throw new InputError('Give exactly one of minutes or until');
  }
  if (args.minutes !== undefined && (!Number.isInteger(args.minutes) || args.minutes <= 0)) {
    throw new InputError('minutes must be a positive integer');
  }
  const from = args.from ? parseInstant(args.from, 'from') : now;
  const until = args.minutes !== undefined
    ? new Date(from.getTime() + args.minutes * 60_000)
    : parseInstant(args.until as string, 'until');
  if (until.getTime() <= Math.max(now.getTime(), from.getTime())) {
    throw new InputError('until must be later than now and later than from');
  }
  // 超大的时间会存成 +192159-… 这种六位年份，手机解析不了，就再也同步不上；用 !(≤) 顺带挡住溢出成 NaN 的情况。
  const limit = now.getTime() + MAX_LOCK_DAYS * 86400_000;
  if (!(until.getTime() <= limit)) {
    throw new InputError(`A lock can end at most ${MAX_LOCK_DAYS} days from now`);
  }
  const note = args.note?.trim() || undefined;
  const startsLater = from.getTime() > now.getTime();
  const end = clock(until, now, tz);
  return {
    // 新锁定覆盖旧锁定，并清掉通融：重新锁上就是要立刻生效。
    state: { ...s, version: s.version + 1, lock: { from: from.toISOString(), until: until.toISOString(), note }, break: null },
    log: { at: now.toISOString(), kind: 'lock', text: note ?? '', until: until.toISOString() },
    push: startsLater
      ? { key: 'lock.scheduled', args: [clock(from, now, tz), end] }
      : args.minutes !== undefined
        ? { key: 'lock.minutes', args: [String(args.minutes), end] }
        : { key: 'lock.until', args: [end] },
    summary: startsLater ? `Lock scheduled from ${clock(from, now, tz)} to ${end}` : `Locked until ${end}`,
  };
}

export function grantBreak(s: State, args: { minutes: number; reason: string }, now: Date, tz: string): Change {
  const t = now.getTime();
  if (!s.lock || t < Date.parse(s.lock.from) || t >= Date.parse(s.lock.until)) {
    throw new InputError('Not inside a lock period, so there is nothing to grant a break from');
  }
  if (!Number.isInteger(args.minutes) || args.minutes <= 0) throw new InputError('minutes must be a positive integer');
  const reason = args.reason.trim();
  if (!reason) throw new InputError('A break needs a reason');
  const until = new Date(Math.min(t + args.minutes * 60_000, Date.parse(s.lock.until)));
  const end = clock(until, now, tz);
  return {
    state: { ...s, version: s.version + 1, break: { until: until.toISOString(), reason } },
    log: { at: now.toISOString(), kind: 'break', text: reason, until: until.toISOString() },
    push: { key: 'break.until', args: [end] },
    summary: `Break granted until ${end}`,
  };
}

export function endLock(s: State, args: { reason: string }, now: Date): Change {
  if (!s.lock || now.getTime() >= Date.parse(s.lock.until)) throw new InputError('There is no lock to end');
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

export function setAllowedSites(s: State, args: { domains: string[] }, now: Date): Change {
  const domains = [...new Set(args.domains.map((d) => d.trim().toLowerCase()))].filter(Boolean);
  const bad = domains.filter((d) => !DOMAIN.test(d));
  if (bad.length) throw new InputError(`Only bare domains are accepted (no https:// and no path); invalid: ${bad.join(', ')}`);
  if (domains.length > MAX_SITES) throw new InputError(`At most ${MAX_SITES} allowed sites; got ${domains.length}`);
  return {
    state: { ...s, version: s.version + 1, allowedSites: domains },
    log: { at: now.toISOString(), kind: 'sites', text: domains.join(',') },
    push: { key: 'sites.updated', args: [] },
    summary: `Allowed sites set to: ${domains.join(', ') || '(none)'}`,
  };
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
