# Agent Statusline

Tern-native statusline plugin: clock, Islamic prayer times, session money
ledger and LLM quota windows as chrome segments, an opt-in quota-meter
widget, and a click-opened status panel block.

Successor to [`@getpipher/omp-statusline`](https://github.com/getpipher/omp-statusline)
(frozen at v0.8.12): the same information set, delivered natively in Tern
chrome. The same snapshot also feeds a thin omp renderer
(`packages/omp-renderer`, npm `@getpipher/agent-statusline`) that keeps the
status block rendering inside the omp TUI.

## Install

```sh
tern plugin install github.com/getpipher/agent-statusline
```

## What it shows

| Surface | Content |
| --- | --- |
| Status bar | one rotating segment (5 s cadence): clock · next prayer · `DAY $…` money · active-provider quota — click opens the Status Panel |
| Quota meter widget (opt-in) | rolling-window usage bar, hover card with every quota window, money windows and next prayer |
| Status panel (click a segment / `ctrl+shift+s`) | info header (weekday/clock, Hijri + Gregorian, city), five prayers, money windows (REPO/DAY/7DAY/30DAY), quota windows with pace + reset + Cost, source age (local reread only — refresh never fetches upstream), versions footer |

Data is read-only side effects of your own machine and accounts:

- **Money** — needs Node.js 24 on Tern's PATH. A separate local process
  scans omp session JSONL (`~/.omp/agent/sessions`) and shares only the
  finished totals, not session records. Large trees can take several
  minutes to scan without holding up quota or prayer-time polls.
  `DAY` starts at local midnight. `7DAY` and `30DAY` start 168 and 720
  hours before the start of the current UTC hour, respectively.
  At midnight or an hour boundary, affected windows show `updating`
  instead of the previous period's total; `REPO` and any still-current
  windows can keep showing. A scan older than 15 minutes shows
  `stale Nm` instead of totals, and a failed scan shows a reason.
- **Quota windows** — mirrored from omp's own usage reports in the active
  profile's `agent.db` (read-only SQLite projection, `scripts/quota-reports.mjs`),
  polled every 30 s. No provider API keys, no direct provider calls; unknown
  subscriptions are discovered from omp's reports. Prerequisites: Node 24 on
  Tern's PATH and an omp profile with usage reports cached.
  When OpenCode Go reports monthly usage and a reset but no duration, omp
  and Tern estimate elapsed time and pace from one UTC calendar month before
  reset. In `25%/~55% (~9d 6h under …)`, usage is reported; `~` marks each
  estimate. Estimates never affect warnings, bars or Cost.
- **Deen** — prayer times + Hijri date from Aladhan for your city,
  cached per city-day.
  Prayer data for a different local day is shown as `prayers stale` until
  refreshed, and the next prayer only switches at its actual time.

## Keys

There are none. Quotas come from omp's cached usage reports, so no API keys
are stored or read by this plugin. Existing key files from earlier versions
are left untouched.

## Commands

| Command | Keys | Action |
| --- | --- | --- |
| Status Panel | `ctrl+shift+s` | Open the panel block over the focused pane |
| Refresh | — | Request fresh money, quota and prayer-time data |
| Config | — | Set config values (city, country, method, escalateMinutes) |
| Rotate Subs | — | Prompt for each discovered quota provider in turn (on/off, default all on); persisted as `rotateSubs` |
| Debug | — | Copy the snapshot JSON (incl. agent model strings) to the clipboard |

## The omp renderer

`packages/omp-renderer` (npm `@getpipher/agent-statusline`) is an omp
extension that reads this plugin's snapshot file
(`<state>/plugin-data/agent-statusline/kv.json`) and renders the classic
status block below the omp composer. Install it in omp with:

```sh
omp plugin install @getpipher/agent-statusline
```

It needs Tern to have produced a snapshot at least once. Afterward, the
info row's `· stale Xm` chip reports the age of the shared snapshot.
Existing panes keep their startup version stamp until restart; once an upgrade lands (and the running stamp and installed package can be read), the versions row shows `(asl X.Y.Z installed · restart to update)` until then.
Money uses its own scan timestamp and window cutoffs, even if Tern is not
running or other rows have just been refreshed. Local renderer refreshes
re-read the snapshot file only; they never change a group's `fetchedAt`.

**Paired rollout:** the renderer and Tern halves must ship together. Install
the matching npm version and restart all readers *before* running
`scripts/deploy-tern.sh "$ver"`; rollback reverses the order (prior Tern
snapshot, then prior npm, restarting together).

## License

MIT — see [LICENSE](LICENSE).
