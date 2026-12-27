import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { intervalSpend } from '../scripts/money-scan.mjs';

const worker = fileURLToPath(new URL('../scripts/money-scan.mjs', import.meta.url));
const mib = 1024 * 1024;
const bucket = (usd, tokens) => ({ usd, tokens });
const windowBucket = (usd, tokens, resetMs) => ({ usd, tokens, resetMs });
const spend = (provider, id, durationMs, resetMs, usd, tokens) => ({ provider, handle: 'h1', id, durationMs, resetMs, usd, tokens });
const session = (cwd) => ({ type: 'session', cwd });
const msg = (id, total, totalTokens, timestamp, provider, model) => {
  const message = { role: 'assistant', usage: { totalTokens, cost: { total } } };
  if (provider !== undefined) message.provider = provider;
  if (model !== undefined) message.model = model;
  return { type: 'message', id, timestamp, message };
};

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'private sessions with spaces-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  return root;
}

function writeSession(root, path, lines) {
  const file = join(root, path);
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, lines.map((line) => typeof line === 'string' ? line : JSON.stringify(line)).join('\n'));
  return file;
}

function run(root, { time = '2026-12-22T18:27:00.125Z', tz = 'Asia/Kathmandu', advanceOnOpen, windows, windowsRaw } = {}) {
  // The fixture changes only the clock; directory/file reads and SQLite are real.
  const clock = `
    import fs from 'node:fs/promises';
    import { syncBuiltinESMExports } from 'node:module';
    let now = ${Date.parse(time)};
    Date.now = () => now;
    const advance = ${JSON.stringify(advanceOnOpen ?? null)};
    if (advance) {
      const open = fs.open;
      fs.open = async (path, ...args) => {
        const file = await open(path, ...args);
        if (path === advance.file) now = Date.parse(advance.time);
        return file;
      };
      syncBuiltinESMExports();
    }
  `;
  // windowsRaw bypasses JSON.stringify to exercise parseWindowsSpec guards.
  const env = { ...process.env, TZ: tz };
  if (windowsRaw !== undefined) env.ASL_WINDOWS = windowsRaw;
  else if (windows === undefined) delete env.ASL_WINDOWS;
  else env.ASL_WINDOWS = JSON.stringify(Object.entries(windows).flatMap(([provider, labels]) => Object.entries(labels).map(([label, w]) => ({ provider, handle: 'h1', id: provider === 'zai' && label === '5hrs' ? 'zai:credits:5h' : label, durationMs: w.lenMs, resetMs: w.resetMs }))));
  return spawnSync(process.execPath, ['--import', `data:text/javascript,${encodeURIComponent(clock)}`, worker, root], {
    encoding: 'utf8',
    env,
    maxBuffer: 16 * mib, timeout: 10_000,
  });
}

function result(runResult) {
  assert.ifError(runResult.error);
  assert.equal(runResult.status, 0, runResult.stderr);
  assert.deepEqual(runResult.stderr, '');
  return JSON.parse(runResult.stdout);
}

function failed(runResult) {
  assert.ifError(runResult.error);
  assert.ok(runResult.status > 0, `expected nonzero exit, got ${runResult.status}`);
  assert.equal(runResult.stdout, '');
  assert.match(runResult.stderr, /^[a-zA-Z0-9 :.-]{1,100}\n$/);
}

const beforeMidnight = '2026-12-22T18:14:59.999Z';
const atMidnight = '2026-12-22T18:15:00.000Z';
const asOf = '2026-12-22T18:27:00.125Z';

