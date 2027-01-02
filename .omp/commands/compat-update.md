---
description: Dual-host (omp + Tern) version compatibility pipeline for the agent-statusline repo — research target omp and Tern releases, re-pin, run typecheck + tests, live-proof both hosts in isolated tmux, version bump, branch + PR to main, signed annotated tag to publish via CI, verify npm propagation, omp plugin install + fresh-pane stamp, and tern plugin link to the exact tag archive. Use when bringing agent-statusline up to date with a new omp (oh-my-pi) or Tern release.
argument-hint: "<omp-version> <tern-version>"
---

# Compat Update (omp + Tern) — $ARGUMENTS

Bismillah! Running the full dual-host compatibility pipeline for agent-statusline.

Invocation (both versions required):
- Positional (primary): `/compat-update 19.8.12 1.0.3` — omp first, tern second.
- Named (also accepted): `/compat-update omp 19.8.12 tern 1.0.3`

**Scope**: This command operates on `~/local-dev/getpipher/agent-statusline/` (the plugin repo; this file lives in-repo at `.omp/commands/compat-update.md`). It covers BOTH hosts: the omp renderer (npm `@getpipher/agent-statusline`) and the Tern plugin half (`host.luau` / `window.luau` / `lib/*.luau`). Do not run it against `~/local-dev/getpipher/omp-statusline` (archived, omp-only).

**Compat surface** (what a new release can break):
- omp: the extension-context members used by `packages/omp-renderer/` (`ctx.ui.setWidget` / `belowEditor`, `session_start` / `session_switch`, `ctx.sessionManager.getSessionName` / `getCwd` / `onEntryAppended`), and the theme facade — the `theme` parameter passed to the `setWidget` factory (`(_tui, theme: SlTheme)`, `index.ts:109`; `theme.sessionAccentInputs` / `theme.fg` / `theme.dark`). The theme does NOT come from `ctx.theme`; a headless probe reads it via `ctx.ui.theme` instead.
- Tern: every `tern.*` API used by the plugin halves — `tern.kv.{get,set}`, `tern.json.{decode,encode,array,null}`, `tern.timer`, `tern.now`, `tern.fetch`, `tern.process.{run,spawn}`, `tern.fs.{read,write,exists}`, `tern.log.warn`, `tern.getenv`, `tern.plugin.{data,dir}`, `tern.pane.list`, `tern.block.define`, `tern.chrome.{status,widget,refresh}`, `tern.command`, `tern.on`, `tern.ui`, `cx.agents:list`, `cx.session:{focused,pane,panes}`.

**Pin surfaces** (keep in lockstep; enforced by `test/pins.test.ts` and `scripts/check-pins.sh`):
- `packages/omp-renderer/src/pins.ts` (`OMP_PIN` / `TERN_PIN`)
- `VERSIONS.md` §2 machine block (`omp_pin=` / `tern_pin=`)
- Version surfaces (lockstep, ONE commit): `packages/omp-renderer/package.json:3`, `plugin.toml:4`, `host.luau:145` (`PLUGIN_VERSION`). The `release.yml` tag guard fails if the tag != any surface.

---

## Phase 1: Audit

### Step 1: Parse Arguments

Parse `$ARGUMENTS` into the omp and tern targets:

- Positional form: first token = omp target, second token = tern target; both required.
- Named form: `omp <semver> tern <semver>` in either order, also accepted.
- Empty `$ARGUMENTS` → ask for BOTH the omp and tern target versions, then stop (do not proceed with one host only).
- Validate BOTH values: each must match numeric semver `X.Y.Z`, no `v` prefix. Either invalid, missing, or extra arguments → stop and ask (name which one failed).
- A host named with the same version as its current pin is a no-op for that host; say so and continue with the other host only.
- With both versions given (the standard case), both hosts are in scope: run the omp span audit (Step 3) AND the tern span audit (Step 4), and re-pin both.

### Step 2: Step 0 — Baseline Pin Check

Run `scripts/check-pins.sh` **with the probe** (no `--no-probe`):

```bash
bash scripts/check-pins.sh
```

- PASS → proceed.
- DRIFT → re-audit before anything else: do not re-pin on top of drift. Diagnose which surface drifted, fix the drift (or roll the audit back), re-run until PASS, then proceed.

### Step 3: Research the omp Span (skip only if the omp target equals the current OMP_PIN — a no-op)

Enumerate EVERY omp release between the current `OMP_PIN` and the target — a compat run must clear the whole span, not just the target tag; a breaking change in an intermediate release is still breaking:

```bash
gh api repos/can1357/oh-my-pi/releases --jq '.[].tag_name'
```

