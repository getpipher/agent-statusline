# omp Quota Mirror Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mirror all verified omp subscription reports in both statuslines without adding provider integrations, credentials or inferred quotas.

**Architecture:** A bounded host-side SQLite reader projects reports into a private reconciliation state. Tern publishes one grouped snapshot for both clients; an independent session scanner returns exact interval totals for revalidation at publication. Prepare readers and pure modules first, then switch host, scanner and Tern in one change.

**Tech Stack:** Node 24 built-ins (`node:sqlite`, `node:crypto`, `node:test`), Tern Luau, TypeScript, pnpm and existing CI.

**Spec:** [Quota subscriptions — mirror omp reports](../specs/2026-12-27-omp-quota-mirror-design.md) (approved design; read both documents).

## Global Constraints

- Baseline `docs/omp-quota-mirror@de53f00`; pin private report semantics to omp **19.8.14**. Permanent `usage.refreshInterval=1m`; local reread every 30 s; freshness `0 ≤ nowMs − fetchedAt ≤ 360000`. Neither cache retention, history, reads nor publication extend it.
- Tasks 3–8 require a recorded Task 2 single-instance idle PASS. Never relax the gate, mix sources or fall back to direct fetches. Staging and paired deployment require separate authorization; this plan grants none.
- No new dependencies. Node 24 runtime requirement on the host only; clients use the snapshot. No provider network, auth, secret or private config reads. No raw keys, payloads, account details, nonce, paths or SQL errors in diagnostics, clipboard or receipts. Fixtures use synthetic values only.
- Use canonical raw providers, never focused models, labels or durations as identity. No guessed windows, cadence, attribution or zero placeholders. Keep independent sections working through failure.
- For each commit use Python eval, not staging commands. Example for Task 1 (substitute each task’s exact touched paths and subject; include deletions):

```python
d = await commit.draft()
await d.only('scripts/quota-reports.mjs', 'test/quota-reports.test.mjs', '.github/workflows/ci.yml')
await d.commit('feat: project bounded omp quota reports read-only', ['- Validate complete report inventories without exposing account data'])
```

## Review Focus

1. Malformed limits must not confirm disappearance; explicit complete `[]` can (T1 `empty versus malformed`, T3).
2. A healthy aggregate trace cannot conceal missing guarded Stencil or a lost xAI product (T1 guarded fixture, T2 `xAI product loss`).
3. Rejoining with a retired timestamp must not resurrect a group (T3 `replay_after_retirement`).
4. A handle or duration change during scanning must clear spend, not reuse it (T6 `changed duration clears`, T8 race).
5. Stopped publishers must age out; unknown revisions must never revive legacy rows (T4 `stopped host`, T7).

---

## File map and order

1. `scripts/quota-reports.mjs` → `scripts/check-quota-mirror.mjs`: projection then independent acceptance gate.
2. After PASS: `lib/quota_groups.luau` → `packages/omp-renderer/src/{read,render,index}.ts` (T3–4); `scripts/money-scan.mjs` → `lib/money_intervals.luau` (T5–6, also needs T3); `lib/quota_view.luau` + `lib/bridge.luau` (T7 needs T3).
3. T8 joins all: `lib/quota_poll.luau`, `host.luau`, `window.luau`, `lib/money.luau`, scanner, removals and user docs. Each task owns its listed tests and CI entries. Run in numeric order; don't activate staged helpers early.

## Shared contract

```ts
type Limit = {id:string, label:string, status:string, windowId?:string, windowLabel?:string,
  usagePct?:number, durationMs?:number, resetMs?:number, usd?:number, tokens?:number};
type Report = {provider:string, handle:string, fetchedAt:number, limits:Limit[]};
type Group = Report & {name:string, availability:'fresh'|'degraded'|'stale'|'ambiguous'};
type Quota = {revision:2, state:'ok'|'unavailable'|'incompatible', groups:Group[]};
type Envelope = {state:Quota['state'], complete:boolean, reports:Report[]};
```

`snapshot.quota: Quota`; only the publisher adds spend. Source `window.resetsAt` → `resetMs`; omit absent optionals. Group order `zai`, `opencode-go` (GO), `openai-codex` (codex), `stencil`, `xai-oauth` (xai), then other raw IDs in UTF-8 byte order. Within provider retain VM-local ordinals (assign new handles in byte order); limits in T3 alias order then by stable ID. `config.rotateSubs: Record<string,boolean>` overrides legacy `rotZai/rotOpen/rotCodex/rotStencil` (zai/opencode/codex/stencil respectively, mapped to raw IDs); default on, preserve absent providers.

