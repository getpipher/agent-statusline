# Per-window spend implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show `· $X.XX TOKENS` per quota window on the omp TUI widget, the Tern sidebar widget, and a `Cost` column in the host panel, attributed by exact interval join.

**Architecture:** `scripts/money-scan.mjs` records `message.provider`/`model` per entry and, given window boundaries transported via the `ASL_WINDOWS` spawn env var, aggregates `byWindow` with the `resetMs - len <= ts < resetMs` join. `lib/money.luau` validates `byWindow` and the host attaches `usd`/`tokens` onto each snapshot window; all pollers stay unchanged. Renderers read `usd`/`tokens` off each window and hide the segment when absent.

**Tech Stack:** Node ≥20 (`node:test`, `node:sqlite`, `node --test`), TypeScript (omp renderer, `pnpm test:run` + `pnpm typecheck`), Luau (`luau test/*.test.luau` via CI).

**Spec:** `docs/superpowers/specs/2026-12-25-per-window-spend-design.md`

## Global Constraints

- Missing data hides the segment entirely — never `$0.00`, `—`, or `0` placeholders (omit, never placeholder).
- `usd`/`tokens` are parsed only when finite, never defaulted to 0 (read.ts `num()` semantics; `windowSeg` gates on `w.usd !== undefined`).
- No status-pill change: `tern.chrome.status` quota pill stays compact (~21-char ellipsis cap), no money segment.
- Providers only: zai, GO (snapshot key `opencode`), codex, stencil. Provider value → snapshot key map: `stencil`, `zai`, `codex` as-is, `opencode-go` → `opencode`; unknown providers stay in global totals only, never in `byWindow`.
- omp tests run from `packages/omp-renderer` via `pnpm test:run` + `pnpm typecheck`.
- Window duration when a poller emits no `durationMs` (only codex does) is resolved by `lib/windows.luau` `lenFor(w)` — the host, never the scan, owns duration inference.
- No version bump in this plan (release is a separate gated step).

## Review Focus

1. **Reset-boundary crossing** — a `MONTH` anniversary reset near month-end or a `5hrs` reset landing mid-minute: entries just before/after the boundary must land in exactly one window or none, never both. Pinned in Task 1 (step 1: boundary entries at `resetMs - len` and `resetMs`, plus pre/post boundary).
2. **Stale/absent snapshot window + `byWindow` arrival race** — a money patch lands after a quota window's `resetMs` rolled past; host must attach only to windows whose `resetMs` still covers the scan's `asOfMs`, else a stale segment shows against a new window. Pinned in Task 2 (step 1: stale-window hide case).
3. **Non-finite / non-number `usd`/`tokens` in snapshot JSON** — `NaN`, `"1.5"`, `null`, or `Infinity` written by a buggy host must not render `$NaN.00`. Pinned in Task 3 (step 1: `usd: "1.42"`/`null`/`1e999` and `tokens: "620"` hide cases; `tokens: 0` with finite `usd` renders `$X.XX` plus `" 0"` token part, never special-cased).
4. **Unmapped provider value in session files** — `message.provider` absent, `Anthropic`, or a future provider must stay in global totals and not crash the scan or create a `byWindow` entry. Pinned in Task 1 (step 1: unknown/absent provider case).
5. **Empty `byWindow` / scan with no windows supplied** — when the host passes no `ASL_WINDOWS` (fresh start before any poller lands), scan must still emit valid output with `byWindow` absent and all existing aggregates unchanged. Pinned in Task 1 (step 1: no-env case) and Task 2 (validator accepts absent `byWindow`).

---

### Task 1: money-scan — record provider/model, emit `byWindow` by interval join

**Files:**
- Modify: `scripts/money-scan.mjs:33-41, 94-99, 119-166, 168-221` (add `providerKey`/`recordWindow` helpers, `entries` gains `provider`/`model` columns, `summarize` gains `byWindow`; argv guard unchanged — still exactly `[worker, root]`)
- Test: `test/money-scan.test.mjs:12-16, 31-52` (extend `msg()` helper, add `run()` env option, new tests)

