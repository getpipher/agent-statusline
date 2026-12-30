# Quota subscriptions — mirror omp reports in agent-statusline

**Draft for review.** The user chose the full mirror and a permanent omp `usage.refreshInterval=1m`. The remaining policies and gates are proposals, not approval to build or cut over.

## Intent / why

A subscription that shows up in omp should not need another integration, key or release to appear in agent-statusline. Today the host fetches four providers independently and the views know their names. Adding xAI alone would leave the next subscription with the same problem. Mirror **data**, not omp's Usage screen: Tern owns the snapshot and both clients keep their familiar layouts.

## Goals

- Discover and retire quota groups automatically as omp reports change. Support new provider and limit IDs without a code or config edit.
- Keep all three weekly xAI limits together on one turn, even though their periods match. Preserve usage, pace, reset and spend wherever the evidence supports them.
- Keep the omp widget, Tern sidebar, compact pill and Status Panel consistent about identity, availability and freshness.

## Non-goals / anti-goals

No new provider clients, auth discovery, Usage UI scraping, quota history, billing reconciliation or changes to prayer, repo and global money behavior. No silent fallback to direct polling. A fresh-looking stale quota, a combined account, a guessed reset, or the same spend presented as three product charges is a failure.

## Approaches

| Approach | Trade-off |
| --- | --- |
| **Full data mirror — selected** | One authority for all subscriptions, including zai, GO, Codex and Stencil. Eliminates duplicate integrations but depends on an internal cache and gives up control of the 45-second zai fetch. The user chose this trade-off. |
| Disjoint hybrid | Keep direct fetches for existing providers and mirror only the rest. Preserves their cadence but keeps keys, two freshness models and a provider ownership list. |
| xAI only | Smallest immediate change; solves three rows once, not subscription discovery or removal. |

## Constraints and cutover gate

Observed in omp **19.8.14**, not a public API: the active profile's `agent.db` has `usage_cache:report:` entries (including versioned forms) and `usage_cache:guarded-report:` entries (Stencil). JSON `value` supplies `provider`, `fetchedAt` (ms) and `limits[]` with `id`, `label`, `status`, `amount.usedFraction` and `window.{id,label,durationMs,resetsAt}`. Timing can be null. The 24-hour retention period is **not** freshness. Roughly hourly `usage_history` is not a live source. Neither cache presence nor opening Usage once establishes a refresh schedule.

### Why one minute

In omp 19.8.14 the interactive status-line timer runs while the session is open, even with Usage closed. Cache hits and backoff affect refreshes. Processes can interleave writes; deduplication is instance-local, so more panes may increase traffic. Only advancing report `fetchedAt` counts for source liveness, not the timer, Tern's local reread, hourly coalesced history or Usage's **Updated** (newest report only). Partial headers can advance Codex or Stencil timestamps without refreshing every limit.

Two passive 30-minute observations (121 samples each, 15 seconds apart) showed stable expected limit counts and no observed 360-second breaches. The 1m trial changed only one session. Maximum observed source gaps, in seconds:

| Provider | 5m baseline, including start-straddling gaps | 1m trial, fully in-trial gaps only |
| --- | ---: | ---: |
| zai | 319.49 | 62.75 |
| GO | 319.42 | 62.77 |
| codex | 351.63 | 67.16 |
| stencil | 319.47 | 75.36 |
| xAI | 319.48 | 62.61 |

The 1m median in-trial gap was about 62.5 seconds. With those different boundaries (the trial excludes a 280.688-second Codex crossing), worst-case observed headroom to 360 seconds was 284.64 seconds versus 8.37 seconds at 5m. These samples are not an SLA, proof of device-wide idleness or a count of outbound requests.

### Formal pre-cutover gate — not yet passed

Require the permanent `usage.refreshInterval=1m` setting and one interactive omp instance for the baseline. For a separate multi-pane run, declare the instance count and each setting; do not substitute combined writes for single-instance evidence.

**Before retiring any poller**, establish the expected roster independently of the database cache. After a successful manual refresh in omp Usage, inventory provider/account groups and their limits using local opaque account slots only. Record no identities, secrets or account metadata. Compare with existing statusline coverage and the user's known five: zai, GO, Codex, Stencil and xAI (credits, build and chat). Resolve discrepancies explicitly before proceeding. If Usage cannot distinguish multiple accounts or coverage is otherwise unknown, block the gate; never use cache contents to define the expected set.

