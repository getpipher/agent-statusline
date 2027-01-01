// src/render.ts — snapshot → ANSI rows. The LOOK is omp-statusline v0.8.12's,
// exactly: same glyphs, tones, separators, spacing. Ported from its
// src/index.ts renderers (infoLine/prayerLine/moneyLine/windowSeg/versionLine)
// against the Tern plugin's snapshot shape instead of live omp state.
//
// Row kinds, in order, each omitted when its data is absent — never placeholders:
//   1 info     󰥔 Thu 10:00 · 1 Jumādá al-ūlá 1448 (19 Nov 2026) · Jakarta [· stale Xm]
//   2 prayers  󰣎 Fajr 04:15 ✓ · … · Asr 15:07 (1h 20m) …   next green; escalateMinutes band → warning
//   3 money    󰄬 REPO $68.36 (1.3B) · DAY $26.50 (4.0M) · 7DAY · 30DAY
//   4 provider 󰚯 zai / GO / codex quota rows — ONE enabled provider with data
//              per render; advances one provider per render with ≥5 s between
//   5 versions 󰚦 omp 18.22.1 · asl 0.1.0 · tern 0.9.28             omitted when all unknown
//   6 drift     ⚠ pins drift: omp <found> ≠ <pin> … — VERSIONS.md §4   only on pin drift, first 60 s of session (non-rotating)
import { formatGregorian, formatReset, formatResetAbs, formatWeekday } from "./format.ts";
import type { AccentFn, SessionAccentInputs } from "./accent.ts";
import type { AslDeen, AslMoneyWindow, AslProvider, AslQuotaGroup, AslQuotaLimit, AslSnapshot, AslWindow } from "./read.ts";
import { OMP_PIN, TERN_PIN } from "./pins.ts";
import { pinDrift, installedAslVersion } from "./versions.ts";

// v0.3.0 token volumes per window — RECTOR's `(138.2M)` dim parens after each $.
// (Copied from omp-statusline src/index.ts fmtTokens.)
export function fmtTokens(t: number): string {
  if (t >= 1e9) return `${(t / 1e9).toFixed(1)}B`;
  if (t >= 1e6) return `${(t / 1e6).toFixed(1)}M`;
  if (t >= 1e3) return `${(t / 1e3).toFixed(1)}K`;
  return `${Math.round(t)}`;
}

// --- omp extension API (structural; no host import — copied from omp-statusline) ---
export interface SlTheme {
  // omp theme instance handed to widget factories (API probe-verified on
  // omp 19.7.0, 2026-12-16): fg(token, text) returns theme-colored ANSI —
  // success/warning/error/accent/dim/text…
  fg(token: string, text: string): string;
  // Theme-derived accent inputs (mirrors omp's Theme.sessionAccentInputs getter).
  // omp ≥ 19.2 dropped it from the widget facade (probe-verified 19.7.0 keys:
  // name/dark/depth/symbols/json, plus italics); index.ts falls back to
  // deriveAccentInputs (theme-inputs.ts), which reads `dark` off this same
  // facade. API-compatible with the 19.2.1 facade (7e23ace, 2026-11-28),
  // which this supersedes as the pin; no visual/pixel accent pass claimed.
  // The other surfaces this pin covers — ui.setWidget registration and the
  // sessionManager facade (getSessionName/getCwd) — are likewise compatible
  // on 19.7.0 (probe-verified 2026-12-16).
  // Note: fg("text") is truecolor on 19.7.0 (truecolor since 19.6.1; it was
  // uncolorized on 19.2.1),
  // so #cdd6f4 now enters the collision hues — a cosmetic accent shift is
  // possible, not a contract change.
  sessionAccentInputs?: SessionAccentInputs;
  // Surface mode flag carried by the live 19.7.0 widget facade; absent →
  // deriveAccentInputs degrades to undefined (dim accent).
  dark?: boolean;
}

// Heat bands (omp-statusline heat): quota windows tint accent → warning (≥70) → error (≥90).
export function heat(pct: number): string {
  if (pct >= 90) return "error";
  if (pct >= 70) return "warning";
  return "accent";
}

// Rotation toggle (shared contract with the Tern window half): undefined →
// on, false or "off" → off, anything else (true, "on", 1) → on. Booleans
// preferred; string forms exist only for config-file tolerance.
export type RotateToggle = boolean | string | undefined;

