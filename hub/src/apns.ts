// 用 APNs 令牌方式（.p8 私钥签 ES256 JWT）给手机发可见通知。
// APNs 只收 HTTP/2，Node 自带的 fetch 只会 HTTP/1.1，所以用 node:http2 发。

import http2 from 'node:http2';
import net from 'node:net';
import type { LogEntry, PushText, State } from './state.ts';

export type ApnsConfig = {
  APNS_KEY?: string; // .p8 文件的完整内容
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_TOPIC?: string; // App 的 bundle id
  APNS_ORIGIN?: string; // 只给测试用，指向本地的 h2c 服务器；不填按手机的 env 选 Apple 的主机
};

export type Device = {
  id?: string; // App 生成的设备 id（UUID），同一台设备重复登记时按它替换；旧版 App 不传
  model?: string; // iPhone / iPad，推送失败时告诉 AI 是哪台
  pushToken?: string;
  env: 'sandbox' | 'production';
  tz: string;
};

// Node 建连接时给每个 IP 只留 250 毫秒，超时就换下一个，全都超时就算连接失败。
// 国内机器到 Apple 的 TCP 握手本身要 200–280 毫秒，按默认值有一半的推送连不上，所以放宽到 3 秒。
net.setDefaultAutoSelectFamilyAttemptTimeout(3000);

// Apple 要求令牌 20–60 分钟刷新一次，签得太勤会被 429 拒绝，所以缓存 45 分钟。
let cached: { jwt: string; iat: number; kid: string } | null = null;

function base64url(data: ArrayBuffer | string): string {
  const bytes = typeof data === 'string' ? new TextEncoder().encode(data) : new Uint8Array(data);
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export async function providerToken(
  cfg: Omit<Required<ApnsConfig>, 'APNS_ORIGIN'>,
  nowSec = Math.floor(Date.now() / 1000),
): Promise<string> {
  if (cached && cached.kid === cfg.APNS_KEY_ID && nowSec - cached.iat < 45 * 60) return cached.jwt;
  const der = Uint8Array.from(atob(cfg.APNS_KEY.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '')), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const signingInput = `${base64url(JSON.stringify({ alg: 'ES256', kid: cfg.APNS_KEY_ID }))}.${base64url(JSON.stringify({ iss: cfg.APNS_TEAM_ID, iat: nowSec }))}`;
  // WebCrypto 的 ECDSA 签名是 r||s 原始格式，正好是 JWS ES256 要的格式，不用转 DER。
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(signingInput));
  cached = { jwt: `${signingInput}.${base64url(sig)}`, iat: nowSec, kid: cfg.APNS_KEY_ID };
  return cached.jwt;
}

/** 发一个 HTTP/2 POST，返回状态码和响应体。 */
function post(origin: string, path: string, headers: Record<string, string>, body: string): Promise<{ status: number; body: string; ids: string }> {
  return new Promise((resolve, reject) => {
    // shortcut: 每次推送新开一条连接；推送量大到 Apple 嫌连接太频繁时，改成复用长连接。
    const client = http2.connect(origin);
    client.setTimeout(10_000, () => client.destroy(new Error('timeout')));
    client.on('error', reject);
    const req = client.request({ ':method': 'POST', ':path': path, ...headers });
    let status = 0;
    let ids = '';
    const chunks: Buffer[] = [];
    req.on('response', (h) => {
      status = Number(h[':status']);
      // apns-unique-id 只有沙盒环境会回。
      ids = [h['apns-id'], h['apns-unique-id']].filter(Boolean).join(' ');
    });
    req.on('data', (c: Buffer) => chunks.push(c));
    req.on('end', () => {
      client.close();
      resolve({ status, body: Buffer.concat(chunks).toString(), ids });
    });
    req.on('error', reject);
    req.end(body);
  });
}

/**
 * 连接断了就重试，最多 3 次。中枢在国内，连 Apple 推送服务的跨境线路偶尔会在请求发出前断开。
 * APNs 回了状态码（哪怕是错误）不重试；万一重复送达，apns-collapse-id 会让手机上只留一条。
 */
async function postWithRetry(...args: Parameters<typeof post>): ReturnType<typeof post> {
  for (let attempt = 1; ; attempt++) {
    try {
      return await post(...args);
    } catch (e) {
      console.error(`APNs attempt ${attempt} failed: ${(e as Error).message}`);
      if (attempt >= 3) throw e;
      await new Promise((r) => setTimeout(r, 500 * attempt));
    }
  }
}

/** 发一条带完整状态和这条记录的可见通知。成功返回 null，失败返回给 AI 看的原因。 */
export async function pushState(
  cfg: ApnsConfig, device: Device | null, text: PushText, state: State, log: LogEntry,
): Promise<string | null> {
  if (!cfg.APNS_KEY || !cfg.APNS_KEY_ID || !cfg.APNS_TEAM_ID || !cfg.APNS_TOPIC) return 'push is not configured on the hub';
  if (!device?.pushToken) return 'the phone has not registered for push yet';
  const origin = cfg.APNS_ORIGIN ?? (device.env === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com');
  try {
    const res = await postWithRetry(origin, `/3/device/${device.pushToken}`, {
      authorization: `bearer ${await providerToken(cfg as Required<ApnsConfig>)}`,
      'apns-topic': cfg.APNS_TOPIC,
      'apns-push-type': 'alert',
      'apns-priority': '10',
      'apns-collapse-id': 'state',
    }, JSON.stringify({
      // mutable-content 让通知扩展在 App 被划掉时也能被唤醒，用附带的 state 加锁或解锁。
      aps: { alert: { title: 'Latch', 'loc-key': text.key, 'loc-args': text.args }, 'mutable-content': 1 },
      state,
      log,
    }));
    if (res.status === 200) {
      // APNs 收下不等于手机收到。记下通知编号，手机没收到时拿它到 Apple 的 Push Notifications Console 查这条的去向。
      console.log(`APNs 200 ${device.env} ${res.ids}`);
      return null;
    }
    // 410 多半是开发版 / 正式版环境不匹配，只记日志，不删推送地址。
    console.error(`APNs ${res.status} ${res.body}`);
    return `APNs ${res.status} ${res.body}`;
  } catch (e) {
    return `APNs request failed: ${(e as Error).message}`;
  }
}
