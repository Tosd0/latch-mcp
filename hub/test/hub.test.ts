import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { addLog, openDb } from '../src/db.ts';
import { createHub, type Hub } from '../src/index.ts';
import { apnsStub, testKeyPair } from './helpers.ts';

const URL_BASE = 'http://localhost';
const TOKEN = 'ab'.repeat(32);

let stub: Awaited<ReturnType<typeof apnsStub>>;
let apns: Record<string, string>;
before(async () => {
  stub = await apnsStub();
  apns = { APNS_KEY: (await testKeyPair()).pem, APNS_KEY_ID: 'K', APNS_TEAM_ID: 'T', APNS_TOPIC: 'com.example.latch', APNS_ORIGIN: stub.origin };
});
after(() => stub.close());

function newHub() {
  const db = openDb(':memory:');
  return { db, hub: createHub(db, apns) };
}

const call = (hub: Hub, path: string, init: RequestInit & { key?: string } = {}, ip = '1.2.3.4') => {
  const headers = new Headers(init.headers);
  if (init.key) headers.set('authorization', `Bearer ${init.key}`);
  return hub.fetch(new Request(URL_BASE + path, { ...init, headers }), ip);
};

async function register(hub: Hub, ip = '1.2.3.4'): Promise<{ appKey: string; aiKey: string }> {
  const res = await call(hub, '/api/register', { method: 'POST' }, ip);
  assert.equal(res.status, 200);
  return res.json() as Promise<{ appKey: string; aiKey: string }>;
}

const getState = async (hub: Hub, key: string) => (await call(hub, '/api/state', { key })).json() as Promise<any>;

const postDevice = (hub: Hub, key: string, body: unknown) =>
  call(hub, '/api/device', { method: 'POST', key, body: JSON.stringify(body), headers: { 'content-type': 'application/json' } });