For each release in the span:
1. Fetch its GitHub release body and scan for API / widget / session / theme changes touching the compat surface.
2. Census the binary-embedded `## [X.Y.Z]` changelog via the content-resolved binary (PATH candidates first, then `$HOME/Library/Application Support/Tern/omp/versions/$TARGET`). Trap: use `grep -c`, NOT `-q` — under `pipefail`, `-q` closes the pipe early and SIGPIPE kills the census; likewise use `while read` for paths containing spaces.
3. Binary census vs the current pin binary (`strings | grep -c` for each used symbol): `setWidget`, `belowEditor`, `session_start`, `session_switch`, `getSessionName`, `getCwd`, `onEntryAppended`. Record counts for both versions (reference: 19.8.9 → 19.8.10 was 19/19, 7/7, 10/10, 9/9, 41/41, 5/5, 198/200 churn). Any drop to zero, or a renamed/removed symbol, is a hard stop — fix the renderer before proceeding.

Theme facade probe (against the target binary, `-e` probe extension, `--mode rpc --no-ui`, isolated `--profile` / `--session-dir`): read the facade via `ctx.ui.theme` (the production accessor is the `setWidget` factory's `theme` argument, `index.ts:109` — not `ctx.theme`) and confirm keys `[name,dark,depth,italics,symbols,json]`; `fg("text")` returns uncolorized; `fg("info")` throws Unknown theme color; `Object.keys(sessionManager)` = `[onEntryAppended]` and `getSessionName` / `getCwd` are prototype-non-enumerable. Any deviation from the known-good shape = stop and investigate.

Widget-lifetime probe: `/new`, `/resume`, and session switch must re-render the widget (no stale/missing widget, no dup). kv landing test: toggle Rotate Subs (restore afterwards) — **never test with keys**; confirm the landing actually persists.

### Step 4: Research the Tern Span (skip only if the tern target equals the current TERN_PIN — a no-op)

Enumerate every release between the current `TERN_PIN` and the target:

```bash
gh api repos/stencil-hq/tern/releases
```

For the target:
1. `tern --version` — record the version AND commit hash.
2. Back up `tern.d.luau`, then regenerate: `tern plugin types .`
3. Diff: sha256 / bytes / line count before vs after; `git diff --numstat`. Inspect **all removed lines** — must be comments/widenings only; any removed code declaration is a hard stop. Confirm every used API (list in Compat surface above) still present in the regenerated defs.
4. Widget-lifetime / kv landing probes as in Step 3, run against the new Tern.

### Step 5: Baseline Gates

Run on the unmodified tree before any edit, with no filtering pipes:

```bash
pnpm -C packages/omp-renderer typecheck
pnpm -C packages/omp-renderer test:run
```

Both must pass (currently 63 tests, `node:test` spec reporter). Any baseline failure is a hard stop — do not re-pin over a red baseline.

### Step 6: Compat Report

Produce the report (template below) with **separate omp and Tern verdicts**. If either host fails, stop: do not re-pin, do not bump, do not ship.

---

## Phase 2: Re-pin & Bump

### Step 7: Re-pin

- Update `packages/omp-renderer/src/pins.ts` (`OMP_PIN` / `TERN_PIN`) for the host(s) in scope only.
- Update the `VERSIONS.md` §2 machine block (`omp_pin=` / `tern_pin=`) to match.
- If a Tern defs regen produced changes, commit the regenerated `tern.d.luau` in this same phase.
- **Pin test stamps**: when pins move, update the hard-coded stamp values in `packages/omp-renderer/test/render.test.ts` (e.g. the `stamp: { omp: "19.8.10", tern: "1.0.2" }` fixtures) to the new pins, or the drift-row assertions go red.
- Append §3 verdict rows in the style of the `19.8.6 → 19.8.9` row: one per host, with span-audit evidence, census counts, and defs hash/byte counts where applicable.
- Update the §1 status header (current release matrix / status line).

### Step 8: Lockstep Bump Decision

- **Both hosts moved, or any version surface changes** → lockstep bump, all three surfaces in ONE commit: `packages/omp-renderer/package.json:3`, `plugin.toml:4`, `host.luau:145` `PLUGIN_VERSION`. Then Phase 3 (branch → PR → signed annotated tag → publish).
- **Only ONE host moved and no lockstep surfaces change** → re-pin-only per the §3 precedent: pins + §3 rows + defs regen only, no version bump, no tag, no publish. State this choice explicitly in the compat report and stop after re-running the gates.
- When in doubt, prefer the lockstep path: a re-pin that also bumps is always publishable; a bumped version without a tag is not.

Re-run after the edit: `bash scripts/check-pins.sh` (with probe), `pnpm -C packages/omp-renderer typecheck`, `pnpm -C packages/omp-renderer test:run`.

---

## Phase 3: Ship

### Step 9: Branch → PR → Merge

- Branch from `origin/main`: `chore/repin-omp-<X>-tern-<Y>` (omit a host's segment if it did not move).
- Open a PR against `main`. Wait for CI green.
- Merge as a **merge commit only**: `gh pr merge --merge --delete-branch`. No squash, no rebase.

### Step 10: Signed Annotated Tag

Tag the merged commit. Trap: bare `git tag` fails (repo `tag.gpgSign=true`) — annotated only:

```bash
git tag -a vNEW -m "..."
```

The `release.yml` tag guard fails the run if the tag != any version surface.

### Step 11: Release & npm Verification

Watch the release run to completion. Then poll npm propagation with `--prefer-online` (no query-string cache-busters — registry Fastly ignores them and serves a stale cached packument):

```bash
npm view @getpipher/agent-statusline@NEW --prefer-online
curl -sI https://registry.npmjs.org/@getpipher/agent-statusline/-/agent-statusline-NEW.tgz
```

Poll on a ~45 s cadence until `npm view` shows `NEW` and the tarball returns HTTP 200. Do not declare success on a single 404 — propagation can lag ~12 minutes.

### Step 12: omp Install & Fresh-Pane Stamp

```bash
omp plugin install @getpipher/agent-statusline@NEW --force
omp plugin doctor
```

Doctor must show the new version ✔. Then live-proof legs (below): baseline leg proves the fresh pane shows `omp <pin> · asl vNEW` and the stamp persists.

### Step 13: Tern Link to the Exact Tag Archive

Link the exact signed-tag archive (never the live worktree — later receipt edits would desync it):

```bash
git archive --format=tar vNEW | tar -x -C ~/local-dev/getpipher/agent-statusline-vNEW
tern plugin link ~/local-dev/getpipher/agent-statusline-vNEW
```

Verify `tern plugin list` shows the plugin Ready and the archive's pins match the tag. Running Tern sessions need `/restart` to pick up the link.

---

## Live-Proof Legs (isolated tmux only)

Traps: always `-f /dev/null` with an isolated socket (`-L <unique-sock>`, fresh `--session-dir`, `capture-pane -p -S -300`, poll ~3 s, first paint ~6–9 s). **Never kill the default socket** — that kills the user's live omp panes. The `TERM_PROGRAM=tern` + `TERM_PROGRAM_VERSION` env must go **inside the pane command**, not as a tmux prefix — `TERM_PROGRAM_VERSION` alone does not render the tern segment (0.2.44 close-out: probe with only `TERM_PROGRAM_VERSION` showed `omp … · asl …` but no `· tern <pin>`; adding `TERM_PROGRAM=tern` fixed it).

Legs:
1. **Baseline** — no Tern env: stamp shows `omp <pin> · asl vNEW`; drift count 0.
2. **Mismatch** — `TERM_PROGRAM=tern TERM_PROGRAM_VERSION=<wrong>` inside the pane command: versions row shows `tern <wrong>` plus the exact `⚠ pins drift: tern <wrong> ≠ <pin> — VERSIONS.md §4`; the drift row expires by ~75–90 s (60 s window anchored at `session_start`, dropped on next 30 s tick) while the stamp persists.
3. **At-pin** — `TERM_PROGRAM=tern TERM_PROGRAM_VERSION=<pin>` inside the pane command: versions row shows `tern <pin>`; `grep -c "pins drift"` = 0 after ≥75 s.

All three legs must pass before the final report.

---

## Compat Report Template

```
====================================================
COMPAT REPORT — agent-statusline
omp:  <current> → <target>
tern: <current> → <target>
====================================================
omp verdict:   COMPATIBLE / INCOMPATIBLE — <span evidence, census counts, probe results>
tern verdict: COMPATIBLE / INCOMPATIBLE — <release evidence, defs hash/bytes, removed-line audit, used-API check>
gates:        check-pins.sh PASS | typecheck PASS | test:run PASS (<n> tests)
decision:     LOCKSTEP BUMP (both hosts / surfaces changed) | RE-PIN-ONLY (§3 precedent, one host, no surface change)
====================================================
```

## Final Report

```
====================================================
Target:       omp <X> / tern <Y>
Baseline:     check-pins PASS, typecheck PASS, test:run PASS (<n> tests)
Re-pin:       pins.ts + VERSIONS.md §2 + §3 rows (+ tern.d.luau regen if any)
Bump:         lockstep v<NEW> (package.json / plugin.toml / host.luau) | re-pin-only, no tag
Ship:         branch chore/repin-... → PR #<n> merged (--merge) → signed annotated tag v<NEW>
Release:      npm view @<NEW> --prefer-online OK, tarball HTTP 200
omp:          install --force OK, doctor ✔ <NEW>, fresh-pane stamp verified
Tern:         plugin link → agent-statusline-v<NEW> archive, Ready, pins match
Live proof:   baseline PASS | mismatch PASS | at-pin PASS
====================================================
```

Alhamdulillah!
