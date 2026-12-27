#!/usr/bin/env node
// Independent idle gate for the omp quota mirror. The roster is supplied
// independently of the cache (see Task 2 brief); this gate never trusts the
// cache to define what should exist. Samples are `{wall, mono, inventory}`
// in ms, inventory shaped like scripts/quota-reports.mjs readReports output.
// One in-memory random key is used for the whole live run.
import { randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { readReports, resolveProfile } from './quota-reports.mjs';

export const INTERVAL_MS = 15000;
export const MIN_SPAN_MS = 1800000;
export const MAX_LATE_MS = 1000;
export const MAX_AGE_MS = 360000;
export const XAI_IDS = ['xai-oauth:credits:1w', 'xai-oauth:product:grokbuild:1w', 'xai-oauth:product:grokchat:1w'];
export const KNOWN_PROVIDERS = ['zai', 'opencode-go', 'openai-codex', 'xai-oauth', 'stencil'];

function validRoster(roster) {
  if (!Array.isArray(roster) || roster.length === 0) return false;
  const seen = new Set();
  for (const entry of roster) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) return false;
    if (typeof entry.provider !== 'string' || entry.provider === '') return false;
    if (!Number.isSafeInteger(entry.slot) || entry.slot <= 0) return false;
    if (!Array.isArray(entry.ids) || entry.ids.length === 0) return false;
    if (new Set(entry.ids).size !== entry.ids.length) return false;
    if (!entry.ids.every(id => typeof id === 'string' && id !== '')) return false;
    const k = `${entry.provider}\0${entry.slot}`;
    if (seen.has(k)) return false;
    seen.add(k);
  }
  return true;
}

export function knownFive(roster) {
  if (!validRoster(roster)) return false;
  const providers = new Set(roster.map(e => e.provider));
  if (providers.size !== KNOWN_PROVIDERS.length || !KNOWN_PROVIDERS.every(p => providers.has(p))) return false;
  const xai = roster.filter(e => e.provider === 'xai-oauth').flatMap(e => e.ids);
  return XAI_IDS.every(id => xai.includes(id));
}

function selectRepresentatives(roster, inv) {
  const rosterProviders = new Set(roster.map(e => e.provider));
  const byHandle = new Map();
  for (const r of inv.reports) {
    if (!r || typeof r !== 'object' || Array.isArray(r) || !rosterProviders.has(r.provider)) continue;
    if (typeof r.handle !== 'string' || r.handle === '' || !Number.isSafeInteger(r.fetchedAt)) return null;
    const k = `${r.provider}\0${r.handle}`;
    const group = byHandle.get(k) ?? [];
    group.push(r);
    byHandle.set(k, group);
  }
  const representatives = [];
  for (const group of byHandle.values()) {
    const newest = Math.max(...group.map(r => r.fetchedAt));
    const atNewest = group.filter(r => r.fetchedAt === newest);
    if (atNewest.length !== 1) return null;
    representatives.push(atNewest[0]);
  }
  const matchForRep = new Array(representatives.length).fill(-1);
  const tryMatch = (entry, seen) => {
    const want = new Set(entry.ids);
    for (let j = 0; j < representatives.length; j++) {
      if (seen.has(j)) continue;
      const r = representatives[j];
      if (r.provider !== entry.provider || !Array.isArray(r.limits) || r.limits.length !== want.size) continue;
      if (new Set(r.limits.map(l => l?.id)).size !== r.limits.length) continue;
      if (!r.limits.every(l => l && typeof l.id === 'string' && want.has(l.id))) continue;
      seen.add(j);
      if (matchForRep[j] === -1 || tryMatch(roster[matchForRep[j]], seen)) {
        matchForRep[j] = roster.indexOf(entry);
        return true;
      }
    }
    return false;
  };
  for (let i = 0; i < roster.length; i++) if (!tryMatch(roster[i], new Set())) return null;
  if (matchForRep.some(v => v === -1)) return null;
  return { representatives, matchForRep };
}

export function evaluateDetailed(roster, samples) {
  const fail = (index, reason) => ({ ok: false, failure: { index, reason } });
  if (!validRoster(roster) || !Array.isArray(samples)) return fail(-1, 'bad-roster');
  if (samples.length < 121) return fail(-1, 'insufficient-samples');
  const handles = new Map(); // entry key -> frozen handle
  const lastFetched = new Map(); // entry key -> last fetchedAt
  const startWall = samples[0]?.wall, startMono = samples[0]?.mono;
  if (!Number.isSafeInteger(startWall) || !Number.isSafeInteger(startMono)) return fail(0, 'bad-timestamp');
  for (let i = 0; i < samples.length; i++) {
    const s = samples[i];
    if (!s || typeof s !== 'object' || Array.isArray(s)) return fail(i, 'bad-sample');
    if (!Number.isSafeInteger(s.wall) || !Number.isSafeInteger(s.mono)) return fail(i, 'bad-timestamp');
    // Schedule from monotonic start; lateness only, never early/backfilled.
    const expectedMono = startMono + i * INTERVAL_MS;
    if (s.mono < expectedMono) return fail(i, 'early-tick');
    if (s.mono - expectedMono > MAX_LATE_MS) return fail(i, 'late-tick');
    if (Math.abs((s.wall - startWall) - (s.mono - startMono)) > MAX_LATE_MS) return fail(i, 'clock-divergence');
    if (i > 0 && (s.wall <= samples[i - 1].wall || s.mono <= samples[i - 1].mono)) return fail(i, 'frozen-clock');
    const inv = s.inventory;
    if (!inv || typeof inv !== 'object' || Array.isArray(inv) || inv.state !== 'ok' || inv.complete !== true || !Array.isArray(inv.reports)) return fail(i, 'incomplete-inventory');
    const selected = selectRepresentatives(roster, inv);
    if (!selected) return fail(i, 'report-mismatch');
    for (let j = 0; j < selected.representatives.length; j++) {
      const entry = roster[selected.matchForRep[j]];
      const r = selected.representatives[j];
      const key = `${entry.provider}\0${entry.slot}`;
      if (handles.has(key)) { if (handles.get(key) !== r.handle) return fail(i, 'handle-change'); } else handles.set(key, r.handle);
      if (r.fetchedAt > s.wall) return fail(i, 'future-fetch');
      if (s.wall - r.fetchedAt > MAX_AGE_MS) return fail(i, 'excessive-age');
      if (lastFetched.has(key)) {
        const prev = lastFetched.get(key);
        if (r.fetchedAt < prev) return fail(i, 'regression');
        if (r.fetchedAt > prev && r.fetchedAt - prev > MAX_AGE_MS) return fail(i, 'excessive-gap');
      }
      lastFetched.set(key, r.fetchedAt);
    }
  }
  if (samples[samples.length - 1].mono - startMono < MIN_SPAN_MS) return fail(samples.length - 1, 'insufficient-span');
  return { ok: true };
}

