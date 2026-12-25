--!strict
-- Agent Statusline — host half.
-- All data work lives in lib/*.luau pollers (quota zai/opencode, deen,
-- money). This entry starts them and assembles their patches into ONE
-- snapshot written to tern.kv "asl/snapshot" (seq-bumped on every accepted
-- patch; last-good data kept on provider failure; errors.* records why).
-- The panel block ("plugin.agent-statusline.panel") is defined here in the
-- panel phase; the manifest's [[blocks]] table lands with it.
local zai = require("./lib/quota_zai")
local opencode = require("./lib/quota_opencode")
local codex = require("./lib/quota_codex")
local stencil = require("./lib/quota_stencil")
local deen = require("./lib/deen")
local money = require("./lib/money")
local moneyView = require("./lib/money_view")
local format = require("./lib/format")
local windows = require("./lib/windows")
local bridge = require("./lib/bridge")

local seq = 0
local snapshot: any = nil

-- Wall-clock epoch ms (os.time, NOT tern.now — that one is monotonic).
local function epochMs(): number
	return os.time() * 1000
end

-- Merge one provider patch into the snapshot and publish. patch nil = the
-- provider failed this cycle: keep last good data, record the error.
local function publish()
	seq += 1
	snapshot.seq = seq
	snapshot.updatedMs = epochMs()
	local config = bridge.readConfig()
	local minutes = config.escalateMinutes
	snapshot.config = if type(minutes) == "number" and minutes == minutes and minutes ~= math.huge and minutes ~= -math.huge and minutes > 0
		then { escalateMinutes = minutes } else nil
	money.attachSpend(snapshot.money and snapshot.money.byWindow, epochMs(), {
		{ key = "zai", windows = snapshot.zai and snapshot.zai.windows },
		{ key = "opencode", windows = snapshot.opencode and snapshot.opencode.windows },
		{ key = "codex", windows = snapshot.codex and snapshot.codex.windows },
		{ key = "stencil", windows = snapshot.stencil and snapshot.stencil.windows },
	})
	if not pcall(tern.kv.set, "asl/snapshot", snapshot) then
		tern.log.warn("could not publish statusline snapshot")
	end
end

local requestedWindowsPoll = false

-- Issue #51: the startup money scan runs before any quota poller has
-- delivered windows, so its byWindow section is empty for a full cycle.
-- When the first quota patch carrying a usable window lands and the money
-- section still lacks byWindow, request a short-delay money re-poll.
local function patchHasWindows(patch: any): boolean
	if type(patch) ~= "table" or type(patch.windows) ~= "table" then
		return false
	end
	for _, w in patch.windows do
		if type(w) == "table" and type(w.label) == "string" and type(w.resetMs) == "number" and w.resetMs == w.resetMs and w.resetMs > 0 then
			return true
		end
	end
	return false
end

local function mergeProvider(name: string, patch: any, err: string?)
	if snapshot == nil then
		return
	end
	if patch ~= nil then
		snapshot[name] = patch
	end
	snapshot.errors[name] = err
	if not requestedWindowsPoll and patchHasWindows(patch) and snapshot.money ~= nil and snapshot.money.byWindow == nil then
		requestedWindowsPoll = true
		money.requestPoll()
	end
	publish()
end

-- Remove only the generated cache and telemetry used by the old in-VM walk.
-- A KV failure must not prevent quota or money polling from starting.
if not pcall(tern.kv.set, "asl/scan", nil) then
	tern.log.warn("could not remove obsolete money scan cache")
end
if not pcall(tern.kv.set, "asl/pass", nil) then
	tern.log.warn("could not remove obsolete money pass telemetry")
end

local function seedMoney(): any
	local ok, prev = pcall(tern.kv.get, "asl/snapshot")
	if not ok or type(prev) ~= "table" or type(prev.money) ~= "table" then
		return nil
	end
	local m = prev.money
	local err = if type(prev.errors) == "table" then prev.errors.money else nil
	if moneyView.state(m, err, epochMs()) == nil then
		return nil
	end
	for _, key in { "repo", "day", "d7", "d30" } do
		local w = m[key]
		if type(w) ~= "table" or type(w.usd) ~= "number" or type(w.tokens) ~= "number" then
			return nil -- malformed persisted shape; don't trust it
		end
	end
	return m
end

snapshot = {
	seq = 0,
	updatedMs = epochMs(),
	money = seedMoney(), -- bridge a recent completed scan across reload
	zai = nil,
	opencode = nil,
	stencil = nil,
	deen = nil,
	errors = { zai = nil, opencode = nil, deen = nil, money = nil, stencil = nil },
}
publish()

-- Feed the money scan the current quota windows so its byWindow totals join
-- the same intervals the quota pollers report. money owns lenFor/encoding.
money.setWindows(function()
	return {
		{ key = "zai", windows = snapshot.zai and snapshot.zai.windows },
		{ key = "opencode", windows = snapshot.opencode and snapshot.opencode.windows },
		{ key = "codex", windows = snapshot.codex and snapshot.codex.windows },
		{ key = "stencil", windows = snapshot.stencil and snapshot.stencil.windows },
	}
end)

zai.start(function(part, err)
	mergeProvider("zai", part, err)
end)
opencode.start(function(part, err)
	mergeProvider("opencode", part, err)
end)
stencil.start(function(part, err)
	mergeProvider("stencil", part, err)
end)
codex.start(function(part, err)
	if err and not codex.fresh(snapshot.codex, epochMs()) then
		part = { windows = tern.json.array({}) }
	end
	mergeProvider("codex", part, err)
end)
deen.start(function(part, err)
	mergeProvider("deen", part, err)
end)
money.start(function(part, err)
	mergeProvider("money", part, err)
end)

-- Honor manual refresh requests (window "Refresh" widget button / command):
-- a stamp newer than the last handled one forces an immediate cycle on every
-- poller. deen also watches the stamp itself; forcing it here is idempotent.
local lastRefreshHandled = 0
local function pollRefreshRequest()
	local v = bridge.readRefresh()
	if v ~= nil and v > lastRefreshHandled then
		lastRefreshHandled = v
		zai.refresh()
		opencode.refresh()
		stencil.refresh()
		codex.refresh()
		deen.refresh()
		money.refresh()
	end
end
local refreshTimer: any
local function refreshLoop()
	if refreshTimer == nil then
		return
	end
	pcall(pollRefreshRequest)
	refreshTimer = tern.timer(10000, refreshLoop)
end
pcall(pollRefreshRequest)
refreshTimer = tern.timer(10000, refreshLoop)
tern.on("unload", function(_cx)
	refreshTimer:cancel()
	refreshTimer = nil
	money.stop()
end)

-- ── panel block (plugin.agent-statusline.panel) ─────────────────────────
-- Freshness = at render (open/focus): view reads tern.kv fresh every call.
-- The compact surfaces (segments + widget) are the live ones.
local PLUGIN_VERSION = "0.2.33" -- keep in sync with plugin.toml + renderer package.json (lockstep enforced by release.yml tag guard)
local ternVersion: string? = nil

-- Probe the tern version once for the footer; omit the segment when the
-- runtime doesn't expose TERN_EXE (never a placeholder).
do
	local exe = tern.getenv("TERN_EXE")
	if type(exe) == "string" and exe ~= "" then
		tern.process.run({ exe, "--version" }, { timeout_ms = 3000 }, function(result, _cx)
			if result.status == 0 and type(result.stdout) == "string" then
				ternVersion = (result.stdout :: string):gsub("%s+$", "")
			end
		end)
	end
end

local ui = tern.ui

local function panelInfoHeader(snap: any, now: number): any
	local spans: { any } = { ui.span(format.formatWeekday(now) .. " " .. format.formatClock(now), "strong") }
	local d = snap.deen
	if type(d) == "table" and type(d.hijri) == "string" then
		spans[#spans + 1] = " · "
		spans[#spans + 1] = ui.span(d.hijri, "")
		if type(d.gregorian) == "string" then
			spans[#spans + 1] = ui.span(" (" .. d.gregorian .. ")", "dim")
		end
	end
	if type(d) == "table" and type(d.city) == "string" then
		spans[#spans + 1] = ui.span(" · " .. d.city, "muted")
	end
	return ui.text(spans)
end

local function panelPrayers(snap: any, now: number): any
	local d = snap.deen
	if type(d) ~= "table" or type(d.prayers) ~= "table" then
		return nil
	end
	local items: { any } = {}
	for _, p in d.prayers do
		if type(p) ~= "table" or type(p.name) ~= "string" or type(p.time) ~= "string" then
			return nil
		end
		local value: any
		if p.past == true then
			value = { ui.span(p.time, "dim"), ui.span(" ✓", "dim") }
		elseif type(d.nextPrayer) == "table" and d.nextPrayer.name == p.name then
			local remainingSec = math.max(0, (d.nextPrayer.inSec or 0) - math.floor((now - (snap.updatedMs or now)) / 1000))
			value = { ui.span(p.time, "success"), ui.span(" (" .. format.formatReset(now + remainingSec * 1000, now) .. ")", "success") }
		else
			value = { ui.span(p.time, "") }
		end
		items[#items + 1] = { { ui.span(p.name, if p.past == true then "dim" else "") }, value }
	end
	return ui.card({ ui.span("Prayers", "strong") }, { ui.kv(items) })
end

local function panelMoney(snap: any, now: number): any
	local m = snap.money
	local err = if type(snap.errors) == "table" then snap.errors.money else nil
	local current, reason = moneyView.state(m, err, now)
	if current == nil then
		if reason == nil then
			return nil
		end
		return ui.card({ ui.span("Money", "strong") }, { ui.text({ ui.span(reason, "muted") }) })
	end
	local items: { any } = {}
	local spec: { any } = {
		{ lbl = "REPO", w = m.repo },
		{ lbl = "DAY", w = m.day, expired = not current.day },
		{ lbl = "7DAY", w = m.d7, expired = not current.rolling },
		{ lbl = "30DAY", w = m.d30, expired = not current.rolling },
	}
	for _, r in spec do
		if r.expired then
			items[#items + 1] = { { ui.span(r.lbl, "") }, { ui.span("updating", "muted") } }
		elseif type(r.w) == "table" and type(r.w.usd) == "number" then
			local value: { any } = { ui.span("$" .. format.formatMoney(r.w.usd), "success") }
			if type(r.w.tokens) == "number" then
				value[#value + 1] = ui.span(" (" .. format.fmtTokens(r.w.tokens) .. ")", "dim")
			end
			items[#items + 1] = { { ui.span(r.lbl, "") }, value }
		end
	end
	if current.rolling and type(m.sub) == "number" then
		items[#items + 1] = { { ui.span("sub", "muted") }, { ui.span("$" .. format.formatMoney(m.sub), "muted") } }
	end
	if type(m.entries) == "number" then
		items[#items + 1] = { { ui.span("entries", "muted") }, { ui.span(tostring(m.entries), "muted") } }
	end
	if #items == 0 then
		return nil
	end
	local head: { any } = { ui.span("Money", "strong") }
	if type(m.repoName) == "string" then
		head[#head + 1] = ui.span(" · " .. m.repoName, "muted")
	end
	return ui.card(head, { ui.kv(items) })
end

local function panelWindows(snap: any, now: number): any?
	local cols: { any } = tern.json.array({
		{ id = "win", head = "Window" },
		{ id = "usage", head = "Usage" },
		{ id = "pace", head = "Pace" },
		{ id = "cost", head = "Cost" },
		{ id = "resets", head = "Resets" },
	})
	local rows: { any } = tern.json.array({})
	local providers: { any } = {
		{ "zai", snap.zai },
		{ "opencode", snap.opencode },
		{ "codex", if codex.fresh(snap.codex, now) then snap.codex else nil },
		{ "stencil", if stencil.fresh(snap.stencil, now) then snap.stencil else nil },
	}
	for _, pr in providers do
		local label, data = pr[1], pr[2]
		if type(data) == "table" and type(data.windows) == "table" then
			for _, w in data.windows do
				if type(w) == "table" and type(w.usagePct) == "number" then
					local len = windows.lenFor(w)
					local pace = windows.paceText(len, w.usagePct, w.elapsedPct or 0)
					local paceTone = if (w.paceOverSec or 0) > 0 then "warning" else "success"
					rows[#rows + 1] = {
						{ ui.span(label .. " " .. w.label, "mono") },
						ui.meter_cell(math.max(0, math.min(1, w.usagePct / 100)), { 0.7, 0.9 }),
						{ ui.span(if pace ~= "" then pace else "—", paceTone) },
						if type(w.usd) == "number" then { ui.span("$" .. format.formatMoney(w.usd) .. (if type(w.tokens) == "number" then " · " .. format.fmtTokens(w.tokens) else ""), "dim") } else {},
						{ ui.span(format.formatResetAbs(w.resetMs, now), "dim") },
					}
				end
			end
		end
	end
	if #rows == 0 then
		return nil
	end
	return ui.card({ ui.span("Quota windows", "strong") }, { ui.table(cols, rows) })
end

local function panelCodex(snap: any, now: number): any?
	if not codex.fresh(snap.codex, now) or type(snap.codex.details) ~= "table" then
		return nil
	end
	local details = snap.codex.details
	local fields: { any } = {
		{ "Plan", details.planType },
		{ "Credit balance", details.creditBalance },
		{ "Earned resets", details.resetCredits },
	}
	local items: { any } = {}
	for _, field in fields do
		local value = field[2]
		if type(value) == "string" or type(value) == "number" then
			items[#items + 1] = { { ui.span(field[1], "") }, { ui.span(tostring(value), "") } }
		end
	end
	return if #items > 0 then ui.card({ ui.span("Codex subscription", "strong") }, { ui.kv(items) }) else nil
end

local panelDef = {
	init = function(_cx, _args, _saved)
		return {}
	end,
	view = function(_state, _cx)
		local now = os.time() * 1000
		local ok, snap = pcall(tern.kv.get, "asl/snapshot")
		if not ok or type(snap) ~= "table" then
			return { main = ui.col({ ui.text({ ui.span("waiting for first snapshot…", "muted") }) }) }
		end
		local parts: { any } = { panelInfoHeader(snap, now) }
		local prayers = panelPrayers(snap, now)
		if prayers then
			parts[#parts + 1] = prayers
		end
		local moneyCard = panelMoney(snap, now)
		if moneyCard then
			parts[#parts + 1] = moneyCard
		end
		local winCard = panelWindows(snap, now)
		if winCard then
			parts[#parts + 1] = winCard
		end
		local codexCard = panelCodex(snap, now)
		if codexCard then
			parts[#parts + 1] = codexCard
		end
		local footer = "asl " .. PLUGIN_VERSION
		if ternVersion then
			footer = footer .. " · tern " .. (ternVersion :: string)
		end
		parts[#parts + 1] = ui.text({ ui.span(footer, "dim") })
		return { main = ui.col(parts) }
	end,
	title = function(_state)
		return "Status Panel"
	end,
}

tern.block.define("panel", panelDef)
