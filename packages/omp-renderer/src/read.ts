// src/read.ts — the Tern plugin's snapshot file reader. Zero data logic:
// resolve the kv.json path (platform ladder), 30 s mtime poll, one boundary
// parse with per-field typeof checks (pi-statusline config contract), typed
// AslSnapshot out. Absent file → null (renderer shows ZERO rows); parse
// failure keeps last-good (fail-soft, like every omp-statusline poller).
//
// Path ladder for <state>: $TERN_CONFIG_DIR if set, else darwin
// ~/Library/Application Support/Tern, else linux $XDG_STATE_HOME/tern ||
// ~/.local/state/tern, else win32 %LOCALAPPDATA%/Tern — then
// /plugin-data/agent-statusline/kv.json.
import { homedir } from "node:os";
import { join } from "node:path";
import { readFileSync, statSync } from "node:fs";
import type { RotateConfig, RotateToggle } from "./render.ts";

export interface AslWindow {
  label: string;
  usagePct: number;
  elapsedPct: number;
  paceOverSec: number;
  resetMs: number;
  usd?: number;
  tokens?: number;
}

export interface AslMoneyWindow {
  usd: number;
  tokens?: number;
}

export interface AslMoney {
  asOfMs?: number;
  dayEndsMs?: number;
  repo?: AslMoneyWindow;
  repoName?: string;
  day?: AslMoneyWindow;
  d7?: AslMoneyWindow;
  d30?: AslMoneyWindow;
  byRepo?: Record<string, AslMoneyWindow>;
}

export interface AslProvider {
  fetchedMs?: number;
  windows: AslWindow[];
}

export interface AslPrayer {
  name: string;
  time: string;
  past: boolean;
}

export interface AslNextPrayer {
  name: string;
  inSec: number;
}

export interface AslDeen {
  city?: string;
  hijri?: string;
  gregorian?: string;
  prayers: AslPrayer[];
  nextPrayer?: AslNextPrayer;
  /** When nextPrayer.inSec was computed; countdowns subtract elapsed time since. */
  computedAtMs?: number;
}

export interface AslQuotaLimit {
  id: string;
  label: string;
  status?: string;
  windowId?: string;
  windowLabel?: string;
  usagePct?: number;
  durationMs?: number;
  resetMs?: number;
  usd?: number;
  tokens?: number;
}

export interface AslQuotaGroup {
  provider: string;
  handle: string;
  name: string;
  fetchedAt: number;
  availability: string;
  limits: AslQuotaLimit[];
}

export interface AslQuota {
  revision: number;
  state: "ok" | "unavailable" | "incompatible";
  groups: AslQuotaGroup[];
}

export interface AslSnapshot {
  seq: number;
  updatedMs: number;
  quota?: AslQuota;
  money?: AslMoney;
  zai?: AslProvider;
  opencode?: AslProvider;
  codex?: AslProvider;
  stencil?: AslProvider;
  deen?: AslDeen;
  errors?: { zai?: string | null; opencode?: string | null; deen?: string | null; money?: string | null; stencil?: string | null };
  config?: { escalateMinutes?: number };
}

const SNAPSHOT_KEY = "asl/snapshot";

function num(v: unknown): number | undefined {
  return typeof v === "number" && Number.isFinite(v) ? v : undefined;
}

function str(v: unknown): string | undefined {
  return typeof v === "string" && v.length > 0 ? v : undefined;
}

function moneyWindow(v: unknown): AslMoneyWindow | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const usd = num((v as Record<string, unknown>).usd);
  if (usd === undefined) return undefined;
  const tokens = num((v as Record<string, unknown>).tokens);
  return tokens === undefined ? { usd } : { usd, tokens };
}

function window_(v: unknown): AslWindow | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const w = v as Record<string, unknown>;
  const label = str(w.label);
  const usagePct = num(w.usagePct);
  const resetMs = num(w.resetMs);
  if (label === undefined || usagePct === undefined || resetMs === undefined) return undefined;
  const usd = num(w.usd);
  const tokens = num(w.tokens);
  return { label, usagePct, resetMs, elapsedPct: num(w.elapsedPct) ?? 0, paceOverSec: num(w.paceOverSec) ?? 0, ...(usd !== undefined ? { usd } : {}), ...(tokens !== undefined ? { tokens } : {}) };
}