Pin the same fixture expectations in Luau and TS: `xai credits 42%/50% · $1.25 100K`, build/chat without spend, same aliases, rounding, heat and local time. For `start=resetMs-durationMs`, positive duration and `start ≤ nowMs < resetMs`, `elapsedPct=100*(nowMs-start)/durationMs`; with usage, `paceOverSec=durationMs*(usagePct-elapsedPct)/100000` (positive over, negative under per `lib/windows.luau:73-86`). Round only for display. Reset reached hides the limit; reset alone allows countdown and local time. Missing either bound omits elapsed, pace and spend, **not** fresh usage or safe status. Never infer from `MONTH` or `1w`.

**Display-only exception:** In both renderers, only grouped `opencode-go` monthly limits with usage, a future reset and no duration may use the previous UTC calendar month’s corresponding reset instant (clamp day, preserve milliseconds and time of day) as an estimated start. Apply the same active interval and unrounded math above. With 14 days left before 2026-02-28 UTC, show `25%/~55% (~9d 6h under …)` in neutral styling for the estimates. Supplied positive durations take precedence. Leave snapshot data, spend, warnings, heat, bars, compact pill and legacy rows unchanged.

### Task 1: Bound the private SQLite projection

**Files:** Create `scripts/quota-reports.mjs`, `test/quota-reports.test.mjs`; add the green command to `.github/workflows/ci.yml:23-30`.

**Interfaces:** `resolveProfile(env): string` → existing absolute `agent.db` (`lib/omp_auth.luau:14-30`: nonempty `PI_CODING_AGENT_DIR`, otherwise `$HOME/.omp/agent`). `readReports(dbPath,scopeKey,nowMs)` → `{state,complete:boolean,reports:Report[]}`; `Report={provider,handle,fetchedAt,limits:Limit[]}` before spend. Preserve separate copies for reconciliation.

- [ ] Verify against **19.8.14** writer/reader code before encoding fixtures: intended profile matches both processes, actual table/columns, anchored ordinary/versioned `usage_cache:report:` and `usage_cache:guarded-report:` grammar, discriminator uniqueness/stability across variants and accounts, complete vs partial/empty writes, status, fractions and timestamp units. Record only sanitized grammar and evidence in test comments. No auth inspection; stop on unverifiable required coverage.
- [ ] Write Node `node:test` cases with `node:assert/strict`, temporary `DatabaseSync` fixtures and synthetic sentinels:

```js
test('missing profile never falls through', () => {
  assert.throws(() => resolveProfile({PI_CODING_AGENT_DIR:'relative', HOME:'/tmp'}))
})
```

  Define `projectFixture(family,provider,limits)` locally: create a fresh temporary DB with the verified schema, insert one synthetic complete report in the named family at `1800000000000` (omit `limits` when undefined), call `readReports` with `Buffer.alloc(32,1)` at that time, close and remove the fixture in `finally`.

```js
test('empty versus malformed', () => {
  const project = limits => projectFixture('guarded-report','stencil',limits)
  const good = project([])
  assert.equal(good.complete,true)
  assert.deepEqual(good.reports[0].limits,[])
  for (const bad of [undefined,null,{},[null]]) {
    assert.deepEqual(project(bad),{state:'unavailable',complete:false,reports:[]})
  }
})
```

  Exercise committed WAL with writer open vs uncommitted changes, version/guard variants, same/different scopes and nonces, equal labels, retained/replayed rows, genuine `[]` vs missing/null/object/invalid member/duplicate ID, empty DB vs compatible empty inventory, locks, drift and every overflow. Assert exact projected objects, no sentinel in results/stdout/stderr or created missing DB.
