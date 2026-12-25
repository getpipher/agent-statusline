--!strict
-- Agent Statusline — window half.
-- ZERO-WORK chrome formatters (4 ms budget): the status bar and the quota
-- widget are COMPOSED FROM PREBUILT UPVALUES — no tern.kv, no agents:list
-- inside a formatter. A 5 s tern.timer reads tern.kv "asl/snapshot",
-- refreshes chrome on every tick, and rotates the status bar one notch per
-- tick (5 s cadence) through prayer · every money window (REPO pane-scoped
-- to the focused pane's cwd; DAY/7DAY/30DAY global) · every quota window of
-- ALL providers with quota data (zai → GO → codex → pass, fixed order).
-- Rotation is NOT gated by the focused pane's model: every active
-- subscription with quota data participates, one notch per tick. Per-provider
-- participation is set via the Rotate Subs palette command (config keys
-- rotZai/rotOpen/rotCodex/rotStencil, default on); every provider additionally degrades
-- to a one-line reason row while its snapshot is stale (6-min fetchedMs gate).
local format = require("./lib/format")
local windows = require("./lib/windows")
local codex = require("./lib/quota_codex")
local keysStore = require("./lib/keys")
local bridge = require("./lib/bridge")
local moneyView = require("./lib/money_view")

type AslWindow = { label: string, usagePct: number, elapsedPct: number, paceOverSec: number, resetMs: number, durationMs: number?, usd: number?, tokens: number? }

-- ── prebuilt chrome pieces (written by timer callbacks, read by formatters)
local segPrayer: any? = nil
local segMoneyRest: { any } = tern.json.array({})
local segZaiSlots: { any } = tern.json.array({})
local segOpenSlots: { any } = tern.json.array({})
local segCodexSlots: { any } = tern.json.array({})
local segPassSlots: { any } = tern.json.array({})
local widgetMoneyRest: { any } = tern.json.array({})
local widgetZaiRows: { any } = tern.json.array({})
local widgetOpenRows: { any } = tern.json.array({})
local widgetCodexRows: { any } = tern.json.array({})
local widgetPassRows: { any } = tern.json.array({})
local widgetPrayerRow: any? = nil
local widgetZaiBar: any? = nil -- { value, text }
local widgetOpenBar: any? = nil
local widgetCodexBar: any? = nil
local widgetPassBar: any? = nil
local widgetDigest: string? = nil
local visibleMoney: any = nil
local snapshot: any = nil
-- Per-provider rotation participation (Rotate Subs palette command, config
-- keys rotZai/rotOpen/rotCodex/rotStencil; nil/missing = on). Hydrated only in timer
-- callbacks and the palette command — formatters read it pure.
local rotateCfg = { zai = true, opencode = true, codex = true, stencil = true }
-- One widget-group entry per enabled provider with rows, fixed order
-- zai → GO → codex → pass: the widget bar and rows index the SAME group so a single
-- 5 s notch shows one provider's data in both the pill and the card.
local widgetGroups: { any } = tern.json.array({})

local function enabled(p: string): boolean
	return rotateCfg[p] ~= false
end

-- Which candidate the status bar shows: advanced one notch per 5 s watcher
-- tick; the formatter indexes candidates[(rotIdx % #candidates) + 1].
local rotIdx = 0

local EXPAND = "plugin.agent-statusline.expand"

local function epochMs(): number
	return os.time() * 1000
end

-- Terminal and password-manager pastes can carry trailing spaces/newlines; a
-- dirty key stores fine but 401s at the usage API — trim before storing.
local function trim(s: string): string
	local t = s:match("^%s*(.-)%s*$")
	return if t ~= nil then t else s
end

-- Window length for a stored quota window (shared helper in lib/windows).
local function windowLen(w: AslWindow): number
	return windows.lenFor(w)
end

-- Per-provider freshness ceiling for zai/GO (mirrors the omp renderer's
-- providerFresh): fetchedMs missing, zero, future, or older than 6 min is
-- stale — the host only stamps it on a successful fetch, so anything else
-- must not render frozen percentages as current.
local QUOTA_MAX_AGE_MS = 6 * 60 * 1000
local function quotaFresh(data: any, now: number): boolean
	local fetched = if type(data) == "table" then data.fetchedMs else nil
	return type(fetched) == "number" and fetched > 0 and fetched <= now and now - fetched <= QUOTA_MAX_AGE_MS
end

-- Degraded (errored / stale) provider: ONE dim reason slot / card row instead
-- of frozen percentages. The host bumps updatedMs on error publishes too, so
-- no global stale chip ever fires for a dead poller — this is the only UI
-- signal that the provider is down. Prefers the host's recorded error, else
-- ages the last-good fetch. Bar stays nil (no % to show honestly).
local function quotaDegraded(providerLabel: string, data: any, err: any, now: number): string
	local fetched = if type(data) == "table" then data.fetchedMs else nil
	if type(err) == "string" and err ~= "" then
		return providerLabel .. " " .. err
	end
	if type(fetched) == "number" and fetched > 0 and fetched <= now then
		return providerLabel .. " stale " .. tostring(math.floor((now - fetched) / 60000)) .. "m"
	end
	return providerLabel .. " no data"
end

local function degradedSlots(providerLabel: string, data: any, err: any, now: number): { any }
	local slots: { any } = tern.json.array({})
	slots[#slots + 1] = {
		icon = "gauge",
		text = quotaDegraded(providerLabel, data, err, now),
		tone = "muted",
		command = EXPAND,
	}
	return slots
end

local function degradedRow(providerLabel: string, data: any, err: any, now: number): { any }
	return {
		label = providerLabel,
		text = quotaDegraded(providerLabel, data, err, now),
		tone = "muted",
	}
end

local function fmtMoney(usd: number): string
	return "$" .. format.formatMoney(usd)
end

-- ── rebuild (timer callbacks only) ──────────────────────────────────────
-- Money chrome builders. REPO is pane-scoped: repoWindowFor picks the byRepo
-- bucket matching basename(focused pane cwd); a known cwd with no bucket
-- reads $0.00 (honest empty), an unknown cwd falls back to the global repo
-- window (nil → slot/row omitted). DAY/7DAY/30DAY stay global windows.
-- Widget-bar pills ellipsize past ~21 chars, so slot tokens render bare (no
-- parens) and labels stay full; widget rows keep the parenthesized form.

-- REPO status slot for ONE resolved window table (per pane via repoWindowFor).
local function repoMoneySlot(w: any): any?
	if type(w) ~= "table" or type(w.usd) ~= "number" then
		return nil
	end
	local tokens = if type(w.tokens) == "number" then " " .. format.fmtTokens(w.tokens) else ""
	return {
		icon = "stack",
		text = "REPO " .. fmtMoney(w.usd) .. tokens,
		tone = "ok",
		command = EXPAND,
	}
end

-- REPO widget row for ONE resolved window table (per pane via repoWindowFor).
local function repoMoneyRow(w: any): any?
	if type(w) ~= "table" or type(w.usd) ~= "number" then
		return nil
	end
	return {
		label = "REPO",
		text = fmtMoney(w.usd)
			.. (if type(w.tokens) == "number" then " (" .. format.fmtTokens(w.tokens) .. ")" else ""),
		tone = "ok",
	}
end

-- Rebuild the global slots and rows together so every chrome surface uses
-- the same freshness decision. REPO is still resolved per pane at render.
local function rebuildMoney(m: any, err: any, now: number, digest: { string })
	local flags, reason = moneyView.state(m, err, now)
	visibleMoney = if flags then m else nil
	segMoneyRest = tern.json.array({})
	widgetMoneyRest = tern.json.array({})
	local function addReason(label: string, text: string)
		local summary = label .. " " .. text
		segMoneyRest[#segMoneyRest + 1] = { icon = "stack", text = summary, tone = "muted", command = EXPAND }
		widgetMoneyRest[#widgetMoneyRest + 1] = { label = label, text = text, tone = "muted" }
		digest[#digest + 1] = summary
	end
	if not flags then
		if reason then
			addReason("money", reason)
		end
		return
	end
	for _, r in {
		{ label = "DAY", w = m.day, current = flags.day },
		{ label = "7DAY", w = m.d7, current = flags.rolling },
		{ label = "30DAY", w = m.d30, current = flags.rolling },
	} do
		if not r.current then
			addReason(r.label, "updating")
		elseif type(r.w) == "table" and type(r.w.usd) == "number" then
			local usd = fmtMoney(r.w.usd)
			local tokens = if type(r.w.tokens) == "number" then format.fmtTokens(r.w.tokens) else nil
			segMoneyRest[#segMoneyRest + 1] = {
				icon = "stack",
				text = r.label .. " " .. usd .. (if tokens then " " .. tokens else ""),
				tone = "ok",
				command = EXPAND,
			}
			widgetMoneyRest[#widgetMoneyRest + 1] = {
				label = r.label,
				text = usd .. (if tokens then " (" .. tokens .. ")" else ""),
				tone = "ok",
			}
			if r.label == "DAY" then
				digest[#digest + 1] = "DAY " .. usd
			end
		end
	end
	if flags.rolling and type(m.sub) == "number" then
		widgetMoneyRest[#widgetMoneyRest + 1] = { label = "sub", text = fmtMoney(m.sub), tone = "muted" }
	end
end

local function rebuildMoneyDigest(now: number, err: any)
	local digest: { string } = {}
	rebuildMoney(snapshot.money, err, now, digest)
	if widgetPrayerRow then
		digest[#digest + 1] = (widgetPrayerRow :: any).text
	end
	widgetDigest = if #digest > 0 then table.concat(digest, " · ") else nil
end

-- REPO window for the focused pane: bucket keyed by basename(pane.cwd).
-- Known cwd, missing/invalid bucket → $0.00 (honest empty bucket). Unknown
-- cwd (nil/"") → global repo window; nil when that is missing too, so the
-- slot/row is omitted exactly like a missing window today.
local function repoWindowFor(money: any, pane: any): any?
	local global = if type(money) == "table" then money.repo else nil
	if pane ~= nil and type(pane.cwd) == "string" and pane.cwd ~= "" then
		local b = format.lastSegment(pane.cwd)
		if b ~= nil and type(money) == "table" and type(money.byRepo) == "table" then
			local r = money.byRepo[b]
			if type(r) == "table" and type(r.usd) == "number" then
				return { usd = r.usd, tokens = if type(r.tokens) == "number" then r.tokens else 0 }
			end
			return { usd = 0, tokens = 0 }
		end
	end
	return global
end

local function windowRowsFrom(providerLabel: string, data: any, now: number): { any }
	local rows: { any } = tern.json.array({})
	if type(data) ~= "table" or type(data.windows) ~= "table" then
		return rows
	end
	for _, w in data.windows do
		if type(w) == "table" and type(w.usagePct) == "number" then
			local len = windowLen(w)
			rows[#rows + 1] = {
				label = providerLabel .. " " .. w.label,
				text = math.floor(w.usagePct + 0.5) .. "%/" .. math.floor((w.elapsedPct or 0) + 0.5) .. "%"
					.. (if type(w.usd) == "number" then " · $" .. format.formatMoney(w.usd) .. (if type(w.tokens) == "number" then " " .. format.fmtTokens(w.tokens) else "") else "")
					.. " ("
					.. windows.paceText(len, w.usagePct, w.elapsedPct or 0)
					.. " · "
					.. format.formatReset(w.resetMs, now)
					.. " · "
					.. format.formatResetAbs(w.resetMs, now)
					.. ")",
				tone = windows.heat(w.usagePct, (w.paceOverSec or 0) > 0),
			}
		end
	end
	return rows
end

local function barFrom(data: any): any?
	if type(data) ~= "table" or type(data.windows) ~= "table" then
		return nil
	end
	local w = data.windows[1]
	if type(w) ~= "table" or type(w.usagePct) ~= "number" then
		return nil
	end
	return {
		value = math.max(0, math.min(1, w.usagePct / 100)),
		text = w.label .. " " .. math.floor(w.usagePct + 0.5) .. "%",
	}
end

-- `3h 22m over` → `3h over`; `30m under` stays one unit; `0m under` (on
-- pace) → "". Keeps quota pills inside the ~21-char ellipsis cap. Lua
-- patterns have no alternation, so the direction word is matched separately.
local function compactPace(pace: string): string
	local dir = pace:match(" (under)$") or pace:match(" (over)$")
	local major = if dir ~= nil then pace:match("^(%S+) %S+ ") else nil
	if dir ~= nil and major ~= nil then
		return major .. " " .. dir
	end
	if pace:match("^0m ") then
		return ""
	end
	return pace
end

-- `3h 42m` → `3h`; `13m` stays. One duration unit keeps prayer pills ≤ cap.
local function compactDur(dur: string): string
	return (dur:match("^%S+")) or dur
end

-- One status slot per quota window of a provider — 5hrs/7DAY(/MONTH) rotate
-- individually with their own pace + heat tone. Space separator (not ` · `)
-- and the short GO label keep the longest pill at the 21-char cap.
local function quotaSlots(providerLabel: string, data: any): { any }
	local slots: { any } = tern.json.array({})
	if type(data) ~= "table" or type(data.windows) ~= "table" then
		return slots
	end
	for _, w in data.windows do
		if type(w) == "table" and type(w.usagePct) == "number" then
			local len = windowLen(w)
			local pace = compactPace(windows.paceText(len, w.usagePct, w.elapsedPct or 0))
			slots[#slots + 1] = {
				icon = "gauge",
				text = providerLabel .. " " .. w.label .. " " .. math.floor(w.usagePct + 0.5) .. "%"
					.. (if pace ~= "" then " " .. pace else ""),
				tone = windows.heat(w.usagePct, (w.paceOverSec or 0) > 0),
				command = EXPAND,
			}
		end
	end
	return slots
end

local function rebuild()
	local now = epochMs()
	if snapshot == nil then
		return
	end
	local d = snapshot.deen

	segPrayer = nil
	if type(d) == "table" and type(d.nextPrayer) == "table" then
		local np = d.nextPrayer
		local timeStr = ""
		if type(d.prayers) == "table" then
			for _, p in d.prayers do
				if p.name == np.name then
					timeStr = p.time
					break
				end
			end
		end
		local remainingSec = math.max(0, (np.inSec or 0) - math.floor((now - (d.computedAtMs or snapshot.updatedMs or now)) / 1000))
		segPrayer = {
			icon = "clock",
			text = np.name
				.. (if timeStr ~= "" then " " .. timeStr else "")
				.. " ("
				.. compactDur(format.formatReset(now + remainingSec * 1000, now))
				.. ")",
			tone = "ok",
			command = EXPAND,
		}
		widgetPrayerRow = {
			label = "next",
			text = np.name .. " (" .. format.formatReset(now + remainingSec * 1000, now) .. ")",
			tone = "ok",
		}
	else
		widgetPrayerRow = nil
	end
	local errors = if type(snapshot.errors) == "table" then snapshot.errors else nil
	rebuildMoneyDigest(now, errors and errors.money)

	-- Disabled providers build EMPTY arrays/nil bar instead of being skipped,
	-- so statusCandidates and quotaWidgetRows stay gate-free: empty inputs
	-- simply contribute nothing. Every enabled provider keeps its freshness
	-- gate (zai/GO: 6-minute fetchedMs ceiling; codex: its own 2 × poll
	-- gate). An enabled provider that is errored/stale instead of fresh
	-- contributes a ONE-LINE degraded slot/row (`zai no key`, `zai stale
	-- 12m`) — never frozen percentages, and never silence: the host bumps
	-- updatedMs on error publishes too, so no global stale chip can fire.
	-- A provider with no data and no error contributes nothing (no lie).
	if enabled("zai") and quotaFresh(snapshot.zai, now) then
		segZaiSlots = quotaSlots("zai", snapshot.zai)
		widgetZaiRows = windowRowsFrom("zai", snapshot.zai, now)
		widgetZaiBar = barFrom(snapshot.zai)
	elseif enabled("zai") and ((errors ~= nil and errors.zai ~= nil) or (type(snapshot.zai) == "table" and type(snapshot.zai.windows) == "table" and #snapshot.zai.windows > 0)) then
		segZaiSlots = degradedSlots("zai", snapshot.zai, errors and errors.zai, now)
		widgetZaiRows = tern.json.array({ degradedRow("zai", snapshot.zai, errors and errors.zai, now) })
		widgetZaiBar = nil
	else
		segZaiSlots = tern.json.array({})
		widgetZaiRows = tern.json.array({})
		widgetZaiBar = nil
	end
	if enabled("opencode") and quotaFresh(snapshot.opencode, now) then
		segOpenSlots = quotaSlots("GO", snapshot.opencode)
		widgetOpenRows = windowRowsFrom("GO", snapshot.opencode, now)
		widgetOpenBar = barFrom(snapshot.opencode)
	elseif enabled("opencode") and ((errors ~= nil and errors.opencode ~= nil) or (type(snapshot.opencode) == "table" and type(snapshot.opencode.windows) == "table" and #snapshot.opencode.windows > 0)) then
		segOpenSlots = degradedSlots("GO", snapshot.opencode, errors and errors.opencode, now)
		widgetOpenRows = tern.json.array({ degradedRow("GO", snapshot.opencode, errors and errors.opencode, now) })
		widgetOpenBar = nil
	else
		segOpenSlots = tern.json.array({})
		widgetOpenRows = tern.json.array({})
		widgetOpenBar = nil
	end
	if enabled("codex") and codex.fresh(snapshot.codex, now) then
		segCodexSlots = quotaSlots("cx", snapshot.codex)
		widgetCodexRows = windowRowsFrom("codex", snapshot.codex, now)
		widgetCodexBar = barFrom(snapshot.codex)
	elseif enabled("codex") and type(snapshot.codex) == "table" and type(snapshot.codex.windows) == "table" and #snapshot.codex.windows > 0 then
		segCodexSlots = degradedSlots("cx", snapshot.codex, nil, now)
		widgetCodexRows = tern.json.array({ degradedRow("codex", snapshot.codex, nil, now) })
		widgetCodexBar = nil
	else
		segCodexSlots = tern.json.array({})
		widgetCodexRows = tern.json.array({})
		widgetCodexBar = nil
	end

	if enabled("stencil") and quotaFresh(snapshot.stencil, now) then
		segPassSlots = quotaSlots("stencil", snapshot.stencil)
		widgetPassRows = windowRowsFrom("stencil", snapshot.stencil, now)
		widgetPassBar = barFrom(snapshot.stencil)
	elseif enabled("stencil") and ((errors ~= nil and errors.stencil ~= nil) or (type(snapshot.stencil) == "table" and type(snapshot.stencil.windows) == "table" and #snapshot.stencil.windows > 0)) then
		segPassSlots = degradedSlots("stencil", snapshot.stencil, errors and errors.stencil, now)
		widgetPassRows = tern.json.array({ degradedRow("stencil", snapshot.stencil, errors and errors.stencil, now) })
		widgetPassBar = nil
	else
		segPassSlots = tern.json.array({})
		widgetPassRows = tern.json.array({})
		widgetPassBar = nil
	end

	-- Rebuild widget groups in the fixed rotation order zai → GO → codex → pass;
	-- providers with no rows contribute no group (nothing to show).
	widgetGroups = tern.json.array({})
	if #widgetZaiRows > 0 then
		widgetGroups[#widgetGroups + 1] = { rows = widgetZaiRows, bar = widgetZaiBar }
	end
	if #widgetOpenRows > 0 then
		widgetGroups[#widgetGroups + 1] = { rows = widgetOpenRows, bar = widgetOpenBar }
	end
	if #widgetCodexRows > 0 then
		widgetGroups[#widgetGroups + 1] = { rows = widgetCodexRows, bar = widgetCodexBar }
	end
	if #widgetPassRows > 0 then
		widgetGroups[#widgetGroups + 1] = { rows = widgetPassRows, bar = widgetPassBar }
	end
end

-- Pure chrome digests shared by Tern's renderers and Debug. They read only
-- prebuilt upvalues and pure helpers: no kv, no agents:list, no rotIdx change.
local function statusCandidates(pane: any?): { any }
	local candidates: { any } = {}
	if segPrayer then
		candidates[#candidates + 1] = segPrayer
	end
	local rs = repoMoneySlot(repoWindowFor(visibleMoney, pane))
	if rs then
		candidates[#candidates + 1] = rs
	end
	for _, s in segMoneyRest do
		candidates[#candidates + 1] = s
	end
	for _, s in segZaiSlots do
		candidates[#candidates + 1] = s
	end
	for _, s in segOpenSlots do
		candidates[#candidates + 1] = s
	end
	for _, s in segCodexSlots do
		candidates[#candidates + 1] = s
	end
	for _, s in segPassSlots do
		candidates[#candidates + 1] = s
	end
	return candidates
end

local function quotaWidgetRows(pane: any?): { any }
	local rows: { any } = tern.json.array({})
	local rr = repoMoneyRow(repoWindowFor(visibleMoney, pane))
	if rr then
		rows[#rows + 1] = rr
	end
	for _, r in widgetMoneyRest do
		rows[#rows + 1] = r
	end
	-- Quota rows: ALL rows of the provider group the rotIdx notch points at —
	-- the same index quotaWidgetBar uses, so pill and card never split.
	if #widgetGroups > 0 then
		local g = widgetGroups[(rotIdx % #widgetGroups) + 1]
		for _, r in (g :: any).rows do
			rows[#rows + 1] = r
		end
	end
	if widgetPrayerRow then
		rows[#rows + 1] = widgetPrayerRow
	end
	rows[#rows + 1] = {
		id = "refresh",
		text = "Force quota/deen/money polls",
		tone = "muted",
		actions = tern.json.array({ { id = "refresh", label = "Refresh" } }),
	}
	return rows
end

local function quotaWidgetBar(_pane: any?): any?
	-- Same index expression as quotaWidgetRows: bar and card always show the
	-- same provider's group.
	if #widgetGroups > 0 then
		return widgetGroups[(rotIdx % #widgetGroups) + 1].bar
	end
	return nil
end

-- ── formatters: compose per focused pane from upvalues (4 ms budget) ────
-- ONE segment: candidates in fixed order (prayer · every money window ·
-- every quota window of all enabled providers), showing the rotIdx-th —
-- a 5 s rotating bar, one slot at a time, so nothing truncates.
tern.chrome.status(function(pane)
	local candidates = statusCandidates(pane)
	if #candidates == 0 then
		return nil
	end
	return { candidates[(rotIdx % #candidates) + 1] }
end)

tern.chrome.widget("quota", {
	name = "Agent quota meter",
	description = "Rolling quota window usage, money windows and next prayer.",
	icon = "gauge",
	styles = { "bar", "text" },
	render = function(pane)
		local bar = quotaWidgetBar(pane)
		local rows = quotaWidgetRows(pane)
		return {
			text = if bar then bar.text else "no quota data",
			tone = if bar then windows.heat(bar.value * 100, false) else "muted",
			title = widgetDigest,
			value = if bar then bar.value else nil,
			card = rows,
		}
	end,
})

-- Refresh button on the widget's hover card (this half offers the widget, so
-- widget_action lands here). Truthy return consumes the click.
tern.on("widget_action", function(ev, cx)
	if type(ev) == "table" and ev.widget == "quota" and ev.act == "refresh" then
		if not bridge.requestRefresh() then
			cx:toast("error", "Refresh request failed — no channel landed")
		end
		return true
	end
	return false
end)

-- ── palette commands ─────────────────────────────────────────────────────
tern.command({
	id = "expand",
	title = "Status Panel",
	keys = { "ctrl+shift+s" },
	run = function(cx)
		-- Block kind is the bare "<plugin>.<block>" form (SDK examples:
		-- longrun.slow, jsonx.explorer); the literal "plugin." prefix belongs to
		-- command ACTIONS only (plugin.<id>.<cmd>). nil here means the host half
		-- isn't loaded on this host (longrun's phrasing) — surface it.
		if cx:new_block("agent-statusline.panel", {}, "over") == nil then
			cx:toast("error", "Status Panel unavailable", "The agent-statusline host half isn't loaded on this host.")
		end
	end,
})

tern.command({
	id = "refresh",
	title = "Refresh",
	run = function(cx)
		if bridge.requestRefresh() then
			cx:toast("info", "Refresh requested")
		else
			cx:toast("error", "Refresh request failed — no channel landed")
		end
	end,
})

-- Validate-before-persist for the OpenCode Go key (keysStore.persistValidated
-- owns the decision): a 401/403 probe keeps the previously stored key and
-- toasts the specific error; "ok"/"unreachable" persist. The merge base is
-- the fresher stored rung, not kv alone. persist/onBad receive the fetch
-- callback's fresh cx (tern.fetch passes one, tern.d.luau:3039); the
-- captured command cx is valid only during the call and must not be used
-- after the async gap, so the fallback below applies only to the
-- synchronous oc=="" path, which never leaves the call.
local function persistValidated(cx: any, zai: string, oc: string, label: string, forcedSuffix: string)
	local function persist(extra: any, freshCx: any?)
		local useCx = freshCx or cx
		local keys = keysStore.stored()
		for k, v in extra do
			keys[k] = v
		end
		local landed = keysStore.store(keys)
		local refreshed = bridge.requestRefresh()
		if landed then
			useCx:toast("success", if refreshed then label .. forcedSuffix else label)
		else
			useCx:toast("error", "Key storage failed — no channel landed")
		end
		if not refreshed then
			useCx:toast("error", "Refresh request failed — no channel landed")
		end
	end
	keysStore.persistValidated(zai, oc, persist, function(freshCx: any?)
		(freshCx or cx):toast("error", "OpenCode Go key rejected (401) — previous key kept")
	end)
end


tern.command({
	id = "set-keys",
	title = "Set Keys",
	run = function(cx)
		cx:prompt({ placeholder = "z.ai API key (empty keeps current)" }):next(function(zaiKey, _err1, cx1)
			cx1:prompt({ placeholder = "OpenCode Go key (empty to skip)" }):next(function(ocKey, _err2, cx2)
				local zai = if type(zaiKey) == "string" then trim(zaiKey) else ""
				local oc = if type(ocKey) == "string" then trim(ocKey) else ""
				if zai == "" and oc == "" then
					cx2:toast("info", "Cancelled — keys unchanged")
					return
				end
				persistValidated(cx2, zai, oc, "Keys stored", " — quota polls forced")
			end)
		end)
	end,
})

tern.command({
	id = "set-oc-key",
	title = "Set OpenCode Go Key",
	run = function(cx)
		cx:prompt({ placeholder = "OpenCode Go key" }):next(function(ocKey, _err, cx1)
			if type(ocKey) ~= "string" then
				cx1:toast("info", "Cancelled — key unchanged")
				return
			end
			local key = trim(ocKey)
			if key == "" then
				cx1:toast("info", "Cancelled — key unchanged")
				return
			end
			persistValidated(cx1, "", key, "OpenCode Go key stored", " — quota poll forced")
		end)
	end,
})

tern.command({
	id = "config",
	title = "Config",
	run = function(cx)
		cx:prompt({ placeholder = "key (city, country, method, escalateMinutes, zaiPollMs, opencodePollMs)" }):next(function(key, _e1, cx1)
			if type(key) ~= "string" or key == "" then
				return
			end
			cx1:prompt({ placeholder = "value for " .. key }):next(function(value, _e2, cx2)
				if type(value) ~= "string" or value == "" then
					return
				end
				local cfg: any = bridge.readConfig()
				if key == "escalateMinutes" or key == "zaiPollMs" or key == "opencodePollMs" then
					cfg[key] = tonumber(value)
					if cfg[key] == nil then
						cx2:toast("error", key .. " needs a number")
						return
					end
				else
					cfg[key] = value
				end
				local landed = bridge.storeConfig(cfg)
				local refreshed = bridge.requestRefresh()
				if landed then
					cx2:toast("success", key .. " = " .. value)
				else
					cx2:toast("error", "Config storage failed — no channel landed")
				end
				if not refreshed then
					cx2:toast("error", "Refresh request failed — no channel landed")
				end
			end)
		end)
	end,
})

tern.command({
	id = "rotate-subs",
	title = "Rotate Subs",
	run = function(cx)
		local function state(b: boolean): string
			return if b then "on" else "off"
		end
		-- Parse one on/off answer: non-string/"" keeps the current state;
		-- anything beyond on/off (case-insensitive) is likely a typo, so the
		-- caller toasts and aborts the whole chain rather than guessing.
		local function parseToggle(value: any): (boolean?, boolean)
			if type(value) ~= "string" or value == "" then
				return nil, false
			end
			local v = (value :: string):lower()
			if v == "on" then
				return true, false
			elseif v == "off" then
				return false, false
			end
			return nil, true
		end
		cx:prompt({ placeholder = "zai in rotation? on/off (now: " .. state(rotateCfg.zai) .. ")" }):next(function(z, _e1, cx1)
			local zv, bad = parseToggle(z)
			if bad then
				cx1:toast("error", "zai needs on or off")
				return
			end
			cx1:prompt({ placeholder = "GO in rotation? on/off (now: " .. state(rotateCfg.opencode) .. ")" }):next(function(o, _e2, cx2)
				local ov, bad2 = parseToggle(o)
				if bad2 then
					cx2:toast("error", "GO needs on or off")
					return
				end
				cx2:prompt({ placeholder = "codex in rotation? on/off (now: " .. state(rotateCfg.codex) .. ")" }):next(function(c, _e3, cx3)
					local cv, bad3 = parseToggle(c)
					if bad3 then
						cx3:toast("error", "codex needs on or off")
						return
					end
					cx3:prompt({ placeholder = "stencil in rotation? on/off (now: " .. state(rotateCfg.stencil) .. ")" }):next(function(p, _e4, cx4)
						local pv, bad4 = parseToggle(p)
						if bad4 then
							cx4:toast("error", "stencil needs on or off")
							return
						end
						if zv ~= nil then
							rotateCfg.zai = zv
						end
						if ov ~= nil then
							rotateCfg.opencode = ov
						end
						if cv ~= nil then
							rotateCfg.codex = cv
						end
						if pv ~= nil then
							rotateCfg.stencil = pv
						end
						-- Merge the booleans into the flat config so the keys survive
						-- other Config writes, then persist through the file bridge.
						local cfg: any = bridge.readConfig()
						cfg.rotZai = rotateCfg.zai
						cfg.rotOpen = rotateCfg.opencode
						cfg.rotCodex = rotateCfg.codex
						cfg.rotStencil = rotateCfg.stencil
						local landed = bridge.storeConfig(cfg)
						rebuild()
						tern.chrome.refresh()
						local summary = "Rotation — zai "
							.. state(rotateCfg.zai)
							.. " · GO "
							.. state(rotateCfg.opencode)
							.. " · codex "
							.. state(rotateCfg.codex)
							.. " · stencil "
							.. state(rotateCfg.stencil)
						if landed then
							cx4:toast("success", summary)
						else
							-- In-VM state is already applied above; only persistence failed.
							cx4:toast("error", "Rotate storage failed — no channel landed")
						end
					end)
				end)
			end)
		end)
	end,
})

tern.command({
	id = "debug",
	title = "Debug",
	run = function(cx)
		local ok, snap = pcall(tern.kv.get, "asl/snapshot")
		local agents: { any } = tern.json.array({})
		local okA, list = pcall(function()
			return cx.agents:list()
		end)
		if okA and type(list) == "table" then
			for _, a in list do
				if type(a) == "table" then
					agents[#agents + 1] = { pane = a.pane, model = a.model, state = a.state }
				end
			end
		end
		-- Prefer the native focused-pane getters; fall back to panes()'s focus
		-- flag when either getter is unavailable. nil is safe for both digests.
		local pane: any? = nil
		local okId, id = pcall(function()
			return cx.session:focused()
		end)
		if okId and type(id) == "number" then
			local okPane, candidate = pcall(function()
				return cx.session:pane(id)
			end)
			if okPane and type(candidate) == "table" then
				pane = candidate
			end
		end
		if pane == nil then
			local okPanes, panes = pcall(function()
				return cx.session:panes()
			end)
			if okPanes and type(panes) == "table" then
				for _, candidate in panes do
					if type(candidate) == "table" and candidate.focused == true then
						pane = candidate
						break
					end
				end
			end
		end
		local candidates = statusCandidates(pane)
		local candidateTexts: { any } = tern.json.array({})
		for _, c in candidates do
			candidateTexts[#candidateTexts + 1] = tostring(c.text)
		end
		local showing: any = tern.json.null
		if #candidates > 0 then
			showing = tostring(candidates[(rotIdx % #candidates) + 1].text)
		end
		local rows = quotaWidgetRows(pane)
		local rowTexts: { any } = tern.json.array({})
		for _, r in rows do
			local label = if type(r.label) == "string" and r.label ~= "" then r.label .. " " else ""
			rowTexts[#rowTexts + 1] = label .. tostring(r.text)
		end
		local bar = quotaWidgetBar(pane)
		local barText = "no quota data"
		if bar ~= nil and type(bar.text) == "string" then
			barText = bar.text
		end
		local payload = tern.json.encode({
			snapshot = if ok then snap else nil,
			agents = agents,
			chrome = {
				focusedPane = if type(pane) == "table" and type(pane.pane) == "number" then pane.pane else tern.json.null,
				cwd = if type(pane) == "table" and type(pane.cwd) == "string" then pane.cwd else tern.json.null,
				candidates = candidateTexts,
				showing = showing,
				widget = { text = barText, title = widgetDigest, rows = rowTexts },
			},
		}, true)
		cx:copy(payload)
		cx:toast("success", "Snapshot + chrome copied (" .. #payload .. " bytes)")
	end,
})

-- ── watcher (timer callbacks: roomy budgets) ────────────────────────────
local function watcher(_cx: any?)
	-- Hydrate per-provider toggles from the config bridge each tick: the
	-- Rotate Subs palette (or any other writer) may flip them at any time.
	-- nil/missing keeps the current value (default on); "off"/false disable.
	local okC, cfg = pcall(bridge.readConfig)
	if okC and type(cfg) == "table" then
		local cfgKeys: { [string]: string } = { zai = "rotZai", opencode = "rotOpen", codex = "rotCodex", stencil = "rotStencil" }
		for p, key in cfgKeys do
			local v = cfg[key]
			if v ~= nil then
				rotateCfg[p] = if v == false or v == "off" then false else true
			end
		end
	end
	local ok, s = pcall(tern.kv.get, "asl/snapshot")
	if ok and type(s) == "table" then
		snapshot = s
		rebuild()
	elseif snapshot ~= nil then
		-- Still age the ledger after a failed KV read.
		local errors = if type(snapshot.errors) == "table" then snapshot.errors else nil
		rebuildMoneyDigest(epochMs(), errors and errors.money)
	end
	-- Rotate one notch per tick and re-render unconditionally: the bar shows
	-- its next candidate every 5 s even when no snapshot data moved.
	rotIdx += 1
	tern.chrome.refresh()
	tern.timer(5000, watcher)
end

-- Refresh chrome on the events that change focus/relevance (REPO money is
-- pane-scoped); rotation itself no longer depends on the focused model.
tern.on("window_start", function(_cx)
	tern.chrome.refresh()
end)
tern.on("focus", function(_ev, _cx)
	tern.chrome.refresh()
end)
tern.on("agent_state", function(_ev, _cx)
	tern.chrome.refresh()
end)

-- The window owns no children; the host stops the money worker on unload.
tern.on("unload", function(_cx) end)

watcher(nil)
