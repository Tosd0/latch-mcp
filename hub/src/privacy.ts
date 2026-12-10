// 隐私政策页面，由中枢直接提供（GitHub 在国内访问不稳定）。

export const PRIVACY_HTML = `<!doctype html>
<html lang="zh">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Latch 隐私政策 / Privacy Policy</title>
<style>
  body { font: 16px/1.6 -apple-system, system-ui, sans-serif; max-width: 40em; margin: 2em auto; padding: 0 1em; color: #222; }
  h1 { font-size: 1.4em; } h2 { font-size: 1.1em; margin-top: 2em; }
  @media (prefers-color-scheme: dark) { body { background: #111; color: #ddd; } }
</style>
</head>
<body>
<h1>Latch 隐私政策</h1>
<p>Latch 没有账号系统，不收集姓名、邮箱、手机号等任何能识别你身份的信息。</p>
<h2>中枢服务器存了什么</h2>
<ul>
  <li>推送地址（Apple 推送服务分配给这台手机的令牌）和推送环境；</li>
  <li>手机的时区，用来把时间显示成你的本地时间；</li>
  <li>白名单预设的名字（预设里有哪些 App 只存在手机上）；</li>
  <li>锁机状态：锁到几点、通融到几点、白名单网站；</li>
  <li>最近 24 小时的记录：加锁备注、通融和解锁的理由、进度汇报；</li>
  <li>两个密钥的哈希值（不存密钥本身），以及注册时间和手机上次联系中枢的时间。</li>
</ul>
<h2>保存多久</h2>
<ul>
  <li>记录在 24 小时后删除。完整历史只存在你的手机上。</li>
  <li>连续 90 天没有联系过中枢的用户，连同所有数据一起删除。</li>
  <li>IP 地址只在内存里用来限制注册频率，不写入数据库。</li>
</ul>
<h2>谁能看到</h2>
<p>你的数据只有持有你密钥的一方能读到：手机上的 App，以及你填了 AI 密钥的 AI 客户端。你交给 AI 客户端的内容受该客户端自己的隐私政策约束。</p>

<h1>Latch Privacy Policy</h1>
<p>Latch has no accounts and does not collect your name, email, phone number, or anything else that identifies you.</p>
<h2>What the hub stores</h2>
<ul>
  <li>The push token Apple assigns to your phone, and the push environment;</li>
  <li>Your phone's time zone, used to show times in your local time;</li>
  <li>The names of your app presets (which apps they contain stays on your phone);</li>
  <li>The lock state: when the lock and any break end, and the allowed websites;</li>
  <li>The log of the last 24 hours: lock notes, reasons for breaks and early unlocks, and progress reports;</li>
  <li>Hashes of your two keys (never the keys themselves), when you registered, and when your phone last contacted the hub.</li>
</ul>
<h2>How long it is kept</h2>
<ul>
  <li>Log entries are deleted after 24 hours. The full history stays only on your phone.</li>
  <li>Users who have not contacted the hub for 90 days are deleted along with all their data.</li>
  <li>IP addresses are only held in memory to rate-limit registration and are never written to the database.</li>
</ul>
<h2>Who can see it</h2>
<p>Only whoever holds your keys can read your data: the app on your phone, and the AI client you gave your AI key to. What you share with an AI client is covered by that client's own privacy policy.</p>
</body>
</html>
`;