- [ ] Run `node --test test/quota-reports.test.mjs` → missing module.
- [ ] Implement `readReports` with Node 24 `DatabaseSync` readOnly, 250 ms busy timeout, one short consistent read, close in finally. Require existing WAL sidecars for WAL mode; never immutable, copy or checkpoint. Cap 128 reports (probe 129), 64 limits each, 64 KiB/value before JSON expansion, 256 KiB encoded including newline. Validate array/type/count **before** expansion. Reject unsafe display strings (including status and window labels): ANSI escapes, C0/C1 controls or >128 UTF-8 bytes. Require positive safe integer milliseconds for fetch, reset and duration when supplied; fetch required and not in future. Omit null timing. Preserve source label/status; accept finite `usedFraction ≥ 0` only when `usagePct=100*usedFraction` is finite; never clamp overage. Test `1.25 → 125`, negative → no usage, fractional ms and ANSI → invalid report.
- [ ] Prove guarded Stencil in the reader: allow its reports only from the verified guarded family; test ordinary-only Stencil cannot satisfy coverage. Register private SQLite function returning HMAC-SHA256 hex over unambiguous `[provider,verifiedScope]` with 32-byte `scopeKey`; never select identities, keys or blobs. `ok/true` only for intact inventories. Reserve `ok/false` for scope ambiguity: omit all copies of affected providers. T3 treats unmatched previous groups in that case as ambiguous, not retired; only `ok/true` can confirm absence. Corruption, busy, overflow → `unavailable/false`; schema mismatch → `incompatible/false`; no raw errors.
- [ ] CLI: derive key privately via SHA-256 of `asl-quota-v2:` plus exactly 64 lowercase hex stdin characters. Host captures a separate Node `randomBytes(32).toString('hex')` nonce once per VM privately, reuses via `tern.process.run` stdin, 5000 ms (`tern.d.luau:405-415`); never persist/log. Emit one envelope only.
- [ ] Add the Node command to CI; rerun → all pass. Selective eval commit: `feat: project bounded omp quota reports read-only`.

### Task 2: Prove independent idle coverage before proceeding

**Files:** Create `scripts/check-quota-mirror.mjs`, `test/check-quota-mirror.test.mjs`; add the synthetic command to `.github/workflows/ci.yml:28-30`.

**Interfaces:** `evaluate(roster,samples): boolean` checks any nonempty roster; CLI additionally enforces known five. Roster JSON array of `{provider,slot:number,ids:string[]}`; samples `{wall,mono,inventory}` in ms using Task 1 with one in-memory random key.

- [ ] Write clock-controlled Node tests:

```js
test('no cache-defined roster', () => assert.equal(evaluate([], []), false))
test('xAI product loss blocks an otherwise advancing trace', () => {
  const ids = ['xai-oauth:credits:1w','xai-oauth:product:grokbuild:1w','xai-oauth:product:grokchat:1w']
  const roster = [{provider:'xai-oauth',slot:1,ids}]
  const samples = Array.from({length:121}, (_,i) => {
    const mono = i*15000, wall = 1800000000000+mono
    const limits = ids.map(id => ({id,label:id,status:'ok'}))
    const reports = [{provider:'xai-oauth',handle:'a'.repeat(64),fetchedAt:wall,limits}]
    return {wall,mono,inventory:{state:'ok',complete:true,reports}}
  })
  assert.equal(evaluate(roster,samples),true)
  samples[60].inventory.reports[0].limits.pop()
  assert.equal(evaluate(roster,samples),false)
})
```

  Generate all five at 15 s: `assert.equal(evaluate(roster,samples),true)` for 121 ticks spanning 1800000 ms; reject `samples.slice(1)` and deletion of tick 60. Shift both clocks and fetches at tick 60 by +1000 ms (pass), then +1 ms more (fail). Assert pass at 360000 ms vs failure at 360001 for both initial age and a source advance crossing the start boundary. Reject frozen timestamps, missing edges/limits, handle swaps, conflicting newest copies, partial reads, clock jumps and sleep.
- [ ] Run `node --test test/check-quota-mirror.test.mjs` → missing module.
- [ ] Implement CLI requiring independently supplied roster before opening DB. Match exact fresh provider/limit sets bijectively to neutral slots, freeze handles; require Stencil (guarded by T1 validation) and all three specified xAI IDs. Compare newest complete copies only; reject ambiguity, regressions or changed coverage. Require ≥1800000 continuous ms and ≥121 samples. Schedule from monotonic start at `i*15000` ms, allow ≤1000 ms lateness per deadline; abort on missed deadline, skipped tick or wall/monotonic divergence >1000 ms, never backfill. Check every age and advancing source gap ≤360000 ms; repeats never reset age. Emit sanitized coverage, ages and maxima only; nonzero on any failure.
- [ ] Add synthetic command to CI; rerun → all pass. Selective eval commit: `test: enforce independent quota mirror idle gate`.
- [ ] User verifies permanent `usage.refreshInterval=1m`, one interactive instance, manually refreshes Usage successfully and inventories opaque slots/limits independently against existing coverage and known five. Map observed Usage labels to T1-verified raw IDs using pinned writer/display code, not cache inventory or private identifiers from the user. Block on indistinguishable accounts, ambiguous labels or discrepancies. Save only the sanitized roster to `"$HOME/.omp/asl-idle-roster.json"` outside the repo. Close Usage; from a separate shell run `node scripts/check-quota-mirror.mjs < "$HOME/.omp/asl-idle-roster.json"`; no requests, UI activity or manual refresh. Separately declare counts/settings for any multi-pane trial; never substitute it.
- [ ] Record PASS only with successful metrics and confirmed uninterrupted idle conditions. Sleep, interaction, clock or roster change requires full rebaseline. **Failure or uncertainty: stop Tasks 3–8 and return to user.** Recheck after pin/schema changes.

