import assert from 'node:assert/strict';
import { evaluate, firstFailure, metrics, runSchedule } from '../scripts/check-quota-mirror.mjs';
import test from 'node:test';
import { spawnSync } from 'node:child_process';

const BASE = 1800000000000;
const XAI_IDS = ['xai-oauth:credits:1w', 'xai-oauth:product:grokbuild:1w', 'xai-oauth:product:grokchat:1w'];

function trace(roster, mutate) {
  const samples = Array.from({ length: 121 }, (_, i) => {
    const mono = i * 15000, wall = BASE + mono;
    const reports = roster.map((entry, s) => ({
      provider: entry.provider, handle: `handle-${s}-${entry.slot}`,
      fetchedAt: wall,
      limits: entry.ids.map(id => ({ id, label: id, status: 'ok' })),
    }));
    return { wall, mono, inventory: { state: 'ok', complete: true, reports } };
  });
  if (mutate) mutate(samples);
  return samples;
}

const FIVE = [
  { provider: 'zai', slot: 1, ids: ['zai:5h', 'zai:7d'] },
  { provider: 'opencode-go', slot: 1, ids: ['opencode-go:5h'] },
  { provider: 'openai-codex', slot: 1, ids: ['openai-codex:5h'] },
  { provider: 'xai-oauth', slot: 1, ids: XAI_IDS },
  { provider: 'stencil', slot: 1, ids: ['stencil:5h'] },
];

test('no cache-defined roster', () => assert.equal(evaluate([], []), false));

test('xAI product loss blocks an otherwise advancing trace', () => {
  const roster = [{ provider: 'xai-oauth', slot: 1, ids: XAI_IDS }];
  const samples = trace(roster);
  assert.equal(evaluate(roster, samples), true);
  samples[60].inventory.reports[0].limits.pop();
  assert.equal(evaluate(roster, samples), false);
});

test('all five at 15s pass; shortened or gapped traces fail', () => {
  const samples = trace(FIVE);
  assert.equal(evaluate(FIVE, samples), true);
  assert.equal(evaluate(FIVE, samples.slice(1)), false);
  const gapped = trace(FIVE, s => { s.splice(60, 1); });
  assert.equal(evaluate(FIVE, gapped), false);
});

test('tick 60 shifted by 1000ms passes, by 1001ms fails', () => {
  const shifted = d => trace(FIVE, s => {
    s[60].mono += d; s[60].wall += d;
    for (const r of s[60].inventory.reports) r.fetchedAt += d;
  });
  assert.equal(evaluate(FIVE, shifted(1000)), true);
  assert.equal(evaluate(FIVE, shifted(1001)), false);
});

test('age boundary 360000 passes, 360001 fails (initial and advance)', () => {
  const roster = [{ provider: 'zai', slot: 1, ids: ['zai:5h'] }];
  const initial = age => trace(roster, s => {
    const f0 = s[0].wall - age;
    s.forEach((x, i) => { x.inventory.reports[0].fetchedAt = f0 + i * 15000; });
  });
  assert.equal(evaluate(roster, initial(360000)), true);
  assert.equal(evaluate(roster, initial(360001)), false);
  const advance = gap => trace(roster, s => {
    const f0 = s[0].wall - 350000;
    s.forEach((x, i) => { x.inventory.reports[0].fetchedAt = i === 0 ? f0 : f0 + gap + (i - 1) * 15000; });
  });
  assert.equal(evaluate(roster, advance(360000)), true);
  assert.equal(evaluate(roster, advance(360001)), false);
});

test('rejects frozen timestamps, missing edges, handle swaps, partial reads', () => {
  const frozen = trace(FIVE, s => { s[60].mono = s[59].mono; s[60].wall = s[59].wall; });
  assert.equal(evaluate(FIVE, frozen), false);
  const missing = trace(FIVE, s => { s[60].inventory.reports = s[60].inventory.reports.slice(1); });
  assert.equal(evaluate(FIVE, missing), false);
  const swapped = trace(FIVE, s => { s[60].inventory.reports[0].handle = 'other-handle'; });
  assert.equal(evaluate(FIVE, swapped), false);
  const partial = trace(FIVE, s => { s[60].inventory.complete = false; });
  assert.equal(evaluate(FIVE, partial), false);
});

test('rejects regressions, conflicts, future fetches, extra reports, bad rosters', () => {
  const regression = trace(FIVE, s => {
    s[60].inventory.reports[0].fetchedAt = s[0].wall - 1;
  });
  assert.equal(evaluate(FIVE, regression), false);
  const conflict = trace(FIVE, s => {
    s[60].inventory.reports.push({ provider: 'zai', handle: 'zzz', fetchedAt: s[60].wall, limits: [{ id: 'zai:5h', label: 'z', status: 'ok' }, { id: 'zai:7d', label: 'z', status: 'ok' }] });
  });
  assert.equal(evaluate(FIVE, conflict), false);
  const future = trace(FIVE, s => { s[60].inventory.reports[0].fetchedAt = s[60].wall + 1; });
  assert.equal(evaluate(FIVE, future), false);
  assert.equal(evaluate([{ provider: 'zai', slot: 1, ids: [] }], trace([{ provider: 'zai', slot: 1, ids: [] }])), false);
  assert.equal(evaluate(FIVE, 'nope'), false);
});

test('older same-id-set copies are ignored; duplicate newest is ambiguous', () => {
  const older = trace(FIVE, s => {
    for (const r of [...s[60].inventory.reports]) {
      s[60].inventory.reports.push({ provider: r.provider, handle: r.handle, fetchedAt: r.fetchedAt - 15000, limits: r.limits });
    }
  });
  assert.equal(evaluate(FIVE, older), true);
  const dupNewest = trace(FIVE, s => {
    const r = s[60].inventory.reports[0];
    s[60].inventory.reports.push({ provider: r.provider, handle: r.handle, fetchedAt: r.fetchedAt, limits: r.limits });
  });
  assert.equal(evaluate(FIVE, dupNewest), false);
});