Close Usage, then start the clock. Observe at least 30 continuous minutes with omp idle, without user requests, manual refreshes or UI activity. Sample read-only, tracking actual advancing `fetchedAt` values for every expected group, including guarded reports and xAI. Require the expected limits, fresh coverage at both edges and no gap over six minutes per provider/account throughout; repeated reads of one timestamp do not count. Record only sanitized coverage, ages and maximum gaps. Sleep, clock jumps, interaction or roster changes invalidate the run: rebaseline and restart the full observation.

Missing coverage, an unverified source or a failed threshold blocks cutover: **stop and return to the user**. Do not ship a partial mirror, switch to hybrid or relax the threshold. A pass is evidence for that version and environment, not a future guarantee. Recheck on omp pin/schema changes.

## Proposed data path

1. A bounded local reader opens only the selected profile's existing database read-only, respecting committed WAL data. No creation, writes, migrations, checkpoints, copies or long-held locks. Read the supported report families together; project only the fields above, not whole keys, JSON blobs, credentials, account metadata or logs. Validate types, bounds, timestamps and display strings; never echo raw rows, SQL errors or source paths to diagnostics, Debug or the clipboard.
2. The Tern host periodically rereads that projection (proposed every 30 seconds, coalescing overlapping requests). It publishes one coherent, versioned snapshot through the existing bridge. The omp renderer and Tern window consume it; neither reads SQLite nor fetches provider data. Read time, publish time and provider fetch time are distinct.
3. Quotas are an ordered **list of groups**, not named provider fields. Each group carries the canonical raw omp provider ID, safe display name, source `fetchedAt`, availability and ordered limits. Each limit retains its stable report `id`, display label, status, optional valid usage fraction and available window ID, label, duration and reset instant in ms. Never key by human label, period or array index. Keep independent snapshot sections usable on quota failure.

**Identity and reconciliation.** Within one proven account scope, collapse duplicate cache variants to the newest complete valid report; never union limits from different fetches. Equal-time conflicting copies are ambiguous. Ignore older replays, including after an account change; a newer complete report replaces its limit set, so deleted limits disappear. Do not treat corrupt or incomplete data as an empty set. Distinguish account scopes only by a verified non-identifying discriminator local to the reader; expose at most opaque group handles and neutral ordinals. Never pick the newest account as the active one. If scope cannot be established, suppress ambiguous groups and report that condition rather than merge them. A stale duplicate is not evidence of a new subscription.

**Lifecycle.** Discover on the first valid fresh report. Recompute age from `fetchedAt` in both clients even if Tern stops publishing. Reject implausible future times. On a busy/missing DB, malformed result or incompatible schema, mark affected data degraded; last good values may remain visibly degraded only within six minutes of the original fetch. Older reports, including retained rows at startup, do not enter rotation. Hide expired numbers and show stale/unavailable state in the panel; resume automatically on fresh data. An elapsed reset invalidates that interval immediately, not at the next successful read.

A confirmed empty limit set or absence from two consecutive complete, successful, compatible inventories retires the corresponding group from the mirror. Failed or partial reads cannot confirm absence. This confirms **report disappearance**, not cancellation: a retained report can outlive logout and an evicted report can belong to a paying user. No timeout proves cancellation. Keep opt-outs across absence and rediscovery. Do not promise immediate detection before omp updates the cache.

## Proposed presentation and controls

Use raw IDs throughout, with presentation aliases (`opencode-go` → GO, `openai-codex` → codex, `xai-oauth` → xai). Migrate existing `opencode`/`codex` rotation preferences to their raw IDs; preserve zai and stencil. Unknown providers default on and use a safe compact name. Derive generic labels from report/window labels, disambiguating collisions with stable limit IDs. Aliases are optional polish, never admission criteria.

Map verified stable limit IDs to the existing display labels: zai, codex and stencil each keep `5hrs` / `7DAY`; GO keeps `5hrs` / `7DAY` / `MONTH`. These are presentation aliases only, not timing inputs. Keep xAI's three distinct IDs on one turn:

| xAI limit ID | Row head, in order |
| --- | --- |
| `xai-oauth:credits:1w` | `xai credits` |
| `xai-oauth:product:grokbuild:1w` | `xai build` |
| `xai-oauth:product:grokchat:1w` | `xai chat` |

A single rotation turn might read (illustrative values):

```text
xai credits 42%/50% · $1.25 100K (… under · … · …)
xai build   36%/50% (… under · … · …)
xai chat    18%/50% (… under · … · …)
```

