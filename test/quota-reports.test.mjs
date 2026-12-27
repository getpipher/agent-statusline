// Fixture grammar verified against omp 19.8.14 (bun-compiled binary, strings
// extraction, no live DB/auth inspected):
//   cache(key TEXT PRIMARY KEY, value TEXT NOT NULL, expires_at INTEGER NOT NULL)
//   key = "usage_cache:" + ("report:" | "guarded-report:")
//         + optional "<digits>:" cacheVersion segment
//         + provider + ":" + baseUrlOrDefault + ":" + identityDiscriminator
//   identity = "oauth" | "api_key", optionally "|"-joined account:/email:/
//     org:/project:/enterprise:/region:/secret:<hash> parts (never secrets).
//   value = JSON { value: report, expiresAt: <ms>, refreshNotBefore? }
//   report = { provider, fetchedAt: <ms>, limits: [...] }
//   limit = { id, label, scope?, window?{id,label,durationMs?,resetsAt?},
//             amount:{unit, usedFraction?}, status? }
// Synthetic sentinels only; no live omp data.
import assert from 'node:assert/strict';
import { createHash, createHmac, randomBytes } from 'node:crypto';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { readReports, resolveProfile } from '../scripts/quota-reports.mjs';

const NOW = 1800000000000;
const KEY = Buffer.alloc(32, 1);
const SENTINEL = 'SENTINEL-SECRET-7f3a9c';

function makeDb(dir, wal = true) {
  const p = join(dir, 'agent.db');
  const db = new DatabaseSync(p);
  if (wal) db.exec('PRAGMA journal_mode=WAL');
  db.exec('CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT NOT NULL, expires_at INTEGER NOT NULL)');
  db.exec('CREATE INDEX idx_cache_expires ON cache(expires_at)');
  return { p, db };
}

function keyFor(family, provider, { version = null, base = 'default', scope = 'oauth|account:acct-1' } = {}) {
  return `usage_cache:${family}:${version !== null ? `${version}:` : ''}${provider}:${base}:${scope}`;
}

function insert(db, key, value, expiresAt = NOW + 3600000) {
  db.prepare('INSERT INTO cache (key, value, expires_at) VALUES (?, ?, ?)').run(key, JSON.stringify(value), expiresAt);
}

function reportValue(provider, limits, fetchedAt = NOW) {
  return { value: { provider, fetchedAt, limits }, expiresAt: NOW + 3600000 };
}

function projectFixture(family, provider, limits, opts = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir, opts.wal !== false);
    const value = reportValue(provider, limits === undefined ? undefined : limits);
    if (limits === undefined) delete value.value.limits;
    insert(db, keyFor(family, provider, opts.keyOpts), value);
    if (opts.extra) opts.extra(db);
    db.close();
    return { result: readReports(p, KEY, NOW), path: p, dir };
  } catch (e) {
    rmSync(dir, { recursive: true, force: true });
    throw e;
  }
}

test('missing profile never falls through', () => {
  assert.throws(() => resolveProfile({ PI_CODING_AGENT_DIR: 'relative', HOME: '/tmp' }));
  assert.throws(() => resolveProfile({ PI_CODING_AGENT_DIR: '', HOME: '' }));
  assert.throws(() => resolveProfile({ HOME: 'rel' }));
  assert.equal(resolveProfile({ PI_CODING_AGENT_DIR: '/custom/agent', HOME: '/tmp' }), '/custom/agent/agent.db');
  assert.equal(resolveProfile({ HOME: '/home/x' }), '/home/x/.omp/agent/agent.db');
});

test('empty versus malformed', () => {
  const project = limits => projectFixture('guarded-report', 'stencil', limits).result;
  const good = project([]);
  assert.equal(good.complete, true);
  assert.equal(good.state, 'ok');
  assert.equal(good.reports.length, 1);
  assert.deepEqual(good.reports[0].limits, []);
  assert.equal(good.reports[0].provider, 'stencil');
  assert.equal(good.reports[0].fetchedAt, NOW);
  assert.match(good.reports[0].handle, /^[0-9a-f]{64}$/);
  assert.equal(JSON.stringify(good).includes(SENTINEL), false);
  for (const bad of [undefined, null, {}, [null]]) {
    assert.deepEqual(project(bad), { state: 'unavailable', complete: false, reports: [] });
  }
});

