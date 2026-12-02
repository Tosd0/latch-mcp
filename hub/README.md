# 中枢（hub）

跑在 Cloudflare Worker 上的小服务器，存锁机状态和汇报记录，对外提供两样东西：

- **MCP 连接器** `https://<worker>/mcp`：加到 claude.ai「设置 → 连接器 → 添加自定义连接器」，在「Request headers」里填 `Authorization` = `Bearer <MCP_TOKEN>`。网页、手机 App、Claude Code 里的 Claude 都能调用。
- **手机接口** `/api/state`、`/api/device`：iPhone App 用 `Authorization: Bearer <APP_TOKEN>` 访问。

其他路径一律 404。设计考量见 [设计文档](../docs/superpowers/specs/2026-11-28-claude-lock-design.md)。

## 常用命令

| 命令 | 作用 |
|---|---|
| `npm test` | 跑单测（Node 24 直接运行 TypeScript） |
| `npm run typecheck` | 生成 Workers 类型并做类型检查 |
| `npx wrangler dev` | 本地运行（密钥放 `.dev.vars`；本地发不了 APNs 推送） |
| `npm run deploy` | 部署到线上 |

## 从零部署

```bash
npm install
npx wrangler d1 create connect-hub        # 把输出的 database_id 填进 wrangler.jsonc
npm run db:init                           # 建表
npm run deploy
openssl rand -hex 24 | npx wrangler secret put MCP_TOKEN
openssl rand -hex 24 | npx wrangler secret put APP_TOKEN
```

实际使用的密钥和连接器地址记在本目录的 `hub-secrets.local`（不进 git）。

推送需要的密钥等开发者账号下来后再设：`APNS_KEY`（.p8 文件内容）、`APNS_KEY_ID`、`APNS_TEAM_ID`、`APNS_TOPIC`（App 的 bundle id）。没设之前，工具照常改状态，只是会提示「手机推送失败」。