### Task 3: Reconcile reports without resurrecting subscriptions

**Files:** Create `lib/quota_groups.luau`, `test/quota-groups.test.luau`; modify `.github/workflows/ci.yml:48-62`.

**Interfaces:** After Task 2 PASS, consume Task 1 `Envelope`. Export pure `reconcile(previous: State?, envelope: Envelope, nowMs: number): State` (only `State.quota` public), `view(limit: Limit, nowMs: number): View?` (Limit plus optional `elapsedPct`, `paceOverSec`), `enabled(config, provider: string): boolean`.
`reconcile` stamps `State.quota = {revision=2, state=envelope.state, groups=groups}` except for ambiguity below. Each group has `provider, handle, name, fetchedAt, availability, limits` per common contract; fold neutral ordinals into `name`, not identity.
Keep private `State.unsafeThrough: {[string]:number}` by raw provider. Remember last verified handles through retirement. On a witnessed account change, overlapping scopes or unresolved scope ambiguity, advance the affected provider’s cutoff to `nowMs` (all possibly affected providers if unknown); advance again on first unambiguous recovery. Retain across misses. Test A → two complete misses → B sets the cutoff at B discovery. Never publish this evidence.

- [ ] **Red — `replay_after_retirement`, `interval_edges`:**

```luau
local Q = require("../lib/quota_groups")
local t = 1795057200000
local l = {id="xai-oauth:credits:1w",label="Weekly",status="ok",usagePct=42,durationMs=20000,resetMs=t+10000}
local r = {provider="xai-oauth",handle=string.rep("a",64),fetchedAt=t,limits={l}}
local function step(s, reports, complete)
    return Q.reconcile(s,{state="ok",complete=complete,reports=reports},t)
end
local a = step(nil,{r},true)
assert(a.quota.groups[1].limits[1].label == "credits")
local b = step(step(a,{},false),{},true)
assert(#b.quota.groups == 1)
local c = step(b,{},true)
assert(#step(c,{r},true).quota.groups == 0)
assert(Q.view(l,t).elapsedPct == 50 and Q.view(l,t+10000) == nil)
assert(Q.view(l,t).paceOverSec == -1.6)
local newer = table.clone(r)
newer.fetchedAt = t+1
local rejoined = Q.reconcile(c,{state="ok",complete=true,reports={newer}},t+1)
assert(#rejoined.quota.groups == 1)
assert(not Q.enabled({rotOpen=false},"opencode-go"))
assert(Q.enabled({rotOpen=false, rotateSubs={["opencode-go"]=true}},"opencode-go"))
```

- [ ] Run `luau test/quota-groups.test.luau` → missing `quota_groups`.
- [ ] Implement reconciliation keyed by raw provider + handle. Compare normalized complete reports before aliasing; newest replaces wholesale, equal-time conflict quarantines until strictly newer. Keep private high-water marks through retirement/account switches. Confirmed newer empty retires immediately; otherwise require two consecutive complete successful misses. Partial/failure interrupts streak; degrade retained values, never refresh age. Test collisions, distinct accounts, newer rediscovery, failure between misses, stale startup and age `0..360000` ms inclusive.
- [ ] Reserve `state="ok", complete=false` for scope ambiguity: mark unmatched prior groups `ambiguous` without limits, global `unavailable` if no prior group represents the ambiguity. Clear quarantine only on verified unambiguous recovery.
- [ ] Implement presentation-only aliases after pin verification: `zai:credits:5h`/`zai:credits:1w`, `openai-codex:primary`/`openai-codex:secondary`, `stencil:5h`/`stencil:7d` → `5hrs`/`7DAY`; GO `rolling-5h`/`weekly`/`monthly` adds `MONTH`. Map `xai-oauth:credits:1w`, `xai-oauth:product:grokbuild:1w`, `xai-oauth:product:grokchat:1w` → `credits`, `build`, `chat` in order. Sort per common contract, stable account ordinals, safe generic labels with ID tie-breaks. Honor raw boolean before legacy false/`"off"`. Drop expired limits; compute elapsed and signed pace only inside explicit intervals (pace requires usage); strip unsupported spend.
- [ ] Add the same Luau command to CI; rerun → exit 0.
- [ ] Selective eval commit: `feat: reconcile quota groups by account and source time`.