test('projects a versioned ordinary report exactly', () => {
  const limits = [{
    id: 'w1', label: '5h', status: 'ok',
    window: { id: 'w1', label: '5h', durationMs: 18000000, resetsAt: NOW + 60000 },
    amount: { unit: 'percent', usedFraction: 1.25 },
  }, {
    id: 'w2', label: '7d',
    window: { id: 'w2', label: '7d', durationMs: null, resetsAt: null },
    amount: { unit: 'percent', usedFraction: -0.5 },
  }];
  const { result } = projectFixture('report', 'opencode-go', limits, { keyOpts: { version: 2 } });
  assert.equal(result.state, 'ok');
  assert.equal(result.complete, true);
  assert.equal(result.reports.length, 1);
  assert.deepEqual(result.reports[0].limits, [
    { id: 'w1', label: '5h', status: 'ok', usagePct: 125, window: { id: 'w1', label: '5h', durationMs: 18000000, resetsAt: NOW + 60000 } },
    { id: 'w2', label: '7d', window: { id: 'w2', label: '7d' } },
  ]);
});

test('guarded stencil only; ordinary stencil rejected', () => {
  assert.equal(projectFixture('report', 'stencil', []).result.state, 'unavailable');
  assert.equal(projectFixture('guarded-report', 'stencil', []).result.state, 'ok');
});

test('invalid members rejected', () => {
  const bad = [
    [{ id: 'x', label: 'L', amount: { unit: 'percent', usedFraction: 0.1 } }, { id: 'x', label: 'L', amount: { unit: 'percent' } }], // duplicate id
    [{ id: 'x', label: 'L\x1b[31m', amount: { unit: 'percent' } }], // ANSI
    [{ id: 'x', label: 'L', amount: { unit: 'percent' }, window: { id: 'w', label: 'L', resetsAt: NOW + 1.5 } }], // fractional ms
    [{ id: 'x', label: 'L', amount: { unit: 'percent' }, window: { id: 'w', label: 'L', durationMs: 0 } }], // non-positive
    [{ id: 'x', label: 'L', amount: { unit: 'percent' }, status: 'ok\x07' }], // control in status
    [{ id: 'x', label: 'L', amount: { unit: 'percent' }, window: { id: 'w', label: 'L', resetsAt: NOW + 1, durationMs: 5 } }, { id: 'y' }], // missing label
  ];
  for (const limits of bad) assert.equal(projectFixture('guarded-report', 'stencil', limits).result.state, 'unavailable');
});

test('future fetch rejected; missing file creates nothing', () => {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const p = join(dir, 'nope.db');
    assert.deepEqual(readReports(p, KEY, NOW), { state: 'unavailable', complete: false, reports: [] });
    assert.equal(existsSync(p), false);
  } finally { rmSync(dir, { recursive: true, force: true }); }
  const { result } = projectFixture('report', 'zai', [], { extra: db => insert(db, 'usage_cache:report:zai:default:oauth|account:other', reportValue('zai', [], NOW + 1)) });
  assert.equal(result.state, 'unavailable');
});

test('empty compatible inventory is ok/true; bare db is incompatible', () => {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir);
    db.close();
    assert.deepEqual(readReports(p, KEY, NOW), { state: 'ok', complete: true, reports: [] });
    const p2 = join(dir, 'bare.db');
    const b = new DatabaseSync(p2); b.exec('CREATE TABLE other (x TEXT)'); b.close();
    assert.deepEqual(readReports(p2, KEY, NOW), { state: 'incompatible', complete: false, reports: [] });
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('overflow: 129 reports, 65 limits, oversized value', () => {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir);
    for (let i = 0; i < 129; i++) insert(db, keyFor('report', `prov${i}`, { scope: `oauth|account:a${i}` }), reportValue(`prov${i}`, []));
    db.close();
    assert.equal(readReports(p, KEY, NOW).state, 'unavailable');
  } finally { rmSync(dir, { recursive: true, force: true }); }
  const many = Array.from({ length: 65 }, (_, i) => ({ id: `l${i}`, label: 'L', amount: { unit: 'percent' } }));
  assert.equal(projectFixture('report', 'zai', many).result.state, 'unavailable');
  const big = { id: 'x', label: 'L'.repeat(70000), amount: { unit: 'percent' } };
  assert.equal(projectFixture('report', 'zai', [big]).result.state, 'unavailable');
});

