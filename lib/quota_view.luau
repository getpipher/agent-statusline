--!strict
-- Pure preparation of grouped quota views for Tern: frame, turn selection,
-- and durable toggle merging. No tern, no I/O. Consumes lib/quota_groups.
local groups = require("./quota_groups")
local format = require("./format")
local windows = require("./windows")

local M = {}

local MAX_AGE_MS = 360000
local ORDER = { zai = 1, ["opencode-go"] = 2, ["openai-codex"] = 3, stencil = 4, ["xai-oauth"] = 5 }

local function deepCopy(v: any): any
	if type(v) ~= "table" then return v end
	local out: {[any]: any} = {}
	for k, val in pairs(v) do out[k] = deepCopy(val) end
	return out
end

local function isFinite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function liveGroup(g: any, nowMs: number): boolean
	if type(g) ~= "table" then return false end
	if g.availability ~= "fresh" and g.availability ~= "degraded" then return false end
	if not isFinite(g.fetchedAt) then return false end
	local age = nowMs - g.fetchedAt
	return age >= 0 and age <= MAX_AGE_MS
end

local function buildRow(provider: string, limit: any, nowMs: number): any?
	local view = groups.view(limit, nowMs)
	if view == nil then return nil end
	local row: {[string]: any} = { id = view.id, label = view.label, status = view.status }
	if isFinite(view.usagePct) then row.usage = view.usagePct end
	if isFinite(view.resetMs) then row.reset = format.formatReset(view.resetMs, nowMs) end
	if isFinite(view.usagePct) and isFinite(view.durationMs) and isFinite(view.elapsedPct) and isFinite(view.resetMs) then
		row.pace = windows.paceText(view.durationMs, view.usagePct, view.elapsedPct)
		row.heat = windows.heat(view.usagePct, view.paceOverSec > 0)
	elseif provider == "opencode-go" and (view.id == "monthly" or view.id == "opencode-go:monthly") and view.durationMs == nil and isFinite(view.usagePct) and isFinite(view.resetMs) then
		local duration = windows.monthlyWindowMs(view.resetMs)
		local start = view.resetMs - duration
		if duration > 0 and start <= nowMs and nowMs < view.resetMs then
			local elapsed = 100 * (nowMs - start) / duration
			row.estimatedElapsed = "~" .. tostring(math.floor(elapsed + 0.5)) .. "%"
			row.pace = "~" .. windows.paceText(duration, view.usagePct, elapsed)
		end
	end
	if isFinite(limit.usd) and isFinite(limit.tokens) and (provider ~= "xai-oauth" or view.id == "xai-oauth:credits:1w") then
		row.cost = { usd = limit.usd, tokens = limit.tokens }
	end
	return row
end

function M.frame(quota: any, config: any, nowMs: number): any
	local out: any = { turns = {}, slots = {}, panel = {}, choices = {} }
	if type(quota) ~= "table" or quota.revision ~= 2 or type(quota.groups) ~= "table" then
		return out
	end
	local seenProviders: {[string]: boolean} = {}
	local ordered = {}
	for _, g in ipairs(quota.groups) do
		if type(g) == "table" and type(g.provider) == "string" and type(g.handle) == "string" then
			if not seenProviders[g.provider] then
				seenProviders[g.provider] = true
				out.choices[#out.choices + 1] = g.provider
			end
			ordered[#ordered + 1] = g
		end
	end
	table.sort(ordered, function(a, b)
		local ra, rb = ORDER[a.provider] or 100, ORDER[b.provider] or 100
		if ra ~= rb then return ra < rb end
		if a.provider ~= b.provider then return a.provider < b.provider end
		if (a.name or a.handle) ~= (b.name or b.handle) then return (a.name or a.handle) < (b.name or b.handle) end
		return a.handle < b.handle
	end)
	for _, g in ipairs(ordered) do
		local rows = {}
		if type(g.limits) == "table" then
			for _, limit in ipairs(g.limits) do
				local row = buildRow(g.provider, limit, nowMs)
				if row then rows[#rows + 1] = row end
			end
		end
		-- Panel is the inspectability surface: every group, enabled or not,
		-- live or not. Non-live groups carry a reason; panel rows never cost.
		local panelRow: {[string]: any} = { provider = g.provider, handle = g.handle, name = groups.displayLabel(g.provider, g.name or g.provider) }
		if not liveGroup(g, nowMs) then
			panelRow.reason = if g.availability == "ambiguous" then "ambiguous" elseif g.availability == "stale" or (isFinite(g.fetchedAt) and nowMs - g.fetchedAt > MAX_AGE_MS) then "stale" else "unavailable"
			if #rows > 0 then panelRow.usage = rows[1].status end
		elseif #rows == 0 then
			panelRow.reason = "empty"
		else
			panelRow.usage = rows[1].status
		end
		if #rows > 0 then panelRow.rows = rows end
		out.panel[#out.panel + 1] = panelRow
		if groups.enabled(config, g.provider) and liveGroup(g, nowMs) and #rows > 0 then
			local turn: any = { handle = g.handle, provider = g.provider, name = groups.displayLabel(g.provider, g.name or g.provider), rows = rows }
			if g.availability == "degraded" then turn.degraded = true end
			local first = rows[1]
			if isFinite(first.usage) and type(first.heat) == "string" then
				turn.bar = { usagePct = first.usage, heat = first.heat }
			end
			out.turns[#out.turns + 1] = turn
			-- Compact slot mirrors the first row; deliberately money-free.
			out.slots[#out.slots + 1] = { handle = g.handle, provider = g.provider, name = groups.displayLabel(g.provider, g.name or g.provider), label = first.label, usage = first.usage, reset = first.reset }
		end
	end
	return out
end

function M.selectTurn(turns: any, previousHandle: string?, advance: boolean): any?
	if type(turns) ~= "table" or #turns == 0 then return nil end
	if advance and previousHandle ~= nil then
		for i, turn in ipairs(turns) do
			if turn.handle == previousHandle then
				return turns[if i < #turns then i + 1 else 1]
			end
		end
		return turns[1]
	end
	if previousHandle ~= nil then
		for _, turn in ipairs(turns) do
			if turn.handle == previousHandle then return turn end
		end
	end
	return turns[1]
end

function M.merge(config: any, answers: any): any
	local out = if type(config) == "table" then deepCopy(config) else {}
	out.rotateSubs = if type(out.rotateSubs) == "table" then deepCopy(out.rotateSubs) else {}
	-- before answers, so a stored off survives and defaults are explicit.
	-- `enabled` checks the raw map first, then legacy keys; xai-oauth has
	-- no legacy key and defaults to true.
	for provider in pairs(ORDER) do
		if out.rotateSubs[provider] == nil then
			out.rotateSubs[provider] = groups.enabled(out, provider)
		end
	end
	if type(answers) == "table" then
		for provider, answer in pairs(answers) do
			if type(answer) == "boolean" then out.rotateSubs[provider] = answer end
		end
	end
	return out
end

return M
