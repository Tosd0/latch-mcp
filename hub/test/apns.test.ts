import assert from 'node:assert/strict';
import { test } from 'node:test';
import { providerToken } from '../src/apns.ts';

const fromBase64url = (s: string) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));

test('providerToken：签出的 ES256 JWT 能用对应公钥验证，并带上 kid / iss', async () => {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey('pkcs8', pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...pkcs8))}\n-----END PRIVATE KEY-----\n`;

  const jwt = await providerToken({ APNS_KEY: pem, APNS_KEY_ID: 'KEY123', APNS_TEAM_ID: 'TEAM456', APNS_TOPIC: 'x' }, 1_800_000_000);
  const [header, claims, sig] = jwt.split('.');

  assert.deepEqual(JSON.parse(new TextDecoder().decode(fromBase64url(header))), { alg: 'ES256', kid: 'KEY123' });
  assert.deepEqual(JSON.parse(new TextDecoder().decode(fromBase64url(claims))), { iss: 'TEAM456', iat: 1_800_000_000 });
  const ok = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' }, pair.publicKey, fromBase64url(sig), new TextEncoder().encode(`${header}.${claims}`),
  );
  assert.equal(ok, true);
});
