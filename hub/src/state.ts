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

/** 一次修改的结果：新状态、写进记录表的一行、推送到手机的文案。 */
export type Change = { state: State; logKind: string; logText: string; notice: string };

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
    throw new InputError(`${field} 需要带时区偏移的 ISO 8601 时间，例如 2026-11-28T23:00:00+09:00，收到的是「${input}」`);
  }
  return new Date(ms);
}

export function lock(
  s: State,
  args: { minutes?: number; until?: string; from?: string; note?: string },
  now: Date,
  tz: string,
): Change {
  // 用户习惯说「锁 45 分钟」，所以优先用 minutes，省得 Claude 自己做时间换算。
  if ((args.minutes === undefined) === (args.until === undefined)) {
    throw new InputError('minutes 和 until 必须且只能给一个');
  }
  if (args.minutes !== undefined && (!Number.isInteger(args.minutes) || args.minutes <= 0)) {
    throw new InputError('minutes 必须是正整数');
  }
  const from = args.from ? parseInstant(args.from, 'from') : now;
  const until = args.minutes !== undefined
    ? new Date(from.getTime() + args.minutes * 60_000)
    : parseInstant(args.until as string, 'until');
  if (until.getTime() <= Math.max(now.getTime(), from.getTime())) {
    throw new InputError('until 必须晚于现在，也晚于 from');
  }
  const note = args.note?.trim() || undefined;
  const startsLater = from.getTime() > now.getTime();
  return {
    // 新锁定覆盖旧锁定，并清掉通融：重新锁上就是要立刻生效。
    state: { ...s, version: s.version + 1, lock: { from: from.toISOString(), until: until.toISOString(), note }, break: null },
    logKind: 'lock',
    logText: `锁定 ${localIso(from, tz)} 至 ${localIso(until, tz)}${note ? `：${note}` : ''}`,
    notice: startsLater
      ? `${clock(from, now, tz)} 开始锁，到 ${clock(until, now, tz)}`
      : args.minutes !== undefined
        ? `锁 ${args.minutes} 分钟，到 ${clock(until, now, tz)}`
        : `锁到 ${clock(until, now, tz)}`,
  };
}

export function grantBreak(s: State, args: { minutes: number; reason: string }, now: Date, tz: string): Change {
  const t = now.getTime();
  if (!s.lock || t < Date.parse(s.lock.from) || t >= Date.parse(s.lock.until)) {
    throw new InputError('现在不在锁定时间段内，不需要通融');
  }
  if (!Number.isInteger(args.minutes) || args.minutes <= 0) throw new InputError('minutes 必须是正整数');
  const reason = args.reason.trim();
  if (!reason) throw new InputError('通融必须写理由');
  const until = new Date(Math.min(t + args.minutes * 60_000, Date.parse(s.lock.until)));
  return {
    state: { ...s, version: s.version + 1, break: { until: until.toISOString(), reason } },
    logKind: 'break',
    logText: `通融 ${args.minutes} 分钟（到 ${localIso(until, tz)}）：${reason}`,
    notice: `通融到 ${clock(until, now, tz)}`,
  };
}

export function endLock(s: State, args: { reason: string }, now: Date): Change {
  if (!s.lock || now.getTime() >= Date.parse(s.lock.until)) throw new InputError('现在没有锁定');
  const reason = args.reason.trim();
  if (!reason) throw new InputError('提前解锁必须写理由');
  return {
    state: { ...s, version: s.version + 1, lock: null, break: null },
    logKind: 'end',
    logText: `提前解锁：${reason}`,
    notice: '已解锁',
  };
}

const DOMAIN = /^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;

export function setAllowedSites(s: State, args: { domains: string[] }): Change {
  const domains = [...new Set(args.domains.map((d) => d.trim().toLowerCase()))].filter(Boolean);
  const bad = domains.filter((d) => !DOMAIN.test(d));
  if (bad.length) throw new InputError(`只接受裸域名（不带 https:// 和路径），这些不合格：${bad.join(', ')}`);
  if (domains.length > MAX_SITES) throw new InputError(`白名单网站最多 ${MAX_SITES} 个，收到 ${domains.length} 个`);
  return {
    state: { ...s, version: s.version + 1, allowedSites: domains },
    logKind: 'sites',
    logText: `白名单网站：${domains.join(', ') || '（空）'}`,
    notice: '白名单网站已更新',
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

/** 本地时间的 ISO 写法，例如 2026-11-28T23:00:00+09:00。Claude 可以直接照这个格式回传。 */
export function localIso(date: Date, tz: string): string {
  const p = parts(date, tz);
  const offset = p.timeZoneName === 'GMT' ? '+00:00' : p.timeZoneName.replace('GMT', '');
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:${p.second}${offset}`;
}

/** 本地日期 YYYY-MM-DD，用来划分「今天」。 */
export function localDate(date: Date, tz: string): string {
  return localIso(date, tz).slice(0, 10);
}

/** 通知文案里的时间：同一天只写「23:00」，跨天写「11-29 01:00」。 */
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
