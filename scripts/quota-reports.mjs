#!/usr/bin/env node
// Bounded, read-only projection of omp 19.8.14 usage reports from the active
// profile's agent.db (cache table). Grammar verified against the pinned
// binary: keys are usage_cache:(report:|guarded-report:)[:<version>:]<provider>:<baseUrl>:<identity>,
// values are JSON {value:{provider,fetchedAt,limits}, expiresAt}. Identity
// discriminators are never selected into results; only keyed HMAC handles.
import { DatabaseSync } from 'node:sqlite';
import { createHash, createHmac } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { isAbsolute, join } from 'node:path';

const MAX_REPORTS = 128;
const MAX_LIMITS = 64;
const MAX_VALUE_BYTES = 64 * 1024;
const MAX_TOTAL_BYTES = 256 * 1024;

export function resolveProfile(env) {
  const dir = typeof env?.PI_CODING_AGENT_DIR === 'string' && env.PI_CODING_AGENT_DIR !== ''
    ? env.PI_CODING_AGENT_DIR
    : typeof env?.HOME === 'string' && env.HOME !== '' ? join(env.HOME, '.omp', 'agent') : null;
  if (!dir || !isAbsolute(dir)) throw new Error('no absolute agent profile');
  return join(dir, 'agent.db');
}

const unavailable = () => ({ state: 'unavailable', complete: false, reports: [] });
const incompatible = () => ({ state: 'incompatible', complete: false, reports: [] });

function safeString(s) {
  if (typeof s !== 'string' || s.length === 0) return false;
  if (Buffer.byteLength(s, 'utf8') > 128) return false;
  for (const ch of s) {
    const c = ch.codePointAt(0);
    if (c < 0x20 || (c >= 0x7f && c <= 0x9f)) return false;
  }
  return true;
}

function isPosSafeInt(v) { return Number.isSafeInteger(v) && v > 0; }

export function parseKey(key) {
  if (typeof key !== 'string') return null;
  // Split the identity discriminator from the right: the baseUrl segment may
  // itself contain ':' (e.g. an origin like https://host:443), so the
  // discriminator is the trailing oauth/api_key segment, not the first
  // colon-delimited field after the provider.
  const m = /^usage_cache:(report:|guarded-report:)(?:(\d+):)?([^:]+):(.+):((?:oauth|api_key)(?:\|.*)?)$/.exec(key);
  if (!m) return null;
  const [, family, , provider, , scope] = m;
  if (!safeString(provider) || !scope || /[\u0000-\u001f\u007f-\u009f]/.test(scope)) return null;
  return { family: family.slice(0, -1), provider, scope };
}

function projectLimit(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  if (!safeString(raw.id) || !safeString(raw.label)) return null;
  const out = { id: raw.id, label: raw.label };
  if (raw.status !== undefined) {
    if (!safeString(raw.status)) return null;
    out.status = raw.status;
  }
  if (!raw.amount || typeof raw.amount !== 'object' || Array.isArray(raw.amount)) return null;
  if (typeof raw.amount.unit !== 'string' || raw.amount.unit.length === 0) return null;
  if (raw.amount.usedFraction !== undefined) {
    const f = raw.amount.usedFraction;
    if (typeof f === 'number' && Number.isFinite(f) && f >= 0) {
      const pct = 100 * f;
      if (!Number.isFinite(pct)) return null;
      out.usagePct = pct;
    } else if (typeof f === 'number' && Number.isFinite(f)) {
      // Negative fractions carry no usable usage; omit rather than clamp.
    } else return null;
  }
  if (raw.window !== undefined && raw.window !== null) {
    if (typeof raw.window !== 'object' || Array.isArray(raw.window)) return null;
    if (!safeString(raw.window.id) || !safeString(raw.window.label)) return null;
    const w = { id: raw.window.id, label: raw.window.label };
    if (raw.window.durationMs !== undefined && raw.window.durationMs !== null) {
      if (!isPosSafeInt(raw.window.durationMs)) return null;
      w.durationMs = raw.window.durationMs;
    }
    if (raw.window.resetsAt !== undefined && raw.window.resetsAt !== null) {
      if (!isPosSafeInt(raw.window.resetsAt)) return null;
      w.resetsAt = raw.window.resetsAt;
    }
    out.window = w;
  }
  return out;
}

