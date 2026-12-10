// 测试共用：生成 .p8 格式的测试私钥，起一个本地明文 HTTP/2 服务器冒充 APNs。

import http2 from 'node:http2';
import type { AddressInfo } from 'node:net';

export async function testKeyPair() {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey('pkcs8', pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...pkcs8))}\n-----END PRIVATE KEY-----\n`;
  return { pem, publicKey: pair.publicKey };
}

export type ApnsRequest = { headers: http2.IncomingHttpHeaders; body: any };

/** 本地 h2c 服务器，记下收到的每个请求，按 status 回应。 */
export async function apnsStub() {
  const stub = {
    origin: '',
    status: 200,
    /** 接下来要直接掐断的请求数，模拟连接在中途断开。 */
    drop: 0,
    received: [] as ApnsRequest[],
    close: () => new Promise<void>((r) => server.close(() => r())),
  };
  const server = http2.createServer((req, res) => {
    if (stub.drop > 0) {
      stub.drop--;
      req.stream.close(http2.constants.NGHTTP2_REFUSED_STREAM);
      return;
    }
    let body = '';
    req.on('data', (c) => { body += c; });
    req.on('end', () => {
      stub.received.push({ headers: req.headers, body: JSON.parse(body) });
      res.writeHead(stub.status);
      res.end(stub.status === 200 ? '' : JSON.stringify({ reason: 'BadEnvironmentKeyInToken' }));
    });
  });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
  stub.origin = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  return stub;
}