### Task 4: Read both snapshot generations in omp

**Files:** Under `packages/omp-renderer/`, modify `src/read.ts:14-78,199-270,295-329`, `src/render.ts:61-101,125-184,339-404`, `src/index.ts:92-100`, `test/render.test.ts:212-247,290-320`, `test/index.test.ts:105-297`.

**Interfaces:** Consume Task 3 wire data via `parseSnapshot(raw: string): AslSnapshot | null`, `parseRotateConfig(raw: string | null): RotateConfig`; retain `renderRows(snap: AslSnapshot, env: RenderEnv): string[]`.

- [ ] **Red — extend `test/render.test.ts` using its existing `snap`, `theme`, `NOW`, `parseSnapshot`, `renderRows` and `resetRotationState`:**

```ts
test("mirror: status only, stopped host and unknown revision", () => {
  resetRotationState();
  const groups = [{provider:"new",handle:"a".repeat(64),name:"new",availability:"fresh",fetchedAt:NOW,
    limits:[{id:"one",label:"daily",status:"limited"}]}];
  const at = (revision:number, age:number) => renderRows(parseSnapshot(JSON.stringify({
    "asl/snapshot":{...snap,quota:{revision,state:"ok",groups}}
  }))!, {theme,now:NOW+age}).join("\n");
  assert.match(at(2,360000), /limited/);
  assert.doesNotMatch(at(2,360000), /zai|GO/);
  assert.doesNotMatch(at(2,360001), /limited/);
  assert.doesNotMatch(at(2,0).split("\n").find(line => line.includes("limited"))!, /NaN|0%|\$/);
  assert.doesNotMatch(at(3,0), /limited|zai|GO/);
});
```

- [ ] Run `node --test packages/omp-renderer/test/{render,index}.test.ts` → missing `limited`.
- [ ] Validate revision 2 separately; legacy freshness/fields only when `quota` is absent, never fallback on malformed/unknown revision. Preserve unrelated rows. Normalize legacy toggles to raw IDs with explicit map precedence; retain old-host behavior. Test persisted off, explicit re-enable, zero candidates and unchanged prayer/money rows.
- [ ] Sample one `now` in `widgetLines`; keep existing poll timer. Filter each render by Task 3 age/reset rules; suppress ambiguous/stale, mark degraded. Preserve cursor by provider+handle across insertions; advance once after ≥5000 ms, replace expired selection immediately. Test 4999/5000/30000 ms and unchanged snapshot ticks. Preserve ANSI heat/width; test three xai rows together, spend only on credits, reset-only countdown/local time without elapsed, pace or spend, no fabricated zeros.
- [ ] Repeat Node command → zero failures; `pnpm -C packages/omp-renderer typecheck` → exit 0.
- [ ] Selective eval commit: `feat: render revision 2 quota groups alongside legacy snapshot support`.

### Task 5: Aggregate raw session intervals (after Task 2 PASS)

**Files:** Modify `scripts/money-scan.mjs:13-24,177-257,306-314`; test `test/money-scan.test.mjs:9-80,190-397`.

**Interfaces:** Consume `ASL_WINDOWS` JSON `Interval[]` where `Interval={provider:string,handle:string,id:string,durationMs:number,resetMs:number}`. Produce `byWindow?:Spend[]`, `Spend=Interval & {usd:number,tokens:number}`. Stage the new aggregate separately from the running CLI until Task 8.

- [ ] **Red:** In the scanner test import `DatabaseSync` from `node:sqlite` and `intervalSpend` from `../scripts/money-scan.mjs`.

```js
test('raw newcomer includes start but excludes reset', () => {
  const db = new DatabaseSync(':memory:');
  try {
    db.exec(`CREATE TABLE entries(provider,stamp,usd,tokens);
      INSERT INTO entries VALUES ('new',10,1,10),('new',20,3,30),('other',12,9,90)`);
    const w = {provider:'new',handle:'a',id:'week',durationMs:10,resetMs:20};
    assert.deepEqual(intervalSpend(db, JSON.stringify([w,w])), [{...w,usd:1,tokens:10}]);
    assert.deepEqual(intervalSpend(db,'[]'), []);
    assert.deepEqual(intervalSpend(db, JSON.stringify([w,{...w,handle:'b'}])), []);
    assert.equal(intervalSpend(db,'{'), undefined);
  } finally { db.close(); }
});
```