test('scans exact windows across local midnight and preserves all-time attribution', (t) => {
  const root = fixture(t);
  const header = session('/private/my repo///');
  const first = msg('monthly-at', 2, 20, '2026-11-22T18:00:00.000Z');
  const legacy = msg('', 0, 0);
  Object.assign(legacy.message.usage, { input: 2, output: 4, cacheRead: 3, cacheWrite: -2 });
  const file = writeSession(root, 'repo-slug/main.jsonl', [
    header, session('/'),
    { ...first, message: { ...first.message, role: 'user' } },
    msg('monthly-at', 'invalid cost', 99),
    msg('month-before', 1, 10, '2026-11-22T17:59:59.999Z'), first,
    msg('month-after', 3, 30, '2026-11-22T18:00:00.001Z'),
    msg('week-before', 4, 40, '2026-12-15T17:59:59.999Z'),
    msg('week-at', 5, 50, '2026-12-15T18:00:00.000Z'),
    msg('week-after', 6, 60, '2026-12-15T18:00:00.001Z'),
    msg('day-before', 7, 70, beforeMidnight),
    msg('day-at', 8, 80, atMidnight),
    msg('day-after', 9, 90, '2026-12-22T18:15:00.001Z'),
    msg('now', 10, 100, asOf),
    msg('future', 11, 110, '2026-12-22T18:27:00.126Z'),
    msg('no-time', 12, 120),
    msg('MONTHLY-AT', 13, 130, 'not a timestamp'),
    msg('monthly-at', 200, 200, asOf),
    msg(undefined, 500, 500, asOf),
    msg('no-total', undefined, 500, asOf),
    { type: 'message', id: 'no-usage', message: { role: 'assistant' } },
    JSON.stringify(msg('infinite-cost', 12345, 500, asOf)).replace('12345', '1e999'),
    legacy, msg('a\0b', 1.25), msg('a', 0.25),
    session('/private/__proto__'), msg('new-repo', 0.5, 1),
    '{"type":"message"',
  ]);
  writeSession(root, 'repo-slug/fork.jsonl', [header, first]);
  writeSession(root, 'repo-slug/session/Agent.jsonl', [header, msg('subagent', 0.75, 8, atMidnight)]);
  writeSession(root, 'repo-slug/session/Agent/__advisor.jsonl', [
    header, msg('advisor', 0.25, 2, '2026-11-22T18:00:00.000Z'),
  ]);
  writeSession(root, 'repo-slug/unknown.jsonl', [msg('unknown', 1, 2)]);
  writeSession(root, 'repo-slug/session/Agent/deep/ignored.jsonl', [msg('too-deep', 100, 100, asOf)]);
  writeSession(root, 'repo-slug/old.jsonl.gz', [msg('archive', 100, 100, asOf)]);
  const stray = writeSession(root, 'stray.jsonl', [msg('root-file', 100, 100, asOf)]);
  symlinkSync(stray, join(root, 'repo-slug', 'linked.jsonl'));
  symlinkSync(join(root, 'repo-slug', 'session', 'Agent', 'deep'), join(root, 'symlink-dir'));

  const before = result(run(root, { time: beforeMidnight }));
  assert.deepEqual(before.day, bucket(7, 70));
  assert.equal(before.dayEndsMs, Date.parse(atMidnight));

  const after = result(run(root, { time: '2026-12-22T17:59:59.999Z', advanceOnOpen: { file, time: asOf } }));
  assert.deepEqual(after, {
    asOfMs: Date.parse(asOf), dayEndsMs: Date.parse('2026-12-23T18:15:00Z'),
    repo: bucket(95, 930), day: bucket(27.75, 278), d7: bucket(45.75, 458), d30: bucket(55, 550),
    sub: 1, entries: 20,
    byRepo: { 'my repo': bucket(93.5, 927), ['__proto__']: bucket(0.5, 1), unknown: bucket(1, 2) },
  });
});

test('counts sessions through a symlinked sessions root', (t) => {
  const root = fixture(t);
  const relocated = join(root, 'relocated sessions');
  const link = join(root, 'sessions');
  writeSession(relocated, 'repo/session.jsonl', [msg('one', 2, 20, asOf)]);
  symlinkSync(relocated, link, 'dir');

  const ledger = result(run(link));
  assert.equal(ledger.entries, 1);
  assert.deepEqual(ledger.day, bucket(2, 20));
});

test('local DAY ends at the next calendar midnight even on a short DST day', (t) => {
  const root = fixture(t);
  writeSession(root, 'repo/session.jsonl', [
    msg('before', 5, 50, '2026-03-08T04:59:59.999Z'),
    msg('at', 3, 30, '2026-03-08T00:00:00-05:00'),
  ]);
  const ledger = result(run(root, { time: '2026-03-08T06:00:00Z', tz: 'America/New_York' }));
  assert.deepEqual(ledger.day, bucket(3, 30));
  assert.equal(ledger.dayEndsMs, Date.parse('2026-03-09T04:00:00Z'));
});

test('counts a valid line larger than the retired 16 MiB read cap and the final unterminated record', (t) => {
  const root = fixture(t);
  const big = msg('big', 1.5, 123, asOf);
  // A multibyte payload straddles both stream chunks and the old whole-file cap.
  big.message.content = 'α'.repeat(8 * mib + 1);
  writeSession(root, 'repo/session.jsonl', [session('/private/repo'), big, msg('last', 0.5, 700, asOf)]);
  const ledger = result(run(root));
  assert.equal(ledger.entries, 2);
  assert.deepEqual(ledger.day, bucket(2, 823));
  assert.deepEqual(ledger.byRepo, { repo: bucket(2, 823) });
});