export function rotateOn(v: RotateToggle): boolean {
  return v !== false && v !== "off";
}

// Rotation state (module-level, one omp process renders one statusline). The
// visible provider advances ONE group per render, but only when ≥5 s passed
// since the last advance. A pure time bucket (floor(now/5000) % groups) is
// harmonically locked to omp's fixed 30 s widget re-render tick: 30 s steps a
// 3-group cycle by exactly 6 ≡ 0 (mod 3), so every render showed the same
// provider forever. Render-count-driven stepping cannot lock — a 30 s tick
// always advances exactly one group — while the ≥5 s floor keeps streaming
// chunk renders (sub-5 s apart) from flipping the provider frantically.
const ROTATE_MIN_MS = 5000;
let rotateSel: string | null = null;
let rotateAdvancedMs = 0;

/** Test hook: rotation state is process-wide module state. */
export function resetRotationState(): void {
  rotateSel = null;
  rotateAdvancedMs = 0;
}

function currentGroupIndex(now: number, keys: string[]): number {
  if (keys.length === 0) return 0;
  const existing = rotateSel !== null ? keys.indexOf(rotateSel) : -1;
  if (existing >= 0 && now <= rotateAdvancedMs) {
    // Unchanged snapshot ticks: preserve cursor, do not advance.
    return existing;
  }
  if (existing >= 0 && now - rotateAdvancedMs < ROTATE_MIN_MS) {
    return existing;
  }
  if (existing >= 0) {
    const next = keys[(existing + 1) % keys.length];
    rotateSel = next;
    rotateAdvancedMs = now;
    return keys.indexOf(next);
  }
  // Expired selection (removed / first render): replace immediately with first key.
  rotateSel = keys[0]!;
  rotateAdvancedMs = now;
  return 0;
}

export interface RotateConfig {
  zai?: RotateToggle;
  opencode?: RotateToggle;
  codex?: RotateToggle;
  stencil?: RotateToggle;
  byProvider?: Record<string, RotateToggle>;
}

// Pace gap, snapshot-carried: the host stores window × (usage% − elapsed%)/100
// as seconds. over = burning faster than the clock → warning; under → success.
// (omp-statusline paceText, fed paceOverSec instead of lengthMs + percentages.)
export function paceFromOverSec(paceOverSec: number): { text: string; token: string } {
  const gapMs = paceOverSec * 1000;
  const m = Math.round(Math.abs(gapMs) / 60_000);
  const d = Math.floor(m / 1440);
  const h = Math.floor((m % 1440) / 60);
  const mm = m % 60;
  const t = d > 0 ? `${d}d ${h}h` : h > 0 ? `${h}h ${mm}m` : `${mm}m`;
  return gapMs > 0 ? { text: `${t} over`, token: "warning" } : { text: `${t} under`, token: "success" };
}

function windowSeg(theme: SlTheme, w: AslWindow, now: number): string {
  const usage = w.usagePct > 100 ? "100%+" : `${Math.round(w.usagePct)}%`;
  const pace = paceFromOverSec(w.paceOverSec);
  const parts = [
    theme.fg(heat(w.usagePct), `${w.label} ${usage}/${Math.round(w.elapsedPct)}%`),
  ];
  if (w.usd !== undefined) {
    parts.push(theme.fg("dim", " · "), theme.fg("success", `$${w.usd.toFixed(2)}`));
    if (w.tokens !== undefined) parts.push(theme.fg("dim", ` ${fmtTokens(w.tokens)}`));
  }
  parts.push(
    theme.fg("dim", " ("),
    theme.fg(pace.token, pace.text),
    theme.fg("dim", " · "),
    theme.fg("dim", formatReset(w.resetMs, now)),
    theme.fg("dim", ` · ${formatResetAbs(w.resetMs, now)}`),
    theme.fg("dim", ")"),
  );
  return parts.join("");
}

function providerLines(theme: SlTheme, providerLabel: string, data: AslProvider, now: number, accent: AccentFn | null): string[] {
  // Option A: accent carries the row glyph + provider label only — segments
  // keep heat semantics. Windows empty/absent → no rows (contract: degraded =
  // shorter block, never placeholders).
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  return data.windows.map((w) => ` ${glyph("󰚯")} ${glyph(providerLabel)} ${windowSeg(theme, w, now)}`);
}