- [ ] Run `node --test test/money-scan.test.mjs` (CI Node 24); expect missing export.
- [ ] Implement `intervalSpend(db:DatabaseSync, raw:string|undefined):Spend[]|undefined` in the worker; guard CLI execution on direct invocation. Missing/non-array/malformed input omits the field; skip invalid members (nonempty strings, positive safe integer times required); valid no-match returns `[]`. Deduplicate tuples structurally; reject conflicting identities and multiple handles per provider. Reuse bound `windowAggregate` with `[resetMs-durationMs,resetMs)`. Match actual provider strings without an allowlist; do not remap `codex` or `opencode` session strings to different raw IDs. Leave global SQL unchanged.
- [ ] Repeat the CI command; expect green including existing CLI/cap cases. Selective eval commit: `feat: aggregate spend by raw quota interval`.

### Task 6: Reconcile eligible spend against live groups

**Files:** Create `lib/money_intervals.luau`; modify `lib/money.luau:16-22,40-86,108-161,176-215,228-265,300-329` at activation; extend `test/money-poll.test.luau:1-43,229-265,309-320`.

**Interfaces:** Consume T3 `Group[]`, private `unsafeThrough` and T5 `Spend[]?`. New module `M.intervals(groups,nowMs,unsafeThrough):Interval[]`, `M.attachSpend(byWindow,nowMs,groups,unsafeThrough):()`; T8 exposes these through money alongside `M.setWindows(getScope:()->({Group},{[string]:number}))` and `M.requestPoll():()`. `getScope` returns current groups and cutoffs together; only eligible tuples leave the host.

- [ ] **Red:** Add `credits only; changed duration clears` after existing `local epochMs = 1795057200000` and before poll setup:

```luau
local m = require('../lib/money_intervals')
local limits = {}
for _, id in {'xai-oauth:credits:1w','xai-oauth:product:grokbuild:1w','xai-oauth:product:grokchat:1w'} do
  table.insert(limits,{id=id,label='same',status='ok',durationMs=604800000,resetMs=epochMs+1000})
end
local groups = {{provider='xai-oauth',handle='a',name='xai',availability='fresh',fetchedAt=epochMs,limits=limits}}
local cutoffs = {}
local rows = m.intervals(groups,epochMs,cutoffs)
assert(#rows==1 and rows[1].id==limits[1].id)
rows[1].usd,rows[1].tokens=2,40
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(limits[1].usd==2 and not limits[2].usd and not limits[3].usd)
groups[1].handle='b'
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(not limits[1].usd and not limits[1].tokens)
groups[1].handle='a'
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(limits[1].usd==2)
limits[1].durationMs-=1
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(not limits[1].usd and not limits[1].tokens)
-- account_switch_blocks_rescan: A retired; even a new B result includes A's history.
groups[1].handle='b'
cutoffs['xai-oauth']=epochMs
rows[1].handle,rows[1].durationMs='b',limits[1].durationMs
assert(#m.intervals(groups,epochMs,cutoffs)==0)
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(not limits[1].usd and not limits[1].tokens)
limits[1].resetMs=epochMs+1000+limits[1].durationMs
groups[1].fetchedAt=epochMs+1000
assert(#m.intervals(groups,epochMs+1000,cutoffs)==1)
```

- [ ] Run `luau test/money-poll.test.luau` (CI); expect missing module.
- [ ] Implement both functions. Count scopes before display/timing filters; suppress ambiguous providers, multiple accounts, duplicate IDs and unclear product overlaps. Permit independently verified provider-wide horizons, xAI credits only, and unambiguous single provider-wide newcomers. Require live age, explicit positive duration and current interval. Clear every attachment first; match all five fields exactly once, rejecting duplicate results. Test second handle, stale/expired, missing timing, overlapping products, independent horizons and duplicate replies.
- [ ] Reject both requests and attachments when `resetMs-durationMs ≤ unsafeThrough[provider]` for a recorded cutoff. Quarantine each affected horizon through reset, even after retirement or a fresh scan: provider-only entries cannot distinguish accounts. Keep blocking while ambiguous; admit only wholly subsequent intervals.
- [ ] Repeat Luau command; expect green. Selective eval commit: `feat: reconcile spend with eligible quota groups`.

### Task 7: Prepare Tern views and controls (Task 2 PASS)

**Files:** Create `lib/quota_view.luau`, `test/quota-view.test.luau`; modify `lib/bridge.luau:46-70`. No entrypoint changes.

