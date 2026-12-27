// agent-statusline — omp in-pane renderer (npm @getpipher/agent-statusline).
// The Tern plugin does ALL data work and writes one snapshot file; this
// extension is a zero-logic consumer: read a JSON file, render the classic
// six-row block below the composer in omp-statusline v0.8.12's exact grammar.
//
//   󰥔 info · 󰣎 prayers · 󰄬 money · 󰚯 zai/GO windows · 󰚦 versions
//
// Staleness: updatedMs older than 5 min appends a dim `· stale Xm` chip to the
// info row. Snapshot file absent → ZERO rows (no error output). Provider quota
// rows advance one provider per render with ≥5 s between advances —
// render-count-driven, since a time bucket locks to omp's fixed 30 s widget
// tick (toggles from config.json rotZai/rotOpen/rotCodex via the same reader).
import { createSnapshotReader } from "./read.ts";
import { basename } from "node:path";
import { renderRows, type SlTheme, type VersionStamp } from "./render.ts";
import { resolveAccent, type AccentFn } from "./accent.ts";
import { deriveAccentInputs } from "./theme-inputs.ts";
import { aslVersion, ompVersion, ternVersion } from "./versions.ts";

// --- omp extension API (structural; no host import — copied from omp-statusline v0.8.12) ---
interface SlWidgetComponent {
  render(options?: unknown): string[];
}
interface SlUi {
  setWidget(
    name: string,
    factory: (tui: unknown, theme: SlTheme) => SlWidgetComponent,
    options?: { placement?: "aboveEditor" | "belowEditor" },
  ): void;
  notify(message: string, type?: "info" | "warning" | "error"): void;
}
interface SlCtx {
  ui: SlUi;
  // omp-native model facade — no longer feeds a render gate (quota rows
  // rotate across providers instead), but kept as inert omp wiring per the
  // extension contract; do not specialize on it.
  models?: { current(): SlModel | null };
  // omp-native session facade — the session NAME feeds the accent hash, and
  // getCwd() is the session's cwd (the process cwd is only the fallback).
  // Optional: unnamed sessions render tokens-only (accent degrades, nothing crashes).
  sessionManager?: { getSessionName?(): string | undefined; getCwd?(): string };
  // Managed timers (omp ExtensionContext): throw/rejection routes through the
  // extension error channel instead of uncaughtException session teardown;
  // unref'd + auto-cleared on session_shutdown. Optional → raw unref'd global
  // timer is the fallback on hosts without them.
  setInterval?(fn: () => void, ms: number): unknown;
  clearTimer?(timer: unknown): void;
}
interface SlModel {
  provider?: string;
}
interface SlApi {
  // "model_select" is part of the omp contract (the old provider gate
  // re-rendered on it); it no longer has render effect but hosts may fire it.
  on(event: "session_start" | "session_switch" | "model_select", handler: (event: unknown, ctx: SlCtx) => void): void;
}

export function currentRepoName(ctx: Pick<SlCtx, "sessionManager"> | null, fallbackCwd: string): string {
  return basename(ctx?.sessionManager?.getCwd?.() ?? fallbackCwd);
}

const WIDGET_NAME = "asl";
const POLL_MS = 30_000;
// Pin-drift visibility window (RECTOR order 2026-12-17): the ⚠ pins drift row
// shows only during the first 60 s after session open, then disappears —
// resetting on every session open (/new, /resume and repeat session_start all
// rebind, so all reset it).
const DRIFT_VISIBLE_MS = 60_000;

