import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  EMPTY_STATE, InputError, type State,
  clock, endLock, grantBreak, isLocked, localIso, lock, setAllowedSites,
} from '../src/state.ts';

const TZ = 'Asia/Tokyo';
const at = (iso: string) => new Date(iso);
const NOW = at('2026-11-28T20:00:00+09:00');

function locked(from = '2026-11-28T20:00:00+09:00', until = '2026-11-28T23:00:00+09:00'): State {
  return lock(EMPTY_STATE, { from, until }, at(from), TZ).state;
}

test('isLocked：锁定时间段是左闭右开，通融期间不算锁定', () => {
  const s = locked();
  assert.equal(isLocked(s, at('2026-11-28T19:59:59+09:00')), false);
  assert.equal(isLocked(s, at('2026-11-28T20:00:00+09:00')), true);
  assert.equal(isLocked(s, at('2026-11-28T23:00:00+09:00')), false);

  const onBreak = grantBreak(s, { minutes: 10, reason: '查资料' }, at('2026-11-28T21:00:00+09:00'), TZ).state;
  assert.equal(isLocked(onBreak, at('2026-11-28T21:05:00+09:00')), false);
  assert.equal(isLocked(onBreak, at('2026-11-28T21:10:00+09:00')), true);
});

test('lock：拒绝不带时区的时间和已经过去的结束时间', () => {
  assert.throws(() => lock(EMPTY_STATE, { until: '2026-11-28T23:00:00' }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { until: '2026-11-28T19:00:00+09:00' }, NOW, TZ), InputError);
  assert.throws(
    () => lock(EMPTY_STATE, { from: '2026-11-28T22:00:00+09:00', until: '2026-11-28T21:00:00+09:00' }, NOW, TZ),
    InputError,
  );
});

test('lock：覆盖旧锁定、清掉通融、版本号加一，时间按 UTC 存储', () => {
  const onBreak = grantBreak(locked(), { minutes: 30, reason: '吃饭' }, at('2026-11-28T21:00:00+09:00'), TZ).state;
  const c = lock(onBreak, { until: '2026-11-29T01:00:00+09:00', note: '写报告' }, at('2026-11-28T21:10:00+09:00'), TZ);
  assert.equal(c.state.break, null);
  assert.equal(c.state.version, onBreak.version + 1);
  assert.equal(c.state.lock?.until, '2026-11-28T16:00:00.000Z');
  assert.equal(c.notice, '锁到 11-29 01:00');
});

test('lock：按分钟锁，从现在起算；minutes 和 until 必须且只能给一个', () => {
  const c = lock(EMPTY_STATE, { minutes: 45 }, NOW, TZ);
  assert.equal(c.state.lock?.until, at('2026-11-28T20:45:00+09:00').toISOString());
  assert.equal(c.notice, '锁 45 分钟，到 20:45');
  assert.equal(isLocked(c.state, NOW), true);
  assert.throws(() => lock(EMPTY_STATE, {}, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { minutes: 45, until: '2026-11-28T23:00:00+09:00' }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { minutes: 0 }, NOW, TZ), InputError);
});

test('lock：开始时间在未来时，通知写明几点开始', () => {
  const c = lock(EMPTY_STATE, { from: '2026-11-28T22:00:00+09:00', until: '2026-11-28T23:30:00+09:00' }, NOW, TZ);
  assert.equal(c.notice, '22:00 开始锁，到 23:30');
  assert.equal(isLocked(c.state, NOW), false);
});

test('grantBreak：不在锁定中时拒绝，超过锁定结束时间时截断', () => {
  assert.throws(() => grantBreak(EMPTY_STATE, { minutes: 5, reason: 'x' }, NOW, TZ), InputError);
  const s = locked();
  assert.throws(() => grantBreak(s, { minutes: 5, reason: '  ' }, at('2026-11-28T21:00:00+09:00'), TZ), InputError);
  const c = grantBreak(s, { minutes: 90, reason: '看个视频' }, at('2026-11-28T22:30:00+09:00'), TZ);
  assert.equal(c.state.break?.until, at('2026-11-28T23:00:00+09:00').toISOString());
});

test('endLock：没有锁定或锁定已结束时拒绝', () => {
  assert.throws(() => endLock(EMPTY_STATE, { reason: '做完了' }, NOW), InputError);
  assert.throws(() => endLock(locked(), { reason: '做完了' }, at('2026-11-28T23:30:00+09:00')), InputError);
  const c = endLock(locked(), { reason: '做完了' }, at('2026-11-28T21:00:00+09:00'));
  assert.equal(c.state.lock, null);
});

test('setAllowedSites：去重、转小写，拒绝带协议或路径的输入和超量列表', () => {
  const c = setAllowedSites(EMPTY_STATE, { domains: ['Docs.Python.org', 'docs.python.org', ' developer.apple.com '] });
  assert.deepEqual(c.state.allowedSites, ['docs.python.org', 'developer.apple.com']);
  assert.throws(() => setAllowedSites(EMPTY_STATE, { domains: ['https://zhihu.com'] }), InputError);
  assert.throws(() => setAllowedSites(EMPTY_STATE, { domains: ['zhihu.com/question'] }), InputError);
  const tooMany = Array.from({ length: 50 }, (_, i) => `site${i}.com`);
  assert.throws(() => setAllowedSites(EMPTY_STATE, { domains: tooMany }), InputError);
});

test('localIso / clock：按时区输出，跨天时带日期', () => {
  assert.equal(localIso(at('2026-11-28T14:00:00Z'), TZ), '2026-11-28T23:00:00+09:00');
  assert.equal(localIso(at('2026-11-28T14:00:00Z'), 'UTC'), '2026-11-28T14:00:00+00:00');
  assert.equal(clock(at('2026-11-28T23:00:00+09:00'), NOW, TZ), '23:00');
  assert.equal(clock(at('2026-11-29T01:00:00+09:00'), NOW, TZ), '11-29 01:00');
});