Retain existing typography, heat and width handling. Quota eligibility never depends on the focused pane's model. Keep existing provider order where possible, append newcomers in stable ID order, and retain the current group across refreshes when still eligible. Rotate multi-row views by group; omp advances on render after at least five seconds, never by wall-clock bucket. Tern's compact slots rotate independently through their own candidates, without sharing the widget cursor. Formatters use in-memory state only; no format-time I/O.

Generate Rotate Subs choices from discovery; a provider toggle covers all its limits and applies to rotation, not collection or panel visibility. Handle zero eligible groups without an empty turn. The pill remains compact and money-free; the panel lists all limits with its existing Cost column. Omit unsupported provider-specific extras such as Codex plan details rather than recovering them from auth data.

Show usage from a valid fraction; otherwise show meaningful safe status only. Reset alone permits countdown and local reset time. Elapsed %, pace and interval spend require a real start and end; derive start only from a supplied positive duration and reset. Never infer duration from `1w`, `MONTH` or a display alias. Omit missing segments, not zero placeholders.

**Display-only exception:** For grouped `opencode-go` monthly limits with usage, a future reset and no supplied duration, estimate the start one UTC calendar month before reset (preserve time through milliseconds; clamp the day to month end). Only within `[start, reset)` may omp and Tern show `~` before each estimated elapsed percentage and pace. A positive supplied duration always wins. Never store the estimate or use it for spend, warnings, heat, bars, the compact pill or legacy rows.

Refresh requests a local reread, **not** an upstream fetch; say so in the palette and panel. Preserve existing money/prayer refresh and unrelated Config settings. Remove quota key prompts and direct polling knobs at cutover; ignore obsolete settings without reading, migrating or deleting stored secrets. Subscription management stays in omp.

If omp safely exposes a slower or disabled refresh setting, show a visible cadence warning in the panel. Never infer settings from observed gaps or require config or secret reads. When the setting is unknown, report freshness by actual source age alone.

## Proposed spend contract

Carry raw provider ID, group identity, stable limit ID, explicit `durationMs` and `resetMs` through the scan request and result. Join actual session provider IDs over `[resetMs − durationMs, resetMs)`, never display labels. Reconcile against the live eligible set at publish time. If discovery or rollover changes that set mid-scan, discard unmatched results, clear obsolete attachments and coalesce a follow-up scan for new intervals. Never reuse spend across identities, expired intervals or changed durations.

Do not allocate provider-only spend among accounts or products. For xAI, only **credits** can receive provider-wide money/tokens; build and chat never inherit them. For unknown overlapping product scopes, omit attribution unless unambiguous. Distinct genuine provider-wide horizons may independently show their own totals; never sum them into global spend. Missing matches hide the segment on both surfaces and leave Cost empty.

## Compatibility and acceptance

Use a new quota schema revision with an explicit reader gate. During deployment, new readers may consume the previous snapshot under its old freshness rules; never combine revisions. Publish no misleading legacy quota fields. Verify old readers fail closed on the new format or require matching readers before switching the host. Unsupported versions must not display stale quotas. Coordinate the npm renderer and Tern snapshot release; roll back both together, not one provider at a time.

- Synthetic SQLite fixtures: normal, versioned and guarded reports, old retained rows, equal-label limits, duplicates, multiple accounts, malformed data, lock contention, empty inventories and schema drift. Assert minimal projection and sanitized failure output with sentinel secrets.
- Clock-controlled host and client tests: six-minute boundary, stopped publisher, expiry during rotation, failure/recovery, deletion and rediscovery, old/new reader combinations and persisted opt-outs. Check exact interval edges, changed durations, stale scanner results and no duplicate xAI spend.
- Separately from the idle gate, test sleep/wake and network loss/recovery. Verify expired values disappear and fresh reports restore them without a restart.
- User walkthrough after the idle gate: add a previously unknown subscription in omp, observe it on both surfaces without editing config, toggle it off/on, switch panes, inspect the panel and refresh without changing source age. Verify all three xAI rows on one turn at normal and narrow widths. Remove the subscription in omp; verify retirement when the source drops it and stale handling while retained. Check existing providers, non-quota rows and controls through restart.

## Left to the builder

Choose the read-only SQLite binding, supported profile resolution and version-prefix matcher against the pinned runtime; verify report completeness, timestamp units, status semantics and safe account discrimination with fixtures before relying on them. Choose exact wire names, bounded read limits, compact fallback labels and mixed-version deployment ordering within the contracts above. If the source cannot safely distinguish accounts or establish required coverage, surface the limitation for review rather than broadening access or inventing data.