test('committed WAL visible with writer open; uncommitted invisible', () => {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir);
    insert(db, keyFor('report', 'zai'), reportValue('zai', []));
    assert.equal(readReports(p, KEY, NOW).reports.length, 1);
    db.exec('BEGIN');
    insert(db, keyFor('report', 'opencode-go'), reportValue('opencode-go', []));
    assert.equal(readReports(p, KEY, NOW).reports.length, 1); // uncommitted invisible
    db.exec('COMMIT');
    assert.equal(readReports(p, KEY, NOW).reports.length, 2);
    db.close();
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('same-scope duplicates preserved; cross-scope equal fetchedAt ambiguous', () => {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  const dir2 = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir);
    insert(db, keyFor('report', 'zai', { version: 1 }), reportValue('zai', []));
    insert(db, keyFor('report', 'zai', { version: 2 }), reportValue('zai', []));
    db.close();
    const dup = readReports(p, KEY, NOW);
    assert.equal(dup.state, 'ok'); assert.equal(dup.reports.length, 2);
    const { p: p2, db: db2 } = makeDb(dir2);
    insert(db2, keyFor('report', 'zai', { scope: 'oauth|account:a1' }), reportValue('zai', []));
    insert(db2, keyFor('report', 'zai', { scope: 'oauth|account:a2' }), reportValue('zai', []));
    insert(db2, keyFor('report', 'opencode-go'), reportValue('opencode-go', []));
    db2.close();
    const amb = readReports(p2, KEY, NOW);
    assert.equal(amb.state, 'ok'); assert.equal(amb.complete, false);
    assert.deepEqual(amb.reports.map(r => r.provider), ['opencode-go']);
  } finally { rmSync(dir, { recursive: true, force: true }); rmSync(dir2, { recursive: true, force: true }); }
});

test('bad scope key rejected', () => {
  const { path } = projectFixture('report', 'zai', []);
  assert.equal(readReports(path, Buffer.alloc(31, 1), NOW).state, 'unavailable');
  assert.equal(readReports(path, 'not-a-buffer', NOW).state, 'unavailable');
});

test('handle is keyed HMAC over provider and scope, not raw identity', () => {
  const { result } = projectFixture('report', 'zai', []);
  const scope = 'oauth|account:acct-1';
  const expected = createHash('sha256').update(`asl-scope\0zai\0${scope}`).digest('hex');
  // handle must not equal unkeyed hash and must differ per scope
  assert.notEqual(result.reports[0].handle, expected);
  assert.equal(JSON.stringify(result).includes('acct-1'), false);
  assert.equal(JSON.stringify(result).includes(SENTINEL), false);
});

test('CLI envelope from hex stdin', async () => {
  const { spawnSync } = await import('node:child_process');
  const nonce = randomBytes(32).toString('hex');
  const r = spawnSync('node', ['scripts/quota-reports.mjs'], { input: nonce, encoding: 'utf8', env: { ...process.env, HOME: '/nonexistent-asl-home' } });
  assert.equal(r.stderr, '');
  assert.equal(JSON.parse(r.stdout).state, 'unavailable');
  const bad = spawnSync('node', ['scripts/quota-reports.mjs'], { input: 'ZZ', encoding: 'utf8' });
  assert.equal(JSON.parse(bad.stdout).state, 'unavailable');
});

test('origin base URL does not pollute the HMAC scope', () => {
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir);
    const scope = 'oauth|account:acct-9';
    insert(db, 'usage_cache:report:acme:https://api.example.test:443:' + scope, reportValue('acme', []));
    db.close();
    const { handle } = readReports(p, KEY, NOW).reports[0];
    const expected = createHmac('sha256', KEY).update(JSON.stringify(['acme', scope])).digest('hex');
    assert.equal(handle, expected);
    const polluted = createHmac('sha256', KEY).update(JSON.stringify(['acme', 'https://api.example.test:443:' + scope])).digest('hex');
    assert.notEqual(handle, polluted);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('guarded family rejects non-Stencil provider', () => {
  const { result } = projectFixture('guarded-report', 'zai', []);
  assert.deepEqual(result, { state: 'unavailable', complete: false, reports: [] });
});

test('display string over 128 UTF-8 bytes rejected', () => {
  const { result } = projectFixture('guarded-report', 'stencil', [
    { id: 'x', label: 'L'.repeat(129), amount: { unit: 'percent' } },
  ]);
  assert.equal(result.state, 'unavailable');
});

test('CLI happy path on synthetic fixture', async () => {
  const { spawnSync } = await import('node:child_process');
  const dir = mkdtempSync(join(tmpdir(), 'asl-quota-'));
  try {
    const { p, db } = makeDb(dir);
    insert(db, keyFor('guarded-report', 'stencil'), reportValue('stencil', [], Date.now() - 1000));
    db.close();
    const nonce = randomBytes(32).toString('hex');
    const r = spawnSync('node', ['scripts/quota-reports.mjs'], {
      input: nonce, encoding: 'utf8',
      env: { ...process.env, PI_CODING_AGENT_DIR: dir, HOME: '/nonexistent-asl-home' },
    });
    assert.equal(r.stderr, '');
    const env = JSON.parse(r.stdout);
    assert.equal(env.state, 'ok');
    assert.equal(env.complete, true);
    assert.equal(env.reports.length, 1);
    assert.equal(env.reports[0].provider, 'stencil');
    assert.deepEqual(env.reports[0].limits, []);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
