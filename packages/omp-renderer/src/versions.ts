// src/versions.ts — version-row stamp sources, copied from omp-statusline
// v0.8.12 (src/versions.ts; slVersion → aslVersion). The RUNNING omp, INSTALLED
// renderer stamp, and HOSTING tern terminal legs are resolved once per process
// and cached; installedAslVersion() re-reads on a short TTL because an upgrade
// replaces package.json mid-session.
import { readFileSync } from "node:fs";
import { execFile } from "node:child_process";
import { promisify } from "node:util";

import { OMP_PIN, TERN_PIN } from "./pins.ts";

// Pin drift: a leg drifts iff its found version is present and != its pin.
// Unknown (absent/unparseable) → NO drift claim for that leg (never false-alarm).
// Returns null when no leg drifts.
export interface PinDrift {
  omp?: string;
  tern?: string;
}

export function pinDrift(stamp: { omp?: string | null; tern?: string | null }): PinDrift | null {
  const drift: PinDrift = {};
  if (stamp.omp && stamp.omp !== OMP_PIN) drift.omp = stamp.omp;
  if (stamp.tern && stamp.tern !== TERN_PIN) drift.tern = stamp.tern;
  return drift.omp || drift.tern ? drift : null;
}

const execFileP = promisify(execFile);

const SEMVER_RE = /\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?/;

// Pure extraction: "18.3.4\n" → "18.3.4"; "omp version 18.3.4 (bun)" → "18.3.4";
// anything without a bare x.y.z token → null.
export function extractSemver(text: string): string | null {
  return SEMVER_RE.exec(text.trim())?.[0] ?? null;
}

// Guard over `--version` output: omp prints "omp/18.4.8" (legacy: "omp version …").
// A bare "22.11.0" — what `node --version`/`bun --version` print when execPath
// points at a plain runtime instead of omp (source/dev runs) — must NOT become
// the omp stamp, so anything without the omp prefix is rejected.
export function parseOmpVersionOutput(text: string): string | null {
  const t = text.trim();
  return /^omp[/ ]/.test(t) ? extractSemver(t) : null;
}

// Spawn THE RUNNING BINARY: process.execPath is whatever binary actually launched
// omp, so the answer is install-agnostic and stays correct for sessions resumed
// across an upgrade. Spawn failure → null: the stamp segment is omitted upstream,
// never rendered as a placeholder lie.
export async function spawnOmpVersion(bin: string): Promise<string | null> {
  try {
    const { stdout } = await execFileP(bin, ["--version"], { timeout: 5_000 });
    return parseOmpVersionOutput(stdout);
  } catch {
    return null;
  }
}

let ompCache: Promise<string | null> | undefined;

// Running-binary spawn, cached process-long so it fires at most once per process.
export function ompVersion(bin: string = process.execPath): Promise<string | null> {
  ompCache ??= spawnOmpVersion(bin);
  return ompCache;
}

// Tern (stencil.so terminal) sets TERM_PROGRAM=tern + TERM_PROGRAM_VERSION for the
// sessions it hosts — a synchronous, install-agnostic source needing no spawn.
// Strict, case-sensitive gate: a lookalike ("Tern") or any other terminal
// (Ghostty, tmux — even with a version set) must not borrow the segment, and
// TERN_* side-channel vars don't count. Unknown version → null: the segment is
// omitted upstream, never rendered as a placeholder lie.
export function ternVersionSource(env: NodeJS.ProcessEnv): string | null {
  if (env.TERM_PROGRAM !== "tern") return null;
  return extractSemver(env.TERM_PROGRAM_VERSION ?? "");
}

let ternCache: string | null | undefined;

// Env read, cached process-long: Tern's version cannot change while the process
// lives. The explicit undefined check caches null misses too — `??=` would
// re-run the gate on every call in the common non-Tern case.
export function ternVersion(env: NodeJS.ProcessEnv = process.env): string | null {
  if (ternCache !== undefined) return ternCache;
  ternCache = ternVersionSource(env);
  return ternCache;
}

// This package's own package.json, resolved relative to this module — works both
// in the repo and under ~/.omp/plugins/node_modules/@getpipher/agent-statusline/.
function readPkgVersion(): string | null {
  try {
    const pkg = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")) as { version?: unknown };
    return typeof pkg.version === "string" && pkg.version.length > 0 ? pkg.version : null;
  } catch {
    return null;
  }
}

let aslCache: string | null | undefined;

export function aslVersion(): string | null {
  if (aslCache !== undefined) return aslCache;
  aslCache = readPkgVersion();
  return aslCache;
}

// FRESH installed version for the restart hint: unlike aslVersion (cached for
// the process lifetime — the stamp is the startup copy), an upgrade REPLACES
// package.json on disk mid-session, so this re-reads each call behind a short
// 60 s TTL cache. Never throws: unparseable/missing → null (unknown leg makes
// no claim).
const INSTALLED_TTL_MS = 60_000;
let installedCache: string | null | undefined;
let installedReadAtMs = 0;

export function installedAslVersion(): string | null {
  const now = Date.now();
  if (installedCache !== undefined && now - installedReadAtMs < INSTALLED_TTL_MS) return installedCache;
  installedCache = readPkgVersion();
  installedReadAtMs = now;
  return installedCache;
}
