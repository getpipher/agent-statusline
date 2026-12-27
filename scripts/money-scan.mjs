// Internal worker for lib/money.luau. Only the complete aggregate crosses into Tern's VM.
import { constants } from 'node:fs';
import { open, opendir, stat } from 'node:fs/promises';
import { isAbsolute, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const HOUR_MS = 3_600_000;
const MAX_STDOUT_BYTES = 1024 * 1024; // Protocol limit, including the trailing newline.
const BATCH_ROWS = 4096;
const TOKEN_PARTS = ['input', 'output', 'cacheRead', 'cacheWrite'];
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const isoStamp = /^(\d{4})-(\d\d)-(\d\d)(?:[Tt ](\d\d):(\d\d)(?::(\d\d))?(?:\.(\d+))?(?:[Zz]|([+-])(\d\d):?(\d\d?))?)?$/;

const PROVIDER_KEYS = { stencil: 'stencil', zai: 'zai', codex: 'codex', 'openai-codex': 'codex', 'opencode-go': 'opencode' };

function parseWindowsSpec() {
  const raw = process.env.ASL_WINDOWS;
  if (raw === undefined) return null;
  try {
    const parsed = JSON.parse(raw);
    return parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

class ScanError extends Error {}

function timestamp(value) {
  if (typeof value !== 'string') return null;
  const match = isoStamp.exec(value);
  if (!match) return null;
  const [, year, month, day, hh, mm, ss = '0', fraction = '', sign, zoneHours, zoneMinutes] = match;
  if (month < 1 || month > 12 || day < 1 || day > 31 || hh > 23 || mm > 59 || ss > 60) return null;
  // The legacy ISO subset treats date-only as UTC and an unzoned date-time as local.
  const ms = Number(fraction.slice(0, 3).padEnd(3, '0'));
  const date = new Date(0);
  if (hh !== undefined && !/[Zz]$/.test(value) && sign === undefined) {
    date.setFullYear(+year, month - 1, +day);
    return date.setHours(+hh, +mm, +ss, ms);
  }
  date.setUTCFullYear(+year, month - 1, +day);
  const offset = sign === undefined ? 0 : (60 * +zoneHours + +zoneMinutes) * (sign === '-' ? -60_000 : 60_000);
  return date.setUTCHours(+(hh ?? 0), +(mm ?? 0), +ss, ms) - offset;
}

function tokens(usage) {
  if (Number.isFinite(usage.totalTokens) && usage.totalTokens > 0) return usage.totalTokens;
  let total = 0;
  for (const key of TOKEN_PARTS) {
    if (Number.isFinite(usage[key])) total += usage[key];
  }
  if (!Number.isFinite(total)) throw new ScanError('money totals out of range');
  return total;
}

// Buffer only a single unfinished line; a torn tail is handled like any malformed record.
async function* lines(file) {
  let pending = [];
  for await (const chunk of file.createReadStream({ autoClose: false })) {
    let start = 0;
    let newline;
    while ((newline = chunk.indexOf(10, start)) !== -1) {
      const part = chunk.subarray(start, newline);
      if (pending.length) {
        pending.push(part);
        yield Buffer.concat(pending);
        pending = [];
      } else if (part.length) {
        yield part;
      }
      start = newline + 1;
    }
    if (start < chunk.length) pending.push(chunk.subarray(start));
  }
  if (pending.length) yield pending.length === 1 ? pending[0] : Buffer.concat(pending);
}

function decode(line) {
  try {
    return JSON.parse(utf8.decode(line));
  } catch (error) {
    if (error instanceof SyntaxError || error.code === 'ERR_ENCODING_INVALID_ENCODED_DATA') return null;
    throw error;
  }
}

async function scanFile(path, sub, record, repoId) {
  // Do not follow symlinks or block on a FIFO replacing an entry after discovery.
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    if (!(await file.stat()).isFile()) throw new ScanError('session file changed');
    let repo = 'unknown';
    let repoKey;
    const currentRepoId = () => repoKey ??= repoId(repo);
    for await (const line of lines(file)) {
      const entry = decode(line);
      if (entry?.type === 'session' && typeof entry.cwd === 'string') {
        let end = entry.cwd.length;
        while (end > 0 && entry.cwd[end - 1] === '/') end--;
        if (end > 0) {
          const name = entry.cwd.slice(entry.cwd.lastIndexOf('/', end - 1) + 1, end);
          if (name !== repo) {
            repo = name;
            repoKey = undefined;
          }
        }
      } else if (entry?.type === 'message' && typeof entry.id === 'string' && entry.message?.role === 'assistant') {
        const usage = entry.message.usage;
        const usd = usage?.cost?.total;
        if (Number.isFinite(usd)) {
          record(entry, currentRepoId, sub, usd, usage);
        }
      }
    }
  } finally {
    await file.close();
  }
}

async function scanTree(path, depth, record, repoId) {
  // Only the established omp layout: repo/main, repo/session/agent, repo/session/agent/advisor.
  // A small dirent buffer and at most four open directories bound the DFS frontier.
  for await (const entry of await opendir(path)) {
    if (entry.isDirectory() && depth < 3) {
      await scanTree(join(path, entry.name), depth + 1, record, repoId);
    } else if (depth > 0 && entry.isFile() && entry.name.endsWith('.jsonl')) {
      await scanFile(join(path, entry.name), depth > 1 ? 1 : 0, record, repoId);
    }
  }
}

function checkedBucket(usd, tokens) {
  if (!Number.isFinite(usd) || !Number.isFinite(tokens)) throw new ScanError('money totals out of range');
  return { usd, tokens };
}

function summarize(db, asOfMs, windowsSpec) {
  const hour = Math.floor(asOfMs / HOUR_MS) * HOUR_MS;
  const dayEndsMs = new Date(asOfMs).setHours(24, 0, 0, 0);
  const totals = db.prepare(`
    SELECT count(*) AS entries, total(usd) AS repoUsd, total(tokens) AS repoTokens,
      total(usd) FILTER (WHERE stamp BETWEEN :dayStart AND :asOfMs) AS dayUsd,
      total(tokens) FILTER (WHERE stamp BETWEEN :dayStart AND :asOfMs) AS dayTokens,
      total(usd) FILTER (WHERE stamp BETWEEN :weekStart AND :asOfMs) AS weekUsd,
      total(tokens) FILTER (WHERE stamp BETWEEN :weekStart AND :asOfMs) AS weekTokens,
      total(usd) FILTER (WHERE stamp BETWEEN :monthStart AND :asOfMs) AS monthUsd,
      total(tokens) FILTER (WHERE stamp BETWEEN :monthStart AND :asOfMs) AS monthTokens,
      total(usd) FILTER (WHERE stamp BETWEEN :monthStart AND :asOfMs AND sub = 1) AS sub
    FROM entries
  `).get({ asOfMs, dayStart: new Date(asOfMs).setHours(0, 0, 0, 0),
    weekStart: hour - 168 * HOUR_MS, monthStart: hour - 720 * HOUR_MS });
  if (!Number.isFinite(totals.sub)) throw new ScanError('money totals out of range');
  const header = JSON.stringify({
    asOfMs, dayEndsMs, entries: totals.entries,
    repo: checkedBucket(totals.repoUsd, totals.repoTokens),
    day: checkedBucket(totals.dayUsd, totals.dayTokens),
    d7: checkedBucket(totals.weekUsd, totals.weekTokens),
    d30: checkedBucket(totals.monthUsd, totals.monthTokens),
    sub: totals.sub,
  }).slice(0, -1) + ',"byRepo":{';
  const tail = '}}\n';
  const chunks = [header];
  let bytes = Buffer.byteLength(header) + tail.length;
  const rows = db.prepare(`
    SELECT repos.label, money.usd, money.tokens FROM (
      SELECT repo_id, total(usd) AS usd, total(tokens) AS tokens FROM entries GROUP BY repo_id
    ) AS money JOIN repos USING (repo_id)
  `);
  for (const { label, usd, tokens } of rows.iterate()) {
    if (bytes + label.byteLength / 2 > MAX_STDOUT_BYTES) throw new ScanError('money result too large');
    const name = Buffer.from(label.buffer, label.byteOffset, label.byteLength).toString('utf16le');
    const row = (chunks.length === 1 ? '' : ',') + JSON.stringify(name) + ':' + JSON.stringify(checkedBucket(usd, tokens));
    bytes += Buffer.byteLength(row);
    if (bytes > MAX_STDOUT_BYTES) throw new ScanError('money result too large');
    chunks.push(row);
  }
  // byWindow: SQL aggregation per (provider, label) over the exact interval
  // [resetMs - lenMs, resetMs). Only providers/labels with >= 1 attributed
  // entry are emitted; absent entirely when windowsSpec has no usable window.
  const windows = [];
  if (windowsSpec) {
    for (const [providerKey, labels] of Object.entries(windowsSpec)) {
      if (labels === null || typeof labels !== 'object' || Array.isArray(labels)) continue;
      const rawProviders = Object.keys(PROVIDER_KEYS).filter((raw) => PROVIDER_KEYS[raw] === providerKey);
      if (rawProviders.length === 0) continue;
      for (const [label, window] of Object.entries(labels)) {
        if (window === null || typeof window !== 'object'
          || !Number.isFinite(window.resetMs) || !Number.isFinite(window.lenMs)
          // The host filters len > 0 and resetMs > 0 in windowsEnv; the scanner is the last gate.
          || window.resetMs <= 0 || window.lenMs <= 0) continue;
        windows.push({ providerKey, label, rawProviders, startMs: window.resetMs - window.lenMs, resetMs: window.resetMs });
      }
    }
  }
  if (windows.length === 0) {
    // A spec that parsed but yielded no usable window still reports byWindow:
    // {} (usable input, zero matches); only an unparseable/wrong-shape spec
    // is treated as absent and omits byWindow entirely.
    if (windowsSpec) {
      // Undo the pre-seeded tail so the replacement byWindow tail is
      // cap-checked like every other segment (cf. 5918e97).
      bytes -= tail.length;
      const segment = '},"byWindow":{}}\n';
      if (bytes + Buffer.byteLength(segment) > MAX_STDOUT_BYTES) throw new ScanError('money result too large');
      chunks.push(segment);
    } else {
      chunks.push(tail);
    }
    return chunks.join('');
  }
  const attributed = [];
  for (const window of windows) {
    const aggregate = windowAggregate(db, window);
    if (aggregate) attributed.push({ ...window, aggregate });
  }
  // Undo the pre-seed; byWindow segments are counted as pushed.
  bytes -= tail.length;
  const push = (segment) => {
    const size = Buffer.byteLength(segment);
    if (bytes + size > MAX_STDOUT_BYTES) throw new ScanError('money result too large');
    bytes += size;
    chunks.push(segment);
  };
  if (attributed.length === 0) {
    // A usable spec was supplied but nothing matched: emit an empty byWindow.
    push('},"byWindow":{}}\n');
    return chunks.join('');
  }
  push('},"byWindow":{');
  let currentKey;
  let needLabelComma = false;
  for (const { providerKey, label, resetMs, aggregate } of attributed) {
    if (providerKey !== currentKey) {
      if (currentKey !== undefined) push('},');
      push(JSON.stringify(providerKey) + ':{');
      currentKey = providerKey;
      needLabelComma = false;
    }
    if (needLabelComma) push(',');
    // resetMs is the scanned interval end: the host uses it to refuse
    // attaching a stale bucket to a rolled-forward window of the same label.
    push(JSON.stringify(label) + ':' + JSON.stringify({ usd: aggregate.usd, tokens: aggregate.tokens, resetMs }));
    needLabelComma = true;
  }
  push('}}}\n');
  return chunks.join('');
}

function windowAggregate(db, { rawProviders, startMs, resetMs }) {
  const placeholders = rawProviders.map(() => '?').join(',');
  const row = db.prepare(`
    SELECT count(*) AS n, total(usd) AS usd, total(tokens) AS tokens
    FROM entries
    WHERE provider IN (${placeholders}) AND stamp IS NOT NULL AND stamp >= ? AND stamp < ?
  `).get(...rawProviders, startMs, resetMs);
  return row.n > 0 ? checkedBucket(row.usd, row.tokens) : null;
}

// Raw-interval aggregation, staged separately from the running CLI (Task 8
// wires it in). Parses an ASL_WINDOWS Interval[] and aggregates entries by
// actual provider strings — no allowlist, no remapping.
export function intervalSpend(db, raw) {
  let spec;
  try {
    if (typeof raw !== 'string') return undefined;
    spec = JSON.parse(raw);
  } catch {
    return undefined;
  }
  if (!Array.isArray(spec)) return undefined;
  const seen = new Set();
  const handlesByProvider = new Map();
  const deduped = [];
  for (const member of spec) {
    if (!member || typeof member !== 'object' || Array.isArray(member)) continue;
    const { provider, handle, id, durationMs, resetMs } = member;
    if (typeof provider !== 'string' || !provider
      || typeof handle !== 'string' || !handle
      || typeof id !== 'string' || !id
      || !Number.isSafeInteger(durationMs) || durationMs <= 0
      || !Number.isSafeInteger(resetMs) || resetMs <= 0) continue;
    const key = JSON.stringify([provider, handle, id, durationMs, resetMs]);
    if (seen.has(key)) continue;
    seen.add(key);
    deduped.push({ provider, handle, id, durationMs, resetMs });
  }
  // Reject conflicting identities: same (provider,id,resetMs) with different
  // durationMs, or same (provider,handle) with different id/resetMs/durationMs.
  const identity = new Map();
  for (const w of deduped) {
    const identityKey = JSON.stringify([w.provider, w.id, w.resetMs]);
    const previous = identity.get(identityKey);
    if (previous && previous.durationMs !== w.durationMs) return [];
    if (previous === undefined) identity.set(identityKey, w);
  }
  const handleIdentity = new Map();
  for (const w of deduped) {
    const handleKey = JSON.stringify([w.provider, w.handle]);
    const previous = handleIdentity.get(handleKey);
    if (previous && (previous.id !== w.id || previous.resetMs !== w.resetMs || previous.durationMs !== w.durationMs)) return [];
    if (previous === undefined) handleIdentity.set(handleKey, w);
  }
  // Multiple handles per provider (after dedup) reject the whole spec.
  for (const w of deduped) {
    if (!handlesByProvider.has(w.provider)) handlesByProvider.set(w.provider, new Set());
    handlesByProvider.get(w.provider).add(w.handle);
  }
  for (const handles of handlesByProvider.values()) {
    if (handles.size > 1) return [];
  }
  const out = [];
  for (const w of deduped) {
    const aggregate = windowAggregate(db, {
      rawProviders: [w.provider],
      startMs: w.resetMs - w.durationMs,
      resetMs: w.resetMs,
    });
    if (aggregate) out.push({ ...w, usd: aggregate.usd, tokens: aggregate.tokens });
  }
  return out;
}

async function scan(root, windowsSpec) {
  if (!(await stat(root)).isDirectory()) throw new ScanError('invalid sessions directory');
  const { DatabaseSync } = await import('node:sqlite');
  // An empty SQLite filename opens a private, automatically deleted temporary disk database.
  // Bound both its page cache and the transaction's write batch; grouping can spill to disk too.
  const db = new DatabaseSync('');
  try {
    db.exec(`
      PRAGMA cache_size = -8192;
      PRAGMA temp_store = FILE;
      CREATE TABLE repos (repo_id INTEGER PRIMARY KEY, label BLOB NOT NULL UNIQUE) STRICT;
      CREATE TABLE entries (
        id BLOB PRIMARY KEY, repo_id INTEGER NOT NULL, stamp INTEGER, sub INTEGER NOT NULL,
        usd REAL NOT NULL, tokens REAL NOT NULL, provider TEXT, model TEXT
      ) WITHOUT ROWID, STRICT;
      BEGIN;
    `);
    const addRepo = db.prepare('INSERT INTO repos (label) VALUES (?) ON CONFLICT (label) DO NOTHING');
    const getRepoId = db.prepare('SELECT repo_id FROM repos WHERE label = ?');
    const findEntry = db.prepare('SELECT 1 FROM entries WHERE id = ?');
    const addEntry = db.prepare('INSERT INTO entries VALUES (?, ?, ?, ?, ?, ?, ?, ?)');
    function repoId(name) {
      const label = Buffer.from(name, 'utf16le');
      const added = addRepo.run(label);
      return added.changes ? added.lastInsertRowid : getRepoId.get(label).repo_id;
    }
    let batch = 0;
    function record(entry, currentRepoId, sub, usd, usage) {
      // UTF-16 bytes preserve exact, case-sensitive JS string identity, even embedded NULs.
      const key = Buffer.from(entry.id, 'utf16le');
      if (findEntry.get(key)) return;
      addEntry.run(key, currentRepoId(), timestamp(entry.timestamp), sub, usd, tokens(usage),
        typeof entry.message.provider === 'string' ? entry.message.provider : null,
        typeof entry.message.model === 'string' ? entry.message.model : null);
      if (++batch === BATCH_ROWS) {
        db.exec('COMMIT; BEGIN;');
        batch = 0;
      }
    }
    await scanTree(root, 0, record, repoId);
    db.exec('COMMIT;');
    return summarize(db, Date.now(), windowsSpec);
  } finally {
    db.close();
  }
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  try {
    const [, , root] = process.argv;
    if (process.argv.length !== 3 || !isAbsolute(root)) throw new ScanError('expected absolute sessions directory');
    process.stdout.write(await scan(resolve(root), parseWindowsSpec()));
  } catch (error) {
    // Never forward paths, source lines, repo names or SQLite error text to Tern.
    process.stderr.write(`${error instanceof ScanError ? error.message : 'money scan failed'}\n`);
    process.exitCode = 1;
  }
}
