--!strict
-- Agent Statusline — host half.
-- All data work lives in lib/*.luau pollers (quota zai/opencode, deen,
-- money). This entry starts them and assembles their patches into ONE
-- snapshot written to tern.kv "asl/snapshot" (seq-bumped on every accepted
-- patch; last-good data kept on provider failure; errors.* records why).
-- The panel block ("plugin.agent-statusline.panel") is defined here in the
-- panel phase; the manifest's [[blocks]] table lands with it.
local quotaPoll = require("./lib/quota_poll")
local quotaGroups = require("./lib/quota_groups")
local deen = require("./lib/deen")
local money = require("./lib/money")
local moneyView = require("./lib/money_view")
local format = require("./lib/format")
local windows = require("./lib/windows")
local quotaView = require("./lib/quota_view")
local bridge = require("./lib/bridge")

local seq = 0
local snapshot: any = nil
local quotaState: any = nil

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
	if quotaState ~= nil and type(quotaState.quota) == "table" then
		-- Tag empty arrays so tern.json encodes them as [] (not {}).
		local q = quotaState.quota
		tern.json.array(q.groups)
		for _, g in ipairs(q.groups or {}) do
			if type(g) == "table" then tern.json.array(g.limits) end
		end
		snapshot.quota = q
	end
	-- Attach spend onto the live groups (mutates limit tables in place), then frame.
	if quotaState ~= nil then
		money.attachSpend(snapshot.money and snapshot.money.byWindow, epochMs(), quotaState.quota and quotaState.quota.groups or {}, quotaState.unsafeThrough)
	end
	if not pcall(tern.kv.set, "asl/snapshot", snapshot) then
		tern.log.warn("could not publish statusline snapshot")
	end
end

local lastRequestedKey: string? = nil
local function onQuotaEnvelope(env: any)
	quotaState = quotaGroups.reconcile(quotaState, env, epochMs())
	-- Only re-poll when live eligibility (captured interval tuples) changes.
	local groups = quotaState.quota and quotaState.quota.groups
	if type(groups) == "table" then
		local ivs = money.intervals(groups, epochMs(), quotaState.unsafeThrough)
		local parts: { string } = {}
		for _, iv in ipairs(ivs) do
			parts[#parts + 1] = tostring(iv.provider) .. "\0" .. tostring(iv.handle) .. "\0" .. tostring(iv.id) .. "\0" .. tostring(iv.durationMs) .. "\0" .. tostring(iv.resetMs)
		end
		table.sort(parts)
		local key = table.concat(parts, "\n")
		if key ~= lastRequestedKey then
			lastRequestedKey = key
			money.requestPoll()
		end
	end
	publish()
end

local function mergeProvider(name: string, patch: any, err: string?)
	if snapshot == nil then return end
	if name == "money" then
		if patch ~= nil then snapshot.money = patch end
		snapshot.errors.money = err
	elseif name == "deen" then
		if patch ~= nil then snapshot.deen = patch end
		snapshot.errors.deen = err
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
	m.byWindow = nil -- legacy buckets are dropped; global totals preserved
	return m
end

snapshot = {
	seq = 0,
	updatedMs = epochMs(),
	money = seedMoney(), -- bridge a recent completed scan across reload
	quota = { revision = 2, state = "unavailable", groups = tern.json.array({}) },
	deen = nil,
	errors = { deen = nil, money = nil },
}
publish()

money.setWindows(function()
	if quotaState == nil then return nil end
	return { quotaState.quota and quotaState.quota.groups or {}, quotaState.unsafeThrough }
end)

quotaPoll.start(onQuotaEnvelope)
deen.start(function(part, err) mergeProvider("deen", part, err) end)
money.start(function(part, err) mergeProvider("money", part, err) end)

-- Honor manual refresh requests (window "Refresh" widget button / command):
-- a stamp newer than the last handled one forces an immediate cycle on every
-- poller. deen also watches the stamp itself; forcing it here is idempotent.
local lastRefreshHandled = 0
local function pollRefreshRequest()
	local v = bridge.readRefresh()
	if v ~= nil and v > lastRefreshHandled then
		lastRefreshHandled = v
		quotaPoll.refresh()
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
	quotaPoll.stop()
	money.stop()
end)

-- ── panel block (plugin.agent-statusline.panel) ─────────────────────────
-- Freshness = at render (open/focus): view reads tern.kv fresh every call.
-- The compact surfaces (segments + widget) are the live ones.
local PLUGIN_VERSION = "0.2.40" -- keep in sync with plugin.toml + renderer package.json (lockstep enforced by release.yml tag guard)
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

local function panelQuota(snap: any, now: number): any?
	local cols: { any } = tern.json.array({
		{ id = "win", head = "Window" },
		{ id = "usage", head = "Usage" },
		{ id = "pace", head = "Pace" },
		{ id = "cost", head = "Cost" },
		{ id = "resets", head = "Resets" },
	})
	local rows: { any } = tern.json.array({})
	local frame = quotaView.frame(type(snap.quota) == "table" and snap.quota or nil, bridge.readConfig(), now)
	for _, panelRow in ipairs(frame.panel or {}) do
		if type(panelRow) == "table" then
			local reason = if type(panelRow.reason) == "string" then panelRow.reason else nil
			if reason ~= nil then
				rows[#rows + 1] = {
					{ ui.span(panelRow.name or panelRow.provider, "mono") },
					{ ui.span(tostring(reason), "dim") },
					{}, {}, {},
				}
			else
				for _, row in ipairs(panelRow.rows or {}) do
					local estimated = type(row.estimatedElapsed) == "string"
					rows[#rows + 1] = {
						{ ui.span((panelRow.name or quotaGroups.displayLabel(panelRow.provider)) .. " " .. (row.label or ""), "mono") },
						if type(row.usage) == "number" then ui.meter_cell(math.max(0, math.min(1, row.usage / 100)), { 0.7, 0.9 }) else {},
						{ ui.span(if estimated and type(row.pace) == "string" and row.pace ~= "" then row.estimatedElapsed .. " · " .. row.pace elseif estimated then row.estimatedElapsed elseif type(row.pace) == "string" and row.pace ~= "" then row.pace else "—", if estimated then "dim" elseif type(row.heat) == "string" and row.heat == "error" then "error" elseif type(row.heat) == "string" and row.heat == "warn" then "warning" else "success") },
						if type(row.cost) == "table" then { ui.span("$" .. format.formatMoney(row.cost.usd) .. (if type(row.cost.tokens) == "number" then " · " .. format.fmtTokens(row.cost.tokens) else ""), "dim") } else {},
						{ ui.span(if type(row.reset) == "string" then row.reset else "—", "dim") },
					}
				end
			end
		end
	end
	local ageText = "source: omp quota reports · no data"
	if type(snap.quota) == "table" then
		local newest: number? = nil
		for _, g in ipairs(snap.quota.groups or {}) do
			if type(g) == "table" and type(g.fetchedAt) == "number" and (newest == nil or g.fetchedAt > newest) then newest = g.fetchedAt end
		end
		if newest ~= nil then
			ageText = "source: omp quota reports · " .. format.formatSpan(math.max(0, now - newest)) .. " old"
		else
			ageText = "source: omp quota reports (" .. tostring(snap.quota.state) .. ") · local reread only"
		end
	end
	if #rows == 0 then
		return ui.card({ ui.span("Quota", "strong") }, { ui.text({ ui.span(ageText, "muted") }) })
	end
	return ui.card({ ui.span("Quota · " .. ageText, "strong") }, { ui.table(cols, rows) })
end

local panelDef = {
	init = function(cx, _args, _saved)
		local state: any = { closed = false, timer = nil }
		local arm: () -> ()
		arm = function()
			if state.closed then return end
			pcall(function() cx:render() end)
			if state.closed then return end
			state.timer = tern.timer(5000, arm)
		end
		state.timer = tern.timer(5000, arm)
		return state
	end,
	unmount = function(state, _cx)
		state.closed = true
		if state.timer ~= nil then pcall(function() state.timer:cancel() end) end
	end,
	view = function(_state, _cx)
		local now = os.time() * 1000
		local snap = snapshot
		if type(snap) ~= "table" then
			return { main = ui.col({ ui.text({ ui.span("waiting for first snapshot…", "muted") }) }) }
		end
		local parts: { any } = { panelInfoHeader(snap, now) }
		local prayers = panelPrayers(snap, now)
		if prayers then parts[#parts + 1] = prayers end
		local moneyCard = panelMoney(snap, now)
		if moneyCard then parts[#parts + 1] = moneyCard end
		local quotaCard = panelQuota(snap, now)
		if quotaCard then parts[#parts + 1] = quotaCard end
		local footer = "asl " .. PLUGIN_VERSION
		if ternVersion then footer = footer .. " · tern " .. (ternVersion :: string) end
		parts[#parts + 1] = ui.text({ ui.span(footer, "dim") })
		return { main = ui.col(parts) }
	end,
	title = function(_state) return "Status Panel" end,
}

tern.block.define("panel", panelDef)