// Degraded (errored / stale) provider: ONE dim reason row instead of frozen
// percentages. The host bumps the global updatedMs on EVERY publish —
// including error publishes — so the info-row `stale Xm` chip can never fire
// for a dead poller; this row is the only UI signal that the provider is
// down. Prefers the host's recorded error, else ages the last-good fetch.
export function degradedLine(theme: SlTheme, providerLabel: string, data: AslProvider | undefined, err: string | null | undefined, now: number, accent: AccentFn | null): string {
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  const fetchedMs = data?.fetchedMs;
  const reason = err
    ? err
    : typeof fetchedMs === "number" && fetchedMs > 0 && fetchedMs <= now
      ? `stale ${Math.floor((now - fetchedMs) / 60_000)}m`
      : "no data";
  return ` ${glyph("󰚯")} ${glyph(providerLabel)} ${theme.fg("dim", reason)}`;
}

const STALE_AFTER_MS = 5 * 60_000;
// last good fetch is older than this renders NO percentage rows — frozen
// usage/elapsed/pace numbers presented as current are worse than no row.
// Missing / zero / future fetchedMs counts as stale: the host only stamps
// fetchedMs on a successful fetch, so anything else is never-current data.
const PROVIDER_MAX_AGE_MS = 6 * 60_000;

export function providerFresh(provider: AslProvider | undefined, now: number): boolean {
  const fetchedMs = provider?.fetchedMs;
  return (
    typeof fetchedMs === "number" &&
    fetchedMs > 0 &&
    fetchedMs <= now &&
    now - fetchedMs <= PROVIDER_MAX_AGE_MS
  );
}

// `updatedMs` older than 5 min → minutes count for the info-row chip; null = fresh.
export function staleMinutes(snap: AslSnapshot, now: number): number | null {
  const age = now - snap.updatedMs;
  return age > STALE_AFTER_MS ? Math.floor(age / 60_000) : null;
}

// Other feeds republish updatedMs even when the last-good prayer patch is unchanged.
function prayerDay(snap: AslSnapshot, now: number) {
  const deen = snap.deen;
  if (!deen) return null;
  const today = formatGregorian(now);
  const day = deen.computedAtMs !== undefined
    ? formatGregorian(deen.computedAtMs)
    : deen.gregorian;
  return { today, current: day !== undefined && day === today };
}