test('distinguishes a readable empty history from missing, invalid or unreadable input', (t) => {
  const root = fixture(t);
  const empty = result(run(root));
  assert.equal(empty.entries, 0);
  assert.deepEqual(empty.repo, bucket(0, 0));
  assert.deepEqual(empty.byRepo, {});
  failed(run(join(root, 'missing sessions')));
  const file = writeSession(root, 'repo/session.jsonl', [msg('good', 10, 100, asOf)]);
  failed(run(file));
  if (process.getuid?.() !== 0) {
    const denied = writeSession(root, 'repo/unreadable.jsonl', [msg('denied', 10, 100, asOf)]);
    chmodSync(denied, 0);
    // A previous readable record does not justify publishing partial numbers.
    failed(run(root));
  }
});

test('accepts exactly 1 MiB of UTF-8 stdout but fails atomically one byte over', (t) => {
  const root = fixture(t);
  const one = msg('one', 1, 1, asOf);
  const writeLabel = (label) => writeSession(root, 'repo/session.jsonl', [session(`/${label}`), one]);
  writeLabel('x');
  const baseline = run(root);
  assert.deepEqual(result(baseline).byRepo, { x: bucket(1, 1) });
  const labelBudget = mib - Buffer.byteLength(baseline.stdout) + 1;
  const label = 'α'.repeat(Math.floor(labelBudget / 2)) + 'x'.repeat(labelBudget % 2);
  writeLabel(label);
  const max = run(root);
  assert.deepEqual(result(max).byRepo[label], bucket(1, 1));
  assert.equal(Buffer.byteLength(max.stdout), mib);
  writeLabel(label + 'x');
  failed(run(root));
});

test('attributes spend by exact interval join, not rolling bucket', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  const len = 5 * 3600_000;
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('at-start', 1, 10, new Date(resetMs - len).toISOString(), 'zai', 'glm-5'),
    msg('before', 2, 20, new Date(resetMs - len - 1).toISOString(), 'zai', 'glm-5'),
    msg('at-reset', 3, 30, new Date(resetMs).toISOString(), 'zai', 'glm-5'),
    msg('inside', 4, 40, new Date(resetMs - 1000).toISOString(), 'zai', 'glm-5'),
    msg('unknown', 5, 50, new Date(resetMs - 1000).toISOString(), 'anthropic', 'claude'),
    msg('no-provider', 6, 60, new Date(resetMs - 1000).toISOString()),
  ]);
  const ledger = result(run(root, { windows: { zai: { '5hrs': { resetMs, lenMs: len } } } }));
  assert.deepEqual(ledger.byWindow, [spend('zai', 'zai:credits:5h', len, resetMs, 5, 50)]);
  assert.equal(ledger.repo.usd, 21); // all entries still counted globally
});

test('maps opencode-go to opencode and drops unknown providers', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('go', 1, 10, new Date(resetMs - 1000).toISOString(), 'opencode-go', 'deepseek'),
    msg('other', 2, 20, new Date(resetMs - 1000).toISOString(), 'opencode', 'x'),
  ]);
  const ledger = result(run(root, { windows: { 'opencode-go': { '5hrs': { resetMs, lenMs: 5 * 3600_000 } } } }));
  assert.deepEqual(ledger.byWindow, [spend('opencode-go', '5hrs', 5 * 3600_000, resetMs, 1, 10)]);
  assert.equal(ledger.entries, 2);
});

test('maps openai-codex to codex', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('codex', 3, 30, new Date(resetMs - 1000).toISOString(), 'openai-codex', 'gpt-5'),
  ]);
  const ledger = result(run(root, { windows: { 'openai-codex': { '5hrs': { resetMs, lenMs: 5 * 3600_000 } } } }));
  assert.deepEqual(ledger.byWindow, [spend('openai-codex', '5hrs', 5 * 3600_000, resetMs, 3, 30)]);
});

test('empty byWindow stays within the 1 MiB cap at the exact boundary', (t) => {
  const root = fixture(t);
  const one = msg('one', 1, 1, asOf);
  const writeLabel = (label) => writeSession(root, 'repo/session.jsonl', [session(`/${label}`), one]);
  // A spec with no matching entries emits `byWindow: {}` (17 bytes incl. the
  // closing brace and newline), replacing the 3-byte tail; the payload that
  // fits exactly without a spec must therefore fail with a spec.
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  const windows = { zai: { '5hrs': { resetMs, lenMs: 5 * 3600_000 } } };
  writeLabel('x');
  const baseline = run(root);
  const labelBudget = mib - Buffer.byteLength(baseline.stdout) + 1;
  const label = '\u03b1'.repeat(Math.floor(labelBudget / 2)) + 'x'.repeat(labelBudget % 2);
  writeLabel(label);
  assert.equal(Buffer.byteLength(run(root).stdout), mib);
  failed(run(root, { windows }));
});

