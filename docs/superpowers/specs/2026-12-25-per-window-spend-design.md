# Per-window spend — Option A money + tokens on quota rows (omp + Tern mirror)

## Intent / why

Quota rows currently show only usage %, elapsed %, pace, and reset time, e.g.
`stencil 5hrs 4%/11% (21m under · 4h 24m · 13:12)`. Money and token spend exist
only as global aggregates (REPO/DAY/7DAY/30DAY), so a user can see how much a
provider has cost overall but not how much has burned inside the window they
are currently spending against.

Users want burn visible per provider per quota window (5hrs, 7DAY, MONTH for
GO) so they can see cost against each limit as it accrues, and can tell at a
glance whether a window is expensive because of heavy use or because of a few
costly calls. This design adds that segment to the quota row itself, on both
surfaces, without changing what the pollers fetch or what the status pill shows.

## Goals

- Every quota window row shows `· $X.XX TOKENS` after the `%/%` head, on both
  the omp TUI widget and the Tern sidebar quota widget.
- Spend is attributed to the actual quota window interval
  (resetMs - duration .. resetMs), not a rolling approximation, so a reset
  boundary is honoured: spend from the previous window is not counted in the
  new one.
- Missing data hides the segment entirely — never `$0.00`, `—`, or `0`
  placeholders (repo contract: omit, never placeholders).

## Non-goals / anti-goals

- No provider-API cost parsing (pollers return only % + reset; zai
  usage/currentValue are counts, not dollars).
- No status-pill change: Tern `tern.chrome.status` quota pill stays compact
  (~21-char ellipsis cap) and does not gain a money segment.
- No past-window history; current window only. No new tracking format.
- Host panel `Cost` column: **IN SCOPE** (added 2026-12-25, user-approved:
  "Approve, plus add the host panel Cost column"). `panelWindows` gains a
  `Cost` column (`$X.XX · TOKENS`, dim/empty when absent).

## Approaches considered

1. Exact interval join (CHOSEN): money-scan records `message.provider` per
   entry; host passes current windows' `resetMs` + duration into the scan;
   scan assigns each entry to the window where
   `resetMs - lenFor(label/durationMs) <= ts < resetMs`. Attribution is
   exact relative to each provider's own quota-window semantics: for windows
   without poller-declared `durationMs` (only codex provides one), duration
   is inferred by the same `lenFor`/`monthlyWindowMs` functions
   (`lib/windows.luau`) the host and the GO quota poller
   (`lib/quota_opencode.luau`) already use — MONTH resolves via the
   anniversary function, not a 30-day approximation.
2. Rolling per-provider aggregates (rejected): last-5h / last-7d buckets mapped
   to 5hrs/7DAY. Simpler, but includes previous-window spend right after a
   reset and `MONTH -> 30d` is a guess.
3. Provider APIs (rejected, dead): no cost/token fields in any poller response.

## Decided design

- `scripts/money-scan.mjs`: record `message.provider` + `message.model` per
  assistant entry alongside `usage.cost.total` and tokens. Emit
  `byWindow: { providerKey: { label: { usd, tokens } } }`. Provider value ->
  snapshot key mapping: `stencil`, `zai`, `codex`, `opencode-go` ->
  `opencode`; unknown providers stay in global totals only.
- Snapshot: host attaches `usd`/`tokens` onto each window object; pollers
  unchanged. `lib/money.luau` validator gains `byWindow` field. Duration for
  5hrs/7DAY/MONTH inferred via existing `lib/windows.luau` `lenFor` when
  poller emits no `durationMs` (only codex does).
- Rendering (Option A): omp `windowSeg` in `packages/omp-renderer/src/render.ts`
  inserts dim ` · ` + `success` `$X.XX` + dim ` TOKENS` between the heat head
  and the dim ` (` parenthetical. Tern `windowRowsFrom` in `window.luau`
  extends card-row `text` with the same `· $X.XX TOKENS` before the pace
  parenthetical. Types: add optional `usd?: number; tokens?: number` to
  `AslWindow` (read.ts), parsed only when finite, never defaulted to 0.
- Tests: money-scan fixtures gain `provider`; new `byWindow` assertions. omp
  fixtures gain `usd`/`tokens` — one present case, one hide-segment case.
  Luau poller tests untouched.

## Left to builder

- Verify `lib/money.luau` -> `money-scan.mjs` calling convention can pass
  window boundaries (resetMs + duration per provider/window); if not, fall
  back to Approach 2 and flag it.
- ~~Confirm `lenFor` MONTH anniversary semantics for GO `MONTH` window.~~
  Resolved (2026-12-25 final review): GO's MONTH duration resolves via
  `windows.lenFor` → `monthlyWindowMs(resetMs)` in `lib/windows.luau` — the
  same anniversary function the GO quota poller
  (`lib/quota_opencode.luau`) uses; attribution is exact relative to the
  poller's own window semantics.
- Manual Tern reload verification (no CI covers window.luau/host.luau
  rendering).
