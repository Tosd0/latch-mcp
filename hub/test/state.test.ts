import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  EMPTY_STATE, InputError, type State,
  checkPushSize, clock, endLock, grantBreak, isLocked, localIso, lock, setAllowedSites,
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
  assert.deepEqual(c.push, { key: 'lock.until', args: ['11-29 01:00'] });
  assert.deepEqual(c.log, { at: '2026-11-28T12:10:00.000Z', kind: 'lock', text: '写报告', until: '2026-11-28T16:00:00.000Z' });
});

test('lock：按分钟锁，从现在起算；minutes 和 until 必须且只能给一个', () => {
  const c = lock(EMPTY_STATE, { minutes: 45 }, NOW, TZ);
  assert.equal(c.state.lock?.until, at('2026-11-28T20:45:00+09:00').toISOString());
  assert.deepEqual(c.push, { key: 'lock.minutes', args: ['45', '20:45'] });
  assert.equal(c.log.text, ''); // 没写备注时记空串，不拼句子
  assert.equal(isLocked(c.state, NOW), true);
  assert.throws(() => lock(EMPTY_STATE, {}, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { minutes: 45, until: '2026-11-28T23:00:00+09:00' }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { minutes: 0 }, NOW, TZ), InputError);
});

test('lock：indefinite 不限时，一直锁到 end_lock；必须显式传，和 minutes / until 互斥', () => {
  const c = lock(EMPTY_STATE, { indefinite: true, note: '写完报告' }, NOW, TZ);
  assert.equal('until' in c.state.lock!, false);
  assert.deepEqual(c.push, { key: 'lock.indefinite', args: [] });
  assert.deepEqual(c.log, { at: NOW.toISOString(), kind: 'lock', text: '写完报告' });
  assert.equal(isLocked(c.state, at('2027-11-28T20:00:00+09:00')), true); // 一年后照样锁着

  // 通融不被截断，结束后自动锁回去；end_lock 随时能结束
  const onBreak = grantBreak(c.state, { minutes: 90, reason: '吃饭' }, NOW, TZ).state;
  assert.equal(onBreak.break?.until, at('2026-11-28T21:30:00+09:00').toISOString());
  assert.equal(isLocked(onBreak, at('2026-11-28T21:30:00+09:00')), true);
  assert.equal(endLock(c.state, { reason: '做完了' }, at('2027-11-28T20:00:00+09:00')).state.lock, null);

  const later = lock(EMPTY_STATE, { indefinite: true, from: '2026-11-28T22:00:00+09:00' }, NOW, TZ);
  assert.deepEqual(later.push, { key: 'lock.scheduled.indefinite', args: ['22:00'] });
  assert.throws(() => lock(EMPTY_STATE, { indefinite: true, from: '2030-01-01T00:00:00+09:00' }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { indefinite: true, minutes: 45 }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { indefinite: false }, NOW, TZ), InputError);
});

test('lock：结束时间最远一年左右，超大的数也报校验说明而不是存进去', () => {
  assert.doesNotThrow(() => lock(EMPTY_STATE, { minutes: 365 * 24 * 60 }, NOW, TZ));
  // 不拦的话会存成 +192159-… 这种六位年份，手机解析不了
  assert.throws(() => lock(EMPTY_STATE, { minutes: 99999999999 }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { minutes: Number.MAX_SAFE_INTEGER }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { until: '9999-01-01T00:00:00Z' }, NOW, TZ), InputError);
  assert.throws(() => lock(EMPTY_STATE, { minutes: 10, from: '2030-01-01T00:00:00Z' }, NOW, TZ), InputError);
});