export function infoLine(
  theme: SlTheme, snap: AslSnapshot, sep: string, accent: AccentFn | null, now: number,
  day = prayerDay(snap, now),
): string {
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  const d = new Date(now);
  const clock = `${formatWeekday(now)} ${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
  const parts = [clock];
  const deen = snap.deen;
  if (day) parts.push(day.current && deen?.hijri ? `${deen.hijri} (${day.today})` : day.today);
  if (deen?.city) parts.push(deen.city);
  if (day && (!day.current || snap.errors?.deen)) parts.push("prayers stale");
  let out = ` ${glyph("󰥔")} ${parts.map((part) => theme.fg("dim", part)).join(sep)}`;
  const stale = staleMinutes(snap, now);
  if (stale !== null) out += `${sep}${theme.fg("dim", `stale ${stale}m`)}`;
  return out;
}

// Escalation band: when the next prayer is within escalateMinutes, its
// countdown cell tints warning instead of success. The snapshot's live config
// wins; the renderer-local default stays the fallback for direct callers.
const DEFAULT_ESCALATE_MINUTES = 30;

export function prayerLine(
  theme: SlTheme,
  deen: AslDeen,
  sep: string,
  accent: AccentFn | null,
  escalateMinutes: number = DEFAULT_ESCALATE_MINUTES,
  now: number = Date.now(),
  updatedMs: number = now,
): string {
  // Option A: accent on the 󰣎 glyph only — prayer names keep their state tokens
  // (past dim ✓, next success/warning, upcoming text).
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  // inSec was computed when the deen snapshot was taken (computedAtMs; the whole-snapshot
  // updatedMs is the fallback for older snapshots). Subtract the elapsed wall time or the
  // countdown freezes between deen fetches (seen live: 24m shown when 11m remained).
  const base = deen.computedAtMs ?? updatedMs;
  const elapsedSec = Math.max(0, now - base) / 1000;
  const cells = deen.prayers.map((p) => {
    if (deen.nextPrayer && p.name === deen.nextPrayer.name) {
      // Next wins over `past` (post-Isha the next prayer is tomorrow's Fajr,
      // which still carries past=true in the snapshot).
      const remaining = Math.max(0, deen.nextPrayer.inSec - elapsedSec);
      const m = Math.floor(remaining / 60);
      const cd = remaining > 0 && remaining < 60 ? `${Math.ceil(remaining)}s`
        : m < 60 ? `${m}m` : `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, "0")}m`;
      const token = m <= escalateMinutes ? "warning" : "success";
      return theme.fg(token, `${p.name} ${p.time} (${cd})`);
    }
    if (p.past) return theme.fg("dim", `${p.name} ${p.time} ✓`);
    return theme.fg("text", `${p.name} ${p.time}`);
  });
  return ` ${glyph("󰣎")} ${cells.join(sep)}`;
}

const MONEY_MAX_AGE_MS = 15 * 60_000;
const HOUR_MS = 3_600_000;

function moneyLine(theme: SlTheme, snap: AslSnapshot, sep: string, accent: AccentFn | null, now: number, repo?: string): string | null {
  // Option A: accent on the 󰄬 glyph + window labels; dollar values stay
  // success-green. omp labels the all-time window REPO (basename of its cwd) —
  // the snapshot's repoName is informational only, the label stays REPO. A
  // matching byRepo bucket (per-pane ledger) wins; invalid/missing buckets
  // degrade to the global window.
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  const err = snap.errors?.money;
  if (err) return ` ${glyph("󰄬")} ${theme.fg("dim", `money ${err}`)}`;
  const m = snap.money;
  if (!m) return null;
  const { asOfMs, dayEndsMs } = m;
  // Mirrors lib/money_view.luau. Neither KV mtime nor global updatedMs
  // says when this independent poller last completed a scan.
  if (asOfMs === undefined || !(asOfMs > 0 && asOfMs <= now)
      || dayEndsMs === undefined || !(dayEndsMs > asOfMs && Number.isFinite(dayEndsMs))) {
    return ` ${glyph("󰄬")} ${theme.fg("dim", "money updating")}`;
  }
  const age = now - asOfMs;
  if (age > MONEY_MAX_AGE_MS) {
    return ` ${glyph("󰄬")} ${theme.fg("dim", `money stale ${Math.floor(age / 60_000)}m`)}`;
  }
  const dayCurrent = now < dayEndsMs;
  const rollingCurrent = Math.floor(now / HOUR_MS) === Math.floor(asOfMs / HOUR_MS);
  const updating = (label: string) => `${glyph(label)} ${theme.fg("dim", "updating")}`;
  const seg = (label: string, w: AslMoneyWindow | undefined): string | null => {
    if (!w) return null;
    const parens = w.tokens !== undefined ? ` ${theme.fg("dim", `(${fmtTokens(w.tokens)})`)}` : "";
    return `${glyph(label)} ${theme.fg("success", `$${w.usd.toFixed(2)}`)}${parens}`;
  };
  const scoped = repo ? m.byRepo?.[repo] : undefined;
  const repoWindow = scoped && Number.isFinite(scoped.usd) && (scoped.tokens === undefined || Number.isFinite(scoped.tokens)) ? scoped : m.repo;
  const parts = [
    seg("REPO", repoWindow),
    dayCurrent ? seg("DAY", m.day) : updating("DAY"),
    rollingCurrent ? seg("7DAY", m.d7) : updating("7DAY"),
    rollingCurrent ? seg("30DAY", m.d30) : updating("30DAY"),
  ].filter((s) => s !== null);
  if (parts.length === 0) return null;
  return ` ${glyph("󰄬")} ${parts.join(sep)}`;
}

export interface VersionStamp {
  omp?: string | null;
  asl?: string | null;
  tern?: string | null;
}

// Segments whose version is unavailable are omitted — never rendered as a
// placeholder lie. Returns null when NO version is known (same contract as
// omp-statusline versionLine).
export function versionLine(theme: SlTheme, stamp: VersionStamp, accent: AccentFn | null, installedAsl?: string | null): string | null {
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  const parts: string[] = [];
  if (stamp.omp) parts.push(`${glyph("omp")} ${theme.fg("dim", stamp.omp)}`);
  if (stamp.asl) parts.push(`${glyph("asl")} ${theme.fg("dim", stamp.asl)}`);
  if (stamp.tern) parts.push(`${glyph("tern")} ${theme.fg("dim", stamp.tern)}`);
  // Restart hint (#72): the stamp is process-lifetime; only claim staleness when
  // BOTH the running and installed versions are known (unknown leg makes no
  // claim, mirroring driftLine).
  if (stamp.asl && installedAsl && installedAsl !== stamp.asl) {
    parts.push(theme.fg("dim", `(asl ${installedAsl} installed · restart to update)`));
  }
  if (parts.length === 0) return null;
  return ` ${glyph("󰚦")} ${parts.join(theme.fg("dim", " · "))}`;
}

// Pin-drift warning: ONE row adjacent to the versions line — deliberately
// OUTSIDE the rotating provider section, so it never rotates away. Derived
// purely from the (cached) stamp: unknown legs make no claim. Detection
// only — re-pinning stays gated behind the VERSIONS.md §4 audit.
// Visibility window: the row shows only while `env.driftVisible` holds
// (index.ts keeps a per-session anchor stamped at every bind and closes the
// window 60 s after session open), so a stale drift never nags forever.
export function driftLine(theme: SlTheme, stamp: VersionStamp): string | null {
  const drift = pinDrift(stamp);
  if (!drift) return null;
  const legs: string[] = [];
  if (drift.omp) legs.push(`omp ${drift.omp} ≠ ${OMP_PIN}`);
  if (drift.tern) legs.push(`tern ${drift.tern} ≠ ${TERN_PIN}`);
  return ` ${theme.fg("warning", `⚠ pins drift: ${legs.join(" · ")} — VERSIONS.md §4`)}`;
}

export interface RenderEnv {
  theme: SlTheme;
  now: number;
  // Per-provider rotation toggles (config.json rotZai/rotOpen/rotCodex).
  // Absent → all on, so direct callers and old call sites keep full rotation.
  rotate?: RotateConfig;
  stamp?: VersionStamp;
  // Restart-hint override: the INSTALLED asl version. Absent → read fresh from
  // package.json (60 s TTL); tests pin installed === running to keep rows stable.
  installedAsl?: string | null;
  accent?: AccentFn | null;
  escalateMinutes?: number;
  // Basename of the current omp pane's cwd — selects that repo's byRepo bucket.
  repo?: string;
  // Drift-row window gate (index.ts: true for the first 60 s after session
  // open). Absent → true, so direct callers and old call sites keep the row.
  driftVisible?: boolean;
}


const GROUP_LABEL: Record<string, string> = {
  zai: "zai", "opencode-go": "GO", "openai-codex": "codex", stencil: "stencil", "xai-oauth": "xai",
};

function groupLabel(g: AslQuotaGroup): string {
  const base = GROUP_LABEL[g.provider];
  if (!base) return g.name;
  // Preserve Task 3 ordinal suffix ("zai #2") from name when present.
  const suffix = g.name.slice(g.provider.length);
  return suffix.startsWith(" #") ? base + suffix : base;
}

function quotaEnabled(rot: RotateConfig, provider: string): boolean {
  const v = rot.byProvider?.[provider];
  if (v !== undefined) return rotateOn(v);
  const legacy: Record<string, RotateToggle> = { zai: rot.zai, "opencode-go": rot.opencode, "openai-codex": rot.codex, stencil: rot.stencil };
  if (legacy[provider] !== undefined) return rotateOn(legacy[provider]);
  return true;
}

function quotaAgeOk(g: AslQuotaGroup, now: number): boolean {
  if (g.fetchedAt <= 0) return false;
  return now - g.fetchedAt <= 360_000;
}

function limitVisible(l: AslQuotaLimit, now: number): boolean {
  return !(l.resetMs !== undefined && l.resetMs <= now);
}

function previousCalendarStartMs(resetMs: number): number {
  const d = new Date(resetMs);
  const day = d.getUTCDate();
  d.setUTCDate(0);
  d.setUTCDate(Math.min(day, d.getUTCDate()));
  return d.getTime();
}

function limitSeg(theme: SlTheme, l: AslQuotaLimit, now: number, provider?: string): string {
  const label = l.label; // aliased by Task 3; windowLabel is raw source text, never display
  const hasUsage = l.usagePct !== undefined;
  // Real interval: a duration+reset pair that can anchor a window start.
  // Spend (\$ / tokens) gates on this. stencil:30d is a rolling trailing-30d
  // media budget: resetMs − durationMs is a reset boundary, not a usage
  // epoch, so elapsed/pace must not derive from it — but spend still does.
  const hasRealInterval = l.durationMs !== undefined && l.durationMs > 0 && l.resetMs !== undefined
    && l.resetMs - l.durationMs <= now && now < l.resetMs;
  const hasInterval = l.id !== "stencil:30d" && hasRealInterval;
  // Display-only estimate for GO's monthly limit when no real duration is
  // supplied: same UTC day in the prior month, clamped to that month's length.
  // Never unlocks spend — spend stays gated on the real interval above.
  const isMonthlyEstimate = provider === "opencode-go"
    && (l.id === "monthly" || l.id === "opencode-go:monthly")
    && l.durationMs === undefined && hasUsage && l.resetMs !== undefined;
  const estimatedStartMs = isMonthlyEstimate ? previousCalendarStartMs(l.resetMs!) : undefined;
  const estimated = estimatedStartMs !== undefined && estimatedStartMs <= now && now < l.resetMs!;
  const effectiveDurationMs = hasInterval ? l.durationMs! : estimated ? l.resetMs! - estimatedStartMs! : undefined;
  const hasElapsed = effectiveDurationMs !== undefined && effectiveDurationMs > 0 && l.resetMs !== undefined
    && l.resetMs - effectiveDurationMs <= now && now < l.resetMs;
  const parts: string[] = [];
  let pace: { text: string; token: string } | null = null;
  if (hasUsage) {
    const usage = l.usagePct! > 100 ? "100%+" : `${Math.round(l.usagePct!)}%`;
    if (hasElapsed) {
      const elapsed = 100 * (now - (l.resetMs! - effectiveDurationMs!)) / effectiveDurationMs!;
      pace = paceFromOverSec(effectiveDurationMs! * (l.usagePct! - elapsed) / 100_000);
      if (estimated) pace = { text: `~${pace.text}`, token: "dim" };
      if (estimated) {
        parts.push(theme.fg(heat(l.usagePct!), `${label} ${usage}`), theme.fg("dim", `/~${Math.round(elapsed)}%`));
      } else {
        parts.push(theme.fg(heat(l.usagePct!), `${label} ${usage}/${Math.round(elapsed)}%`));
      }
    } else {
      parts.push(theme.fg(heat(l.usagePct!), `${label} ${usage}`));
    }
  } else {
    parts.push(theme.fg("dim", label));
  }
  if (hasUsage && hasRealInterval && l.usd !== undefined) {
    parts.push(theme.fg("dim", " · "), theme.fg("success", `$${l.usd.toFixed(2)}`));
    if (l.tokens !== undefined) parts.push(theme.fg("dim", ` ${fmtTokens(l.tokens)}`));
  }
  if (l.status !== undefined && l.status !== "ok") parts.push(theme.fg("dim", ` ${l.status}`));
  if (l.resetMs !== undefined) {
    parts.push(theme.fg("dim", " ("));
    if (pace) parts.push(theme.fg(pace.token, pace.text), theme.fg("dim", " · "));
    parts.push(theme.fg("dim", formatReset(l.resetMs, now)), theme.fg("dim", ` · ${formatResetAbs(l.resetMs, now)}`), theme.fg("dim", ")"));
  }
  return parts.join("");
}

function quotaGroupLines(theme: SlTheme, g: AslQuotaGroup, now: number, accent: AccentFn | null): string[] {
  if (g.availability === "ambiguous" || g.availability === "stale") return [];
  const glyph = accent ?? ((t: string) => theme.fg("dim", t));
  const label = groupLabel(g);
  const visible = g.limits.filter((l) => limitVisible(l, now));
  if (visible.length === 0) return [];
  return visible.map((l) => ` ${glyph("󰚯")} ${glyph(label)} ${limitSeg(theme, l, now, g.provider)}`);
}

export function renderRows(snap: AslSnapshot, env: RenderEnv): string[] {
  const { theme, now } = env;
  const sep = theme.fg("dim", " · ");
  const accent = env.accent ?? null;
  const escalateMinutes = snap.config?.escalateMinutes ?? env.escalateMinutes;
  const lines: string[] = [];
  const day = prayerDay(snap, now);
  lines.push(infoLine(theme, snap, sep, accent, now, day));
  if (day?.current && snap.deen?.prayers.length) {
    lines.push(prayerLine(theme, snap.deen, sep, accent, escalateMinutes, now, snap.updatedMs));
  }
  const money = moneyLine(theme, snap, sep, accent, now, env.repo);
  if (money) lines.push(money);
  // Provider quota rows rotate: fixed order zai → GO → codex → pass, every provider
  // gated on its own fetchedMs (6 min), not the global snapshot clock — a dead
  // poller can never freeze its last-good percentages in place as current.
  // A provider that is enabled but errored/stale (or has data but no fresh
  // fetch) contributes a ONE-LINE degraded group — `zai no key` /
  // `zai stale 12m` — instead of vanishing: the host bumps updatedMs on
  // error publishes too, so the global `stale Xm` chip would never fire.
  // Never-shown-when-absent: a provider with neither windows nor an error
  // and no fetch stamp contributes nothing (no placeholder lie).
  // The visible group advances one provider per render with ≥5 s between
  // advances (module state — see currentGroupIndex for why a time bucket
  // cannot work).
  const rot = env.rotate ?? {};
  if (snap.quota !== undefined) {
    const keys: string[] = [];
    const qgroups: string[][] = [];
    const seen = new Set<string>();
    for (const g of snap.quota.groups) {
      if (!quotaEnabled(rot, g.provider)) continue;
      if (!quotaAgeOk(g, now)) continue;
      const key = `${g.provider}\0${g.handle}`;
      if (seen.has(key)) continue;
      seen.add(key);
      const rows = quotaGroupLines(theme, g, now, accent);
      if (rows.length === 0) continue;
      keys.push(key);
      qgroups.push(rows);
    }
    if (snap.quota.revision === 2 && qgroups.length > 0) lines.push(...qgroups[currentGroupIndex(now, keys)]);
    // quota present: legacy providers never fall back.
  } else {
    const groups: string[][] = [];
    const keys: string[] = [];
  if (rotateOn(rot.zai)) {
    if (snap.zai && snap.zai.windows.length > 0 && providerFresh(snap.zai, now)) {
      groups.push(providerLines(theme, "zai", snap.zai, now, accent)); keys.push("zai");
    } else if (snap.errors?.zai || (snap.zai && snap.zai.windows.length > 0)) {
      groups.push([degradedLine(theme, "zai", snap.zai, snap.errors?.zai, now, accent)]); keys.push("zai");
    }
  }
  if (rotateOn(rot.opencode)) {
    // Display label "GO" matches the Tern widget naming; internal keys stay "opencode".
    if (snap.opencode && snap.opencode.windows.length > 0 && providerFresh(snap.opencode, now)) {
      groups.push(providerLines(theme, "GO", snap.opencode, now, accent)); keys.push("GO");
    } else if (snap.errors?.opencode || (snap.opencode && snap.opencode.windows.length > 0)) {
      groups.push([degradedLine(theme, "GO", snap.opencode, snap.errors?.opencode, now, accent)]); keys.push("GO");
    }
  }
  const codex = snap.codex;
  if (rotateOn(rot.codex)) {
    if (codex && codex.windows.length > 0 && providerFresh(codex, now)) {
      groups.push(providerLines(theme, "codex", codex, now, accent)); keys.push("codex");
    } else if (codex && codex.windows.length > 0) {
      groups.push([degradedLine(theme, "codex", codex, null, now, accent)]); keys.push("codex");
    }
  }
  const stencil = snap.stencil;
  if (rotateOn(rot.stencil)) {
    if (stencil && stencil.windows.length > 0 && providerFresh(stencil, now)) {
      groups.push(providerLines(theme, "stencil", stencil, now, accent)); keys.push("stencil");
    } else if (snap.errors?.stencil || (stencil && stencil.windows.length > 0)) {
      groups.push([degradedLine(theme, "stencil", stencil, snap.errors?.stencil, now, accent)]); keys.push("stencil");
    }
  }
    if (groups.length > 0) lines.push(...groups[currentGroupIndex(now, keys)]);
  }
  if (env.stamp) {
    const version = versionLine(theme, env.stamp, accent, env.installedAsl !== undefined ? env.installedAsl : installedAslVersion());
    if (version) lines.push(version);
    if (env.driftVisible !== false) {
      const drift = driftLine(theme, env.stamp);
      if (drift) lines.push(drift);
    }
  }
  return lines;
}