export default function agentStatusline(pi: SlApi): void {
  const reader = createSnapshotReader();
  let ctx: SlCtx | null = null;
  let started = false;
  // Timer bookkeeping: exactly one tick timer at a time. armTimer clears the
  // previous handle (via the ctx that created it) before arming a new one, so
  // session_switch re-arming never doubles timers. `timerArmed` is separate
  // from the handle because a managed host may return an opaque/falsy handle.
  let timerArmed = false;
  let timerHandle: unknown = null;
  let timerClear: ((handle: unknown) => void) | null = null;
  // Clock-line stamp: asl resolves synchronously (package.json next to the
  // source) and tern synchronously from the environment (TERM_PROGRAM/
  // TERM_PROGRAM_VERSION, fixed before omp launches); omp resolves async (one
  // `--version` spawn of the RUNNING binary) and re-renders.
  let stamp: VersionStamp = { omp: null, asl: aslVersion(), tern: ternVersion() };
  // Drift-row anchor: stamped at every bindSession (session_start incl.
  // repeats + session_switch), so each session open restarts the 60 s window.
  // Cutoff is tick-granular: the row vanishes at the first statusline render
  // after the window closes (the existing 30 s tick covers it; no extra timer).
  let driftAnchor = 0;

  function widgetLines(theme: SlTheme): string[] {
    const snap = reader.current();
    if (!snap) return []; // absent/unreadable snapshot → zero rows, no error output
    // Option A accent, resolved fresh per render (omp re-hands the theme on
    // factory calls, so /theme switches re-dress on the next tick). Session
    // renames re-roll the hue at the next tick — no rename event.
    const accent: AccentFn | null = resolveAccent(true, ctx?.sessionManager?.getSessionName?.(), theme.sessionAccentInputs ?? deriveAccentInputs(theme));
    const now = Date.now();
    const driftVisible = now - driftAnchor < DRIFT_VISIBLE_MS;
    return renderRows(snap, { theme, now, rotate: reader.rotate(), stamp, accent, repo: currentRepoName(ctx, process.cwd()), driftVisible });
  }

  function renderWidget(): void {
    if (!ctx) return;
    try {
      ctx.ui.setWidget(
        WIDGET_NAME,
        (_tui: unknown, theme: SlTheme) => ({ render: () => widgetLines(theme) }),
        { placement: "belowEditor" },
      );
    } catch {
      // Widget surface unavailable → no fallback surface by contract (the
      // six-row block is the only surface; absent snapshot already means zero rows).
    }
  }

  function disarmTimer(): void {
    if (!timerArmed) return;
    timerArmed = false;
    const handle = timerHandle;
    const clear = timerClear;
    timerHandle = null;
    timerClear = null;
    try {
      clear?.(handle);
    } catch {
      // Clearing a host timer after a switch/shutdown may already be a no-op
      // host-side; there is no recovery path and the new timer (if any) is
      // armed independently below.
    }
  }

  function armTimer(slCtx: SlCtx): void {
    disarmTimer(); // idempotent: re-arming replaces, never doubles
    // Countdowns (prayer + quota resets) move without new data; the same tick
    // polls the snapshot file's mtime for host-side updates (30 s cadence).
    // The tick closes over module state (`reader`, `ctx`, `stamp`) by
    // reference — not the originating session's ctx — so a tick from any
    // session renders through the CURRENT ctx/widget. Re-arming on switch
    // therefore only re-binds the timer to the new session's timer surface
    // (managed timers may not survive a session switch host-side); it is
    // not needed for closure freshness.
    const tick = (): void => {
      reader.poll();
      renderWidget();
    };
    if (typeof slCtx.setInterval === "function" && typeof slCtx.clearTimer === "function") {
      timerHandle = slCtx.setInterval(tick, POLL_MS);
      timerClear = (handle: unknown) => slCtx.clearTimer?.(handle);
    } else {
      const t = setInterval(tick, POLL_MS);
      t.unref?.();
      timerHandle = t;
      timerClear = () => clearInterval(t);
    }
    timerArmed = true;
  }

  function start(slCtx: SlCtx): void {
    started = true;
    reader.poll();
    renderWidget(); // first paint NOW — the reader is sync; the tick only refreshes countdowns
    void ompVersion().then((omp) => {
      if (omp && omp !== stamp.omp) {
        stamp = { ...stamp, omp };
        renderWidget(); // tick would cover it; render immediately so the stamp never flickers in late
      }
    });
    armTimer(slCtx);
  }

  // Session binding (omp 19.7.0, verified 2026-12-16): extensions.md
  // (~1179) — /new, /resume and ctx.newSession/ctx.switchSession REMOVE
  // widgets; re-register in a session_switch handler. Binary census of the
  // shipped 19.7.0 bundle agrees (identical counts to 19.6.1, 2026-12-16):
  // `type: "session_start"` is emitted only
  // at runner initialization (TUI/RPC/SDK init sites); AgentSession
  // newSession clears hook widgets (#Ga/#V transaction →
  // hud.widgets.clear()) and then emits session_switch reason:"new",
  // switchSession clears then emits reason:"resume" (commit after), and
  // fork emits reason:"fork" WITHOUT clearing (widgets kept, per docs).
  // /clear (resetSessionContext) emits session_clear only and keeps
  // widgets. So on 19.7.0 a clearing switch never arrives as a bare
  // repeat session_start — but late binding delivers the stored
  // session_start whenever an extension binds (Runner.emit), a path the
  // emit census cannot cover for repeat delivery, and future omp may
  // re-init runners. Routing repeat session_start through the same
  // idempotent path as session_switch costs nothing and closes that
  // residual: setWidget same-name replaces in place and armTimer disarms
  // the old handle first, so a same-session double-start still leaves
  // exactly one widget and one timer. ctx is rebound first because
  // renderWidget/widgetLines read the module-level `ctx` dynamically
  // (new session's ui/sessionManager/theme). The version stamp is
  // process-lifetime (same running binary), so rebinding does not
  // re-resolve it — only first start() does.
  function bindSession(slCtx: SlCtx): void {
    ctx = slCtx;
    driftAnchor = Date.now(); // every open (start, repeat start, switch) restarts the drift window
    if (!started) {
      start(slCtx);
      return;
    }
    reader.poll();
    renderWidget();
    armTimer(slCtx);
  }

  pi.on("session_start", (_event: unknown, slCtx: SlCtx) => bindSession(slCtx));
  pi.on("session_switch", (_event: unknown, slCtx: SlCtx) => bindSession(slCtx));

  // Provider gate is gone (rotation is time-derived), but the event stays part
  // of the extension contract — keep the re-render listener so the wiring is
  // unchanged for hosts that fire it.
  pi.on("model_select", () => renderWidget());
}