/** 发一个 MCP JSON-RPC 请求，返回 result；SSE 和 JSON 两种响应都能解析。 */
async function mcp(hub: Hub, path: string, key: string | undefined, method: string, params: unknown = {}) {
  const res = await call(hub, path, {
    method: 'POST',
    key,
    headers: { 'content-type': 'application/json', accept: 'application/json, text/event-stream' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  if (res.status !== 200) return { status: res.status, result: undefined as any };
  const text = await res.text();
  const json = res.headers.get('content-type')?.includes('text/event-stream')
    ? JSON.parse(text.split('\n').filter((l) => l.startsWith('data: ')).at(-1)!.slice(6))
    : JSON.parse(text);
  return { status: res.status, result: json.result };
}

const callTool = async (hub: Hub, key: string, name: string, args: unknown = {}) => {
  const { result } = await mcp(hub, '/mcp', key, 'tools/call', { name, arguments: args });
  return { text: result.content[0].text as string, isError: !!result.isError };
};

test('注册：返回两把 32 字节 base64url 钥匙，库里只存哈希', async () => {
  const { db, hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  assert.match(appKey, /^[\w-]{43}$/);
  assert.match(aiKey, /^[\w-]{43}$/);
  const row = JSON.stringify(db.prepare('SELECT * FROM users').get());
  assert.ok(!row.includes(appKey) && !row.includes(aiKey));
});

test('注册限流：同一 IP 一小时第 11 次返回 429，别的 IP 不受影响；窗口过期后清理掉计数', async () => {
  const { hub } = newHub();
  for (let i = 0; i < 10; i++) await register(hub, '9.9.9.9');
  assert.equal((await call(hub, '/api/register', { method: 'POST' }, '9.9.9.9')).status, 429);
  await register(hub, '8.8.8.8');
  hub.cleanup(new Date(Date.now() + 3600_000));
  await register(hub, '9.9.9.9');
});

test('GET /api/state：格式和最近 24 小时记录（升序），手机钥匙更新 last_seen_at，AI 钥匙只更新 last_ai_at', async () => {
  const { db, hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  const userId = (db.prepare('SELECT id FROM users').get() as { id: string }).id;
  const now = Date.now();
  addLog(db, userId, { at: new Date(now - 25 * 3600_000).toISOString(), kind: 'report', text: 'too old' });
  addLog(db, userId, { at: new Date(now - 2 * 3600_000).toISOString(), kind: 'report', text: 'second' });
  addLog(db, userId, { at: new Date(now - 3 * 3600_000).toISOString(), kind: 'lock', text: '', until: new Date(now).toISOString(), from: new Date(now - 3600_000).toISOString() });

  const viaAi = await getState(hub, aiKey);
  assert.deepEqual(Object.keys(viaAi), ['version', 'lock', 'break', 'allowedSites', 'log']);
  assert.deepEqual(viaAi.log.map((e: any) => e.text), ['', 'second']);
  assert.equal('until' in viaAi.log[1], false);
  assert.equal(viaAi.log[0].from, new Date(now - 3600_000).toISOString());
  assert.equal('from' in viaAi.log[1], false);
  assert.equal((db.prepare('SELECT last_seen_at FROM users').get() as any).last_seen_at, null);
  assert.notEqual((db.prepare('SELECT last_ai_at FROM users').get() as any).last_ai_at, null);

  await getState(hub, appKey);
  assert.notEqual((db.prepare('SELECT last_seen_at FROM users').get() as any).last_seen_at, null);
});

test('用户隔离：A 的钥匙读不到、改不了 B 的数据', async () => {
  const { hub } = newHub();
  const a = await register(hub);
  const b = await register(hub);
  assert.equal((await callTool(hub, a.aiKey, 'lock', { minutes: 30, note: 'A only' })).isError, false);
  assert.equal((await getState(hub, a.appKey)).lock.note, 'A only');
  const bState = await getState(hub, b.appKey);
  assert.equal(bState.lock, null);
  assert.deepEqual(bState.log, []);
  const bStatus = JSON.parse((await callTool(hub, b.aiKey, 'get_status')).text);
  assert.equal(bStatus.lock, null);
});

test('AI 钥匙调不了手机专用接口，手机钥匙调不了 MCP', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  assert.equal((await postDevice(hub, aiKey, { env: 'sandbox', tz: 'UTC' })).status, 404);
  assert.equal((await call(hub, '/api/reset-ai-key', { method: 'POST', key: aiKey })).status, 404);
  assert.equal((await mcp(hub, '/mcp', appKey, 'tools/list')).status, 404);
  assert.equal((await mcp(hub, `/mcp/${appKey}`, undefined, 'tools/list')).status, 404);
});

test('重置 AI 钥匙：旧的立即失效，新的能用，手机钥匙不受影响', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  const res = await call(hub, '/api/reset-ai-key', { method: 'POST', key: appKey });
  assert.equal(res.status, 200);
  const { aiKey: newAiKey } = (await res.json()) as { aiKey: string };
  assert.notEqual(newAiKey, aiKey);
  assert.equal((await mcp(hub, '/mcp', aiKey, 'tools/list')).status, 404);
  assert.equal((await call(hub, '/api/state', { key: aiKey })).status, 404);
  assert.equal((await mcp(hub, '/mcp', newAiKey, 'tools/list')).status, 200);
  assert.equal((await call(hub, '/api/state', { key: appKey })).status, 200);
});

test('MCP：请求头和路径两种鉴权都能用，错钥匙、缺钥匙一律 404', async () => {
  const { hub } = newHub();
  const { aiKey } = await register(hub);
  const init = await mcp(hub, '/mcp', aiKey, 'initialize', {
    protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test', version: '0' },
  });
  assert.equal(init.status, 200);
  assert.doesNotMatch(init.result.instructions, /claude|chatgpt|gemini/i);
  const viaPath = await mcp(hub, `/mcp/${aiKey}`, undefined, 'tools/list');
  assert.deepEqual(
    viaPath.result.tools.map((t: any) => t.name).sort(),
    ['add_report', 'end_lock', 'get_status', 'grant_break', 'lock', 'set_allowed_sites'],
  );
  for (const t of viaPath.result.tools) assert.doesNotMatch(t.description, /claude|chatgpt|gemini/i);

  assert.equal((await mcp(hub, '/mcp', 'wrong', 'tools/list')).status, 404);
  assert.equal((await mcp(hub, '/mcp', undefined, 'tools/list')).status, 404);
  assert.equal((await mcp(hub, '/mcp/wrong', undefined, 'tools/list')).status, 404);
  assert.equal((await mcp(hub, '/mcp/', undefined, 'tools/list')).status, 404);
});

test('MCP 加锁：写状态和记录，推送带 loc-key、完整状态和这条记录', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  assert.equal((await postDevice(hub, appKey, { pushToken: TOKEN, env: 'sandbox', tz: 'Asia/Tokyo' })).status, 204);
  stub.received.length = 0;

  const r = await callTool(hub, aiKey, 'lock', { minutes: 45, note: 'write the report' });
  assert.equal(r.isError, false);
  assert.match(r.text, /Pushed to the phone/);

  const state = await getState(hub, appKey);
  assert.equal(state.version, 1);
  assert.equal(state.log.length, 1);
  const [push] = stub.received;
  assert.equal(push.headers[':path'], `/3/device/${TOKEN}`);
  assert.equal(push.body.aps.alert['loc-key'], 'lock.minutes');
  assert.equal(push.body.aps.alert['loc-args'][0], '45');
  assert.match(push.body.aps.alert['loc-args'][1], /^(\d\d-\d\d )?\d\d:\d\d$/);
  const { log, presets, aiConnected, ...rest } = state;
  assert.deepEqual(push.body.state, rest);
  assert.deepEqual(push.body.log, { ...log[0], text: 'write the report' });
  assert.equal('device' in push.body.state, false);

  // add_report 不改状态、不推送。
  await callTool(hub, aiKey, 'add_report', { text: 'halfway done' });
  assert.equal(stub.received.length, 1);
  assert.equal((await getState(hub, appKey)).version, 1);
});

test('MCP：推送失败时工具结果说明手机下次打开 App 时同步；参数错误返回说明', async () => {
  const { hub } = newHub();
  const { aiKey } = await register(hub);
  const r = await callTool(hub, aiKey, 'set_allowed_sites', { domains: ['docs.python.org'] });
  assert.match(r.text, /not registered for push.*next time the app is opened/);
  const bad = await callTool(hub, aiKey, 'lock', { until: '2026-01-01T00:00:00' });
  assert.equal(bad.isError, true);
  assert.match(bad.text, /UTC offset/);

  // 不限时的锁定在 get_status 里 until 是 null，AI 据此知道要自己 end_lock。
  assert.match((await callTool(hub, aiKey, 'lock', { indefinite: true })).text, /no end time.*end_lock/);
  const st = JSON.parse((await callTool(hub, aiKey, 'get_status', {})).text);
  assert.equal(st.locked, true);
  assert.equal(st.lock.until, null);
});

test('get_status：没登记时区按 UTC，返回最近 24 小时记录（本地时间）', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  await callTool(hub, aiKey, 'add_report', { text: 'started' });
  let status = JSON.parse((await callTool(hub, aiKey, 'get_status')).text);
  assert.equal(status.timeZone, 'UTC');
  assert.match(status.now, /\+00:00$/);
  assert.equal(status.phoneLastSeen, 'never');
  assert.deepEqual(status.recentLog.map((e: any) => [e.kind, e.text]), [['report', 'started']]);

  await postDevice(hub, appKey, { env: 'production', tz: 'Asia/Shanghai' });
  status = JSON.parse((await callTool(hub, aiKey, 'get_status')).text);
  assert.match(status.recentLog[0].at, /\+08:00$/);
  assert.match(status.phoneLastSeen, /\+08:00$/);
});

const DEFAULT = { id: '00000000-0000-4000-8000-000000000001', name: '默认' };
const STUDY = { id: '00000000-0000-4000-8000-000000000002', name: '学习' };

test('白名单预设：手机登记的预设出现在 get_status 里，加锁时定下的预设和它的网站随状态下发', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  let status = JSON.parse((await callTool(hub, aiKey, 'get_status')).text);
  assert.deepEqual(status.appPresets, []);
  const device = (presets = [DEFAULT, STUDY]) => postDevice(hub, appKey, { env: 'sandbox', tz: 'UTC', presets });
  assert.equal((await device()).status, 204);
  await callTool(hub, aiKey, 'set_allowed_sites', { domains: ['github.com'] });
  await callTool(hub, aiKey, 'set_allowed_sites', { domains: ['ucd.ie'], preset: '学习' });
  status = JSON.parse((await callTool(hub, aiKey, 'get_status')).text);
  assert.deepEqual(status.appPresets, [
    { name: '默认', isDefault: true, allowedSites: null },
    { name: '学习', isDefault: false, allowedSites: ['ucd.ie'] },
  ]);

  const r = await callTool(hub, aiKey, 'lock', { minutes: 30, preset: '学习' });
  assert.equal(r.isError, false);
  assert.match(r.text, /using app preset "学习"/);
  const state = await getState(hub, appKey);
  assert.equal(state.lock.preset, STUDY.id);
  assert.deepEqual(state.presetSites, { [STUDY.id]: ['ucd.ie'] });
  assert.equal(JSON.parse((await callTool(hub, aiKey, 'get_status')).text).lock.preset, '学习');
  assert.equal((await callTool(hub, aiKey, 'lock', { minutes: 30, preset: '娱乐' })).isError, true);

  // 结束后再锁、不指定：接着用上次那组
  await callTool(hub, aiKey, 'end_lock', { reason: '测试' });
  await callTool(hub, aiKey, 'lock', { minutes: 30 });
  assert.equal((await getState(hub, appKey)).lock.preset, STUDY.id);

  // 按 id 对应：改名之后锁定和网站都还在，get_status 显示新名字
  await device([DEFAULT, { ...STUDY, name: '复习' }]);
  status = JSON.parse((await callTool(hub, aiKey, 'get_status')).text);
  assert.deepEqual(status.appPresets[1], { name: '复习', isDefault: true, allowedSites: ['ucd.ie'] });
  assert.equal(status.lock.preset, '复习');
});

