-- 状态（key = 'state'）和手机信息（key = 'device'）各一行 JSON
CREATE TABLE IF NOT EXISTS kv (key TEXT PRIMARY KEY, json TEXT NOT NULL);

-- 汇报、锁定、通融等记录，at 为 UTC ISO 时间
CREATE TABLE IF NOT EXISTS log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  at TEXT NOT NULL,
  kind TEXT NOT NULL,
  text TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS log_at ON log (at);
