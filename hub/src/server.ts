// node:http 和 Request/Response 之间的薄转换层。

import http from 'node:http';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import type { ReadableStream } from 'node:stream/web';

export const MAX_BODY = 64 * 1024;

/**
 * 只有对端是本机（前面是反代）时才信 X-Forwarded-For，否则谁都能伪造它绕开注册限流。
 * 取最后一个值：那是反代亲眼看到的地址。nginx 这类反代会把客户端自带的值留在前面，取第一个就能被伪造。
 */
export function clientIp(remote: string | undefined, forwardedFor: string | undefined): string {
  const loopback = remote === '::1' || !!remote?.startsWith('127.') || !!remote?.startsWith('::ffff:127.');
  const last = forwardedFor?.split(',').at(-1)?.trim();
  return loopback && last ? last : remote ?? '';
}

/** 读完请求体；超过 MAX_BODY 返回 null。 */
function readBody(req: http.IncomingMessage): Promise<Buffer | null> {
  if (Number(req.headers['content-length']) > MAX_BODY) return Promise.resolve(null);
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    req.on('data', (c: Buffer) => {
      size += c.length;
      if (size > MAX_BODY) {
        req.removeAllListeners('data');
        resolve(null);
      } else {
        chunks.push(c);
      }
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

export function createServer(handle: (req: Request, ip: string) => Promise<Response>): http.Server {
  return http.createServer(async (req, res) => {
    try {
      const body = req.method === 'GET' || req.method === 'HEAD' ? undefined : await readBody(req);
      if (body === null) {
        // 剩下没读的请求体不再理会，回完就断开连接。
        res.writeHead(413, { connection: 'close' }).end('Payload too large');
        return;
      }
      const headers = new Headers();
      for (let i = 0; i < req.rawHeaders.length; i += 2) headers.append(req.rawHeaders[i], req.rawHeaders[i + 1]);
      const forwardedFor = req.headers['x-forwarded-for'];
      const ip = clientIp(req.socket.remoteAddress, Array.isArray(forwardedFor) ? forwardedFor[0] : forwardedFor);

      const response = await handle(
        new Request(new URL(req.url ?? '/', 'http://localhost'), { method: req.method, headers, body }),
        ip,
      );
      res.writeHead(response.status, Object.fromEntries(response.headers));
      if (!response.body) {
        res.end();
        return;
      }
      // MCP 可能回 SSE 流，边收边写；客户端断开时 pipeline 会取消上游。
      await pipeline(Readable.fromWeb(response.body as ReadableStream), res);
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === 'ERR_STREAM_PREMATURE_CLOSE') return;
      console.error(e);
      if (!res.headersSent) res.writeHead(500).end('Internal error');
      else res.destroy();
    }
  });
}