const IPHONE = '00000000-0000-4000-8000-0000000000a1';
const IPAD = '00000000-0000-4000-8000-0000000000a2';

test('多台设备：每台都收到推送，某台失败时说明是哪台；同一台再登记只替换不重复', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  await postDevice(hub, appKey, { id: IPHONE, model: 'iPhone', pushToken: 'aa'.repeat(32), env: 'sandbox', tz: 'UTC' });
  await postDevice(hub, appKey, { id: IPAD, model: 'iPad', pushToken: 'bb'.repeat(32), env: 'sandbox', tz: 'Asia/Tokyo' });
  // iPhone 拿到了新推送地址：替换原来那条，不多出一台
  await postDevice(hub, appKey, { id: IPHONE, model: 'iPhone', pushToken: 'cc'.repeat(32), env: 'sandbox', tz: 'Asia/Shanghai' });
  stub.received.length = 0;

  const r = await callTool(hub, aiKey, 'lock', { minutes: 30 });
  assert.match(r.text, /Pushed to all 2 devices/);
  assert.deepEqual(stub.received.map((p) => p.headers[':path']).sort(), [`/3/device/${'bb'.repeat(32)}`, `/3/device/${'cc'.repeat(32)}`]);
  // 时区跟最近登记的那台走
  assert.equal(JSON.parse((await callTool(hub, aiKey, 'get_status')).text).timeZone, 'Asia/Shanghai');

  stub.status = 400;
  try {
    const failed = await callTool(hub, aiKey, 'end_lock', { reason: '测试' });
    assert.match(failed.text, /Push failed on iPhone \(APNs 400.*\); iPad \(APNs 400/);
  } finally {
    stub.status = 200;
  }
});