test('CLI rejects a roster missing the known five before opening the DB', () => {
  const r = spawnSync(process.execPath, ['scripts/check-quota-mirror.mjs'], {
    input: JSON.stringify([{ provider: 'zai', slot: 1, ids: ['zai:5h'] }]), encoding: 'utf8', cwd: new URL('..', import.meta.url).pathname,
  });
  assert.notEqual(r.status, 0);
  assert.match(r.stdout + r.stderr, /known five|roster/i);
});

test('two slots for one provider at different fetchedAt both pass', () => {
  const roster = [
    { provider: 'xai-oauth', slot: 1, ids: ['xai-oauth:credits:1w'] },
    { provider: 'xai-oauth', slot: 2, ids: ['xai-oauth:product:grokbuild:1w'] },
  ];
  const samples = trace(roster, s => {
    s.forEach(x => { x.inventory.reports[1].fetchedAt = x.wall - 30000; });
  });
  assert.equal(evaluate(roster, samples), true);
});

test('conflicting copy at newest fetchedAt with different id set blocks', () => {
  const conflict = trace(FIVE, s => {
    const r = s[60].inventory.reports[0];
    s[60].inventory.reports.push({ provider: 'zai', handle: 'other', fetchedAt: r.fetchedAt, limits: [{ id: 'zai:5h', label: 'z', status: 'ok' }] });
  });
  assert.equal(evaluate(FIVE, conflict), false);
});

test('runSchedule fires every tick at or after its monotonic deadline', async () => {
  const t0 = performance.now();
  const now = () => performance.now() - t0;
  const seen = [];
  const { samples, aborted } = await runSchedule({
    intervalMs: 50, count: 50, now, wallNow: now,
    sample: (i, mono) => { seen.push([i, mono]); return { wall: mono, mono, inventory: { state: 'ok', complete: true, reports: [] } }; },
  });
  assert.equal(aborted, false);
  assert.equal(samples.length, 50);
  for (const [i, mono] of seen) assert.ok(mono >= i * 50, `tick ${i} fired early at ${mono}`);
});

test('runSchedule aborts immediately on a late tick', async () => {
  let t = 0;
  const now = () => (t += 2000); // each read jumps 2s: tick 1 misses its 50ms deadline
  const { samples, aborted, failure } = await runSchedule({
    intervalMs: 50, count: 50, now, wallNow: () => t,
    sample: (i, mono) => ({ wall: mono, mono, inventory: { state: 'ok', complete: true, reports: [] } }),
  });
  assert.equal(aborted, true);
  assert.equal(failure.reason, 'late-tick');
  assert.ok(samples.length < 50);
});

test('firstFailure reports the first failing constraint', () => {
  const good = trace(FIVE);
  assert.equal(firstFailure(FIVE, good), null);
  // Missing provider: drop the stencil report at tick 60.
  const missing = trace(FIVE, s => { s[60].inventory.reports = s[60].inventory.reports.filter(r => r.provider !== 'stencil'); });
  assert.deepEqual(firstFailure(FIVE, missing), { index: 60, reason: 'report-mismatch' });
  // Changed limit set: drop one xAI limit at tick 60.
  const changed = trace(FIVE, s => { s[60].inventory.reports[3].limits.pop(); });
  assert.deepEqual(firstFailure(FIVE, changed), { index: 60, reason: 'report-mismatch' });
  // Regression: fetchedAt goes backwards at tick 61.
  const regression = trace(FIVE, s => { s[61].inventory.reports[0].fetchedAt = s[60].inventory.reports[0].fetchedAt - 1; });
  assert.deepEqual(firstFailure(FIVE, regression), { index: 61, reason: 'regression' });
  // Excessive age: zai fetchedAt 360001 ms before wall at tick 0.
  const age = trace(FIVE, s => { s[0].inventory.reports[0].fetchedAt = s[0].wall - 360001; });
  assert.deepEqual(firstFailure(FIVE, age), { index: 0, reason: 'excessive-age' });
  // Excessive advancing gap: jump >360000 ms between ticks 0 and 1.
  const gap = trace(FIVE, s => { s[0].inventory.reports[0].fetchedAt = s[0].wall - 350000; s[1].inventory.reports[0].fetchedAt = s[1].wall - 1; });
  assert.deepEqual(firstFailure(FIVE, gap), { index: 1, reason: 'excessive-gap' });
  // Clock divergence: wall shifts +1001 ms at tick 60 (mono on schedule).
  const divergence = trace(FIVE, s => { s[60].wall += 1001; s[60].inventory.reports.forEach(r => r.fetchedAt += 1001); });
  assert.deepEqual(firstFailure(FIVE, divergence), { index: 60, reason: 'clock-divergence' });
  // Span: 120 samples (one short).
  assert.deepEqual(firstFailure(FIVE, good.slice(0, 120)), { index: -1, reason: 'insufficient-samples' });
});

test('metrics ignores older same-id-set copies and non-roster reports', () => {
  const samples = trace(FIVE, s => {
    const r = s[60].inventory.reports[0];
    s[60].inventory.reports.push({ provider: r.provider, handle: r.handle, fetchedAt: r.fetchedAt - 15000, limits: r.limits });
    s[60].inventory.reports.push({ provider: 'other-provider', handle: 'h', fetchedAt: s[60].wall - 300000, limits: [{ id: 'x', label: 'x', status: 'ok' }] });
  });
  assert.deepEqual(metrics(FIVE, samples), { samples: 121, maxAgeMs: 0, maxGapMs: 15000 });
});
