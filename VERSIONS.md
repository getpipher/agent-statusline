# VERSIONS — footprint & host-pin ledger

Durable ledger for diffing future omp/Tern upgrades against last-pinned state.
Baseline: 2026-12-15 drift audit at HEAD `v0.2.9` (`e253a16`, 2026-12-13).
Dates are local (+0700) unless noted. No secret values belong in this file.

## 1. Current release matrix

| Surface | Version | Source of truth | How it ships |
|---|---|---|---|
| omp renderer (`asl` in omp pane) | **0.2.46** | `packages/omp-renderer/package.json:3` | npm `@getpipher/agent-statusline`, tag-gated: `.github/workflows/release.yml` tag guard asserts tag == renderer == `plugin.toml` == `host.luau` `PLUGIN_VERSION` (lockstep, 2026-12-15) |
| Tern plugin (`asl` in Tern panel) | **0.2.46** | `plugin.toml:4` + `host.luau` (`PLUGIN_VERSION`) | Frozen tagged snapshot — `scripts/deploy-tern.sh` cuts `agent-statusline-<ver>` from the `v<ver>` tag; **not** in the npm tarball |
| Repo root package | 0.1.0 (dead) | `package.json` (`"private"`) | Never published; ignore |



**Status 2026-12-27: 0.2.36 RELEASED — first OIDC trusted-publishing publish (provenance-signed); `repository` field added to `packages/omp-renderer/package.json` (`5c13f89`, fixes E422 provenance validation on first tag attempt `52124008057`); lockstep bump only, no re-pin; pins stay omp 19.8.14 / Tern 1.0.5. Release run 52124249117 passed on the tagged commit (tag guard ✓, Publish ✓); npm 0.2.36 resolved with `dist.attestations` provenance present.**

