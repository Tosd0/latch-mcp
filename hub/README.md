# 中枢（hub）

Latch 的服务器：一个 Node 程序，数据存在一个 SQLite 文件里。它保存每个用户的锁机状态和最近 24 小时的记录，状态一变就推送给手机。所有用户共用一个实例，官方实例在 `https://api.latchmcp.cn`。

对外提供：

| 路径 | 密钥 | 作用 |
|---|---|---|
| `/mcp` | AI 密钥，`Authorization: Bearer <AI 密钥>` | 给 AI 用的 MCP 入口 |
| `/mcp/<AI 密钥>` | 密钥在路径里 | 同上，给不能自定义请求头的客户端 |
| `POST /api/register` | 无 | 新建用户，返回手机密钥和 AI 密钥 |
| `GET /api/state` | 手机密钥或 AI 密钥 | 当前状态和最近 24 小时的记录 |
| `POST /api/device` | 手机密钥 | 登记推送地址、推送环境、时区和 白名单预设的名字（最多 20 个，每个最多 30 字） |
| `POST /api/reset-ai-key` | 手机密钥 | 换一个 AI 密钥，旧的立即失效 |
| `GET /privacy` | 无 | 隐私政策 |

密钥不对、路径不对、方法不对，一律返回 404，不返回 401：部分 MCP 客户端收到 401 会以为要走 OAuth 登录。

## 本机运行

需要 Node 24 或更新的版本（直接运行 TypeScript，数据库用 Node 自带的 `node:sqlite`）。

```bash
npm install
npm start          # 监听 8787 端口，数据库写到当前目录的 latch.db
```

要改端口、数据库位置或配置推送，把 `.env.example` 复制成 `.env` 再填。不配 APNs 时一切照常，只是 AI 改了状态后不推送，手机下次打开 App 时同步。

要让局域网里的手机连，在 `.env` 里设 `HOST=0.0.0.0`，手机连 `http://<电脑名>.local:8787`（电脑名在 系统设置 → 通用 → 共享 → 本地主机名）。

## 部署

服务器上需要 Node 24+（装在 `/usr/bin/node`）和 Caddy。Caddy 负责 HTTPS 和证书续期，把请求转给本机端口。

```bash
git clone <仓库地址> /opt/latch-mcp
cd /opt/latch-mcp/hub
npm ci --omit=dev
cp .env.example .env              # 填 APNs 配置；.p8 私钥放在 /etc/latch/ 下，只让 latch 用户能读
useradd -r latch
cp deploy/latch-hub.service /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now latch-hub
```

再把 `deploy/Caddyfile` 的内容并进 `/etc/caddy/Caddyfile`，`systemctl reload caddy`。

更新：`git pull`，然后 `systemctl restart latch-hub`。

数据库在 `/var/lib/latch/latch.db`，备份这一个文件即可。中枢每小时清理一次（启动时也跑一次）：删掉 24 小时前的记录，以及 90 天没联系过中枢的用户。

推送成功时日志里有一行 `APNs 200 <环境> <通知编号>`。手机没收到通知时，拿编号到 Apple 的 Push Notifications Console 查这条通知的去向。服务器在国内时，到 Apple 推送服务的连接握手要 200–280 毫秒，比 Node 默认给每个 IP 留的 250 毫秒还长，所以中枢把这个等待时间放宽到 3 秒。

注册限流按 IP 计数。只有请求来自本机（也就是经过 Caddy）时，中枢才信 `X-Forwarded-For` 里的地址；有人绕过 Caddy 直连端口时按他的真实地址算。

## 配置

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `HOST` | `127.0.0.1` | 监听地址；本机开发给局域网里的手机连时设 `0.0.0.0` |
| `PORT` | `8787` | 监听端口 |
| `DB_PATH` | `latch.db` | SQLite 文件路径 |
| `APNS_KEY_PATH` / `APNS_KEY` | 无 | `.p8` 私钥的路径，或直接放内容，二选一 |
| `APNS_KEY_ID` | 无 | 私钥的 Key ID |
| `APNS_TEAM_ID` | 无 | 开发者账号的 Team ID |
| `APNS_TOPIC` | 无 | App 的 bundle id |

## 命令

| 命令 | 作用 |
|---|---|
| `npm start` | 启动中枢（有 `.env` 就读） |
| `npm test` | 跑测试 |
| `npm run typecheck` | 类型检查 |