function provider(v: unknown): AslProvider | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const raw = v as Record<string, unknown>;
  const windows = Array.isArray(raw.windows)
    ? raw.windows.map(window_).filter((w): w is AslWindow => w !== undefined)
    : [];
  return { fetchedMs: num(raw.fetchedMs), windows };
}

function deen(v: unknown): AslDeen | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const raw = v as Record<string, unknown>;
  const prayers = Array.isArray(raw.prayers)
    ? raw.prayers
      .map((p): AslPrayer | undefined => {
        if (typeof p !== "object" || p === null) return undefined;
        const name = str((p as Record<string, unknown>).name);
        const time = str((p as Record<string, unknown>).time);
        if (name === undefined || time === undefined) return undefined;
        return { name, time, past: (p as Record<string, unknown>).past === true };
      })
      .filter((p): p is AslPrayer => p !== undefined)
    : [];
  let nextPrayer: AslNextPrayer | undefined;
  const np = raw.nextPrayer;
  if (typeof np === "object" && np !== null) {
    const name = str((np as Record<string, unknown>).name);
    const inSec = num((np as Record<string, unknown>).inSec);
    if (name !== undefined && inSec !== undefined) nextPrayer = { name, inSec };
  }
  return {
    city: str(raw.city),
    hijri: str(raw.hijri),
    gregorian: str(raw.gregorian),
    prayers,
    nextPrayer,
    computedAtMs: num(raw.computedAtMs),
  };
}

function money(v: unknown): AslMoney | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const raw = v as Record<string, unknown>;
  const byRepo: Record<string, AslMoneyWindow> = {};
  const rawByRepo = raw.byRepo;
  if (typeof rawByRepo === "object" && rawByRepo !== null) {
    for (const [name, value] of Object.entries(rawByRepo)) {
      if (!name) continue;
      const window = moneyWindow(value);
      if (window) byRepo[name] = window;
    }
  }
  const out: AslMoney = {
    asOfMs: num(raw.asOfMs),
    dayEndsMs: num(raw.dayEndsMs),
    repo: moneyWindow(raw.repo),
    repoName: str(raw.repoName),
    day: moneyWindow(raw.day),
    d7: moneyWindow(raw.d7),
    d30: moneyWindow(raw.d30),
  };
  if (Object.keys(byRepo).length > 0) out.byRepo = byRepo;
  return out;
}

export function ternStateBase(env: NodeJS.ProcessEnv = process.env, platform: NodeJS.Platform = process.platform, home: string = homedir()): string {
  return env.TERN_CONFIG_DIR
    ? env.TERN_CONFIG_DIR
    : platform === "darwin"
      ? join(home, "Library", "Application Support", "Tern")
      : platform === "linux"
        ? (env.XDG_STATE_HOME ? join(env.XDG_STATE_HOME, "tern") : join(home, ".local", "state", "tern"))
        : platform === "win32"
          ? join(env.LOCALAPPDATA ?? join(home, "AppData", "Local"), "Tern")
          : join(home, ".local", "state", "tern"); // exotic platforms → linux-style state dir
}

export function snapshotPath(env: NodeJS.ProcessEnv = process.env, platform: NodeJS.Platform = process.platform, home: string = homedir()): string {
  return join(ternStateBase(env, platform, home), "plugin-data", "agent-statusline", "kv.json");
}

export function configPath(env: NodeJS.ProcessEnv = process.env, platform: NodeJS.Platform = process.platform, home: string = homedir()): string {
  return join(ternStateBase(env, platform, home), "plugin-data", "agent-statusline", "config.json");
}