**Interfaces:** Consume Task 3 `view(limit,nowMs)`, `enabled(config,provider)`. Produce pure `frame(quota,config,nowMs):{turns:{Turn},slots:{Slot},panel:{Row},choices:{string}}`, `selectTurn(turns,previousHandle:string?,advance:boolean):Turn?`, `merge(config,answers:{[string]:boolean}):Config`. Turn = handle, rows and optional bar; choices = distinct raw providers.

- [ ] **Red — opted-out status remains inspectable:**

```luau
local v=require('../lib/quota_view')
local q={revision=2,state='ok',groups={{provider='new',handle='a',name='new',
  fetchedAt=1000,availability='fresh',limits={{id='lim',label='cap',status='blocked'}}}}}
local c=v.merge({city='Solo',rotOpen=false,rotCodex=false,rotateSubs={gone=false}},{new=false})
assert(c.rotateSubs['opencode-go']==false and c.rotateSubs['openai-codex']==false)
local f=v.frame(q,c,1000)
assert(#f.turns==0 and #f.slots==0 and f.choices[1]=='new')
assert(f.panel[1].usage=='blocked' and not f.panel[1].cost)
assert(c.city=='Solo' and c.rotateSubs.gone==false)
local unknown=table.clone(q)
unknown.revision=3
assert(#v.frame(unknown,{},1000).turns==0)
assert(#v.frame(q,{},361000).turns==1 and #v.frame(q,{},361001).turns==0)
```

- [ ] Run `luau test/quota-view.test.luau`; expect missing module.
- [ ] Implement signatures using `lib/format.luau` and `lib/windows.luau` heat/pace. Gate revision, availability, source age and elapsed resets at display. Test degraded marking, stale/ambiguous panel-only reasons, countdown-only, xAI trio with credits-only Cost, money-free compact slots, synchronized bar/card, reorder retaining handle until advance, removals and zero choices. Preserve independent pill cursor.
- [ ] On merge, materialize legacy preferences via Task 3 `enabled` for missing raw keys before answers. T1 exposes no verified cadence setting: assert age only, no warning inferred from slow or repeated samples.
- [ ] Exercise `bridge.storeConfig(c)` with `getfenv` file roundtrip returning distinct nested tables: equal map succeeds; missing/changed false fails. Replace shallow read-back identity with structural comparison; retain file-first config and refresh semantics.
- [ ] Add `luau test/quota-view.test.luau` to CI. Repeat command → exit 0. Selective eval commit: `feat: prepare grouped Tern quota views and durable toggles`.

### Task 8: Switch host, scanner and Tern together (Tasks 2–7 PASS)

**Files:** Create `lib/quota_poll.luau`, `test/quota-poll.test.luau`; modify `host.luau:1-185,293-388`, `window.luau:1-125,240-319,366-903`, Task 5–6 activation files and paths below.

**Interfaces:** `start(emit:(Envelope)->()):()`, `refresh():()`, `stop():()` feed Task 3 `reconcile(previous:State?,envelope,nowMs):State`; publish only `State.quota` alongside independent sections.

- [ ] **Red — timeout coalesces, unload ignores late success:**

```luau
local p=require('../lib/quota_poll')
local calls,events={},{}
local watchdog
getfenv(p.start).tern={plugin={dir='/fixture'},timer=function(ms,fn)
  if ms==5500 then watchdog=fn end
  return {cancel=function() end}
end,
 process={run=function(_,opts,cb) table.insert(calls,{opts=opts,cb=cb}) end}}
p.start(function(e) table.insert(events,e) end)
calls[1].cb({status=0,stdout=string.rep('a',64)})
p.refresh(); p.refresh(); assert(#calls==2 and calls[2].opts.timeout_ms==5000)
calls[2].cb({timed_out=true}); assert(#events==1 and #calls==3)
assert(calls[2].opts.stdin==string.rep('a',64) and calls[3].opts.stdin==calls[2].opts.stdin)
p.refresh(); p.refresh()
watchdog() -- call 3 never returned
assert(#events==2 and #calls==4)
calls[3].cb({status=0,stdout='{}'})
assert(#events==2 and #calls==4)
p.stop(); calls[4].cb({status=0,stdout='{}'}); assert(#events==2)
```