test('多台设备：旧版 App 不带设备 id，升级后带着同一个推送地址登记，替换掉旧的那条', async () => {
  const { db, hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  await postDevice(hub, appKey, { pushToken: TOKEN, env: 'sandbox', tz: 'UTC' });
  await postDevice(hub, appKey, { pushToken: TOKEN, env: 'sandbox', tz: 'UTC' });
  await postDevice(hub, appKey, { id: IPHONE, model: 'iPhone', pushToken: TOKEN, env: 'sandbox', tz: 'UTC' });
  const devices = JSON.parse((db.prepare('SELECT devices FROM users').get() as { devices: string }).devices);
  assert.deepEqual(devices, [{ id: IPHONE, model: 'iPhone', pushToken: TOKEN, env: 'sandbox', tz: 'UTC' }]);
  stub.received.length = 0;
  assert.match((await callTool(hub, aiKey, 'lock', { minutes: 30 })).text, /Pushed to the phone/);
  assert.equal(stub.received.length, 1);
});

test('多台设备：只存单台设备的旧数据照常读出，设备和预设都还在', async () => {
  const { db, hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  db.prepare('UPDATE users SET device = ?').run(JSON.stringify({ pushToken: TOKEN, env: 'sandbox', tz: 'Asia/Tokyo', presets: [DEFAULT, STUDY] }));
  const status = JSON.parse((await callTool(hub, aiKey, 'get_status')).text);
  assert.equal(status.timeZone, 'Asia/Tokyo');
  assert.deepEqual(status.appPresets.map((p: any) => p.name), ['默认', '学习']);
  stub.received.length = 0;
  await callTool(hub, aiKey, 'lock', { minutes: 30, preset: '学习' });
  assert.equal(stub.received[0].headers[':path'], `/3/device/${TOKEN}`);
  assert.deepEqual((await getState(hub, appKey)).presets, [DEFAULT, STUDY]);

  // 新设备登记写进新列，旧列原样留着：中枢退回旧版时还能给原来那台推送
  await postDevice(hub, appKey, { id: IPAD, model: 'iPad', pushToken: 'bb'.repeat(32), env: 'sandbox', tz: 'UTC' });
  assert.equal(JSON.parse((db.prepare('SELECT device FROM users').get() as { device: string }).device).pushToken, TOKEN);
  assert.equal(JSON.parse((await callTool(hub, aiKey, 'get_status')).text).timeZone, 'UTC');
});

test('预设名单所有设备共用：哪台报上来就以哪台为准，手机拉状态时拿得到；AI 钥匙拉状态不带这些', async () => {
  const { hub } = newHub();
  const { appKey, aiKey } = await register(hub);
  let state = await getState(hub, appKey);
  assert.deepEqual(state.presets, []);
  assert.equal(state.aiConnected, false);

  await postDevice(hub, appKey, { id: IPHONE, env: 'sandbox', tz: 'UTC', presets: [DEFAULT, STUDY] });
  // 不带预设的登记不动名单
  await postDevice(hub, appKey, { id: IPAD, env: 'sandbox', tz: 'UTC' });
  assert.deepEqual((await getState(hub, appKey)).presets, [DEFAULT, STUDY]);
  await postDevice(hub, appKey, { id: IPAD, env: 'sandbox', tz: 'UTC', presets: [{ ...STUDY, name: '复习' }] });
  assert.deepEqual(JSON.parse((await callTool(hub, aiKey, 'get_status')).text).appPresets.map((p: any) => p.name), ['复习']);

  state = await getState(hub, appKey);
  assert.deepEqual(state.presets, [{ ...STUDY, name: '复习' }]);
  assert.equal(state.aiConnected, true);
  const viaAi = await getState(hub, aiKey);
  assert.equal('presets' in viaAi || 'aiConnected' in viaAi, false);
});

test('POST /api/device：设备 id 必须是 UUID，型号是 1–30 个字符的字符串', async () => {
  const { hub } = newHub();
  const { appKey } = await register(hub);
  const post = (extra: object) => postDevice(hub, appKey, { env: 'sandbox', tz: 'UTC', ...extra });
  assert.equal((await post({ id: 'nope' })).status, 400);
  assert.equal((await post({ id: 1 })).status, 400);
  assert.equal((await post({ model: '' })).status, 400);
  assert.equal((await post({ model: 'x'.repeat(31) })).status, 400);
  assert.equal((await post({ id: IPAD, model: 'iPad' })).status, 204);
});

test('POST /api/device：白名单预设的个数、id、名字长度、空白和重复都要校验', async () => {
  const { hub } = newHub();
  const { appKey } = await register(hub);
  const post = (presets: unknown) => postDevice(hub, appKey, { env: 'sandbox', tz: 'UTC', presets });
  const p = (i: number, name = `p${i}`) => ({ id: `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`, name });
  assert.equal((await post('默认')).status, 400);
  assert.equal((await post(['默认'])).status, 400);
  assert.equal((await post([{ id: 'nope', name: '默认' }])).status, 400);
  assert.equal((await post([p(1, '')])).status, 400);
  assert.equal((await post([p(1, ' 学习')])).status, 400);
  assert.equal((await post([p(1, '学习'), p(2, '学习')])).status, 400);
  assert.equal((await post([p(1), { ...p(1), name: 'other' }])).status, 400);
  assert.equal((await post([p(1, 'a'.repeat(31))])).status, 400);
  assert.equal((await post(Array.from({ length: 21 }, (_, i) => p(i)))).status, 400);
  // 长度按字符算：30 个 emoji 是 60 个 UTF-16 单位，也算 30
  assert.equal((await post([p(100, '📚'.repeat(30)), ...Array.from({ length: 19 }, (_, i) => p(i))])).status, 204);
  assert.equal((await post([])).status, 204);
});

test('POST /api/device：校验环境、时区和推送地址格式', async () => {
  const { hub } = newHub();
  const { appKey } = await register(hub);
  assert.equal((await postDevice(hub, appKey, { env: 'dev', tz: 'UTC' })).status, 400);
  assert.equal((await postDevice(hub, appKey, { env: 'sandbox', tz: 'Mars/Base' })).status, 400);
  assert.equal((await postDevice(hub, appKey, { env: 'sandbox', tz: 'UTC', pushToken: 'xyz' })).status, 400);
  assert.equal((await postDevice(hub, appKey, { env: 'sandbox', tz: 'UTC', pushToken: 123 })).status, 400);
  assert.equal((await call(hub, '/api/device', { method: 'POST', key: appKey, body: 'not json' })).status, 400);
  assert.equal((await postDevice(hub, appKey, { env: 'sandbox', tz: 'UTC' })).status, 204);
});

test('其余一律 404：未知路径、错方法、错钥匙；/privacy 返回 HTML', async () => {
  const { hub } = newHub();
  const { appKey } = await register(hub);
  assert.equal((await call(hub, '/nope')).status, 404);
  assert.equal((await call(hub, '/api/register')).status, 404);
  assert.equal((await call(hub, '/api/state', { method: 'POST', key: appKey })).status, 404);
  const unknown = await call(hub, '/api/state', { key: 'wrong' });
  assert.equal(unknown.status, 404);
  assert.equal(unknown.headers.get('latch-error'), 'unknown-key');
  const anonymous = await call(hub, '/api/state');
  assert.equal(anonymous.status, 404);
  assert.equal(anonymous.headers.get('latch-error'), null); // 没带钥匙、路径不对的 404 不带这个头
  assert.equal((await call(hub, '/nope', { key: 'wrong' })).headers.get('latch-error'), null);
  const privacy = await call(hub, '/privacy');
  assert.equal(privacy.status, 200);
  assert.match(privacy.headers.get('content-type') ?? '', /text\/html/);
  const html = await privacy.text();
  assert.match(html, /24 小时/);
  assert.match(html, /24 hours/);
});

test('清理：删 24 小时前的记录，删 90 天没联系过的用户及其记录', async () => {
  const { db, hub } = newHub();
  const now = new Date('2026-12-01T00:00:00Z');
  const day = 86400_000;
  const ids: Record<string, string> = {};
  for (const name of ['active', 'stale', 'fresh', 'neverSeenOld', 'aiOnly']) {
    await register(hub, name);
    ids[name] = (db.prepare('SELECT id FROM users ORDER BY rowid DESC LIMIT 1').get() as { id: string }).id;
  }
  const set = db.prepare('UPDATE users SET created_at = ?, last_seen_at = ? WHERE id = ?');
  const iso = (ms: number) => new Date(now.getTime() - ms).toISOString();
  set.run(iso(200 * day), iso(10 * day), ids.active); // 注册很久但最近联系过：留
  set.run(iso(200 * day), iso(91 * day), ids.stale); // 91 天没联系：删
  set.run(iso(30 * day), null, ids.fresh); // 从没联系过、注册 30 天：留
  set.run(iso(91 * day), null, ids.neverSeenOld); // 从没联系过、注册 91 天：删
  set.run(iso(200 * day), iso(120 * day), ids.aiOnly); // 手机 120 天没联系，但 AI 最近用过：留
  db.prepare('UPDATE users SET last_ai_at = ? WHERE id = ?').run(iso(5 * day), ids.aiOnly);
  addLog(db, ids.active, { at: iso(25 * 3600_000), kind: 'report', text: 'old' });
  addLog(db, ids.active, { at: iso(3600_000), kind: 'report', text: 'recent' });
  addLog(db, ids.stale, { at: iso(3600_000), kind: 'report', text: 'stale user' });

  hub.cleanup(now);

  const left = (db.prepare('SELECT id FROM users').all() as { id: string }[]).map((r) => r.id).sort();
  assert.deepEqual(left, [ids.active, ids.fresh, ids.aiOnly].sort());
  assert.deepEqual(db.prepare('SELECT user_id, text FROM log').all().map((r) => ({ ...r })), [{ user_id: ids.active, text: 'recent' }]);
});