test('lock：开始时间在未来时，推送写明几点开始', () => {
  const c = lock(EMPTY_STATE, { from: '2026-11-28T22:00:00+09:00', until: '2026-11-28T23:30:00+09:00' }, NOW, TZ);
  assert.deepEqual(c.push, { key: 'lock.scheduled', args: ['22:00', '23:30'] });
  assert.equal(isLocked(c.state, NOW), false);
  // 记录带上开始时刻，手机统计锁定时长才不会从下指令那一刻算起；立刻生效的锁不带（见上面的用例）
  assert.equal(c.log.from, at('2026-11-28T22:00:00+09:00').toISOString());
});

const DEFAULT = { id: '00000000-0000-4000-8000-000000000001', name: '默认' };
const STUDY = { id: '00000000-0000-4000-8000-000000000002', name: '学习' };
const PRESETS = [DEFAULT, STUDY];

test('lock：AI 按名字指定预设，锁定里存 id，名字对不上时报错', () => {
  const c = lock(EMPTY_STATE, { minutes: 45, preset: '学习' }, NOW, TZ, PRESETS);
  assert.equal(c.state.lock?.preset, STUDY.id);
  assert.equal(c.summary, 'Locked until 20:45 using app preset "学习"');
  assert.deepEqual(c.push, { key: 'lock.minutes', args: ['45', '20:45'] });
  assert.throws(() => lock(EMPTY_STATE, { minutes: 45, preset: '娱乐' }, NOW, TZ, PRESETS), /Unknown app preset "娱乐"\. The phone has: 默认, 学习/);
  assert.throws(() => lock(EMPTY_STATE, { minutes: 45, preset: '学习' }, NOW, TZ, []), /has not reported any app presets/);
  // 手机没报过预设（旧版 App）时不带这个键
  const plain = lock(EMPTY_STATE, { minutes: 45 }, NOW, TZ, []);
  assert.equal('preset' in plain.state.lock!, false);
  assert.equal(plain.summary, 'Locked until 20:45');
});

test('lock：AI 没指定预设时接着用上一次锁定的那组，没有就用第一组', () => {
  // 没锁过：第一组
  const first = lock(EMPTY_STATE, { minutes: 45 }, NOW, TZ, PRESETS);
  assert.equal(first.state.lock?.preset, DEFAULT.id);
  assert.equal(first.summary, 'Locked until 20:45 using app preset "默认"');
  // 指定过一次之后，结束锁定再锁，不指定也还是那组
  const study = lock(EMPTY_STATE, { minutes: 45, preset: '学习' }, NOW, TZ, PRESETS);
  assert.equal(study.state.lastPreset, STUDY.id);
  const ended = endLock(study.state, { reason: '做完了' }, NOW);
  assert.equal(lock(ended.state, { minutes: 45 }, NOW, TZ, PRESETS).state.lock?.preset, STUDY.id);
  // 上次那组已经删了：回到第一组
  assert.equal(lock(ended.state, { minutes: 45 }, NOW, TZ, [DEFAULT]).state.lock?.preset, DEFAULT.id);
});

test('setAllowedSites：指定预设时只改那组的网站，通用列表不动；已删掉的预设的网站顺手清掉', () => {
  const s: State = { ...EMPTY_STATE, allowedSites: ['github.com'], presetSites: { gone: ['x.com'] } };
  const c = setAllowedSites(s, { domains: ['ucd.ie'], preset: '学习' }, NOW, PRESETS);
  assert.deepEqual(c.state.allowedSites, ['github.com']);
  assert.deepEqual(c.state.presetSites, { [STUDY.id]: ['ucd.ie'] });
  assert.equal(c.log.text, '学习: ucd.ie');
  assert.equal(c.state.version, 1);
  assert.throws(() => setAllowedSites(s, { domains: ['ucd.ie'], preset: '娱乐' }, NOW, PRESETS), /Unknown app preset/);
  // 不指定预设时改通用列表；手机没报过预设时不清旧数据
  const general = setAllowedSites(s, { domains: ['a.com'] }, NOW);
  assert.deepEqual(general.state.allowedSites, ['a.com']);
  assert.deepEqual(general.state.presetSites, { gone: ['x.com'] });
});