test('parsed-but-empty byWindow early return still honors the 1 MiB cap', (t) => {
  const root = fixture(t);
  const one = msg('one', 1, 1, asOf);
  const writeLabel = (label) => writeSession(root, 'repo/session.jsonl', [session(`/${label}`), one]);
  // The spec parses but yields zero usable windows, so the empty-byWindow
  // early return pushes `,"byWindow":{}}\n` (17 bytes) in place of the 3-byte
  // tail. At the exact boundary that 14-byte growth must trip the cap check.
  const windows = { zai: {} };
  writeLabel('x');
  const baseline = run(root);
  const labelBudget = mib - Buffer.byteLength(baseline.stdout) + 1;
  const label = '\u03b1'.repeat(Math.floor(labelBudget / 2)) + 'x'.repeat(labelBudget % 2);
  writeLabel(label);
  assert.equal(Buffer.byteLength(run(root).stdout), mib);
  failed(run(root, { windows }));
});

test('a leaked ASL_WINDOWS in the harness env does not reach a no-spec run', (t) => {
  const root = fixture(t);
  writeSession(root, 'repo/session.jsonl', [session('/private/repo'), msg('one', 2, 20, asOf)]);
  process.env.ASL_WINDOWS = JSON.stringify({ zai: { '5hrs': { resetMs: Date.parse(asOf) + 3600_000, lenMs: 5 * 3600_000 } } });
  try {
    const ledger = result(run(root));
    assert.equal(ledger.byWindow, undefined);
  } finally {
    delete process.env.ASL_WINDOWS;
  }
});

test('malformed ASL_WINDOWS values never fail the scan or emit byWindow', (t) => {
  const root = fixture(t);
  writeSession(root, 'repo/session.jsonl', [session('/private/repo'), msg('one', 2, 20, asOf)]);
  const resetMs = Date.parse(asOf) + 3600_000;
  const lenMs = 5 * 3600_000;
  // Unusable specs (parse failure, wrong top-level shape) must be equivalent:
  // exit 0, valid JSON, no byWindow key at all.
  for (const raw of ['{', 'null', '"scalar"', '42']) {
    const ledger = result(run(root, { windowsRaw: raw }));
    assert.equal(ledger.byWindow, undefined, `raw ${raw} must not emit byWindow`);
    assert.deepEqual(ledger.day, bucket(2, 20), `raw ${raw} must keep totals`);
  }
  // Specs that parse but contain no usable window emit `byWindow: {}`
  // (aligned by b59c90db); only unparseable specs above omit the key. The
  // pinned fork lives in the windows-shape test below.
  const invalidWindow = result(run(root, { windowsRaw: JSON.stringify([{ provider: 'zai', handle: 'h1', id: 'x', durationMs: 0, resetMs }]) }));
  assert.deepEqual(invalidWindow.day, bucket(2, 20));
  const unknownProvider = result(run(root, { windowsRaw: JSON.stringify([{ provider: 'no-such-provider', handle: 'h1', id: '5hrs', durationMs: lenMs, resetMs }]) }));
  assert.deepEqual(unknownProvider.day, bucket(2, 20));
});

test('spec-shaped values with no usable windows emit an empty byWindow', (t) => {
  const root = fixture(t);
  writeSession(root, 'repo/session.jsonl', [session('/private/repo'), msg('one', 2, 20, asOf)]);
  const resetMs = Date.parse(asOf) + 3600_000;
  const lenMs = 5 * 3600_000;
  // A parsed spec object is usable input even when every window inside is
  // dropped or matches nothing: the scan then reports byWindow: {} rather
  // than pretending no spec was given.
  for (const [name, spec] of Object.entries({
    'missing fields': [{ provider: 'zai', handle: 'h1', id: 'x', resetMs }],
    'string-typed duration': [{ provider: 'zai', handle: 'h1', id: 'x', durationMs: '5h', resetMs }],
    'non-positive duration': [{ provider: 'zai', handle: 'h1', id: 'x', durationMs: 0, resetMs }],
    'non-positive resetMs': [{ provider: 'zai', handle: 'h1', id: 'x', durationMs: lenMs, resetMs: -5 }],
    'empty array': [],
  })) {
    const ledger = result(run(root, { windowsRaw: JSON.stringify(spec) }));
    assert.deepEqual(ledger.byWindow, [], `${name} must emit an empty byWindow`);
    assert.deepEqual(ledger.day, bucket(2, 20), `${name} must keep totals`);
  }
});