// config.json contract (same keys as the Tern window half's Rotate Subs
// palette): plain object, per-provider toggle keys. Absent file/keys → all
// on; false/"off" → off; anything else → on. Parse never throws — garbled
// file reads as {} (all on) by the reader's keep-last-good style.
export function parseRotateConfig(raw: string | null): RotateConfig {
  if (raw === null) return {};
  let obj: unknown;
  try {
    obj = JSON.parse(raw);
  } catch {
    return {};
  }
  if (typeof obj !== "object" || obj === null) return {};
  const o = obj as Record<string, unknown>;
  const out: RotateConfig = {};
  const byProvider: Record<string, RotateToggle> = {};
  const set = (key: string, v: RotateToggle) => { byProvider[key] = v; };
  if (o.rotZai !== undefined) set("zai", o.rotZai as RotateToggle);
  if (o.rotOpen !== undefined) set("opencode-go", o.rotOpen as RotateToggle);
  if (o.rotCodex !== undefined) set("openai-codex", o.rotCodex as RotateToggle);
  if (o.rotStencil !== undefined) set("stencil", o.rotStencil as RotateToggle);
  // Explicit per-provider map (rotateSubs) wins over legacy keys.
  const subs = o.rotateSubs;
  if (typeof subs === "object" && subs !== null) {
    for (const [k, v] of Object.entries(subs as Record<string, unknown>)) {
      if (typeof k === "string" && k.length > 0) byProvider[k] = v as RotateToggle;
    }
  }
  if (typeof subs === "object" && subs !== null && Object.keys(subs).length > 0) out.byProvider = byProvider;
  // Legacy aliases preserved for old call sites.
  if (o.rotZai !== undefined) out.zai = o.rotZai as RotateToggle;
  if (o.rotOpen !== undefined) out.opencode = o.rotOpen as RotateToggle;
  if (o.rotCodex !== undefined) out.codex = o.rotCodex as RotateToggle;
  if (o.rotStencil !== undefined) out.stencil = o.rotStencil as RotateToggle;
  return out;
}

function readRotateFile(path: string): RotateConfig {
  let raw: string;
  try {
    raw = readFileSync(path, "utf8");
  } catch {
    return {};
  }
  return parseRotateConfig(raw);
}

// One boundary parse of the tern.kv JSON (object key → value), then per-field
// typeof checks on the "asl/snapshot" member. Anything malformed → null.
function quotaLimit(v: unknown): AslQuotaLimit | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const l = v as Record<string, unknown>;
  const id = str(l.id); const label = str(l.label);
  if (id === undefined || label === undefined) return undefined;
  const out: AslQuotaLimit = { id, label };
  const status = str(l.status); if (status !== undefined) out.status = status;
  const windowId = str(l.windowId); if (windowId !== undefined) out.windowId = windowId;
  const windowLabel = str(l.windowLabel); if (windowLabel !== undefined) out.windowLabel = windowLabel;
  const usagePct = num(l.usagePct); if (usagePct !== undefined) out.usagePct = usagePct;
  const durationMs = num(l.durationMs); if (durationMs !== undefined) out.durationMs = durationMs;
  const resetMs = num(l.resetMs); if (resetMs !== undefined) out.resetMs = resetMs;
  const usd = num(l.usd); if (usd !== undefined) out.usd = usd;
  const tokens = num(l.tokens); if (tokens !== undefined) out.tokens = tokens;
  return out;
}

function quotaGroup(v: unknown): AslQuotaGroup | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const g = v as Record<string, unknown>;
  const provider = str(g.provider); const handle = str(g.handle); const name = str(g.name);
  const fetchedAt = num(g.fetchedAt); const availability = str(g.availability);
  if (provider === undefined || handle === undefined || name === undefined ||
      fetchedAt === undefined || availability === undefined) return undefined;
  if (!Array.isArray(g.limits)) return undefined;
  const limits = g.limits.map(quotaLimit).filter((l): l is AslQuotaLimit => l !== undefined);
  return { provider, handle, name, fetchedAt, availability, limits };
}

function quota(v: unknown): AslQuota | undefined {
  if (typeof v !== "object" || v === null) return undefined;
  const q = v as Record<string, unknown>;
  if (typeof q.revision !== "number" || !Number.isFinite(q.revision)) return undefined;
  if (q.state !== "ok" && q.state !== "unavailable" && q.state !== "incompatible") return undefined;
  if (!Array.isArray(q.groups)) return undefined;
  const groups = q.groups.map(quotaGroup).filter((g): g is AslQuotaGroup => g !== undefined);
  return { revision: q.revision, state: q.state, groups };
}

