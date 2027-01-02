--!strict
-- Agent Statusline — window half.
-- ZERO-WORK chrome formatters (4 ms budget): the status bar and the quota
-- widget are COMPOSED FROM PREBUILT UPVALUES — no tern.kv, no agents:list
-- inside a formatter. A 5 s tern.timer reads tern.kv "asl/snapshot",
-- refreshes chrome on every tick, and rotates the status bar one notch per
-- tick (5 s cadence) through prayer · every money window (REPO pane-scoped
-- to the focused pane's cwd; DAY/7DAY/30DAY global) · every quota window of
-- ALL providers with quota data (discovered providers, frame order).
-- Rotation is NOT gated by the focused pane's model: every active
-- subscription with quota data participates, one notch per tick. Per-provider
-- participation is set via the Rotate Subs palette command (config keys
-- rotZai/rotOpen/rotCodex/rotStencil, default on); every provider additionally degrades
-- to a one-line reason row while its snapshot is stale (6-min fetchedMs gate).
local format = require("./lib/format")
local deenView = require("./lib/deen_view")
local groups = require("./lib/quota_groups")
local quotaView = require("./lib/quota_view")
local bridge = require("./lib/bridge")
local moneyView = require("./lib/money_view")

type AslWindow = { label: string, usagePct: number, elapsedPct: number, paceOverSec: number, resetMs: number, durationMs: number?, usd: number?, tokens: number? }

-- ── prebuilt chrome pieces (written by timer callbacks, read by formatters)
local segPrayer: any? = nil
local segMoneyRest: { any } = tern.json.array({})
local segQuotaSlots: { any } = tern.json.array({})
local widgetMoneyRest: { any } = tern.json.array({})
local widgetPrayerRow: any? = nil
local widgetQuotaBar: any? = nil -- { value, text }
local widgetDigest: string? = nil
local visibleMoney: any = nil
local snapshot: any = nil
-- Per-provider rotation participation (Rotate Subs palette command, config
-- rotateSubs in the bridge config; nil/missing = on). Formatters read it pure.
local rotateCfg: { [string]: boolean } = {}
-- One widget-group entry per enabled provider with rows, fixed order
-- zai → GO → codex → pass: the widget bar and rows index the SAME group so a single
-- 5 s notch shows one provider's data in both the pill and the card.
local widgetGroups: { any } = tern.json.array({})

local function enabled(p: string): boolean
	return rotateCfg[p] ~= false
end

-- Which candidate the status bar shows: advanced one notch per 5 s watcher
-- tick; the formatter indexes candidates[(statusIdx % #candidates) + 1].

local statusIdx = 0
local currentTurnHandle: string? = nil
local advanceWidget = false

local EXPAND = "plugin.agent-statusline.expand"

local function epochMs(): number
	return os.time() * 1000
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

local function quotaFrameSlots(frame: any): { any }
	local slots: { any } = tern.json.array({})
	for _, slot in ipairs(frame.slots or {}) do
		if type(slot) == "table" then
			slots[#slots + 1] = {
				icon = "gauge",
				text = (slot.name or groups.displayLabel(slot.provider or "")) .. " " .. (slot.label or "") .. (if type(slot.usage) == "number" then " " .. math.floor(slot.usage + 0.5) .. "%" else "") .. (if type(slot.reset) == "string" then " " .. slot.reset else ""),
				tone = "ok",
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
	local d = deenView.state(snapshot, now)

	segPrayer = nil
	widgetPrayerRow = nil
	if d.nextPrayer then
		local np = d.nextPrayer
		local timeStr = ""
		if type(d.prayers) == "table" then
			for _, p in d.prayers do
				if type(p) == "table" and p.name == np.name and type(p.time) == "string" then
					timeStr = p.time
					break
				end
			end
		end
		local suffix = if d.marker then " · " .. d.marker else ""
		local tone = if d.marker then "warn" else "ok"
		segPrayer = {
			icon = "clock",
			text = np.name
				.. (if timeStr ~= "" then " " .. timeStr else "")
				.. " ("
				.. string.gsub(d.countdown, " ", "")
				.. ")" .. suffix,
			tone = tone,
			command = EXPAND,
		}
		widgetPrayerRow = {
			label = "next",
			text = np.name .. " (" .. d.countdown .. ")" .. suffix,
			tone = tone,
		}
	elseif d.marker then
		segPrayer = { icon = "clock", text = d.marker, tone = "warn", command = EXPAND }
		widgetPrayerRow = { label = "status", text = d.marker, tone = "warn" }
	end
	local errors = if type(snapshot.errors) == "table" then snapshot.errors else nil
	rebuildMoneyDigest(now, errors and errors.money)

	local cfg: any = bridge.readConfig()
	local currentFrame: any = quotaView.frame(snapshot.quota, cfg, now)
	segQuotaSlots = quotaFrameSlots(currentFrame)
	-- Build one widget group per enabled turn (rotation advances by handle).
	widgetGroups = tern.json.array({})
	for _, turn in ipairs(currentFrame.turns or {}) do
			local rows: { any } = tern.json.array({})
			for _, row in ipairs(turn.rows or {}) do
				local usageText = if type(row.usage) == "number" then math.floor(row.usage + 0.5) .. "%" .. (if type(row.estimatedElapsed) == "string" then "/" .. row.estimatedElapsed else "") else ""
				local resetText = if type(row.reset) == "string" then " (" .. (if type(row.pace) == "string" and type(row.estimatedElapsed) == "string" then row.pace .. " · " else "") .. row.reset .. ")" else ""
				rows[#rows + 1] = { label = (turn.name or groups.displayLabel(turn.provider)) .. " " .. (row.label or ""), text = usageText .. resetText, tone = if type(row.heat) == "string" then row.heat else "muted" }
			end
			local bar: any? = nil
			if type(turn.bar) == "table" then bar = { value = turn.bar.usagePct / 100, text = (turn.name or turn.provider) .. " " .. math.floor(turn.bar.usagePct + 0.5) .. "%" } end
			widgetGroups[#widgetGroups + 1] = { rows = rows, bar = bar, handle = turn.handle }
	end
	local selected = quotaView.selectTurn(currentFrame.turns, currentTurnHandle, advanceWidget)
	advanceWidget = false
	if selected == nil then
		widgetQuotaBar = nil
		widgetGroups = tern.json.array({})
		currentTurnHandle = nil
	elseif selected ~= nil then
		currentTurnHandle = selected.handle
		widgetQuotaBar = if type(selected.bar) == "table" then { value = selected.bar.usagePct / 100, text = (selected.name or selected.provider) .. " " .. math.floor(selected.bar.usagePct + 0.5) .. "%" } else nil
		for _, g in ipairs(widgetGroups) do
			if g.handle == selected.handle then widgetGroups = tern.json.array({ g }) break end
		end
	end
end

-- Pure chrome digests shared by Tern's renderers and Debug. They read only
-- prebuilt upvalues and pure helpers: no kv, no agents:list, no cursor change.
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
	for _, s in segQuotaSlots do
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
	-- Quota rows: ALL rows of the selected turn —
	-- the same index quotaWidgetBar uses, so pill and card never split.
	if #widgetGroups > 0 then
		for _, r in (widgetGroups[1] :: any).rows do
			rows[#rows + 1] = r
		end
	end
	if widgetPrayerRow then
		rows[#rows + 1] = widgetPrayerRow
	end
	rows[#rows + 1] = {
		id = "refresh",
		text = "Local reread (quota/deen/money)",
		tone = "muted",
		actions = tern.json.array({ { id = "refresh", label = "Refresh" } }),
	}
	return rows
end

local function quotaWidgetBar(_pane: any?): any?
	return widgetQuotaBar
end

-- ── formatters: compose per focused pane from upvalues (4 ms budget) ────
-- ONE segment: candidates in fixed order (prayer · every money window ·
-- every quota window of all enabled providers), showing the statusIdx-th —
-- a 5 s rotating bar, one slot at a time, so nothing truncates.
tern.chrome.status(function(pane)
	local candidates = statusCandidates(pane)
	if #candidates == 0 then
		return nil
	end
	return { candidates[(statusIdx % #candidates) + 1] }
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
		bridge.requestRefresh(function(landed, cx1)
			if cx1 ~= nil and not landed then
				cx1:toast("error", "Refresh request failed — no channel landed")
			end
		end)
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
		bridge.requestRefresh(function(landed, cx1)
			if cx1 ~= nil then
				if landed then
					cx1:toast("info", "Local reread requested — quotas re-read from omp reports, not re-fetched upstream")
				else
					cx1:toast("error", "Refresh request failed — no channel landed")
				end
			end
		end)
	end,
})

tern.command({
	id = "config",
	title = "Config",
	run = function(cx)
		cx:prompt({ placeholder = "key (city, country, method, escalateMinutes)" }):next(function(key, _e1, cx1)
			if type(key) ~= "string" or key == "" then
				return
			end
			cx1:prompt({ placeholder = "value for " .. key }):next(function(value, _e2, cx2)
				if type(value) ~= "string" or value == "" then
					return
				end
				local cfg: any = bridge.readConfig()
				if key == "escalateMinutes" then
					cfg[key] = tonumber(value)
					if cfg[key] == nil then
						cx2:toast("error", key .. " needs a number")
						return
					end
				elseif key == "city" or key == "country" or key == "method" then
					cfg[key] = value
				else
					cx2:toast("error", "unknown config key")
					return
				end
				bridge.storeConfig(cfg, function(landed, cx1)
					if cx1 ~= nil then
						if landed then
							cx1:toast("success", key .. " = " .. value)
						else
							cx1:toast("error", "Config storage failed — no channel landed")
						end
					end
					bridge.requestRefresh(function(refreshed, cx2)
						if cx2 ~= nil and not refreshed then
							cx2:toast("error", "Refresh request failed — no channel landed")
						end
					end)
				end)
			end)
		end)
	end,
})

tern.command({
	id = "rotate-subs",
	title = "Rotate Subs",
	run = function(cx)
		local ok, snap = pcall(tern.kv.get, "asl/snapshot")
		local frame: any = if ok and type(snap) == "table" then quotaView.frame(snap.quota, bridge.readConfig(), epochMs()) else { choices = tern.json.array({}) }
		local choices: { string } = {}
		for _, c in ipairs(frame.choices or {}) do if type(c) == "string" then choices[#choices + 1] = c end end
		if #choices == 0 then cx:toast("info", "No quota providers discovered yet") return end
		local answers: { [string]: boolean } = {}
		local function parseToggle(value: any): (boolean?, boolean, boolean)
			if type(value) ~= "string" or value == "" then return nil, false, true end
			local v = (value :: string):lower()
			if v == "on" then return true, false, false end
			if v == "off" then return false, false, false end
			return nil, true, true
		end
		local function ask(idx: number, cxN: any)
			if idx > #choices then
				local cfg: any = bridge.readConfig()
				local merged = quotaView.merge(cfg, answers)
				bridge.storeConfig(merged, function(landed, cx1)
					if cx1 ~= nil then
						if landed then cx1:toast("success", "Rotation updated") else cx1:toast("error", "Rotate storage failed — no channel landed") end
					end
				end)
				return
			end
			local provider = choices[idx]
			cxN:prompt({ placeholder = groups.displayLabel(provider) .. " in rotation? on/off" }):next(function(value, _e, cxNext)
				local v, bad, aborted = parseToggle(value)
				if aborted then
					if bad then cxNext:toast("error", groups.displayLabel(provider) .. " needs on or off") else cxNext:toast("info", "Cancelled — rotation unchanged") end
					return -- abort chain without storing
				end
				answers[provider] = v
				ask(idx + 1, cxNext)
			end)
		end
		ask(1, cx)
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
			showing = tostring(candidates[(statusIdx % #candidates) + 1].text)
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
		local safeSnap: any = if ok and type(snap) == "table" then { seq = snap.seq, updatedMs = snap.updatedMs, quota = snap.quota, deen = snap.deen, money = snap.money, errors = snap.errors, config = snap.config } else nil
		local payload = tern.json.encode({
			snapshot = safeSnap,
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
	local ok, s = pcall(tern.kv.get, "asl/snapshot")
	if ok and type(s) == "table" then
		snapshot = s
		rebuild()
	elseif snapshot ~= nil then
		rebuild() -- recheck deadlines in memory against retained snapshot
	end
	statusIdx += 1
	advanceWidget = true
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