export function evaluate(roster, samples) {
  return evaluateDetailed(roster, samples).ok;
}

export function firstFailure(roster, samples) {
  const result = evaluateDetailed(roster, samples);
  return result.ok ? null : result.failure;
}
function coverageOf(roster) {
  const out = {};
  for (const e of roster) {
    (out[e.provider] ??= []).push({ slot: e.slot, ids: e.ids });
  }
  return out;
}

// Metrics over roster-matched newest-per-handle representatives only
// (same selection as evaluate): strictly older copies and non-roster
// reports are ignored.
export function metrics(roster, samples) {
  let maxAge = 0, maxGap = 0;
  const seen = new Map();
  for (const s of samples) {
    const inv = s?.inventory;
    if (!inv || !Array.isArray(inv.reports)) continue;
    const selected = selectRepresentatives(roster, inv);
    if (!selected) continue;
    for (const r of selected.representatives) {
      const k = `${r.provider}\0${r.handle}`;
      maxAge = Math.max(maxAge, s.wall - r.fetchedAt);
      if (seen.has(k)) maxGap = Math.max(maxGap, Math.max(0, r.fetchedAt - seen.get(k)));
      seen.set(k, r.fetchedAt);
    }
  }
  return { samples: samples.length, maxAgeMs: maxAge, maxGapMs: maxGap };
}

function waitUntil(deadline, now) {
  return new Promise(resolve => {
    const arm = () => {
      const remaining = deadline - now();
      if (remaining <= 0) return resolve();
      setTimeout(() => { if (now() < deadline) arm(); else resolve(); }, Math.ceil(remaining) + 1);
    };
    arm();
  });
}

// Deadline-aligned sampler: tick i fires at origin + i*intervalMs, never early.
// Aborts immediately (no backfill) if a tick is >maxLateMs late, early, or
// the wall clock diverges from the monotonic schedule by >maxLateMs.
export async function runSchedule({ intervalMs, count, now, wallNow, sample, maxLateMs = MAX_LATE_MS }) {
  const taken = [];
  const origin = now();
  const originWall = wallNow();
  const check = (i, mono, wall) => {
    const expected = origin + i * intervalMs;
    if (mono < expected || mono - expected > maxLateMs) return { index: i, reason: mono < expected ? 'early-tick' : 'late-tick' };
    if (Math.abs((wall - originWall) - (mono - origin)) > maxLateMs) return { index: i, reason: 'clock-divergence' };
    return null;
  };
  for (let i = 0; i < count; i++) {
    if (i > 0) await waitUntil(origin + i * intervalMs, now);
    const takenAt = now();
    const s = sample(i, takenAt, wallNow());
    const bad = check(i, takenAt, s.wall);
    if (bad) return { samples: taken, aborted: true, failure: bad };
    taken.push(s);
  }
  return { samples: taken, aborted: false };
}


if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
  let roster;
  try { roster = JSON.parse(readFileSync(0, 'utf8')); } catch { roster = null; }
  if (!knownFive(roster)) {
    process.stderr.write('roster must contain the known five providers (incl. all three xAI IDs)\n');
    process.exit(2);
  }
  const dbPath = resolveProfile(process.env);
  const key = randomBytes(32); // one key, in memory only, whole run
  const startMono = process.hrtime.bigint();
  const monoMs = () => Number(process.hrtime.bigint() - startMono) / 1e6;
  const { samples, aborted, failure } = await runSchedule({
    intervalMs: INTERVAL_MS, count: 121, now: monoMs, wallNow: Date.now,
    sample: (i, mono, wall) => ({ wall, mono: Math.round(mono), inventory: readReports(dbPath, key, wall) }),
  });
  if (aborted) {
    process.stdout.write(`${JSON.stringify({ ok: false, coverage: coverageOf(roster), ...metrics(roster, samples), failure })}\n`);
    process.exit(1);
  }
  const ok = evaluate(roster, samples);
  const out = { ok, coverage: coverageOf(roster), ...metrics(roster, samples) };
  if (!ok) out.failure = firstFailure(roster, samples);
  process.stdout.write(`${JSON.stringify(out)}\n`);
  process.exit(ok ? 0 : 1);
}