export function parseSnapshot(raw: string): AslSnapshot | null {
  let kv: unknown;
  try {
    kv = JSON.parse(raw);
  } catch {
    return null;
  }
  if (typeof kv !== "object" || kv === null) return null;
  const s = (kv as Record<string, unknown>)[SNAPSHOT_KEY];
  if (typeof s !== "object" || s === null) return null;
  const seq = num((s as Record<string, unknown>).seq);
  const updatedMs = num((s as Record<string, unknown>).updatedMs);
  if (seq === undefined || updatedMs === undefined) return null;
  const rawQuota = (s as Record<string, unknown>).quota;
  // quota present but malformed/unknown revision -> null (no legacy fallback).
  if (rawQuota !== undefined && quota(rawQuota) === undefined) return null;
  const snap: AslSnapshot = { seq, updatedMs };
  const q = quota(rawQuota);
  if (q) snap.quota = q;
  const m = money((s as Record<string, unknown>).money);
  if (m) snap.money = m;
  const zai = provider((s as Record<string, unknown>).zai);
  if (zai) snap.zai = zai;
  const oc = provider((s as Record<string, unknown>).opencode);
  if (oc) snap.opencode = oc;
  const codex = provider((s as Record<string, unknown>).codex);
  if (codex) snap.codex = codex;
  const stencil = provider((s as Record<string, unknown>).stencil);
  if (stencil) snap.stencil = stencil;
  const d = deen((s as Record<string, unknown>).deen);
  if (d) snap.deen = d;
  const rawErrors = (s as Record<string, unknown>).errors;
  if (typeof rawErrors === "object" && rawErrors !== null) {
    const errors: NonNullable<AslSnapshot["errors"]> = {};
    for (const k of ["zai", "opencode", "deen", "money", "stencil"] as const) {
      const v = str((rawErrors as Record<string, unknown>)[k]);
      if (v !== undefined) errors[k] = v;
    }
    if (Object.keys(errors).length > 0) snap.errors = errors;
  }
  const cfg = (s as Record<string, unknown>).config;
  if (typeof cfg === "object" && cfg !== null) {
    const minutes = num((cfg as Record<string, unknown>).escalateMinutes);
    if (minutes !== undefined && minutes > 0) snap.config = { escalateMinutes: minutes };
  }
  return snap;
}

export function readSnapshotFile(path: string): AslSnapshot | null {
  let raw: string;
  try {
    raw = readFileSync(path, "utf8");
  } catch {
    return null;
  }
  return parseSnapshot(raw);
}

export interface SnapshotReader {
  /** Re-check the file mtime; re-read + re-parse on change. Tolerate errors. */
  poll(): void;
  /** Last-good snapshot, or null (absent file / never parsed). */
  current(): AslSnapshot | null;
  /** Last-good rotate toggles from config.json; {} (all on) when absent. */
  rotate(): RotateConfig;
  path(): string;
}

export function createSnapshotReader(opts: { path?: string; configPath?: string } = {}): SnapshotReader {
  const path = opts.path ?? snapshotPath();
  const config = opts.configPath ?? configPath();
  let lastMtimeMs: number | null = null;
  let snap: AslSnapshot | null = null;
  let lastCfgMtimeMs: number | null = null;
  let rotate: RotateConfig = {};
  return {
    path: () => path,
    current: () => snap,
    rotate: () => rotate,
    poll: () => {
      // Same 30 s poll cadence covers config.json; absent file → {} (all on),
      // mtime-unchanged → skip, garbled parse → {} (fail-soft, never throw).
      // Polled first so toggles refresh even while the snapshot is absent.
      let cfgMtimeMs: number | null = null;
      try {
        cfgMtimeMs = statSync(config).mtimeMs;
      } catch {
        cfgMtimeMs = null;
      }
      if (cfgMtimeMs === null) {
        lastCfgMtimeMs = null;
        rotate = {};
      } else if (lastCfgMtimeMs === null || cfgMtimeMs !== lastCfgMtimeMs) {
        lastCfgMtimeMs = cfgMtimeMs;
        rotate = readRotateFile(config);
      }
      let mtimeMs: number;
      try {
        mtimeMs = statSync(path).mtimeMs;
      } catch {
        lastMtimeMs = null;
        snap = null; // absent file → ZERO rows by contract
        return;
      }
      if (lastMtimeMs !== null && mtimeMs === lastMtimeMs) return;
      lastMtimeMs = mtimeMs;
      const next = readSnapshotFile(path);
      if (next) snap = next; // unreadable/torn → keep last-good
    },
  };
}
