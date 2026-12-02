// 启动入口：读环境变量、打开数据库、起 HTTP 服务、每小时清理一次。

import { readFileSync } from 'node:fs';
import { openDb } from './db.ts';
import { createHub } from './index.ts';
import { createServer } from './server.ts';

const env = process.env;
const hub = createHub(openDb(env.DB_PATH ?? 'latch.db'), {
  APNS_KEY: env.APNS_KEY || (env.APNS_KEY_PATH ? readFileSync(env.APNS_KEY_PATH, 'utf8') : undefined),
  APNS_KEY_ID: env.APNS_KEY_ID,
  APNS_TEAM_ID: env.APNS_TEAM_ID,
  APNS_TOPIC: env.APNS_TOPIC,
});

hub.cleanup();
setInterval(() => hub.cleanup(), 3600_000);

const port = Number(env.PORT ?? 8787);
// 默认只听本机，由反代对外提供 HTTPS，免得明文端口直接暴露在公网；本机开发要让局域网里的手机连，设 HOST=0.0.0.0。
const host = env.HOST ?? '127.0.0.1';
createServer(hub.fetch).listen(port, host, () => console.log(`latch hub listening on ${host}:${port}`));