**Status 2026-12-27: 0.2.37 RELEASED — hide-`ok` quota status fix (PR #59, `d4af662`) rides this tag; lockstep bump only, no re-pin; pins stay omp 19.8.14 / Tern 1.0.5. Release run 52132960482 passed on the tagged commit (tag guard ✓, pins freshness ✓, Publish ✓); npm 0.2.37 resolved with `dist.attestations` provenance present.**

**Status 2026-12-27: 0.2.38 RELEASED — hide-`degraded` fix (PR #60, merge `d3eff7a`) rides this tag; lockstep bump only, no re-pin; pins stay omp 19.8.14 / Tern 1.0.5. Release run 52135880036 passed on the tagged commit (tag guard ✓, pins freshness ✓, Publish ✓); npm 0.2.38 resolved with `dist.attestations` provenance present.**

**Status 2027-01-02: 0.2.46 RELEASED — signed annotated tag `v0.2.46` (tag object `7a6b6aaf4e84d6c3ab1ee655a50c5bc91fef03e3`) on merge `de14f8bc7a475e10225a8029f1dd1c8249fdbc08` (PR #81); lockstep bump only, no re-pin; pins stay omp 19.9.2 / Tern 1.0.8. Carries the 30D MEDIA fix (commit `d82a373`): `stencil:30d` aliases to `30D MEDIA` (upstream media pool, `scope.tier: "media"` — percent pool, not a generic 30-day token window) and pace/elapsed projection is suppressed for the media row only (`M.view` + TS `limitSeg`); spend kept (trailing-30-day interval spend via `money_intervals`, unchanged). Row-level contract pinned in `test/quota-view.test.luau` and `packages/omp-renderer/test/render.test.ts`. Release run 53278351646 passed (tag guard ✓, pins freshness ✓, Publish ✓); npm `@getpipher/agent-statusline@0.2.46` resolved (~4 min lag) with `dist.attestations` SLSA provenance, tarball HTTP 200. `omp plugin install @getpipher/agent-statusline@0.2.46 --force` + doctor 4 ok / 0 warnings / 0 errors, installed src byte-identical to tag; stamp legs baseline/mismatch/at-pin pass (baseline `omp 19.9.2 · asl 0.2.46 · tern 1.0.8`, drift 0; mismatch row expired ~82 s); `deploy-tern.sh 0.2.46` reloaded (banner 0.2.46, snapshot byte-identical to tag, `tern plugin list` Ready), `check-pins.sh` all OK. Fresh pane: Gregorian 02 Jan 2027, stamp 0.2.46, no drift. Rollout: existing panes pick up the renderer on next restart; Tern snapshot already live.**

**Status 2027-01-02: 0.2.45 RELEASED — signed annotated tag `v0.2.45` (tag object `443537a43982da22d7a3f63e0e85dbca61c22ff4`) on merge `d1c07cde4cd93c7898588f3a77284423c1455c5c` (PR #80); lockstep bump only, no re-pin; pins stay omp 19.9.2 / Tern 1.0.8. Carries the quota fix (commit `0d006ff`): `stencil:30d` aliases to `30DAY` (was raw upstream label 'omp pass media') and `dedupXaiBuild` hides the `xai-oauth:product:grokbuild:1w` row only when `usagePct`/`resetMs`/`durationMs` exactly match `xai-oauth:credits:1w` (divergent product quotas still render both). Release run 53246604835 passed (tag guard ✓, pins freshness ✓, Publish ✓); npm `@getpipher/agent-statusline@0.2.45` resolved (~5 min lag) with `dist.attestations` SLSA provenance, tarball HTTP 200. `omp plugin install @getpipher/agent-statusline@0.2.45 --force` + doctor 4 ok / 0 warnings / 0 errors, installed src byte-identical to tag; stamp legs baseline/mismatch/at-pin pass (baseline `omp 19.9.2 · asl 0.2.45 · tern 1.0.8`, drift 0; mismatch row expired ~92 s); `deploy-tern.sh 0.2.45` reloaded (banner 0.2.45, snapshot byte-identical to tag, `tern plugin list` Ready), `check-pins.sh` all OK. Fresh pane: Gregorian 02 Jan 2027, stamp 0.2.45, no drift. Rollout: existing panes pick up the renderer on next restart; Tern snapshot already live.**

**Status 2027-01-02: 0.2.44 RELEASED — signed annotated tag `v0.2.44` (tag object `d0545eb03260373d006ab29df9ccb5319a46d491`) on merge `4f4b0895c7175f563f9859c1e2720d87a5d59fa8` (PR #79); re-pin omp 19.9.1 → 19.9.2 and Tern 1.0.7 → 1.0.8 (omp COMPATIBLE, Tern COMPATIBLE WITH FIX: regenerated defs + `tern.fs.write`/`tern.fs.remove` awaitable adaptation in `lib/bridge.luau`); commits `3a902a7` (re-pin + bump + bridge fix) + `c5c4efe` (harness stub + nil-cx guards); pins omp 19.9.2 / Tern 1.0.8; lockstep bump only beyond the re-pin. Release run 53227784391 passed; npm `@getpipher/agent-statusline@0.2.44` resolved with SLSA provenance (integrity `sha512-PcIb5mfVhGfES/R31i/72rB+cIIiREnG7isduhQQvuQMBe6ECQWm2o/7jbtWNmQ9wZss3sTJYYAGNDBuKcaRow==`, tarball HTTP 200). `omp plugin install --force` + doctor 4 ok / 0 warnings / 0 errors, installed src byte-identical to tag; `deploy-tern.sh 0.2.44` OK (`.path` → `agent-statusline-0.2.44`, plugin list Ready), `check-pins.sh` all OK. Live proof: baseline PASS (`omp 19.9.2 · asl 0.2.44 · tern 1.0.8`, drift 0), mismatch PASS (drift row shown then expired ~90 s), at-pin PASS (drift 0 after ≥75 s). Rollout: running omp/Tern sessions need restart to pick up the new renderer/snapshot; compatible-patch exception — snapshot schema unchanged, deploy before all readers restart is acceptable.**

**Status 2027-01-01: 0.2.43 RELEASED — signed annotated tag `v0.2.43` (tag object `f9534b3`) on merge `d4be8a0` (PR #78); lockstep bump only, no re-pin; pins stay omp 19.9.1 / Tern 1.0.7. Carries PR #74 (merge `b41c87f`, closes #70): same-day legacy deen positive tests on both surfaces. Release run 53073582676 passed (tag guard ✓, pins freshness ✓, Publish ✓); npm latest `0.2.43` resolved (~90 s lag) with SLSA provenance (`dist.attestations` present). `omp plugin install @getpipher/agent-statusline@0.2.43 --force` + doctor 4 ok / 0 warnings / 0 errors, installed src byte-identical to tag; `deploy-tern.sh 0.2.43` reloaded (banner 0.2.43, snapshot byte-identical), `check-pins.sh` all OK. Live kv snapshot fresh with quota + deen. Stamp leg verified post-restart: isolated tmux pane captured `omp 19.9.1 · asl 0.2.43 · tern 1.0.7` with no drift rows (headless `-p` mode does not render the interactive widget, so the capture needs an interactive pane). Rollout: existing panes pick up the renderer on next restart.**

**Status 2026-12-31: 0.2.42 RELEASED — signed annotated tag `v0.2.42` (tag object `01d42ea9c0`) on `6c86f20602`; lockstep bump only, no re-pin; pins stay omp 19.9.1 / Tern 1.0.7. PR #73 (closes #72) adds a restart hint for stale renderer stamps. Release run 52961667510 passed (tag guard ✓, Publish ✓); npm latest `0.2.42` resolved with SLSA provenance, tarball HTTP 200. `omp plugin doctor` 4 ok / 0 warnings / 0 errors, installed src byte-identical to tag; stamp legs baseline/mismatch/at-pin pass; `deploy-tern.sh 0.2.42` reloaded, snapshot byte-identical to tag, `check-pins.sh` all OK. Fresh pane: `asl 0.2.42` stamp, drift 0, no hint (installed == running), GO MONTH `~` markers live. Rollout: existing panes keep their stamp until restart — the new hint now tells them.**

**Status 2026-12-31: 0.2.41 RELEASED — signed annotated tag `v0.2.41` (tag object `aa0419c`) on merge `e32800e` (PR #71); lockstep bump with re-pin: omp 19.9.0 → 19.9.1 (COMPATIBLE, see §3), Tern pin unchanged 1.0.7. PR #69 (merge `06cb959`) fixes midnight and prayer boundary handling (#67/#68). Release run 52873859994 passed (tag guard ✓, Publish ✓); npm latest `0.2.41` resolved with provenance, tarball HTTP 200. omp install `--force` + `doctor` 4 ok / 0 warnings; stamp legs baseline/mismatch/at-pin pass; `deploy-tern.sh 0.2.41` (.path flip, reload, snapshot byte-identical to tag), `check-pins.sh` all OK. Fresh pane: Gregorian = today, no early ✓, no drift. Compatible rollout — existing panes pick up the renderer on next restart.**

**Status 2026-12-30: 0.2.40 RELEASED — signed annotated tag `v0.2.40` (tag object `db7d912`) on `7b8b504`; lockstep bump only, no re-pin; pins stay omp 19.9.0 / Tern 1.0.7. PR #64 (merge `ca87f36`, #62/#63) fixes Tern grouped-quota pace precision — unrounded elapsed percentage for pace, signed gap for heat (incl. 31-day rounding case). PR #66 (merge `1428f4d`, #65) adds estimated GO MONTH pace in omp and Tern: reset-only intervals estimate the start one UTC calendar month earlier, clamped at month end, marked with `~`, preferring supplied durations; estimates stay out of warnings, bars, and spend. Release run 52795046144 passed on the tagged commit (tag guard ✓, Publish ✓); npm latest `0.2.40` resolved with `dist.attestations` provenance present and tarball HTTP 200. Live install verified: `omp plugin doctor` 4 ok / 0 warnings / 0 errors; fresh omp session shows `asl 0.2.40` with no drift. `scripts/deploy-tern.sh 0.2.40` loaded 0.2.40, snapshot byte-identical to tag, `check-pins.sh` passed. Compatible rollout — existing panes pick up the renderer on next restart.**

**Status 2026-12-30: 0.2.39 RELEASED — signed annotated tag `v0.2.39` (tag object `f8bf167`) on merge `7294b224` (PR #61), lockstep bump with re-pin: omp 19.8.14 → 19.9.0 and Tern 1.0.5 → 1.0.7 (both verdicts COMPATIBLE, zero code changes — see §3). Release run 52683343018 passed on the tagged commit; npm `0.2.39` resolved and the tarball returned HTTP 200. Live install verified: `omp plugin install @getpipher/agent-statusline@0.2.39 --force` + `omp plugin doctor` 4 ok / 0 warnings / 0 errors at v0.2.39. Tern plugin linked to the exact tag archive (`agent-statusline-0.2.39`, Ready); `check-pins.sh` all OK (tern_snapshot 0.2.39). Live-proof legs (isolated tmux sockets, fresh `--session-dir`): baseline `omp 19.9.0 · asl 0.2.39` with zero `pins drift` rows; mismatch leg rendered `tern 0.0.0-wrong` + `⚠ pins drift: tern 0.0.0-wrong ≠ 1.0.7 — VERSIONS.md §4`, drift expired by ~83 s while the stamp persisted; at-pin leg `tern 1.0.7` with zero `pins drift` rows after ≥75 s.**

**Status 2026-12-27: re-pinned — Tern 1.0.4 → 1.0.5 (verdict COMPATIBLE, defs regen; omp unchanged 19.8.14; no release version change; see §3).**

**Status 2026-12-25: 0.2.29 — rename omp pass display label to "stencil" + round quota percents to whole percents. (0.2.28 shipped the label rename only; its render.ts windowSeg printed raw fractional percents.) Pins unchanged (omp 19.8.14 / Tern 1.0.4).**

**Status 2026-12-25: 0.2.33 RELEASED — money cold-start re-poll (`8f0e460`, #51) + Tern deploy automation (ed95ee4/6f18286, #50) ride this tag; lockstep bump only, no re-pin; pins stay omp 19.8.14 / Tern 1.0.4. Release run 51762221614 passed on the tagged commit (tag guard ✓, Publish ✓); npm 0.2.33 resolved (~3 min lag); host install verified 0.2.33; `scripts/deploy-tern.sh 0.2.33` deployed snapshot to `agent-statusline-v0.2.33` + `.path` flip + reload (banner 0.2.33); live kv money.byWindow confirmed present with all 4 providers (codex/opencode/stencil/zai buckets with usd/tokens) — first publish observed ~6 min post-reload (09:31Z snapshot; poll jq path initially wrong, so exact first-land time not pinpointed).**

**Status 2026-12-25: 0.2.32 RELEASED — codex provider-map fix (`3733413`): money-scan maps raw `openai-codex` session provider id → codex quota snapshot key, surfacing codex spend; lockstep bump only, no re-pin; pins stay omp 19.8.14 / Tern 1.0.4. Release run 51750266938 passed on the tagged commit (tag guard ✓, typecheck + tests ✓, Publish ✓); npm 0.2.32 resolved (~3 min lag); host install verified; Tern snapshot deployed to `agent-statusline-v0.2.32` + `.path` flip + reload (banner 0.2.32); live kv byWindow shows codex {5hrs, 7DAY} with usd/tokens.**

**Status 2026-12-25: 0.2.31 RELEASED — per-window spend (PR #49, merge `b3cc518`): lockstep bump only, no re-pin; pins stay omp 19.8.14 / Tern 1.0.4. Release run 51718518549 passed on the tagged commit (tag guard ✓, typecheck + tests ✓, Publish ✓); npm 0.2.31 resolved (~2 min lag); host install verified.**
**Status 2026-12-25: 0.2.30 — Status Panel (host.luau `panelWindows`) renders stencil quota rows after codex, gated by `stencil.fresh` (6-min fetchedMs, matching window.luau/renderer). Pins unchanged (omp 19.8.14 / Tern 1.0.4).**

**Status 2026-12-24: 0.2.25 RELEASED — signed annotated tag `v0.2.25` (tag object `c64ff0f`) on merge `3fc78b9` (PR #42), lockstep bump with re-pin: omp 19.8.10 → 19.8.12 and Tern 1.0.2 → 1.0.3 (verdict COMPATIBLE, zero code changes — see §3). Release run 51455713168 passed on the tagged commit; npm `0.2.25` resolved and the tarball returned HTTP 200. Live install verified: `omp plugin install @getpipher/agent-statusline@0.2.25 --force` + `omp plugin doctor` 4 ok / 0 warnings / 0 errors at v0.2.25. Live-proof legs (isolated tmux sockets, fresh `--session-dir`): baseline `omp 19.8.12 · asl 0.2.25` with zero `pins drift` rows; Tern mismatch leg rendered `tern 1.0.2` + `⚠ pins drift: tern 1.0.2 ≠ 1.0.3 — VERSIONS.md §4`, drift expired by ~99 s while the stamp persisted; Tern at-pin leg rendered `tern 1.0.3` with `pins drift` count 0 after ≥75 s. Tern plugin linked from the exact tag archive at `~/local-dev/getpipher/agent-statusline-v0.2.25` (Ready, pins match). Post-release §4 probe receipt (this commit): theme-facade + sessionManager-enumerability headless probe on 19.8.12 byte-matches the 19.8.10 baseline (see §3 19.8.10 → 19.8.12 row); widget re-renders after `/new` (stamp count 1 pre/post) and after closing the empty `/resume` picker; `/resume` switch leg could not be exercised — the isolated `--session-dir` held a single session file, so the picker legitimately reported “No sessions in current folder” and no switchable target existed; Rotate Subs kv-landing NOT exercised — the palette was not reachable through the `tern` CLI harness (key chords typed as literal text, `palette …` lines landed as shell text, `capture --surfaces` showed only terminal text), so no config/kv value was changed and pre/post state is verified identical. Follow-up receipt: `/resume` switch leg now exercised with a seeded second session (see §3 row) — PASS; Rotate Subs kv-landing still NOT exercised — in a supervised `tern serve` control harness the palette opened via `key Meta+k`, but no `agent-statusline` command (Rotate Subs, Status Panel) appeared in any search, while host commands did; `ctrl+shift+s` also did nothing, consistent with the window half not being loaded in the headless server. No config/kv value was changed; pre/post state re-verified identical.**

**Status 2026-12-23: 0.2.24 RELEASED — signed annotated tag `v0.2.24` (tag object `6293587`) on merge `e7937e5` (PR #40), lockstep bump with re-pin: omp 19.8.9 → 19.8.10 and Tern 1.0.1 → 1.0.2 (verdict COMPATIBLE, zero code changes — see §3). Release run 51188735417 passed on the tagged commit (tag guard ✓, typecheck + 63 tests ✓, Publish ✓); npm `0.2.24` resolved and the tarball returned HTTP 200. Live install verified: `omp plugin install @getpipher/agent-statusline@0.2.24 --force` + `omp plugin doctor` 4 ok / 0 errors at v0.2.24. Live-proof legs (isolated tmux sockets, fresh `--session-dir`): baseline `omp 19.8.10 · asl 0.2.24` with zero `pins drift` rows; Tern mismatch leg rendered `tern 0.9.61` + `⚠ pins drift: tern 0.9.61 ≠ 1.0.2 — VERSIONS.md §4`, drift expired by ~86 s while the stamp persisted; Tern at-pin leg rendered `tern 1.0.2` with `pins drift` count 0 after ≥85 s.**
**Status 2026-12-22: 0.2.23 RELEASED — signed annotated tag `v0.2.23` (object
`b999f2c`) on `c3dd5f3`, lockstep bump only, no re-pin: pins stay omp 19.8.9
/ Tern 1.0.1. Release run 50992624399 passed on the tagged commit (tag guard
✓, typecheck + 63 tests ✓, Publish ✓); npm `0.2.23` resolved and the tarball
returned HTTP 200 with `OMP_PIN = "19.8.9"` in `src/pins.ts`. Live install
verified: `omp plugin install @getpipher/agent-statusline@0.2.23 --force` +
`omp plugin doctor` 4 ok / 0 errors at v0.2.23. Fresh isolated-tmux omp pane
stamped `asl 0.2.23` (dim SGR precedes) with zero `pins drift` rows; Tern
live-proof leg N/A — no Tern re-pin in this release.**

**Status 2026-12-22: 0.2.23 releasing — lockstep bump only, no re-pin: pins
stay omp 19.8.9 / Tern 1.0.1. Ships the 19.8.9 re-pin (PR #39, merge
`5ab5ce4`) already audited above; Step 0 `check-pins.sh` PASS against the
installed omp 19.8.9 / Tern 1.0.1.**

**Status 2026-12-22: omp re-pinned to 19.8.9 on a re-pin branch after the §4
drift audit (re-pin only, zero code changes; verdict COMPATIBLE — see §3).
Span audited release-by-release: 19.8.7 (per-package changelogs), 19.8.8,
19.8.9 (GitHub release bodies). All asl-used surfaces unchanged:
`setWidget`/`belowEditor` (binary census 7 (belowEditor) / 19 (setWidget) on 19.8.9), `session_start`/
`session_switch` emission, `getSessionName`/`getCwd` on sessionManager,
`ui.setWidget` factory shape, and the theme facade (`fg` + `sessionAccentInputs`
/ `dark` fallback). No `ExtensionContext`/`ExtensionAPI` changes, no
`onEntryAppended` changes. Tern unchanged at 1.0.1 (`5803524`). asl stays
0.2.22 RELEASED — this re-pin does not change that state: no new tag, no
publish. Installed panes still run the 0.2.22 renderer pinned to omp 19.8.6,
so they will surface the drift row until a future release + `omp plugin
install` + full omp restart.**

**Status 2026-12-22: 0.2.22 RELEASED — signed annotated tag `v0.2.22` on `6f6bde4`, no re-pin: pins stay omp 19.8.6 / Tern 1.0.1 at release time. Previous release: 0.2.21 RELEASED — signed annotated tag `v0.2.21` on
`8be5dcd`, no re-pin: pins stay omp 19.8.6 / Tern 1.0.1. Includes the native
omp credential bridge (PR #37, merge `9cb9b01`): opencode-go and zai keys
now read from `~/.omp/agent/agent.db` as the top ladder rung. Release run
50971077253 passed on the tagged commit; npm `latest` is 0.2.21 and the
exact tarball returned HTTP 200. Live install verified: `omp plugin install
@getpipher/agent-statusline@0.2.21 --force` + `omp plugin doctor` show
0.2.21, Tern `plugin link` of the `v0.2.21-8be5dcd` git-archive staging dir
lists `agent-statusline 0.2.21 … ready`, the snapshot shows fresh
zai/opencode `fetchedMs` with `errors: {}`, and a fresh isolated-tmux omp
pane stamped `asl 0.2.21` with money/z.ai rows rendered (runtime omp
19.8.9 pin-drift warning expected).**

**Status 2026-12-22: 0.2.20 RELEASED — signed annotated tag `v0.2.20` on
`7a446a4` (object `09c4c9f`), no re-pin: pins stay omp 19.8.6 / Tern 1.0.1.
Includes the OpenCode Go key validation fix (PR #35, merge `4997a93`). Release
run 50950052832 passed on the tagged commit; npm `latest` is 0.2.20 and the
exact tarball returned HTTP 200. Live install verified: `omp plugin install
@getpipher/agent-statusline@0.2.20 --force` + `omp plugin doctor` show 0.2.20,
Tern `plugin link` of the `v0.2.20-7a446a4` git-archive staging dir lists
`agent-statusline 0.2.20 … ready`, and a fresh isolated-tmux omp pane stamped
`asl 0.2.20` with money/z.ai rows rendered (runtime omp 19.8.8 pin-drift
warning expected).**

**Status 2026-12-22: 0.2.19 RELEASED — signed annotated tag `v0.2.19` on
`9602851` (2026-12-22 +0700), no re-pin: pins stay omp 19.8.6 / Tern 1.0.1.
Includes the money ledger rollover fix (PR #34, merge `dd588c77`). Release run
50936964676 and main CI run 50936964085 passed on the tagged commit. GitHub
Release and npm `latest` both show 0.2.19; the exact npm tarball returned HTTP
200. `omp plugin install @getpipher/agent-statusline@0.2.19 --force` replaced
the preview symlink with a real 0.2.19 directory, and `omp plugin doctor`
passed. Tern 1.0.1 links the exact signed-tag archive and reports ASL 0.2.19
ready. In a fresh omp instance on an isolated tmux socket, the footer showed
`omp 19.8.8 · asl 0.2.19` (runtime omp was already ahead of its pin); the money
windows matched the post-activation snapshot and the z.ai poll succeeded
without a manual refresh. Use `/restart` to load the new renderer in existing
omp sessions.**

**Status 2026-12-21: Tern 1.0.0 → 1.0.1 re-pin only — no lockstep bump, no tag/publish. asl stays 0.2.17. `TERN_PIN` / `tern_pin=` moved to 1.0.1 (`5803524`); `tern plugin types` regen 158,563 bytes (sha256 `7fc8a395…`, 3,268 lines) vs committed 1.0.0 defs 156,617 bytes (`1348d366…`): diff 46 additions / 14 deletions, 13 comment-only, one code change `CanvasAction.value: string?` → `(string | number)?`, new optional `WidgetCardSlider` type; verdict COMPATIBLE (declare tern block byte-identical, all 23 used tern.* paths unchanged). OMP pin unchanged (19.8.6).**
**Status 2026-12-22: 0.2.18 RELEASED — annotated tag `v0.2.18` on `033c3a6`
(2026-12-22 +0700), plain patch, no re-pin: pins stay omp 19.8.6 / Tern 1.0.1.
Lockstep bump only: renderer `packages/omp-renderer/package.json`,
`plugin.toml` and `host.luau` `PLUGIN_VERSION` move together to 0.2.18;
carries the stale-quota fix (PR #32, merge `9f73453`). `release.yml` run
50899634151 success (lockstep guard passed, typecheck + tests green);
published to npm (`@getpipher/agent-statusline@0.2.18`, `latest`) and cut the
GitHub Release. Host install: `omp plugin install
@getpipher/agent-statusline@0.2.18 --force` done — installed copy is a real
directory at 0.2.18; `omp plugin doctor` 4 ok, 0 warnings, 0 errors. Live
proof in a fresh omp 19.8.6 instance (isolated tmux socket): versions row
`omp 19.8.6 · asl 0.2.18`.**
**Status 2026-12-21: lockstep bump 0.2.17 — rides the Tern 1.0.0 re-pin
(`chore/repin-tern-1.0.0`, `TERN_PIN` 1.0.0). Lockstep bump only, no
functional change: renderer `packages/omp-renderer/package.json`,
`plugin.toml` and `host.luau` `PLUGIN_VERSION` move together to 0.2.17
(pins unchanged in this commit).**

**Status 2026-12-15: 0.2.10 RELEASED — annotated tag `v0.2.10` (`150039f`) on
`e31c76e` (2026-12-15 +0700), after the Tern 0.9.56 re-pin (`e31c76e`).**
Both surfaces shipped in lockstep (`session_switch` fix + pin-drift warning +
Tern 0.9.56 re-pin with byte-identical defs). `release.yml` run 49421087937
passed the lockstep guard, typecheck, and tests, then published to npm
(`@getpipher/agent-statusline@0.2.10`, `latest`) and cut the GitHub Release.

**Status 2026-12-16: omp re-pinned to 19.7.0 on main after the §4 drift audit
(re-pin only, zero code changes). asl still 0.2.10 RELEASED — this re-pin does
not change that state: no new tag, no publish. Installed panes still run the
0.2.10 renderer pinned to omp 19.6.1, so they will show the drift row until a
future release + `omp plugin install` + full omp restart.**

**Status 2026-12-17: omp re-pinned to 19.7.1 and Tern re-pinned to 0.9.60 on
main after the §4 drift audits (re-pin only, zero code changes; both verdicts
COMPATIBLE — see §3). asl still 0.2.11 RELEASED — this re-pin does not change
that state: no new tag, no publish. Installed panes still run the 0.2.11
renderer pinned to omp 19.7.0 / Tern 0.9.58, so they will surface the drift
row until a future release + `omp plugin install` + full omp restart (that
future renderer then shows the row only for the first 60 s of a session).**

**Status 2026-12-16: 0.2.11 RELEASED — annotated tag `v0.2.11` (`14fdb23`) on
`c24a2f9` (2026-12-16 +0700), after the omp 19.7.0 re-pin (`3dbcccd`) and the
Tern 0.9.58 re-pin (`7bbe128`).** Lockstep bump only, no functional change;
pins are omp 19.7.0 / Tern 0.9.58. `release.yml` run 49683496218 passed the
lockstep guard, typecheck, and tests, then published to npm
(`@getpipher/agent-statusline@0.2.11`, `latest`) and cut the GitHub Release.
Installed panes keep running the 0.2.10 renderer (pinned to omp 19.6.1 / Tern
0.9.56) and keep showing the drift row until `omp plugin install
@getpipher/agent-statusline@0.2.11` **and** a full omp restart — the drift row
clears for a pane only after that restart. The four untested §4 items remain
open and are not closed by this release: live `/new`+/resume widget survival,
accent pixel pass, light-theme surface, headless/RPC `setWidget` form.

**Status 2026-12-17: 0.2.12 RELEASED — annotated tag `v0.2.12` (`9433ee4b`) on
`f4ac1219` (2026-12-17 +0700), carrying the omp 19.7.1 + Tern 0.9.60 re-pins
(`21da06d`, both §4 audits COMPATIBLE — see §3) and the pins-drift warning
60-second auto-hide after session open (`f26ee4c`).** `release.yml` run
50077975972 passed the lockstep guard, typecheck, and tests, then published to
npm (`@getpipher/agent-statusline@0.2.12`, `latest`) and cut the GitHub
Release. The new renderer shows the drift row only for the first 60 s of each
session (anchored at `bindSession`, reset on `/new` / `/resume`; on an idle
pane the row clears at the next ~30 s statusline tick after the window
closes). Installed panes keep running 0.2.11 (always-visible drift row) until
`omp plugin install @getpipher/agent-statusline@0.2.12` **and** a full omp
restart. The four untested §4 items remain open.

**Status 2026-12-20: omp re-pinned to 19.8.6 on a re-pin branch after the §4
drift audit (re-pin only, zero code changes; verdict COMPATIBLE — see §3;
Tern unchanged at 0.9.61). asl stays 0.2.15 RELEASED — this re-pin does not
change that state: no new tag, no publish. Installed panes still run the
0.2.15 renderer pinned to omp 19.8.4 / Tern 0.9.61, so they will surface the
drift row (first 60 s after session open) until a future release
+ `omp plugin install` + full omp restart.**

**Status 2026-12-20: omp re-pinned to 19.8.4 and Tern re-pinned to 0.9.61 on a
re-pin branch after the §4 drift audits (re-pin only, zero code changes;
both verdicts COMPATIBLE — see §3). asl stays 0.2.14 RELEASED — this re-pin
does not change that state: no new tag, no publish. Installed panes still
run the 0.2.14 renderer pinned to omp 19.8.2 / Tern 0.9.60, so they will
surface the drift row (first 60 s after session open) until a future release
+ `omp plugin install` + full omp restart.**

**Status 2026-12-18: omp re-pinned to 19.8.2 on a re-pin branch after the §4
drift audit (re-pin only, zero code changes; verdict COMPATIBLE — see §3; Tern
unchanged at 0.9.60). asl stays 0.2.13 RELEASED — this re-pin does not change
that state: no new tag, no publish. Installed panes run the 0.2.13 renderer
pinned to omp 19.8.0, so they will surface the drift row (first 60 s after
session open) until the next release + `omp plugin install` + full omp
restart.**

**Status 2026-12-18: omp re-pinned to 19.8.0 on main after the §4 drift audit
(re-pin only, zero code changes; verdict COMPATIBLE — see §3; Tern unchanged at
0.9.60). asl still 0.2.12 RELEASED — this re-pin does not change that state: no
new tag, no publish. Installed panes still run the 0.2.12 renderer pinned to
omp 19.7.1, so they will surface the drift row (first 60 s after session open)
until a future release + `omp plugin install` + full omp restart.**

**Status 2026-12-18: 0.2.14 RELEASED — annotated tag `v0.2.14` (`294bd92`) on
`670b70a` (2026-12-18 +0700), ride-after the omp 19.8.2 re-pin (merge
`1443956`, PR #20). Lockstep bump only, no functional change. `release.yml`
run 50300258326 success (lockstep guard passed, typecheck + 54 tests green);
published to npm (`@getpipher/agent-statusline@0.2.14`, `latest`) and cut the
GitHub Release. Host install: `omp plugin install
@getpipher/agent-statusline@0.2.14 --force` done — installed copy is a real
directory at 0.2.14 with `OMP_PIN = 19.8.2`. Live proof in a fresh omp 19.8.2
instance: versions row `omp 19.8.2 · asl 0.2.14`, no drift row. After a full
omp restart the pins match, so the drift row does not appear.**

**Status 2026-12-20: 0.2.16 RELEASED — annotated tag `v0.2.16` (`a240fd6`) on
`dc44f75` (2026-12-20 +0700), ride-after the omp 19.8.6 re-pin (merge `36f84d3`,
PR #22). Lockstep bump only, no functional change. `release.yml` run
50650231225 success (lockstep guard passed, typecheck + tests green);
published to npm (`@getpipher/agent-statusline@0.2.16`, `latest`) and cut the
GitHub Release. Host install: `omp plugin install
@getpipher/agent-statusline@0.2.16 --force` done — installed copy is a real
directory at 0.2.16 with `OMP_PIN = 19.8.6` / `TERN_PIN = 0.9.61`. Live proof
in a fresh omp 19.8.6 instance: versions row `omp 19.8.6 · asl 0.2.16`, no
drift row.**

**Status 2026-12-21: Tern 0.9.61 → 1.0.0 re-pin only — no lockstep bump, no tag/publish. asl stays 0.2.16 RELEASED. `TERN_PIN` / `tern_pin=` moved to 1.0.0 (`02e75c1`); `tern plugin types` regen byte-identical to the committed 0.9.61 defs (sha256 `1348d366…`, 156,617 bytes) — no defs change. OMP pin unchanged (19.8.6).**

**Status 2026-12-20: 0.2.15 RELEASED — annotated tag `v0.2.15` (`fa0773d`) on
`fb60654` (2026-12-20 +0700), ride-after the omp 19.8.4 + Tern 0.9.61 re-pin
(merge `faaee54`, PR #21). Lockstep bump only, no functional change. `release.yml`
run 50538267889 success (lockstep guard passed, typecheck + 54 tests green);
published to npm (`@getpipher/agent-statusline@0.2.15`, `latest`) and cut the
GitHub Release. Host install: `omp plugin install
@getpipher/agent-statusline@0.2.15 --force` done — installed copy is a real
directory at 0.2.15 with `OMP_PIN = 19.8.4` / `TERN_PIN = 0.9.61`. Live proof
in a fresh omp 19.8.4 instance: versions row `omp 19.8.4 · asl 0.2.15`, no
drift row. After a full omp restart the pins match, so the drift row does
not appear.**

**Status 2026-12-18: 0.2.13 RELEASED — annotated tag `v0.2.13` (`d2cd6bd`) on
`838d57e` (2026-12-18 +0700), ride-after the omp 19.8.0 re-pin (`c57efa7`).
Lockstep bump only, no functional change. `release.yml` run 50202784265
success (lockstep guard passed, typecheck + 54 tests green); published to
npm (`@getpipher/agent-statusline@0.2.13`, `latest`) and cut the GitHub
Release. Host install: `omp plugin install @getpipher/agent-statusline@0.2.13`
done — installed copy is a real directory at 0.2.13 with `OMP_PIN = 19.8.0`.
Installed panes still run the previous renderer until a **full omp restart**;
after the restart the pins match (omp 19.8.0 / tern 0.9.60) so the drift row
should not appear at all.**

**History:** the surfaces drifted before this unification — renderer released at
0.2.9 (`e253a16`, 2026-12-13) while the Tern plugin stayed frozen at 0.2.3 since
2026-11-19 (`c457f1f`), untouched by releases v0.2.4–v0.2.9 (renderer-only fixes).
**Decision (2026-12-15, adopted):** single lockstep version across both surfaces,
enforced by the `release.yml` tag guard (tag == renderer `package.json` ==
`plugin.toml` == `host.luau` `PLUGIN_VERSION`), replacing sync-by-comment.

Where each `asl X.Y.Z` stamp comes from:

- **omp pane:** `packages/omp-renderer/src/versions.ts:76-85` reads the
  renderer `package.json` version at runtime; rendered by `render.ts:229-233`.
- **Tern panel:** `host.luau:308-312` footer is `"asl " .. PLUGIN_VERSION`
  (plus live `tern --version` output when available).
- **`window.luau`:** no version stamp anywhere.
- **Snapshot (`asl/snapshot` kv):** no version field — the two halves never
  agree on a protocol version; each surface reports only its own number.

## 2. Host pin ledger

| Host | Last verified/pinned | Last audited | Verdict |
|---|---|---|---|
\| omp | 19.2.1 at last release (probe-verified 2026-11-28, `7e23ace`); 19.6.1 pins updated at `src/theme-inputs.ts:3,6` and `src/render.ts:29-45` (2026-12-15); 19.7.0 re-pin only (2026-12-16) — provenance comments in `src/theme-inputs.ts`, `src/render.ts`, `src/index.ts` updated — `test/theme-inputs.test.ts:4,28` remains intentionally 19.2.1-faithful compatibility characterization, not re-pinned; 19.7.1 re-pin only (2026-12-17); 19.8.0 re-pin only (2026-12-18); 19.8.2 re-pin only (2026-12-18); 19.8.4 re-pin only (2026-12-20); 19.8.6 re-pin only (2026-12-20); 19.8.9 re-pin only (2026-12-22); 19.8.10 re-pin only (2026-12-23); 19.8.12 re-pin only (2026-12-24); 19.8.14 re-pin only (2026-12-25); 19.9.0 re-pin only (2026-12-30); 19.9.1 re-pin only (2026-12-31); 19.9.2 re-pin only (2027-01-02) | **19.9.2 (audited 2027-01-02; binary census on 19.9.1 vs 19.9.2; see §3)** — prior: 19.9.1 (audited 2026-12-31; binary census on 19.9.0 vs 19.9.1; see §3)** — prior: 19.9.0 (audited 2026-12-30; binary census on 19.8.14 vs 19.9.0; see §3)** | Compatible; re-pin only, zero code changes (see §3) |
| Tern | `tern.d.luau` previously generated 2026-11-19 (`c457f1f`) | **1.0.8 (`17a8e81`), audited 2027-01-02; 1.0.7 (`e66a2e0`), audited 2026-12-30; 1.0.5 (`84aa050`), audited 2026-12-27; 1.0.4 (`9f6b5a5`) audited 2026-12-25; 1.0.3 (`8055aad`) audited 2026-12-24; `tern plugin types` regen 173,326 bytes (sha256 `a110e87d…`, 3,549 lines) vs committed 1.0.4 defs 170,006 bytes (`6cf74087…`, 3,500 lines): diff 57 additions / 8 deletions, all widenings/comments only; all used APIs present; prior 1.0.4 regen was byte-identical to 1.0.3 defs (170,006 bytes, `6cf74087…`, 3,500 lines); prior 1.0.2 audit 2026-12-23** | Compatible; re-pin only (see §3) |

Machine-readable pins (consumed by `scripts/check-pins.sh` — exactly one
`omp_pin=` / `tern_pin=` line each; keep in sync with the table above):

```text
omp_pin=19.9.2
tern_pin=1.0.8
```

These pins are mirrored in `packages/omp-renderer/src/pins.ts` (`OMP_PIN` /
`TERN_PIN`), which the renderer compares against the running omp/Tern versions
at session start to surface a non-rotating `⚠ pins drift` row on mismatch
(unknown/absent leg = no drift claim). The row is visible only during the
first 60 s after session open (auto-hidden after that; every session open —
`/new`, `/resume`, repeat start — resets the window), so a stale drift never
nags for the whole session. Sync is enforced by
`packages/omp-renderer/test/pins.test.ts` (release-blocking, runs in
`release.yml` Tests before Publish) and secondarily by the `pins-sync` check
in `scripts/check-pins.sh`. Detection only — re-pinning stays gated behind §4.

Identify live binaries before diffing:

```sh
omp --version
tern --version
tern plugin types diff   # or regenerate and `git diff tern.d.luau`
```

## 3. Audit verdict summary

| Host | 19.2.1/Nov-19 → current | Action |
|---|---|---|
| omp 19.2.1 → 19.6.1 | Compatible. Facade only gains `italics`; `fg("text")` now returns truecolor (cosmetic accent-shift risk via collision hues); `model_select` listener is dead but harmless. **One potentially-breaking item:** docs say widgets are removed on `/new`, `/resume`, `switchSession` and must re-register in `session_switch` — previous code registered only in `session_start` behind a `started` guard. | `session_switch` re-register hardening **landed in working tree 2026-12-15** (not yet released); version-pin comments updated to omp 19.6.1 |
| Tern Nov-19 defs → 0.9.55 | Compatible. Every used API is signature-identical or purely additive (`kv`, `plugin.data`, `fs`, chrome/widget/command, `timer`/`now`, `process.run`/`fetch`/`json`/`getenv`, `cx.agents`/`pane.list`/`block.define`, `schema = 1`). `tern.runtime.os` unused in code. Live plugin: ready, no problems, all pollers fresh. | Regenerate `tern.d.luau`; correct stale kv comments. **File bridge retained:** 0.9.55 kv still has a whole-file-rewrite rename race (later rename wins), and live `asl/keys` never lands while `keys.json` does — so the read-back-verified file bridge stays justified; simplification is not. |
| Tern 0.9.55 → 0.9.56 | Compatible; no change. `tern plugin types` regenerated defs are **byte-identical** to the 0.9.55 repo defs (sha256 `033c7a5f…`), so every used API (`kv`, `plugin.data`, `fs`, chrome/widget/command, `timer`/`now`, `process.run`/`fetch`/`json`/`getenv`, `cx.agents`/`pane.list`/`block.define`, `schema = 1`) is present with identical signatures. Live plugin ready, no problems; `luau-analyze window.luau` shows exactly the known 5 non-tern warnings; snapshot pollers populated, errors empty. | Re-pin only: `TERN_PIN`/`tern_pin=` → 0.9.56 (2026-12-15). No executable-code change. |
| omp 19.6.1 → 19.7.0 (2026-12-16) | Compatible; zero code changes. Binary census identical for `setWidget`/`belowEditor`/session events/`getSessionName`; live probe facade keys `[name,dark,depth,italics,symbols,json]`, `fg` tokens incl. `text`=#cdd6f4 unchanged, `dark=true`, `sessionManager` `Object.keys=[onEntryAppended]` with `getSessionName`/`getCwd` on prototype; `omp/19.7.0` stamp parses; no deprecations touching used APIs. **Untested, carried open (never ticked off here):** live `/new`+/resume widget survival; accent pixel pass; light-theme surface; headless/RPC `setWidget` function-form (factory not invoked in `-p` mode, pre-existing both versions). | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.7.0 (2026-12-16). No executable-code change; provenance comments bumped. |
| Tern 0.9.56 re-confirm (2026-12-16) | Compatible; no change. Regenerated defs **byte-identical** to repo `tern.d.luau` (sha256 `033c7a5fc6f75215706dfc797cbd54353abeda51569e3fad2383035d6c00ee5e`, 144,847 bytes); all used APIs present identical; `luau-analyze` shows exactly the known 5-warning baseline. | No action: `TERN_PIN`/`tern_pin=` stay 0.9.56; `tern.d.luau` not regenerated/committed. |
| Tern 0.9.56 → 0.9.58 (2026-12-16) | Compatible; defs differ but purely additive/comment-only: 3,013→3,096 lines, zero removed code declarations (all removed lines are comments); additions are optional `UiEvent` scroll fields, new `EditorPosition`/`EditorHover`/`NotifyOptions`/`NotificationActionEvent` types, `cx.session:clear_alert`, `cx:notify`/`remove_notification`, and an `editor_hover` `tern.on` overload. Every used API (`tern.kv{get,set}`, `plugin.data`, `fs{read,write,list}`, `chrome{status,widget,refresh}`, `command`, `on`, `ui`, `timer`, `now`, `fetch`, `json{decode,encode,array,null}`, `getenv`, `process.run`, `runtime`, `pane.list`, `block.define`, `cx.agents:list()`, `cx.session{focused,pane,panes}`, `schema=1`) present with identical signature (no pre-existing declaration line changed); `luau-analyze window.luau` shows exactly the known 5 non-tern warnings (80× Unknown global 'tern' noise). New defs sha256 `4b8bf2cd46ff408228b8da160991b5564e525a5181151deb577a672ca9bdf1fd`, 149,356 bytes. | Re-pin only: `TERN_PIN`/`tern_pin=` → 0.9.58 + regenerated `tern.d.luau` committed (2026-12-16). No executable-code change. |

| omp 19.7.0 → 19.7.1 (2026-12-17) | Compatible; zero code changes. Binary census 13/13 identical vs 19.7.0; only deltas are minifier identifier renames. `fg("text")` literal not headlessly provable on 19.7.1 (basis = normalized call-context identity + 19.7.0 live verify); no deprecations touching used APIs. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.7.1 (2026-12-17). No executable-code change. |
| omp 19.7.1 → 19.8.0 (2026-12-18) | Compatible; zero code changes. Binary census identical for all asl-used points (setWidget/`belowEditor`, session_start/session_switch emission, newSession/switchSession widget-clear, getSessionName/getCwd/onEntryAppended, theme tokens incl. `Unknown theme` strings, TERM_PROGRAM_VERSION, plugin-lock/manifest keys, extension entry loading); only deltas are minifier identifier renames (`z$e`→`l3e` class). Live headless A/B probe on both binaries byte-identical: facade keys `[name,dark,depth,italics,symbols,json]`, `dark=true`, `depth=truecolor`, `fg` truecolor bytes incl. `text`=#cdd6f4 and unknown-token throws, `bg()` throws on all probed tokens, `sessionManager` `Object.keys=[onEntryAppended]`. 19.8.0 changelog has no Breaking/Deprecated entries touching used APIs; the prior row's `fg("text")` 19.7.1 method-gap is closed (live-verified on 19.7.1 this audit). | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.8.0 (2026-12-18). No executable-code change. |
| omp 19.8.0 → 19.8.2 (2026-12-18) | Compatible; zero code changes, span audited release-by-release (19.8.1 and 19.8.2 bodies fetched). Binary census identical for all asl-used points (setWidget/`belowEditor`, session_start/session_switch emission, newSession/switchSession widget-clear, getSessionName/getCwd/onEntryAppended, theme tokens incl. `Unknown theme` strings, TERM_PROGRAM_VERSION, plugins.lock/manifest keys, extension entry loading); only deltas are minifier identifier renames (`AF`→`kF`, `Co`→`Po` class) plus one new unrelated string (Chrome tab-sharing notice in the browser-relay surface). Live headless A/B probe (`-e` probe extension, isolated `--profile`, dark-catppuccin forced via profile config.yml) on both binaries byte-identical: facade keys `[dark,depth,italics,json,name,symbols]`, `dark=true`, `depth=truecolor`, `fg` truecolor bytes incl. `text`=`\x1b[38;2;205;214;244m` (#cdd6f4) and unknown-token throws ("Unknown theme color: subtext", `bg` throws "Unknown theme background color"), `sessionManager` `Object.keys=[onEntryAppended]` with `getSessionName`/`getCwd` on the prototype. Changelogs: 19.8.1 has no breaking entries; 19.8.2's single Breaking entry (`stripDeepseekSpecialTokens` removal) is pi-catalog/provider level — not on the asl host surface (widgets/theme/session). | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.8.2 (2026-12-18). No executable-code change. |
| Tern 0.9.58 → 0.9.60 (2026-12-17) | Compatible; no change. `tern --version` → 0.9.60 (`ce4a63c`); regenerated defs **byte-identical** to committed `tern.d.luau` (sha256 `4b8bf2cd…`) — no regen commit. All asl-used surfaces present; live plugin on 0.9.60 healthy (pollers fresh, file bridge intact). | Re-pin only: `TERN_PIN`/`tern_pin=` → 0.9.60 (2026-12-17). `tern.d.luau` not regenerated/committed; no executable-code change. |
| omp 19.8.2 → 19.8.4 (2026-12-20) | Compatible; zero code changes, span audited release-by-release (19.8.3 and 19.8.4 changelogs fetched). Binary census identical for all asl-used points (setWidget 17/`belowEditor` 7, session_start/session_switch + `reason:"new"` 10/9, getSessionName 41, onEntryAppended 5, Unknown theme color/background throws 6, widgets.clear 2, omp-plugins.lock.json 5, TERM_PROGRAM_VERSION 8, `38;2` 22, `fg:` 41); fg/bg bodies byte-identical modulo minifier renames; theme-class `get name()`/`get depth()` + options{depth, italics} identical. Live headless A/B probe (`-e` probe extension, isolated `--profile`, dark-catppuccin forced) on 19.8.2 and 19.8.4 byte-identical: facade keys `[name,dark,depth,italics,symbols,json]`, `dark=true`, `depth=truecolor`, `italics=true`, fg("text")=\x1b[38;2;205;214;244m (#cdd6f4), unknown-token throws, bg() throws on all 8 probed tokens, sessionManager Object.keys=[onEntryAppended], getSessionName/getCwd on prototype only. 19.8.3 breaking entries all provider/catalog/SDK-level (Factory Droid removal, geminiNativeContent/OAuthRequestIdentity, RpcClient.handoff signature, flattenLine re-export) — none touch widgets/theme/session/extension entry; 19.8.4 has no Breaking section (paste threshold, Tern image zoom, Wrapped//wrapped removal). Untested §4 items carried open. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.8.4 (2026-12-20). No executable-code change. |
| Tern 0.9.60 → 0.9.61 (2026-12-20) | Compatible; re-pin + regenerated defs. `tern --version` → 0.9.61 (`d3d3ba0`); regenerated `tern.d.luau` 156,617 bytes (sha256 `1348d366…`) vs committed 149,356 bytes (`4b8bf2cd…`): diff 153 additions / 13 removals, all additive/relaxing — new types SelectionSource, RangeOf, SourceRange, NoteRange, NoteSpec, AnnotationEvent, ReportArgs, WidgetCardChart/Bar, HostMessage, PaneLifecycleEvent; new optional fields client/source/heading/tabs/meter/chart/selected; new hosts:send, annotations, on("annotation"\|"message") arms; relaxations WidgetCardRow.text string→string?, cx:action(name) gained optional args: ReportArgs? (asl never calls :action()); PaneEvent→PaneLifecycleEvent rename, body byte-identical (asl never annotates it); all other removed lines are comments. Used-API census (16 tern.* prefixes + cx.agents:list(), cx.session, schema=1) all present, identical signatures. Live plugin `agent-statusline 0.2.14 … ready`, kv.json fresh, asl/snapshot seq 49, errors {}; luau-analyze exactly the known 5 non-tern warnings. | Re-pin only: `TERN_PIN`/`tern_pin=` → 0.9.61 (2026-12-20), regenerated `tern.d.luau` committed. No executable-code change. |
| Tern 0.9.61 → 1.0.0 (2026-12-21) | Compatible; no change. `tern --version` → 1.0.0 (`02e75c1`); regenerated `tern.d.luau` **byte-identical** to committed 0.9.61 defs (sha256 `1348d366…`, 156,617 bytes) — zero additions/removals, all used APIs present unchanged. | Re-pin only; `tern.d.luau` regenerated (no content change); `TERN_PIN`/`tern_pin=` → 1.0.0; render goldens moved to 1.0.0. No lockstep bump — asl stays 0.2.16, no tag/publish. |
| Tern 1.0.0 → 1.0.1 (2026-12-21) | Compatible; re-pin + regenerated defs. `tern --version` → 1.0.1 (`5803524`); regenerated `tern.d.luau` 158,563 bytes (sha256 `7fc8a395…`, 3,268 lines) vs committed 1.0.0 defs 156,617 bytes (`1348d366…`, 3,236 lines): diff 46 additions / 14 deletions, 13 comment-only; one code change `CanvasAction.value: string?` → `(string | number)?`, new optional `WidgetCardSlider` type. Whole `declare tern` block byte-identical; all 23 used tern.* paths unchanged. | Re-pin only; `TERN_PIN`/`tern_pin=` → 1.0.1; render goldens moved to 1.0.1. No lockstep bump — asl stays 0.2.17, no tag/publish. |
| omp 19.8.4 → 19.8.6 (2026-12-20) | Compatible; zero code changes, span audited release-by-release (19.8.5 per-package changelogs and 19.8.6 GitHub release body fetched; no GitHub Release for 19.8.5 — tag-only, so its changelog is the per-package `## [19.8.5]` sections). Binary census vs on-disk 19.8.4 identical for all asl-used points (setWidget 17/`belowEditor` 7, session_start/session_switch + `reason: "new"` 10/9/2, getSessionName 41, onEntryAppended 5, Unknown theme color/background throws 6, widgets.clear 2, omp-plugins.lock.json 5, TERM_PROGRAM_VERSION 8, `38;2` 22); only `fg:` differs by one raw `strings` hit (41→40) — the delta is a binary-minifier artifact: the `fg: 0` cell in the 19.8.4 default-attrs object is present in 19.8.6 at a different offset, and all `fg(token, text)` call sites match. Live headless A/B probe (`-e` probe extension, isolated `--profile`, default `titanium` theme — no dark-catppuccin theme installed in the probe profile, so the 19.8.2→19.8.4 `#cdd6f4` literal is not re-verified here) on 19.8.4 and 19.8.6 identical except one delta: `symbols.activityFrames` (spinner glyph set) — 19.8.4 `⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏` vs 19.8.6 `⠙⠸⢰⣠⣄⡆⠇⠋` (the 19.8.6 changelog's three-dot snake spinner); all other `symbols` keys (preset/box/sharp/spinnerFrames/ellipsis) identical, and asl never reads `theme.symbols` (own glyphs in `render.ts`; grep confirms only comments reference it) — facade keys `[name,dark,depth,italics,symbols,json]`, `dark=true`, `depth=truecolor`, `italics=true`, fg("text")=`\x1b[39mX\x1b[39m` (uncolorized default theme), fg("accent")=`\x1b[38;2;0;180;255m`, unknown-token throws, bg() throws on all probed tokens, sessionManager Object.keys=[onEntryAppended], getSessionName/getCwd prototype-only. Neither 19.8.5 nor 19.8.6 has a Breaking section; entries are provider/telemetry/live-call/Tern-UI only — none touch widgets, theme facade, session events, extension entry, or session JSONL. Widget lifetime (/new, /resume survival) untested — carried open. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.8.6 (2026-12-20). No executable-code change. |
| omp 19.8.6 → 19.8.9 (2026-12-22) | Compatible; zero code changes, span audited release-by-release (19.8.7 per-package changelogs and 19.8.8 / 19.8.9 GitHub release bodies fetched). No `setWidget`/`belowEditor`, `session_start`/`session_switch`, `getSessionName`/`getCwd`, `ExtensionContext`/`ExtensionAPI`, or `onEntryAppended` changes in any of the three releases. Binary census on the live 19.8.9 binary identical for all asl-used points (belowEditor 7, session_start/session_switch 19, setWidget 19, getCwd 199, onEntryAppended 5, sessionAccentInputs present). Live proof in a fresh omp 19.8.9 instance (isolated tmux socket): versions row `omp 19.8.9 · asl 0.2.22` and drift row `⚠ pins drift: omp 19.8.9 ≠ 19.8.6` rendered pre-re-pin (expected), zai/quota rows live. | Re-pin only; `OMP_PIN` / `omp_pin=` moved to 19.8.9, renderer tests updated to the new at-pin stamp (deliberate-drift fixtures keep stale stamps). |
| omp 19.8.9 → 19.8.10 (2026-12-23) | Compatible; zero code changes. Span audited release-by-release: v19.8.10 sits immediately after v19.8.9 (no intermediate tag); 19.8.10 GitHub release body (493394491) and the embedded binary `## [19.8.10]` changelog show only provider/Tern-UI/usage fixes — no extension, widget, theme, or session-JSONL changes. Binary census via `strings` on the Tern version files (`$HOME/Library/Application Support/Tern/omp/versions/{19.8.9,19.8.10}`, `grep -c` occurrence counts): `belowEditor` 7/7, `setWidget` 19/19, `session_start` 10/10, `session_switch` 9/9, `getSessionName` 41/41, `onEntryAppended` 5/5, `getCwd` 198/200 (churn, not removal); `model_select`/`sessionAccentInputs` 0 in both (JS-bundle surface). Headless live probe (`-e` probe extension, `--mode rpc --no-ui`, isolated `--profile`/`--session-dir`): theme facade via `ctx.ui.theme` keys `[name,dark,depth,italics,symbols,json]` (name=titanium, `dark=true`, `depth=truecolor`, `italics=true`), `fg("text")` uncolorized `\x1b[39m`, `fg("accent")` truecolor `38;2;0;180;255`, `fg("info")` throws `Unknown theme color: info`, no `sessionAccentInputs` on the facade; sessionManager `Object.keys() = [onEntryAppended]`, `getSessionName`/`getCwd` present but non-enumerable on the prototype. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.8.10 (2026-12-23). No executable-code change. |
| Tern 1.0.1 → 1.0.2 (2026-12-23) | Compatible; re-pin + regenerated defs. `tern --version` → 1.0.2 (`2d7f515`); regenerated `tern.d.luau` 165,763 bytes (sha256 `3bb79accd20ed541f1ef2c32ba54ae4f1ede8aeee59e8e19e172dca1018bf7cb`, 3,417 lines) vs committed 1.0.1 defs 158,563 bytes (`7fc8a395…`, 3,268 lines): `git diff --numstat` 160 additions / 11 deletions. Diff inspected line-by-line: all 11 removed lines are comments or widenings — `TabTree`/`Float` gained optional `kind`/`id` fields (no signature narrowing), the pane-kind enum gained `"disasm" \| "chooser" \| "files" \| "github"`; additions are new types (git/Panes/LSP, `AgentAskResult` + `try_ask`), new optional fields and new `cx` methods. No used-API signature changed; all used `tern.*` paths (`kv`, `fs`, `chrome`, `command`, `on`, `timer`, `now`, `fetch`, `json`, `getenv`, `process.run`, `pane.list`, `block.define`, `plugin.data`) still declared. | Re-pin only; `TERN_PIN`/`tern_pin=` → 1.0.2; `tern.d.luau` regenerated/committed. Lockstep bump to 0.2.24 (re-pin rides the release). |

| omp 19.8.10 → 19.8.12 (2026-12-24) | Compatible; zero code changes. Span audited release-by-release: exactly two intervening tags v19.8.11 (2026-12-23T01:48Z) and v19.8.12 (2026-12-23T16:24Z); release notes additive only (optionalRules/pi.supportsCatalogRule, sideTurnCache, plugin-doctor opt-in, malformed login fix), breakings tool-call/edit gating only. Binary census (`strings -n 8 | grep -c` on both binaries): setWidget 19/19, belowEditor 7/7, session_start 10/10, session_switch 9/9, getSessionName 41/41, getCwd 200/200, onEntryAppended 5/5, model_select 0/0, sessionAccentInputs 0/0. Embedded changelogs extracted for both releases, no compat-surface mentions. Post-release §4 probe receipt (2026-12-24, installed omp 19.8.12 binary, headless `-e` probe extension, `--mode rpc --no-ui`, isolated `--profile`/`--session-dir`): theme facade via `ctx.ui.theme` keys `[name,dark,depth,italics,symbols,json]` (name=titanium, `dark=true`, `depth=truecolor`, `italics=true`), `fg("text","x")` uncolorized `\x1b[39mx\x1b[39m`, `fg("accent","x")` truecolor `38;2;0;180;255`, `fg("info","x")` throws `Unknown theme color: info`, no `sessionAccentInputs` on the facade; sessionManager `Object.keys() = [onEntryAppended]`, `getSessionName`/`getCwd` present as functions but non-enumerable, non-own prototype methods — byte-identical to the 19.8.10 baseline above. Widget-lifetime (isolated tmux socket `-L asl-life2-1912`, fresh `--session-dir`, installed 0.2.25 renderer): versions row `omp 19.8.12 · asl 0.2.25` present exactly once before and after `/new`; stamp re-rendered after closing the empty `/resume` picker. The `/resume` switch leg was not exercised: the isolated `--session-dir` held a single session file, so the picker legitimately showed “No sessions in current folder” and offered no switchable target. Rotate Subs kv-landing was not exercised: the palette was not reachable through the `tern` CLI harness in the isolated session (key chords were typed as literal text, `palette …` lines landed as shell text, `capture --surfaces` showed only terminal text); pre/post `config.json` and `asl/config` kv were verified byte-identical (no `rotZai`/`rotOpen`/`rotCodex` keys present). Follow-up receipt (2026-12-24): `/resume` switch leg exercised on a fresh isolated socket `-L asl-life3-1912` with two named sessions seeded (`probe-two`, then `probe-new` via `/new` + `/rename`): picker listed both, `Down` + `Enter` switched to `probe-two` (header `probe-two · …`) and the versions row `omp 19.8.12 · asl 0.2.25` re-rendered exactly once, full six-row block intact — PASS. Rotate Subs kv-landing retried via a supervised `tern serve` control harness (`--control /tmp/asl-ctl.sock`, `tern ctl`): palette opened with `key Meta+k` and host commands rendered, but searches for “Rotate Subs”, “Status Panel”, “Rotate”, “Subs”, “agent”, “plugin”, “rotate-subs” and “agent-statusline” matched no plugin command (e.g. “Nothing matches “Rotate Subs””), and `key ctrl+shift+s` produced no state change — consistent with the window half not being loaded in the headless server, not with a command defect (the archive's `window.luau` registers both commands, and `tern plugin list` shows agent-statusline 0.2.25 `ready`). The toggle therefore remains unexercised; it needs a live window-half host (`--control` window or a real Tern window). Pre/post `config.json` and `asl/config` re-verified byte-identical after the retry; no `rotZai`/`rotOpen`/`rotCodex` keys present, nothing restored because nothing changed. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.8.12 (2026-12-24). No executable-code change. |
| Tern 1.0.2 → 1.0.3 (2026-12-24) | Compatible; re-pin + regenerated defs. `tern --version` → 1.0.3 (`8055aad`); regenerated `tern.d.luau` 170,006 bytes (sha256 `6cf74087f5641b07826dc4ad5b2b91f2bee424bd47aac4ff202731eba6934d6d`, 3,500 lines) vs committed 1.0.2 defs 165,763 bytes (`3bb79acc…`, 3,417 lines): diff 94 additions / 11 deletions. Removed lines: 9 comments + 2 code lines = backward-compatible widening of generic `Awaitable<T>` (new AwaitableContext default). Added: git-review API (GitReviewSource/GitReviewLines/GitReview/GitNoteSpec/GitAnnotationSource/GitAnnotationSet/GitCx.review/annotate/ReviewChangedEvent/GitChangedEvent). All used APIs (kv, plugin.data/dir, fs, chrome, command, timer, now, fetch, json, getenv, process, pane.list, block.define, cx.agents:list, new_block, toast, prompt, schema) present, signatures identical. | Re-pin only; `TERN_PIN`/`tern_pin=` → 1.0.3; `tern.d.luau` regenerated/committed. Lockstep bump to 0.2.25 (re-pin rides the release). |

| omp 19.8.12 → 19.8.14 (2026-12-25) | Compatible; zero code changes. Span exactly v19.8.13 + v19.8.14, no canary. 19.8.13 only compat-adjacent item is the pi-tui ctx.ui.custom caret fix (#23804); breakings are the pi-utils import relocation and eval hasError→isError. 19.8.14 is Nix flake only. Binary resolved by content at `~/Library/Application Support/Tern/omp/versions/19.8.14`; census 19.8.12 vs 19.8.14: setWidget 19/19, belowEditor 7/7, session_start 10/10, session_switch 9/9, getSessionName 41/41, getCwd 201/201, onEntryAppended 5/5. Theme probe PASS on 19.8.14: ctx.ui.theme keys [dark, depth, italics, json, name, symbols] (name=titanium), fg("text") uncolorized, fg("info") throws Unknown theme color, Object.keys(sessionManager)=[onEntryAppended], getSessionName/getCwd prototype-non-enumerable. | No action: zero code changes. |
| Tern 1.0.4 → 1.0.5 (2026-12-27) | Compatible; re-pin + regenerated defs. `tern --version` → 1.0.5 (`84aa050`); single intervening release v1.0.4 → v1.0.5, release notes API-clean. Regenerated `tern.d.luau` 173,326 bytes (sha256 `a110e87d…3a7`, 3,549 lines) vs committed 1.0.4 defs 170,006 bytes (sha256 `6cf74087…d6d`, 3,500 lines): diff 57 additions / 8 deletions, all widenings/comments only; all used APIs present. | Re-pin only: `tern.d.luau` regen; no code changes. |

| omp 19.8.14 → 19.9.0 (2026-12-30) | Compatible; zero code changes, span audited release-by-release (v19.8.15/v19.8.16/v19.9.0, no compat-surface changes in release bodies). Binary census 19.8.14→19.9.0: setWidget 19/19, belowEditor 7/7, session_start 10/11, session_switch 9/9, getSessionName 41/41, getCwd 201/213, onEntryAppended 5/5; theme probe matches known-good. | Re-pin only; `OMP_PIN` / `omp_pin=` moved to 19.9.0, render stamp fixtures re-pinned (deliberate-drift fixtures keep stale stamps). |
| Tern 1.0.5 → 1.0.7 (2026-12-30) | Compatible; re-pin + regenerated defs. `tern --version` → 1.0.7 (`e66a2e0`); span v1.0.6/v1.0.7. Regenerated `tern.d.luau` 173,593 bytes (sha256 `19340351…`, 3,551 lines) vs committed 1.0.5 defs 173,326 bytes (sha256 `a110e87d…`, 3,549 lines): diff 6 insertions / 4 deletions, all comment-only; all used APIs present. | Re-pin only: `tern.d.luau` regen; no code changes. |
| omp 19.9.0 → 19.9.1 (2026-12-31) | Compatible; no renderer logic changes required for the pin. Official compare `b07ddb6` → `a1f4b25` shows no used widget, theme, session event or usage-cache contract changes. Binary census vs 19.9.0, literal API counts identical 19/7/11/9/41/213/5 for `setWidget`, `belowEditor`, `session_start`, `session_switch`, `getSessionName`, `getCwd`, `onEntryAppended`. PTY `belowEditor` factory works; theme keys `[dark,depth,italics,json,name,symbols]`; truecolor dark titanium; `fg(text)` reset-only; `sessionManager` keys `[onEntryAppended]` with `getSessionName`/`getCwd` on prototype; re-registration restores single widget on `/new`, `/resume` switch not exercised. Tern 1.0.7 (`e66a2e0`) unchanged; regenerated defs 173,593 bytes identical. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.9.1 (2026-12-31). No renderer logic changes required. |
| omp 19.9.1 → 19.9.2 (2027-01-02) | Compatible; re-pin only. Single release v19.9.2. Census 19.9.1→19.9.2: setWidget 19/19, belowEditor 7/7, session_start 11/11, session_switch 9/9, getSessionName 41/41, getCwd 213→214, onEntryAppended 5/5. Theme probe on 19.9.2 via ctx.ui.theme matches known-good; 19.9.1 control probe identical (fg("text") theme-env dependent). No renderer changes. | Re-pin only: `OMP_PIN`/`omp_pin=` → 19.9.2 (2027-01-02). |
| Tern 1.0.7 → 1.0.8 (2027-01-02) | Compatible with fix; re-pin + regenerated defs + async fs.write adaptation. `tern --version` → 1.0.8 (`17a8e81`); single step. Regen 175,422 bytes (sha256 `0c77acdd…`, 3,580 lines) vs 1.0.7 173,593 bytes (`19340351…`, 3,551 lines): +41/-12; removed = 7 comments, 3 widenings, 2 declarations (fs.write/fs.remove → Awaitable<nil>). All used APIs present. `lib/bridge.luau` writers now settle via :next with read-back in callback; `window.luau` callers take done(landed, cx). | Re-pin + `tern.d.luau` regen + `lib/bridge.luau` awaitable adaptation. |


## 4. Future-update procedure

On any asl release **or** omp/Tern host upgrade, work through this list and
update §1–§2 in the same change:

- [ ] **Step 0 — pin check:** run `scripts/check-pins.sh`; on DRIFT, re-audit
      per below and update pins (machine-readable block in §2).
- [ ] **Version numbers (lockstep):** bump ALL THREE version surfaces plus this
      file in ONE commit: renderer `packages/omp-renderer/package.json:3`,
      `plugin.toml:4`, and `host.luau` `PLUGIN_VERSION`, then tag `vX.Y.Z`.
      The `release.yml` tag guard fails the release if tag != any surface, so
      drift cannot ship silently (adopted 2026-12-15, replacing the earlier
      pending/sync-by-comment state).
- [ ] **Re-pin hosts:** record omp/Tern versions with date + commit beside
      the existing pin comments; update the table in §2.
      Bump `packages/omp-renderer/src/pins.ts` (`OMP_PIN`/`TERN_PIN`) and the
      §2 machine block together — `test/pins.test.ts` enforces the sync.
- [ ] **Regen Tern defs:** regenerate `tern.d.luau`, diff it, and confirm
      every used API is still present with the same signature.
- [ ] **Re-probe omp theme facade:** `fg()` tokens incl. `text`, `dark`
      flag, facade key set (expected: `name/dark/depth/symbols/json`, plus
      `italics` since 19.6.x). Note: homebrew `luau-analyze` cannot parse
      the shipped defs — expect the known 5-warning `window.luau` baseline,
      no new ones.
- [ ] **Re-probe sessionManager enumerability:** `Object.keys()` is
      `[onEntryAppended]`; `getSessionName`/`getCwd` live non-enumerable on
      the prototype — code must not rely on enumeration.
- [ ] **Widget lifetime:** confirm the widget survives `/new`, `/resume`,
      and session switch (re-register on `session_switch` if removed).
- [ ] **kv landing test:** toggle Rotate Subs via the palette, verify
      `asl/config` in kv and `config.json` agree, then **restore** the
      original setting. Never test with keys; no key files are read or written by the quota mirror.
- [ ] **Checks:** `pnpm -C packages/omp-renderer typecheck` and
      `pnpm -C packages/omp-renderer test:run` green; confirm the pane
      `asl` stamp matches the renderer version actually installed
      (`~/.omp/plugins/node_modules`), not just the repo.
- [ ] **Paired rollout (quota mirror):** install the matching npm version and restart all readers before `scripts/deploy-tern.sh "$ver"`; rollback reverses the order — prior Tern snapshot, then prior npm, restarting together.
- [ ] **Tern snapshot deploy (post-release, after host install):** run
      `scripts/deploy-tern.sh <ver>` — cuts the frozen snapshot dir from the
      `v<ver>` tag (`git archive` → `agent-statusline-v<ver>`), verifies the
      tag's and the snapshot's `PLUGIN_VERSION` against `<ver>`, flips
      `agent-statusline.path`, and reloads the plugin (`--skip-reload` to
      defer). This closes the #50 gap: on 0.2.31 the Tern half stayed on the
      previous version because this step was manual.
- [ ] **Tern live-proof leg (required on every Tern re-pin):** production
      Tern sets `TERM_PROGRAM=tern` and `TERM_PROGRAM_VERSION=<ver>` itself
      for the sessions it hosts. In a bare isolated tmux harness neither is
      present (tmux overwrites `TERM_PROGRAM` with `tmux`), so `versions.ts`
      resolves the Tern leg to `null`, `pinDrift()` makes no Tern claim, and
      "no pins-drift row" is **vacuous for tern** — it proves the omp leg
      only. Simulate Tern by setting the env **inside the pane command**, not
      as an env prefix before `tmux` (tmux always overwrites `TERM_PROGRAM`):

      ```sh
      # (a) mismatch leg — wrong Tern version must render the drift row
      tmux -L asl-proof-mismatch new-session -d -x 170 -y 50 -s proof \
        "env TERM_PROGRAM=tern TERM_PROGRAM_VERSION=0.9.61 omp --session-dir /tmp/asl-proof-sessions-mismatch"
      # full scrollback (-S -300); plain capture-pane -p can miss statusline rows
      tmux -L asl-proof-mismatch capture-pane -p -S -300 -t proof

      # (b) at-pin leg — repeat on a fresh socket/dir with TERM_PROGRAM_VERSION=<pin>
      ```

      - **(a) Mismatch leg:** with a deliberately wrong
        `TERM_PROGRAM_VERSION`, assert within the first 60 s that the
        versions row renders `tern <wrong>` (e.g.
        `󰚦 omp 19.8.6 · asl 0.2.17 · tern 0.9.61`) and the exact drift row
        `⚠ pins drift: tern <wrong> ≠ <pin> — VERSIONS.md §4` appears; then
        confirm the drift row disappears by ~60–90 s while the `tern` stamp
        persists. The 60 s visibility window is anchored at `session_start`
        and the row is dropped on the next 30 s tick, so wait ~75–90 s, not
        65 s.
      - **(b) At-pin leg:** launch with `TERM_PROGRAM_VERSION=<pin>` and
        assert the versions row renders `tern <pin>` and no `pins drift`
        line appears in the pane or its scrollback (`grep -c "pins drift"`
        equals 0) after ≥75 s. A bare tmux run that never rendered a `tern`
        stamp does not satisfy this step.
      - **Isolation/cleanup:** use only an isolated tmux socket
        (`-L <sock>`), never the default socket; kill only that server
        (`tmux -L <sock> kill-server`) and delete the temporary
        `--session-dir` trees.
