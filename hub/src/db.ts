// SQLite 存储：每个用户一行（状态、设备列表、白名单预设存成 JSON），另有一张记录表。
// node:sqlite 是同步 API，一个事务里的读-改-写不会被别的请求插进来。

import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import type { Device } from './apns.ts';
import { type AppPreset, EMPTY_STATE, type LogEntry, type State } from './state.ts';

export type User = {
  id: string;
  state: State;
  /** 同一个用户的所有设备，最近登记的在前。 */
  devices: Device[];
  /** 白名单预设的 id 和名字，所有设备共用一份，以最后报上来的为准。 */
  presets: AppPreset[];
  lastSeenAt: string | null;
  /** AI 用钥匙联系过中枢没有。 */
  aiConnected: boolean;
};

type UserRow = {
  id: string; state: string; device: string | null; devices: string | null; presets: string | null;
  last_seen_at: string | null; last_ai_at: string | null;
};
// 只支持一台设备时存在 device 列里的单个对象，预设挂在它上面。设备列表和预设另存新列、不改 device 列，
// 这样中枢退回旧版时还能读到那一台设备照常推送。
type LegacyDevice = Device & { presets?: AppPreset[] };
const USER_COLUMNS = 'id, state, device, devices, presets, last_seen_at, last_ai_at';
type LogRow = { at: string; kind: LogEntry['kind']; text: string; until: string | null; from_at: string | null };

export const newKey = () => randomBytes(32).toString('base64url');
// 只存钥匙的哈希，数据库泄露也拿不到能用的钥匙。钥匙本身是 256 位随机数，不需要加盐慢哈希。
export const hashKey = (key: string) => createHash('sha256').update(key).digest('hex');

export function openDb(path: string): DatabaseSync {
  const db = new DatabaseSync(path); // 外键约束默认开启，删用户时记录跟着删
  db.exec(`
    CREATE TABLE IF NOT EXISTS users (
      id TEXT PRIMARY KEY,
      app_key_hash TEXT NOT NULL UNIQUE,
      ai_key_hash TEXT NOT NULL UNIQUE,
      state TEXT NOT NULL,
      device TEXT,
      last_seen_at TEXT,
      last_ai_at TEXT,
      created_at TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS log (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      at TEXT NOT NULL,
      kind TEXT NOT NULL,
      text TEXT NOT NULL,
      until TEXT
    );
    CREATE INDEX IF NOT EXISTS log_user_at ON log (user_id, at);
    CREATE INDEX IF NOT EXISTS log_at ON log (at);
  `);
  // 预约锁定的开始时刻、设备列表、共用的白名单预设是后加的列，旧库补上。
  const logColumns = db.prepare('PRAGMA table_info(log)').all() as { name: string }[];
  if (!logColumns.some((c) => c.name === 'from_at')) db.exec('ALTER TABLE log ADD COLUMN from_at TEXT');
  const userColumns = db.prepare('PRAGMA table_info(users)').all() as { name: string }[];
  for (const column of ['devices', 'presets']) {
    if (!userColumns.some((c) => c.name === column)) db.exec(`ALTER TABLE users ADD COLUMN ${column} TEXT`);
  }
  return db;
}

/** 在一个事务里跑 fn，出错回滚。 */
export function transaction<T>(db: DatabaseSync, fn: () => T): T {
  db.exec('BEGIN IMMEDIATE');
  try {
    const result = fn();
    db.exec('COMMIT');
    return result;
  } catch (e) {
    db.exec('ROLLBACK');
    throw e;
  }
}

export function createUser(db: DatabaseSync, now: Date): { appKey: string; aiKey: string } {
  const appKey = newKey();
  const aiKey = newKey();
  db.prepare('INSERT INTO users (id, app_key_hash, ai_key_hash, state, created_at) VALUES (?, ?, ?, ?, ?)')
    .run(randomUUID(), hashKey(appKey), hashKey(aiKey), JSON.stringify(EMPTY_STATE), now.toISOString());
  return { appKey, aiKey };
}

