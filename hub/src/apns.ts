// 用 APNs 令牌方式（.p8 私钥签 ES256 JWT）给手机发可见通知。
// 注意：本地 wrangler dev 不支持 HTTP/2，发不了 APNs；只有线上环境能发（workerd#4841）。

import type { State } from './state.ts';

export type ApnsConfig = {
  APNS_KEY?: string; // .p8 文件的完整内容
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_TOPIC?: string; // App 的 bundle id
};

export type Device = {
  pushToken?: string;
  env: 'sandbox' | 'production';
  tz: string;
  lastSeenAt?: string;
};

// Apple 要求令牌 20–60 分钟刷新一次，签得太勤会被 429 拒绝，所以缓存 45 分钟。
// shortcut: 缓存只在单个 isolate 内有效，多个 isolate 会各签一份；个人用量下够用，被 429 时再改存 D1。
let cached: { jwt: string; iat: number } | null = null;

function base64url(data: ArrayBuffer | string): string {
  const bytes = typeof data === 'string' ? new TextEncoder().encode(data) : new Uint8Array(data);
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export async function providerToken(cfg: Required<ApnsConfig>, nowSec = Math.floor(Date.now() / 1000)): Promise<string> {
  if (cached && nowSec - cached.iat < 45 * 60) return cached.jwt;
  const der = Uint8Array.from(atob(cfg.APNS_KEY.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '')), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const signingInput = `${base64url(JSON.stringify({ alg: 'ES256', kid: cfg.APNS_KEY_ID }))}.${base64url(JSON.stringify({ iss: cfg.APNS_TEAM_ID, iat: nowSec }))}`;
  // WebCrypto 的 ECDSA 签名是 r||s 原始格式，正好是 JWS ES256 要的格式，不用转 DER。
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(signingInput));
  cached = { jwt: `${signingInput}.${base64url(sig)}`, iat: nowSec };
  return cached.jwt;
}

/** 发一条带完整状态的可见通知。成功返回 null，失败返回给 Claude 看的原因。 */
export async function pushState(cfg: ApnsConfig, device: Device | null, notice: string, state: State): Promise<string | null> {
  if (!cfg.APNS_KEY || !cfg.APNS_KEY_ID || !cfg.APNS_TEAM_ID || !cfg.APNS_TOPIC) return '中枢还没配置推送密钥';
  if (!device?.pushToken) return '手机还没登记推送地址';
  const host = device.env === 'production' ? 'api.push.apple.com' : 'api.sandbox.push.apple.com';
  try {
    const res = await fetch(`https://${host}/3/device/${device.pushToken}`, {
      method: 'POST',
      headers: {
        authorization: `bearer ${await providerToken(cfg as Required<ApnsConfig>)}`,
        'apns-topic': cfg.APNS_TOPIC,
        'apns-push-type': 'alert',
        'apns-priority': '10',
        'apns-collapse-id': 'state',
      },
      // mutable-content 让通知扩展在 App 被划掉时也能被唤醒，用附带的 state 加锁或解锁。
      body: JSON.stringify({ aps: { alert: { title: 'Connect', body: notice }, 'mutable-content': 1 }, state }),
    });
    // 410 多半是开发版 / 正式版环境不匹配，只报告，不删推送地址。
    return res.ok ? null : `APNs ${res.status} ${await res.text()}`;
  } catch (e) {
    return `APNs 请求失败：${(e as Error).message}`;
  }
}