function projectReport(parsed, nowMs) {
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null;
  const rep = parsed.value;
  if (!rep || typeof rep !== 'object' || Array.isArray(rep)) return null;
  if (typeof parsed.expiresAt !== 'number' || !Number.isFinite(parsed.expiresAt)) return null;
  if (!isPosSafeInt(rep.fetchedAt) || rep.fetchedAt > nowMs) return null;
  if (!Array.isArray(rep.limits) || rep.limits.length > MAX_LIMITS) return null;
  if (typeof rep.provider !== 'string' || rep.provider.length === 0) return null;
  const limits = [];
  const seen = new Set();
  for (const raw of rep.limits) {
    const p = projectLimit(raw);
    if (!p || seen.has(p.id)) return null;
    seen.add(p.id);
    limits.push(p);
  }
  return { provider: rep.provider, fetchedAt: rep.fetchedAt, limits };
}

export function readReports(dbPath, scopeKey, nowMs) {
  if (!Buffer.isBuffer(scopeKey) || scopeKey.length !== 32) return unavailable();
  if (!isPosSafeInt(nowMs)) return unavailable();
  if (typeof dbPath !== 'string' || !existsSync(dbPath)) return unavailable();
  let db;
  try {
    db = new DatabaseSync(dbPath, { readOnly: true });
    db.exec('PRAGMA busy_timeout = 250');
    const cols = db.prepare('PRAGMA table_info(cache)').all();
    const shape = cols.map(c => `${c.name}:${String(c.type).toUpperCase()}:${c.notnull ? 1 : 0}:${c.pk ? 1 : 0}`);
    if (cols.length !== 3 || !shape.includes('key:TEXT:0:1') || !shape.includes('value:TEXT:1:0') || !shape.includes('expires_at:INTEGER:1:0')) {
      return incompatible();
    }
    db.function('asl_parse', (key) => {
      const p = parseKey(key);
      return p ? JSON.stringify([p.family, p.provider, p.scope]) : null;
    });
    db.function('asl_handle', (provider, scope) =>
      createHmac('sha256', scopeKey).update(JSON.stringify([provider, scope]), 'utf8').digest('hex'));
    const rows = db.prepare(`
      SELECT key, value,
        json_extract(asl_parse(key), '$[0]') AS family,
        json_extract(asl_parse(key), '$[1]') AS provider,
        asl_handle(json_extract(asl_parse(key), '$[1]'), json_extract(asl_parse(key), '$[2]')) AS handle
      FROM cache
      WHERE key LIKE 'usage_cache:report:%' OR key LIKE 'usage_cache:guarded-report:%'
      ORDER BY key
      LIMIT ${MAX_REPORTS + 1}`).all();
    if (rows.length > MAX_REPORTS) return unavailable();
    let total = 0;
    const reports = [];
    for (const row of rows) {
      if (row.family === null) return unavailable();
      if (typeof row.value !== 'string' || Buffer.byteLength(row.value, 'utf8') > MAX_VALUE_BYTES) return unavailable();
      total += Buffer.byteLength(row.value, 'utf8') + 1;
      if (total > MAX_TOTAL_BYTES) return unavailable();
      let parsed;
      try { parsed = JSON.parse(row.value); } catch { return unavailable(); }
      if (row.family === 'guarded-report' && row.provider !== 'stencil') return unavailable();
      if (row.family === 'report' && row.provider === 'stencil') return unavailable();
      const projected = projectReport(parsed, nowMs);
      if (!projected || projected.provider !== row.provider) return unavailable();
      reports.push({ provider: projected.provider, handle: row.handle, fetchedAt: projected.fetchedAt, limits: projected.limits });
    }
    const byProviderTime = new Map();
    for (const r of reports) {
      const k = `${r.provider}\0${r.fetchedAt}`;
      const set = byProviderTime.get(k) ?? new Set();
      set.add(r.handle);
      byProviderTime.set(k, set);
    }
    const ambiguous = new Set();
    for (const [k, handles] of byProviderTime) if (handles.size > 1) ambiguous.add(k.split('\0')[0]);
    if (ambiguous.size) {
      return { state: 'ok', complete: false, reports: reports.filter(r => !ambiguous.has(r.provider)) };
    }
    return { state: 'ok', complete: true, reports };
  } catch {
    return unavailable();
  } finally {
    try { db?.close(); } catch {}
  }
}

export function deriveKey(stdinText) {
  if (typeof stdinText !== 'string' || !/^[0-9a-f]{64}$/.test(stdinText.trim())) return null;
  return createHash('sha256').update(`asl-quota-v2:${stdinText.trim()}`).digest();
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  let input = '';
  try { input = readFileSync(0, 'utf8'); } catch {}
  const key = deriveKey(input);
  let result = unavailable();
  if (key) {
    try { result = readReports(resolveProfile(process.env), key, Date.now()); } catch { /* stay unavailable */ }
  }
  process.stdout.write(`${JSON.stringify(result)}\n`);
}