function toUser(row: UserRow): User {
  const legacy = row.device ? (JSON.parse(row.device) as LegacyDevice) : null;
  const { presets: legacyPresets, ...legacyDevice } = legacy ?? {};
  return {
    id: row.id,
    state: JSON.parse(row.state) as State,
    devices: row.devices ? (JSON.parse(row.devices) as Device[]) : legacy ? [legacyDevice as Device] : [],
    presets: row.presets ? (JSON.parse(row.presets) as AppPreset[]) : (legacyPresets ?? []),
    lastSeenAt: row.last_seen_at,
    aiConnected: row.last_ai_at !== null,
  };
}

/** 按钥匙找用户，同时告诉调用方这是手机钥匙还是 AI 钥匙。 */
export function findByKey(db: DatabaseSync, key: string): { user: User; role: 'app' | 'ai' } | null {
  const hash = hashKey(key);
  const row = db.prepare(`SELECT ${USER_COLUMNS}, app_key_hash = ? AS is_app FROM users WHERE app_key_hash = ? OR ai_key_hash = ?`)
    .get(hash, hash, hash) as (UserRow & { is_app: number }) | undefined;
  return row ? { user: toUser(row), role: row.is_app ? 'app' : 'ai' } : null;
}

export function getUser(db: DatabaseSync, id: string): User | null {
  const row = db.prepare(`SELECT ${USER_COLUMNS} FROM users WHERE id = ?`).get(id) as UserRow | undefined;
  return row ? toUser(row) : null;
}

/** 记一笔「联系过中枢」。手机和 AI 分开记：get_status 要报手机上次同步时间，不能被 AI 的请求冲掉。 */
export function touch(db: DatabaseSync, id: string, role: 'app' | 'ai', now: Date): void {
  const column = role === 'app' ? 'last_seen_at' : 'last_ai_at';
  db.prepare(`UPDATE users SET ${column} = ? WHERE id = ?`).run(now.toISOString(), id);
}

export function saveState(db: DatabaseSync, id: string, state: State): void {
  db.prepare('UPDATE users SET state = ? WHERE id = ?').run(JSON.stringify(state), id);
}

export function saveDevices(db: DatabaseSync, id: string, devices: Device[]): void {
  db.prepare('UPDATE users SET devices = ? WHERE id = ?').run(JSON.stringify(devices), id);
}

export function savePresets(db: DatabaseSync, id: string, presets: AppPreset[]): void {
  db.prepare('UPDATE users SET presets = ? WHERE id = ?').run(JSON.stringify(presets), id);
}

export function resetAiKey(db: DatabaseSync, id: string): string {
  const aiKey = newKey();
  db.prepare('UPDATE users SET ai_key_hash = ? WHERE id = ?').run(hashKey(aiKey), id);
  return aiKey;
}

export function addLog(db: DatabaseSync, userId: string, entry: LogEntry): void {
  db.prepare('INSERT INTO log (user_id, at, kind, text, until, from_at) VALUES (?, ?, ?, ?, ?, ?)')
    .run(userId, entry.at, entry.kind, entry.text, entry.until ?? null, entry.from ?? null);
}

/** 最近 24 小时的记录，按时间升序。 */
export function recentLog(db: DatabaseSync, userId: string, now: Date): LogEntry[] {
  const since = new Date(now.getTime() - 24 * 3600_000).toISOString();
  const rows = db.prepare('SELECT at, kind, text, until, from_at FROM log WHERE user_id = ? AND at >= ? ORDER BY at, id')
    .all(userId, since) as LogRow[];
  return rows.map(({ until, from_at, ...rest }) => ({ ...rest, ...(until && { until }), ...(from_at && { from: from_at }) }));
}

/**
 * 删 24 小时前的记录，以及 90 天没联系过中枢的用户（从没联系过的按注册时间算）。
 * 手机和 AI 哪边联系过都算活跃：只靠 AI 锁机、很久不打开 App 的用户不能被删。
 */
export function cleanup(db: DatabaseSync, now: Date): void {
  const t = now.getTime();
  db.prepare('DELETE FROM log WHERE at < ?').run(new Date(t - 24 * 3600_000).toISOString());
  db.prepare('DELETE FROM users WHERE MAX(COALESCE(last_seen_at, created_at), COALESCE(last_ai_at, created_at)) < ?').run(new Date(t - 90 * 86400_000).toISOString());
}