test('checkPushSize：状态和记录加起来超过 APNs 上限时拒绝', () => {
  const domains = Array.from({ length: 49 }, (_, i) => `site-number-${i}.example.com`);
  const ok = setAllowedSites(EMPTY_STATE, { domains: domains.slice(0, 20) }, NOW);
  checkPushSize(ok);
  let s = ok.state;
  const presets = Array.from({ length: 5 }, (_, i) => ({ id: `00000000-0000-4000-8000-00000000001${i}`, name: `p${i}` }));
  assert.throws(() => {
    for (const p of presets) {
      const c = setAllowedSites(s, { domains, preset: p.name }, NOW, presets);
      checkPushSize(c);
      s = c.state;
    }
  }, /too large/);
});

test('grantBreak：不在锁定中时拒绝，超过锁定结束时间时截断', () => {
  assert.throws(() => grantBreak(EMPTY_STATE, { minutes: 5, reason: 'x' }, NOW, TZ), InputError);
  const s = locked();
  assert.throws(() => grantBreak(s, { minutes: 5, reason: '  ' }, at('2026-11-28T21:00:00+09:00'), TZ), InputError);
  const c = grantBreak(s, { minutes: 90, reason: '看个视频' }, at('2026-11-28T22:30:00+09:00'), TZ);
  assert.equal(c.state.break?.until, at('2026-11-28T23:00:00+09:00').toISOString());
  assert.deepEqual(c.push, { key: 'break.until', args: ['23:00'] });
  assert.deepEqual(c.log, { at: '2026-11-28T13:30:00.000Z', kind: 'break', text: '看个视频', until: '2026-11-28T14:00:00.000Z' });
});

test('endLock：没有锁定或锁定已结束时拒绝', () => {
  assert.throws(() => endLock(EMPTY_STATE, { reason: '做完了' }, NOW), InputError);
  assert.throws(() => endLock(locked(), { reason: '做完了' }, at('2026-11-28T23:30:00+09:00')), InputError);
  const c = endLock(locked(), { reason: '做完了' }, at('2026-11-28T21:00:00+09:00'));
  assert.equal(c.state.lock, null);
  assert.deepEqual(c.push, { key: 'lock.ended', args: [] });
  assert.deepEqual(c.log, { at: '2026-11-28T12:00:00.000Z', kind: 'end', text: '做完了' });
});

test('setAllowedSites：去重、转小写，拒绝带协议或路径的输入和超量列表', () => {
  const c = setAllowedSites(EMPTY_STATE, { domains: ['Docs.Python.org', 'docs.python.org', ' developer.apple.com '] }, NOW);
  assert.deepEqual(c.state.allowedSites, ['docs.python.org', 'developer.apple.com']);
  assert.deepEqual(c.push, { key: 'sites.updated', args: [] });
  assert.equal(c.log.text, 'docs.python.org,developer.apple.com');
  assert.throws(() => setAllowedSites(EMPTY_STATE, { domains: ['https://zhihu.com'] }, NOW), InputError);
  assert.throws(() => setAllowedSites(EMPTY_STATE, { domains: ['zhihu.com/question'] }, NOW), InputError);
  const tooMany = Array.from({ length: 50 }, (_, i) => `site${i}.com`);
  assert.throws(() => setAllowedSites(EMPTY_STATE, { domains: tooMany }, NOW), InputError);
});

test('localIso / clock：按时区输出，跨天时带日期', () => {
  assert.equal(localIso(at('2026-11-28T14:00:00Z'), TZ), '2026-11-28T23:00:00+09:00');
  assert.equal(localIso(at('2026-11-28T14:00:00Z'), 'UTC'), '2026-11-28T14:00:00+00:00');
  assert.equal(clock(at('2026-11-28T23:00:00+09:00'), NOW, TZ), '23:00');
  assert.equal(clock(at('2026-11-29T01:00:00+09:00'), NOW, TZ), '11-29 01:00');
});
