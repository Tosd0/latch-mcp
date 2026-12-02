import assert from 'node:assert/strict';
import type { AddressInfo } from 'node:net';
import { test } from 'node:test';
import { clientIp, createServer, MAX_BODY } from '../src/server.ts';

test('clientIp：只有对端是本机时才信 X-Forwarded-For，取反代追加的最后一个值', () => {
  assert.equal(clientIp('127.0.0.1', '6.6.6.6, 203.0.113.7'), '203.0.113.7'); // 前面的 6.6.6.6 是客户端自己填的
  assert.equal(clientIp('::1', '203.0.113.7'), '203.0.113.7');
  assert.equal(clientIp('::ffff:127.0.0.1', '203.0.113.7'), '203.0.113.7');
  assert.equal(clientIp('198.51.100.2', '203.0.113.7'), '198.51.100.2'); // 直连的人伪造不了
  assert.equal(clientIp('127.0.0.1', undefined), '127.0.0.1');
});

async function withServer(fn: (base: string) => Promise<void>) {
  const server = createServer(async (req, ip) =>
    Response.json({ method: req.method, path: new URL(req.url).pathname, ip, auth: req.headers.get('authorization'), body: await req.text() }),
  );
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
  try {
    await fn(`http://127.0.0.1:${(server.address() as AddressInfo).port}`);
  } finally {
    server.closeAllConnections();
    await new Promise((r) => server.close(r));
  }
}

test('createServer：请求和响应原样转换，IP 取 X-Forwarded-For', async () => {
  await withServer(async (base) => {
    const res = await fetch(`${base}/mcp/abc?x=1`, {
      method: 'POST', headers: { authorization: 'Bearer k', 'x-forwarded-for': '203.0.113.7' }, body: '{"a":1}',
    });
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), { method: 'POST', path: '/mcp/abc', ip: '203.0.113.7', auth: 'Bearer k', body: '{"a":1}' });
  });
});

test('createServer：请求体超过 64 KB 返回 413，不交给处理函数', async () => {
  await withServer(async (base) => {
    const res = await fetch(`${base}/api/device`, { method: 'POST', body: 'x'.repeat(MAX_BODY + 1) });
    assert.equal(res.status, 413);
    // 没有 content-length 的分块请求体也要拦住。
    const chunked = await fetch(`${base}/api/device`, {
      method: 'POST',
      body: new ReadableStream({ start(c) { c.enqueue(new Uint8Array(MAX_BODY)); c.enqueue(new Uint8Array(10)); c.close(); } }),
      duplex: 'half',
    } as RequestInit);
    assert.equal(chunked.status, 413);
    const ok = await fetch(`${base}/api/device`, { method: 'POST', body: 'x'.repeat(MAX_BODY) });
    assert.equal(ok.status, 200);
  });
});