- [ ] Run `luau test/quota-poll.test.luau` → missing module.
- [ ] Use `tern.d.luau:405-415,446-455,3218-3220` (`run(argv,opts,cb)`, `opts.stdin`, `status`, `timed_out`); no cancellation handle. Implement immediate then fixed 30000 ms reads, one pending bit, generation and per-attempt guards. Set process timeout 5000 ms plus a 5500 ms `tern.timer` for a dropped callback; finish exactly once, cancel timers on completion/unload, drain at most one pending read. Seed once privately via `node -e "process.stdout.write(require('node:crypto').randomBytes(32).toString('hex'))"`; validate 64 lowercase hex, send only as stdin to `node --disable-warning=ExperimentalWarning scripts/quota-reports.mjs` under `tern.plugin.dir`. Test spawn failure, timeout, malformed/oversize (>256 KiB), subsequent successful recovery and cadence; emit sanitized failures only.
- [ ] **Atomic activation (same commit):** Switch both ends and migrate object fixtures together; delete legacy parsing/joins. Encode empty arrays explicitly as `[]`; cap UTF-8 stdout including empty array and newline at 1 MiB, validate seven-field rows without losing valid global totals. Compare live eligibility against captured request tuples, not matched buckets, on every publish; prune obsolete results and coalesce additions via existing pending flag. Extend race test: two changes during one scan, late old reply clears, `advance(999)` no child, `advance(1)` exactly one using latest roster, then 180000 ms cadence. Re-run both CI commands including empty, populated and one-byte-over cap tests.
- [ ] Replace host fanout with poll lifecycle, revision-2 unavailable startup, explicit `tern.json.array` tags (`tern.d.luau:3132`) and coherent publication. Strip seeded `byWindow`, preserve global totals. Remove named quota fields and provider errors; only T4 may read legacy snapshots. Wire `money.setWindows(getScope)` to T3 state. Each publish use `money.intervals(groups,nowMs,unsafeThrough)` for pruning and `money.requestPoll()` decisions, then `money.attachSpend(byWindow,nowMs,groups,unsafeThrough)`.
- [ ] Activate Task 7 on five-second watcher including failed reads; recheck deadlines in memory on render. In `panelDef.init` store a self-rearming `tern.timer(5000,fn)` calling the captured block `cx:render()`; `unmount` marks closed and calls `timer:cancel()` (`tern.d.luau:855-865,2293-2296,2334,3156`; one-shot, no mount callback). Use host memory in panel view, not `tern.kv.get`; show source age, Cost and local-reread semantics. Keep pane REPO, prayer/money refresh. Prompt discovered providers sequentially; cancel/invalid aborts, merge once into latest bridge config. Allowlist unrelated Config keys; sanitize Debug by allowlist.
- [ ] Never read credentials, migrate keys or delete stored secrets. Exercise startup, Config, Debug and Refresh with synthetic secret files: assert zero opens/writes to those files and unchanged contents.
- [ ] Remove key prompts, direct knobs, Codex extras, `lib/{quota_zai,quota_opencode,quota_codex,quota_stencil,keys,omp_auth}.luau`, obsolete `lib/windows.luau:7-28,40-70`, only `test/quota-{watchdog,codex-poll,keys,keys-robustness,stencil,ompauth}.test.luau` and `test/quota-codex.test.mjs`. Update `.github/workflows/ci.yml:28-29,55-62` for surviving and new tests, including `luau test/quota-poll.test.luau`.
- [ ] In `packages/omp-renderer/test/render.test.ts` parse `test/fixtures/full-snapshot.json` relative to the renderer package via existing `FIXTURE_PATH`; at `NOW` assert the original legacy rotation rows, then replace named providers/errors with a T4 revision-2 group, preserving `seq`, `updatedMs`, prayer and money. Feed that JSON to `parseSnapshot` and `renderRows` from an isolated export of the baseline renderer at `de53f00` (no production compatibility shim): assert no quota rows, unrelated rows unchanged. New reader must show only the new group. Verify local refresh leaves `fetchedAt` unchanged.
- [ ] Update `README.md:23-101`, `packages/omp-renderer/README.md:15-18`, `VERSIONS.md:323-365` for mirror prerequisites, controls, gate and paired rollout. Repeat red and Task 3–7 checks plus `luau test/money-view.test.luau` → exit 0. Selective eval commit: `feat: switch Tern quotas and spend to omp reports`.
- [ ] Authorized staging only: in matched Tern PTY run `omp --no-session`; verify normal/narrow xAI turns, pane switches, panel, refresh preserving fetchedAt, restart, sleep/network expiry and recovery. User adds an unknown subscription in omp, observes both clients, toggles off/on, checks panel and other rows through restart, then removes it; check retained stale data versus two confirmed misses. No release here. Document approved release order: matching npm install and restart all readers before `scripts/deploy-tern.sh "$ver"`; rollback prior Tern then prior npm and restart together.