test('nested windows of one provider aggregate the same entry into both buckets', (t) => {
  const root = fixture(t);
  const longReset = Date.parse('2026-12-29T18:27:00.125Z');
  const shortReset = Date.parse('2026-12-22T23:27:00.125Z');
  // 5hrs window nested inside the 7DAY window of the same provider.
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('both', 4, 40, new Date(shortReset - 1000).toISOString(), 'zai', 'glm-5'),
    msg('long-only', 2, 20, new Date(shortReset + 3600_000).toISOString(), 'zai', 'glm-5'),
  ]);
  const ledger = result(run(root, { windows: { zai: {
    '5hrs': { resetMs: shortReset, lenMs: 5 * 3600_000 },
    '7DAY': { resetMs: longReset, lenMs: 7 * 24 * 3600_000 },
  } } }));
  // Per-label independent aggregation: no first-match short-circuit.
  assert.deepEqual(ledger.byWindow, [
    spend('zai', 'zai:credits:5h', 5 * 3600_000, shortReset, 4, 40),
    spend('zai', '7DAY', 7 * 24 * 3600_000, longReset, 6, 60),
  ]);
});

test('usable spec with no matches emits empty byWindow', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('outside', 1, 10, new Date(resetMs - 5 * 3600_000 - 1000).toISOString(), 'zai', 'glm-5'),
    msg('bad-stamp', 2, 20, 'not-a-timestamp', 'zai', 'glm-5'),
  ]);
  const ledger = result(run(root, { windows: { zai: { '5hrs': { resetMs, lenMs: 5 * 3600_000 } } } }));
  assert.deepEqual(ledger.byWindow, []);
  assert.equal(ledger.repo.usd, 3);
});

test('drops spec windows with non-positive lenMs or resetMs', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('inside', 4, 40, new Date(resetMs - 1000).toISOString(), 'zai', 'glm-5'),
  ]);
  const ledger = result(run(root, { windows: { zai: {
    '5hrs': { resetMs, lenMs: 5 * 3600_000 },
    'zero-len': { resetMs, lenMs: 0 },
    'neg-reset': { resetMs: -5, lenMs: 3600_000 },
  } } }));
  // The host filters len > 0 and resetMs > 0 in windowsEnv; the scanner is the last gate.
  assert.deepEqual(ledger.byWindow, [spend('zai', 'zai:credits:5h', 5 * 3600_000, resetMs, 4, 40)]);
});

test('no ASL_WINDOWS still emits valid output without byWindow', (t) => {
  const root = fixture(t);
  writeSession(root, 'repo/session.jsonl', [session('/private/repo'), msg('one', 2, 20, asOf)]);
  const ledger = result(run(root));
  assert.equal(ledger.byWindow, undefined);
  assert.deepEqual(ledger.day, bucket(2, 20));
});

test('raw newcomer includes start but excludes reset', () => {
  const db = new DatabaseSync(':memory:');
  try {
    db.exec(`CREATE TABLE entries(provider,stamp,usd,tokens);
      INSERT INTO entries VALUES ('new',10,1,10),('new',20,3,30),('other',12,9,90)`);
    const w = {provider:'new',handle:'a',id:'week',durationMs:10,resetMs:20};
    assert.deepEqual(intervalSpend(db, JSON.stringify([w,w])), [{...w,usd:1,tokens:10}]);
    assert.deepEqual(intervalSpend(db,'[]'), []);
    assert.deepEqual(intervalSpend(db, JSON.stringify([w,{...w,handle:'b'}])), []);
    assert.equal(intervalSpend(db,'{'), undefined);
  } finally { db.close(); }
});

test('same handle aggregates multiple ids independently', () => {
  const db = new DatabaseSync(':memory:');
  try {
    db.exec(`CREATE TABLE entries(provider,stamp,usd,tokens);
      INSERT INTO entries VALUES ('new',5,1,10),('new',15,2,20),('new',25,4,40)`);
    const five = {provider:'new',handle:'a',id:'5hrs',durationMs:10,resetMs:20};
    const week = {provider:'new',handle:'a',id:'week',durationMs:30,resetMs:30};
    assert.deepEqual(intervalSpend(db, JSON.stringify([five, week])), [
      {...five, usd: 2, tokens: 20},
      {...week, usd: 7, tokens: 70},
    ]);
    // Same identity with a conflicting resetMs is still rejected.
    assert.deepEqual(intervalSpend(db, JSON.stringify([five, {...five, resetMs: 25}])), []);
  } finally { db.close(); }
});