**Interfaces:**
- Consumes: existing entry shape — `entry.message.usage.cost.total` (finite gate at line 97), `timestamp(entry.timestamp)`, `tokens(usage)` (lines 33-41), `checkedBucket(usd, tokens)` (lines 119-122).
- Produces: `scan(root, windowsSpec)` where `windowsSpec: { providerKey: { label: { resetMs: number, lenMs: number } } } | null`. Stdout JSON gains `byWindow: { [providerKey: string]: { [label: string]: { usd: number, tokens: number } } }` (only providers/labels with at least one attributed entry; absent entirely when `windowsSpec` is null/empty — Task 2's validator requires this).
- Transport (pinned): `ASL_WINDOWS` env var, JSON-encoded by the host (`lib/money.luau` Task 2), parsed by the scan at the top-level `try` block; argv stays exactly `[worker, root]` (`#argv == 3` guard unchanged, `test/money-poll.test.luau` asserts it). The scan maps entry `message.provider` through `PROVIDER_KEYS = { stencil: 'stencil', zai: 'zai', codex: 'codex', 'opencode-go': 'opencode' }`; unknown/absent → no `byWindow` attribution (global totals only).
- Interval join (body given — algorithm not determined by signature+tests): for each entry with finite `usd`, compute `ts = timestamp(entry.timestamp)`; if `ts === null` skip `byWindow` attribution (existing totals behavior unchanged). For each `(providerKey, label)` in `windowsSpec` matching the entry's mapped provider: if `resetMs - lenMs <= ts && ts < resetMs`, add `usd`/`tokens` to `byWindow[providerKey][label]` via `checkedBucket` accumulation. The join is independent per label: an entry is attributed to every window whose `[resetMs - lenMs, resetMs)` interval contains it — e.g. a 5hrs interval lies inside the same provider's 7DAY/MONTH intervals, so one entry legitimately belongs to several windows. Assert-free, do not error.

- [ ] **Step 1: Write the failing test**

Extend `msg()` at `test/money-scan.test.mjs:13` to carry provider/model: `const msg = (id, total, totalTokens, timestamp, provider, model) => ({ type: 'message', id, timestamp, message: { role: 'assistant', provider, model, usage: { totalTokens, cost: { total } } } })` (omitting `provider`/`model` when `undefined`).
Add a `windows` option to `run()` (line 31): when set, pass `env: { ...process.env, TZ: tz, ASL_WINDOWS: JSON.stringify(windows) }` instead of the plain env object at line 49.
Add three tests:

```js
test('attributes spend by exact interval join, not rolling bucket', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  const len = 5 * 3600_000;
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('at-start', 1, 10, new Date(resetMs - len).toISOString(), 'zai', 'glm-5'),
    msg('before', 2, 20, new Date(resetMs - len - 1).toISOString(), 'zai', 'glm-5'),
    msg('at-reset', 3, 30, new Date(resetMs).toISOString(), 'zai', 'glm-5'),
    msg('inside', 4, 40, new Date(resetMs - 1000).toISOString(), 'zai', 'glm-5'),
    msg('unknown', 5, 50, new Date(resetMs - 1000).toISOString(), 'anthropic', 'claude'),
    msg('no-provider', 6, 60, new Date(resetMs - 1000).toISOString()),
  ]);
  const ledger = result(run(root, { windows: { zai: { '5hrs': { resetMs, lenMs: len } } } }));
  assert.deepEqual(ledger.byWindow, { zai: { '5hrs': bucket(5, 50) } });
  assert.equal(ledger.repo.usd, 21); // all entries still counted globally
});

test('maps opencode-go to opencode and drops unknown providers', (t) => {
  const root = fixture(t);
  const resetMs = Date.parse('2026-12-22T18:27:00.125Z');
  writeSession(root, 'repo/session.jsonl', [
    session('/private/repo'),
    msg('go', 1, 10, new Date(resetMs - 1000).toISOString(), 'opencode-go', 'deepseek'),
    msg('other', 2, 20, new Date(resetMs - 1000).toISOString(), 'opencode', 'x'),
  ]);
  const ledger = result(run(root, { windows: { opencode: { '5hrs': { resetMs, lenMs: 5 * 3600_000 } } } }));
  assert.deepEqual(ledger.byWindow, { opencode: { '5hrs': bucket(1, 10) } });
  assert.equal(ledger.entries, 2);
});

test('no ASL_WINDOWS still emits valid output without byWindow', (t) => {
  const root = fixture(t);
  writeSession(root, 'repo/session.jsonl', [session('/private/repo'), msg('one', 2, 20, asOf)]);
  const ledger = result(run(root));
  assert.equal(ledger.byWindow, undefined);
  assert.deepEqual(ledger.day, bucket(2, 20));
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `node --test test/money-scan.test.mjs`
Expected: FAIL — `ledger.byWindow` is `undefined` on the first two tests (`AssertionError: expected ... got undefined`).

- [ ] **Step 3: Implement in `scripts/money-scan.mjs`**

Add `PROVIDER_KEYS` map and `parseWindowsSpec()` (env `ASL_WINDOWS`; malformed JSON or non-object → `null`, never throw). Add `provider`/`model` columns to the `entries` table (`scripts/money-scan.mjs:179-182`, `addEntry` at line 188) — store the raw provider string (`TEXT` via `?` binding; null when absent). In `record()` (lines 195-204), pass `entry.message.provider`/`entry.message.model` through. In `summarize(db, asOfMs, windowsSpec)`, after the existing `byRepo` assembly, build `byWindow` by SQL aggregation per `(provider, label)` using the interval predicate on `stamp` — only when `windowsSpec` is non-null and non-empty. Emit `byWindow` only then, via the same `header`/`tail` streaming pattern (lines 140-165) but appended as a final top-level key after `byRepo` closes. Guard: `stamp` may be NULL (unparseable timestamp) — `WHERE stamp IS NOT NULL` for `byWindow` only; existing totals unchanged. Thread `windowsSpec` through `scan(root, windowsSpec)` (line 168) and read it once in the top-level `try` (lines 213-216).

- [ ] **Step 4: Run test to verify it passes**

Run: `node --test test/money-scan.test.mjs`
Expected: PASS — all tests green, including the pre-existing exact-window/midnight/DST/oversize suites (no regression: `byWindow` absent without env, aggregates byte-identical).

- [ ] **Step 5: Commit**

```bash
git add scripts/money-scan.mjs test/money-scan.test.mjs
git commit -m "feat(money-scan): emit byWindow via exact interval join"
```

---

### Task 2: Luau wiring — validator accepts `byWindow`; host attaches `usd`/`tokens` to snapshot windows

**Files:**
- Modify: `lib/money.luau:10-13, 56-94, 150-165` (add `byWindow` to `RESULT_FIELDS`, validate it, build `ASL_WINDOWS` env from current snapshot windows, pass `env` to `tern.process.spawn`)
- Modify: `host.luau:30-52` (attach `usd`/`tokens` from `snapshot.money.byWindow` onto provider windows in `publish()`/`mergeProvider`, before `tern.kv.set`)
- Test: `test/money-poll.test.luau` (extend `fixture()` with `byWindow`, add validator + env-shape assertions)

**Interfaces:**
- Consumes: Task 1's stdout shape — `byWindow?: { [providerKey: string]: { [label: string]: { usd: number, tokens: number } } }`; host snapshot provider shape `{ windows: { label, usagePct, elapsedPct, paceOverSec, resetMs, durationMs? }[] }` (all four pollers, `lib/quota_*.luau`); `windows.lenFor(w)` (`lib/windows.luau:59-70`) for duration inference.
- Produces: `readPatch` accepts `byWindow` when every nested bucket passes `validBucket` (lines 24-34) — absent `byWindow` still valid. `poll()` builds `env = { ASL_WINDOWS = <json string> }` (or omits `env` when no snapshot windows exist yet) and passes it as `opts.env` to `tern.process.spawn` (tern.d.luau `SpawnOptions.env: { [string]: string }?`). Snapshot windows gain optional `usd`/`tokens` (finite numbers only) in `host.luau` before publish; a window with no matching `byWindow` entry keeps no `usd`/`tokens` keys (never `0`).

- [ ] **Step 1: Write the failing test**

In `test/money-poll.test.luau`, extend `fixture()` (lines 106-119) to include `byWindow = { zai = { ["5hrs"] = { usd = 3.5, tokens = 120 }, opencode = { MONTH = { usd = 1, tokens = 2 } } }`. Add assertions after the first successful publish: `assert(patch.byWindow.zai["5hrs"].usd == 3.5, "byWindow must survive readPatch")`. Add a validator negative case to the existing `for _, invalidate in {...}` loop (lines 240-247): `function(part) part.byWindow = { zai = { ["5hrs"] = { usd = "x", tokens = 1 } } } end` → expect failure. Add an env-shape assertion inside the mocked `tern.process.spawn` (lines 48-67): capture `opts.env` and assert `opts.env == nil or type(opts.env.ASL_WINDOWS) == "string"` and, when present, decoding it yields a table whose values have numeric `resetMs`/`lenMs`. Add a stale-window hide test for `M.attachSpend` (new pure export, see Step 3): call it with `fixture()`'s `byWindow` and windows `{ { key = "zai", windows = { { label = "5hrs", resetMs = epochMs + 3600000 } } } }` (fresh → `usd == 3.5, tokens == 120`) and a second window with `resetMs = epochMs - 1` (expired → no `usd`/`tokens` keys). Assert both.

- [ ] **Step 2: Run test to verify it fails**

Run: `luau test/money-poll.test.luau`
Expected: FAIL — `byWindow` rejected by `RESULT_FIELDS` (`readPatch` returns nil) or `opts.env` absent.

- [ ] **Step 3: Implement in `lib/money.luau` and `host.luau`**

`lib/money.luau`: add `byWindow = true` to `RESULT_FIELDS` (line 10-13); in `readPatch`, when `part.byWindow ~= nil`, require `type(part.byWindow) == "table"` and validate every `providerKey → label → bucket` with `validBucket`, else return nil. Add pure export `M.attachSpend(byWindow: any, now: number, providers: { { key: string, windows: { any } } }): ()` that, for each provider/window, sets `w.usd`/`w.tokens` only when `byWindow[key][w.label]` is a finite-bucket table AND `w.resetMs > now` (expired windows get no attachment — Review Focus #2); returns nothing, mutates the window tables. In `poll()`, before `tern.process.spawn` (line 150), build the spec from a new module-level `M.setWindows` hook: the host registers a callback returning the current snapshot windows; `poll()` maps each `{ label, resetMs, durationMs }` through `windows.lenFor` (require `./windows`) into `{ [providerKey] = { [label] = { resetMs = w.resetMs, lenMs = len } } }`, JSON-encodes it (`tern.json.encode`, `pcall`-guarded; on encode failure omit `env` — scan then emits no `byWindow`), and passes `env = { ASL_WINDOWS = encoded }` in spawn opts only when non-empty. Keep argv exactly 3 elements — do not add a positional arg.
`host.luau`: in `publish()` (lines 30-41), after computing `snapshot`, call `money.attachSpend(snapshot.money and snapshot.money.byWindow, epochMs(), { { key = "zai", windows = snapshot.zai and snapshot.zai.windows }, { key = "opencode", windows = snapshot.opencode and snapshot.opencode.windows }, { key = "codex", windows = snapshot.codex and snapshot.codex.windows }, { key = "stencil", windows = snapshot.stencil and snapshot.stencil.windows } })` before `tern.kv.set`; pass `nil` providers/windows when absent (guard inside `attachSpend`). Register `money.setWindows` at host startup (after `snapshot` init, lines 82-92) with a callback reading the four current provider tables and returning the same shape — `lib/money.luau` owns `lenFor`/`ASL_WINDOWS` encoding; `host.luau` owns only the provider enumeration. Do not add `usd`/`tokens` to poller patch tables.

- [ ] **Step 4: Run test to verify it passes**

Run: `luau test/money-poll.test.luau`
Expected: PASS — "Money poll lifecycle passed" (validator accepts valid `byWindow`, rejects malformed, env passed when windows known).

- [ ] **Step 5: Commit**

```bash
git add lib/money.luau host.luau test/money-poll.test.luau
git commit -m "feat(host): attach byWindow spend to snapshot quota windows"
```

---

### Task 3: omp renderer — parse `usd`/`tokens`, render Option A segment

**Files:**
- Modify: `packages/omp-renderer/src/read.ts:16-22, 97-105` (`AslWindow.usd?`/`tokens?`, parse in `window_()`)
- Modify: `packages/omp-renderer/src/render.ts:124-136` (`windowSeg` inserts the segment)
- Modify: `packages/omp-renderer/test/fixtures/full-snapshot.json` (add `usd`/`tokens` to zai `5hrs` window)
- Test: `packages/omp-renderer/test/render.test.ts:49-72` (update `EXPECTED_FULL` zai `5hrs` row; add hide-segment + parse-edge tests)

**Interfaces:**
- Consumes: Task 2's snapshot windows — `usd?: number, tokens?: number` on each `AslWindow` (JSON numbers only).
- Produces: `AslWindow` gains `usd?: number; tokens?: number` (finite-only via `num()`, lines 81-83; absent when missing/non-finite — never defaulted to 0). `windowSeg` (render.ts:124) inserts, between the head and the dim ` (` paren: `theme.fg("dim", " · ")`, `theme.fg("success", "$" + w.usd.toFixed(2))`, and when `w.tokens !== undefined`, `theme.fg("dim", " " + fmtTokens(w.tokens))` — using the existing `fmtTokens` (render.ts:22-27). When `w.usd === undefined` the three pieces are omitted entirely (byte-identical to today's rows).

- [ ] **Step 1: Write the failing test**
In `full-snapshot.json`, add `"usd": 1.42, "tokens": 620000` to the zai `5hrs` window.
Add tests after the full-snapshot test:
1. Hide-segment: clone `snap`, delete `usd`/`tokens` from the first zai window → rendered row equals the pre-change grammar (no `$`, no ` · $` segment).

Update `EXPECTED_FULL` row 4 (render.test.ts:64) to the exact concatenation (same helper pattern as the current line 64):
`windowRow("zai", `${acc("5hrs 16%/26%")}${dim(" · ")}${ok("$1.42")}${dim(" 620.0K")}${dim(" (")}${ok("30m under")}${dim(" · ")}${dim("3h 42m")}${dim(" · 13:42")}${dim(")")}`)` — segment is `dim(" · ")` + `ok("$1.42")` + `dim(" 620.0K")` (fmtTokens(620000) = "620.0K"), then the existing ` (`.
2. Parse edges: `parseSnapshot` on a raw JSON string with `usd: "1.42"`, `usd: null`, `tokens: "620"` → parsed window has `usd`/`tokens` undefined; with `usd: 1.42, tokens: 0` → `usd === 1.42` and `tokens === 0` (0 is finite, so the segment renders `$1.42` plus token part `" 0"` from `fmtTokens(0)` — do not special-case 0). With `usd: 1e999` (parses to `Infinity`) → `usd` undefined.
- [ ] **Step 2: Run test to verify it fails**

Run: `pnpm -C packages/omp-renderer test:run`
Expected: FAIL — `EXPECTED_FULL` mismatch (no `$1.42` segment) and parse-edge assertions fail (window_ drops/doesn't carry `usd`).

- [ ] **Step 3: Implement in `read.ts` and `render.ts`**

`read.ts`: add `usd?: number; tokens?: number` to `AslWindow` (lines 16-22); in `window_()` (lines 97-105), return `{ ..., usd: num(w.usd), tokens: num(w.tokens) }` (spread/assign only when defined — `num()` already returns `undefined` for non-finite).
`render.ts`: in `windowSeg` (lines 124-136), build the head first, then `if (w.usd !== undefined) parts.push(theme.fg("dim", " · "), theme.fg("success", \`$${w.usd.toFixed(2)}\`)); if (w.tokens !== undefined) parts.push(theme.fg("dim", \` ${fmtTokens(w.tokens)}\`))`, then the existing ` (…)` tail. Keep the join order exactly: head, [segment], ` (`, pace, ` · `, reset, ` · abs`, `)`.

- [ ] **Step 4: Run test to verify it passes**

Run: `pnpm -C packages/omp-renderer test:run && pnpm -C packages/omp-renderer typecheck`
Expected: PASS — full suite + typecheck green; EXPECTED_FULL matches byte-for-byte.

- [ ] **Step 5: Commit**

```bash
git add packages/omp-renderer/src/read.ts packages/omp-renderer/src/render.ts packages/omp-renderer/test/fixtures/full-snapshot.json packages/omp-renderer/test/render.test.ts
git commit -m "feat(omp-renderer): render per-window spend in windowSeg"
```

---

### Task 4: Tern widget mirror — `windowRowsFrom` text gains `· $X.XX TOKENS`

**Files:**
- Modify: `window.luau:22, 241-264` (`AslWindow` type gains `usd?: number, tokens?: number`; `windowRowsFrom` text builder)
- Test: manual verification only — no CI covers `window.luau` rendering (per spec "Left to builder"). Add no automated test; the verification step below is the gate.

**Interfaces:**
- Consumes: Task 2's snapshot windows — `w.usd`/`w.tokens` (finite numbers or absent), already attached by host `publish()`.
- Produces: `windowRowsFrom` (window.luau:241) row `text` = `<pct>/<elapsed>%` + (`· $X.XX TOKENS` when `type(w.usd) == "number"`) + ` (<pace> · <reset> · <abs>)`. `fmtTokens` (lib/format.luau:33-42) and `formatMoney` (lib/format.luau:44-46) already exist — reuse both; do not add helpers.

- [ ] **Step 1: Implement the change**

Extend the `AslWindow` type (window.luau:22) with `usd: number?, tokens: number?`. In `windowRowsFrom` (lines 249-258), after the head and before `.. " ("`, insert:
`.. (if type(w.usd) == "number" then " · $" .. format.formatMoney(w.usd) .. (if type(w.tokens) == "number" then " " .. format.fmtTokens(w.tokens) else "") else "")`.
When `usd` is absent the text is byte-identical to today. Use `if` expressions (existing file style, e.g. line 248 `w.elapsedPct or 0`) — no new function.

- [ ] **Step 2: Verify by reload (manual — no CI)**

Run: `tern plugin reload agent-statusline`
Expected: the Tern sidebar quota widget shows the active provider's rows with `· $X.XX TOKENS` before the pace parens, e.g. `5hrs 4%/11% · $1.42 620.0K (21m under · 4h 24m · 13:12)` for a window with spend; windows with no spend show the old form with no `· $` segment. Confirm the status pill is unchanged (no money segment).

- [ ] **Step 3: Commit**

```bash
git add window.luau
git commit -m "feat(window): mirror per-window spend in sidebar widget rows"
```

---

### Task 5: Host panel — `panelWindows` gains `Cost` column

**Files:**
- Modify: `host.luau:253-289` (`panelWindows`: add `Cost` column def + row cell)
- Test: manual verification only — no CI covers `host.luau` panel rendering. Add no automated test; the verification step below is the gate.

**Interfaces:**
- Consumes: Task 2's snapshot windows — `w.usd`/`w.tokens` (finite numbers or absent).
- Produces: `panelWindows` cols gain `{ id = "cost", head = "Cost" }` (after `pace`, before `resets`); each row gains a fifth cell: `ui.span("$" .. format.formatMoney(w.usd) .. (if type(w.tokens) == "number" then " · " .. format.fmtTokens(w.tokens) else ""), "dim")` when `type(w.usd) == "number"`, else an empty `{}` cell (dim/empty when absent — never `$0.00`).

- [ ] **Step 1: Implement the change**

In `panelWindows` (host.luau:253-289), insert `{ id = "cost", head = "Cost" }` into the `cols` array (line 254-259) after the `pace` entry, and in the row construction (lines 275-280) add the cost cell between the pace cell and the resets cell, using the finite-number gate above. Reuse `format.formatMoney`/`format.fmtTokens` (already required at host.luau:16).

- [ ] **Step 2: Verify by reload (manual — no CI)**

Run: `tern plugin reload agent-statusline`, open the Status Panel.
Expected: "Quota windows" table has five columns (Window / Usage / Pace / Cost / Resets); Cost reads `$1.42 · 620.0K` for a window with spend and is empty for a window without spend; no `$0.00` anywhere.

- [ ] **Step 3: Commit**

```bash
git add host.luau
git commit -m "feat(panel): add Cost column to Quota windows table"
```

---

### Task 6: Final verification

**Files:** none (verification only; do not edit).

- [ ] **Step 1: Run the full gates**

Run:
```bash
node --test test/money-scan.test.mjs
pnpm -C packages/omp-renderer test:run
pnpm -C packages/omp-renderer typecheck
luau test/money-poll.test.luau
luau test/money-view.test.luau
luau test/quota-stencil.test.luau
luau test/quota-codex-poll.test.luau
luau test/quota-watchdog.test.luau
luau test/quota-keys.test.luau
luau test/quota-keys-robustness.test.luau
luau test/quota-ompauth.test.luau
```
( Luau commands exactly as `.github/workflows/ci.yml:45-59` downloads luau 0.751 first — run the same `curl`/`sha256sum -c`/`unzip` preamble if `luau` is not on PATH.)
Expected: all green.

- [ ] **Step 2: Sanity-check the diff**

Run: `git log --oneline -5` to confirm the five task commits, then `git diff --stat HEAD~5..HEAD` and confirm the change set is only: `scripts/money-scan.mjs`, `test/money-scan.test.mjs`, `lib/money.luau`, `host.luau`, `window.luau`, `test/money-poll.test.luau`, `packages/omp-renderer/src/{read,render}.ts`, `packages/omp-renderer/test/{render.test.ts,fixtures/full-snapshot.json}` — no version files (`plugin.toml`, `packages/omp-renderer/package.json`, `PLUGIN_VERSION` in host.luau) touched.

- [ ] **Step 3: Confirm no version bump**

Run: `git diff HEAD~5..HEAD -- plugin.toml packages/omp-renderer/package.json host.luau | wc -l` → `0` (host.luau carries `PLUGIN_VERSION` in lockstep — a bump there would slip through a plugin.toml/package.json-only diff). Release (tag → release.yml → npm) is a separate gated step per Global Constraints.

- [ ] **Step 4: Commit (only if Step 2/3 surfaced a fix)**

If verification required a code fix, commit it as its own `fix: …` commit; otherwise no commit — the plan ends here.
