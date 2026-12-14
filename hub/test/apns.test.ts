import assert from 'node:assert/strict';
import net from 'node:net';
import { test } from 'node:test';
import { providerToken, pushState } from '../src/apns.ts';
import { EMPTY_STATE } from '../src/state.ts';
import { apnsStub, testKeyPair } from './helpers.ts';

const fromBase64url = (s: string) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));

test('连 APNs 时每个 IP 至少等 1 秒：国内到 Apple 握手要 200–280 毫秒，Node 默认的 250 毫秒会让推送连不上', () => {
  assert.ok(net.getDefaultAutoSelectFamilyAttemptTimeout() >= 1000);
});

test('providerToken：签出的 ES256 JWT 能用对应公钥验证，并带上 kid / iss', async () => {
  const { pem, publicKey } = await testKeyPair();
  const jwt = await providerToken({ APNS_KEY: pem, APNS_KEY_ID: 'KEY123', APNS_TEAM_ID: 'TEAM456', APNS_TOPIC: 'x' }, 1_800_000_000);
  const [header, claims, sig] = jwt.split('.');

  assert.deepEqual(JSON.parse(new TextDecoder().decode(fromBase64url(header))), { alg: 'ES256', kid: 'KEY123' });
  assert.deepEqual(JSON.parse(new TextDecoder().decode(fromBase64url(claims))), { iss: 'TEAM456', iat: 1_800_000_000 });
  const ok = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' }, publicKey, fromBase64url(sig), new TextEncoder().encode(`${header}.${claims}`),
  );
  assert.equal(ok, true);
});

test('providerToken：45 分钟内复用缓存，过了就重签', async () => {
  const { pem } = await testKeyPair();
  const cfg = { APNS_KEY: pem, APNS_KEY_ID: 'CACHE', APNS_TEAM_ID: 'T', APNS_TOPIC: 'x' };
  const first = await providerToken(cfg, 1_900_000_000);
  assert.equal(await providerToken(cfg, 1_900_000_000 + 44 * 60), first);
  assert.notEqual(await providerToken(cfg, 1_900_000_000 + 45 * 60), first);
  // 换了私钥（Key ID 不同）时不能沿用旧私钥签的令牌。
  const rotated = await providerToken({ ...cfg, APNS_KEY_ID: 'ROTATED' }, 1_900_000_000 + 45 * 60 + 1);
  assert.match(rotated, new RegExp(`^${btoa(JSON.stringify({ alg: 'ES256', kid: 'ROTATED' })).replace(/=+$/, '')}\\.`));
});

test('pushState：走 HTTP/2 发出，header 和 payload 符合约定', async () => {
  const stub = await apnsStub();
  const { pem } = await testKeyPair();
  const cfg = { APNS_KEY: pem, APNS_KEY_ID: 'K', APNS_TEAM_ID: 'T', APNS_TOPIC: 'com.example.latch', APNS_ORIGIN: stub.origin };
  const state = { ...EMPTY_STATE, version: 3 };
  const log = { at: '2026-11-28T12:00:00.000Z', kind: 'lock' as const, text: '', until: '2026-11-28T12:45:00.000Z' };
  try {
    const err = await pushState(cfg, { pushToken: 'ab'.repeat(32), env: 'sandbox', tz: 'UTC' }, { key: 'lock.minutes', args: ['45', '12:45'] }, state, log);
    assert.equal(err, null);
    const [req] = stub.received;
    assert.equal(req.headers[':path'], `/3/device/${'ab'.repeat(32)}`);
    assert.equal(req.headers['apns-topic'], 'com.example.latch');
    assert.equal(req.headers['apns-push-type'], 'alert');
    assert.equal(req.headers['apns-priority'], '10');
    assert.equal(req.headers['apns-collapse-id'], 'state');
    assert.match(String(req.headers.authorization), /^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    assert.deepEqual(req.body, {
      aps: { alert: { title: 'Latch', 'loc-key': 'lock.minutes', 'loc-args': ['45', '12:45'] }, 'mutable-content': 1 },
      state,
      log,
    });

    // APNs 报错时把原因带回来，不抛异常。
    stub.status = 410;
    const failed = await pushState(cfg, { pushToken: 'ab'.repeat(32), env: 'sandbox', tz: 'UTC' }, { key: 'lock.ended', args: [] }, state, log);
    assert.match(failed ?? '', /410/);
  } finally {
    await stub.close();
  }
});

test('pushState：没配置密钥或没登记推送地址时不发请求，直接说明原因', async () => {
  const text = { key: 'lock.ended', args: [] };
  const log = { at: '2026-11-28T12:00:00.000Z', kind: 'end' as const, text: 'done' };
  assert.match(await pushState({}, { pushToken: 'ab'.repeat(32), env: 'sandbox', tz: 'UTC' }, text, EMPTY_STATE, log) ?? '', /not configured/);
  const cfg = { APNS_KEY: 'x', APNS_KEY_ID: 'K', APNS_TEAM_ID: 'T', APNS_TOPIC: 't' };
  assert.match(await pushState(cfg, { env: 'sandbox', tz: 'UTC' }, text, EMPTY_STATE, log) ?? '', /not registered/);
  assert.match(await pushState(cfg, null, text, EMPTY_STATE, log) ?? '', /not registered/);
});

test('pushState：连接中途断开会重试，连断 3 次才报错', async () => {
  const stub = await apnsStub();
  const { pem } = await testKeyPair();
  const cfg = { APNS_KEY: pem, APNS_KEY_ID: 'K', APNS_TEAM_ID: 'T', APNS_TOPIC: 'com.example.latch', APNS_ORIGIN: stub.origin };
  const device = { pushToken: 'ab'.repeat(32), env: 'sandbox' as const, tz: 'UTC' };
  const text = { key: 'lock.ended', args: [] };
  const log = { at: '2026-11-28T12:00:00.000Z', kind: 'end' as const, text: '' };
  try {
    stub.drop = 2;
    assert.equal(await pushState(cfg, device, text, EMPTY_STATE, log), null);
    assert.equal(stub.received.length, 1);

    stub.drop = 3;
    assert.match(await pushState(cfg, device, text, EMPTY_STATE, log) ?? '', /APNs request failed/);
    assert.equal(stub.received.length, 1);
  } finally {
    await stub.close();
  }
});
