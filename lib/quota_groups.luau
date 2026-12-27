--!strict
-- Pure quota-group reconciliation. Consumes Task 1 Envelope reports.
local M = {}

local ORDER = { zai = 1, ["opencode-go"] = 2, ["openai-codex"] = 3, stencil = 4, ["xai-oauth"] = 5 }
local LEGACY = { zai = "rotZai", ["opencode-go"] = "rotOpen", ["openai-codex"] = "rotCodex", stencil = "rotStencil" }

local ALIAS: {[string]: string} = {
	["zai:credits:5h"] = "5hrs", ["zai:credits:1w"] = "7DAY",
	["openai-codex:primary"] = "5hrs", ["openai-codex:secondary"] = "7DAY",
	["stencil:5h"] = "5hrs", ["stencil:7d"] = "7DAY",
	["opencode-go:rolling-5h"] = "5hrs", ["opencode-go:weekly"] = "7DAY", ["opencode-go:monthly"] = "MONTH",
	["rolling-5h"] = "5hrs", ["weekly"] = "7DAY", ["monthly"] = "MONTH",
	["xai-oauth:credits:1w"] = "credits", ["xai-oauth:product:grokbuild:1w"] = "build", ["xai-oauth:product:grokchat:1w"] = "chat",
}
-- Alias rank per provider, then stable ID.
local RANK: {[string]: {[string]: number}} = {
	zai = { ["zai:credits:5h"] = 1, ["zai:credits:1w"] = 2 },
	["openai-codex"] = { ["openai-codex:primary"] = 1, ["openai-codex:secondary"] = 2 },
	stencil = { ["stencil:5h"] = 1, ["stencil:7d"] = 2 },
	["opencode-go"] = { ["rolling-5h"] = 1, ["weekly"] = 2, ["monthly"] = 3 },
	["xai-oauth"] = { ["xai-oauth:credits:1w"] = 1, ["xai-oauth:product:grokbuild:1w"] = 2, ["xai-oauth:product:grokchat:1w"] = 3 },
}

local function aliasLabel(id: string, label: string): string
	return ALIAS[id] or label
end

local function limitRank(provider: string, id: string): number
	local r = RANK[provider]
	if r then return r[id] or 100 end
	return 100
end

function M.view(limit: any, nowMs: number): any
	if limit.resetMs ~= nil and limit.resetMs <= nowMs then return nil end
	local v: {[string]: any} = { id = limit.id, label = aliasLabel(limit.id, limit.label) }
	for _, k in ipairs({ "status", "windowId", "windowLabel", "usagePct", "durationMs", "resetMs" }) do
		if limit[k] ~= nil then v[k] = limit[k] end
	end
	if limit.durationMs ~= nil and limit.durationMs > 0 and limit.resetMs ~= nil then
		local start = limit.resetMs - limit.durationMs
		if start <= nowMs and nowMs < limit.resetMs then
			local elapsed = 100 * (nowMs - start) / limit.durationMs
			v.elapsedPct = elapsed
			if limit.usagePct ~= nil then
				v.paceOverSec = limit.durationMs * (limit.usagePct - elapsed) / 100000
			end
		end
	end
	return v
end

function M.enabled(config: any, provider: string): boolean
	if type(config) == "table" and type(config.rotateSubs) == "table" then
		local v = config.rotateSubs[provider]
		if type(v) == "boolean" then return v end
	end
	local key = LEGACY[provider]
	if key and config ~= nil then
		local v = config[key]
		if v == false or v == "off" then return false end
	end
	return true
end

local function normLimits(limits: any): string
	local arr = {}
	for _, l in ipairs(limits or {}) do
		table.insert(arr, table.concat({ l.id or "", l.status or "", tostring(l.usagePct), tostring(l.durationMs), tostring(l.resetMs) }, "\1"))
	end
	table.sort(arr)
	return table.concat(arr, "\2")
end

local function providerRank(p: string): number return ORDER[p] or 100 end

function M.reconcile(previous: any, envelope: any, nowMs: number): any
	local st = {}
	if previous ~= nil then
		for k, v in pairs(previous) do st[k] = v end
	end
	st.unsafeThrough = st.unsafeThrough or {}
	st._misses = st._misses or {}
	st._ordinals = st._ordinals or {}
	st._retired = st._retired or {}
	st._quarantined = st._quarantined or {}
	st._seen = st._seen or {}

	local groups = {}
	if previous ~= nil and previous.quota ~= nil then
		for _, g in ipairs(previous.quota.groups or {}) do groups[#groups + 1] = g end
	end
	local byKey: {[string]: any} = {}
	for _, g in ipairs(groups) do byKey[g.provider .. "\0" .. g.handle] = g end

	local function markUnsafe(provider: string)
		st.unsafeThrough[provider] = math.max(st.unsafeThrough[provider] or 0, nowMs)
	end
	local function availFor(g: any, fresh: boolean): string
		if st._quarantined[g.provider .. "\0" .. g.handle] then return "ambiguous" end
		if fresh then return "fresh" end
		if nowMs - g.fetchedAt > 360000 then return "stale" end
		return "degraded"
	end

	if envelope.state ~= "ok" or envelope.complete == false and envelope.state ~= "ok" then
		-- handled below; fallthrough guard
	end

	if envelope.state == "ok" and envelope.complete == false then
		-- Scope ambiguity: retain prior groups, strip limits, mark ambiguous.
		if #groups == 0 then
			for k in pairs(st._quarantined) do st._quarantined[k] = nil end
			return { quota = { revision = 2, state = "unavailable", groups = {} }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen }
		end
		for _, g in ipairs(groups) do
			st._quarantined[g.provider .. "\0" .. g.handle] = true
			g.availability = "ambiguous"
			g.limits = {}
			markUnsafe(g.provider)
		end
		st._misses = {}
		return { quota = { revision = 2, state = "ok", groups = groups }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen }
	end

	if envelope.state ~= "ok" then
		for _, g in ipairs(groups) do
			g.availability = availFor(g, false)
			if g.availability ~= "ambiguous" then g.limits = g.limits end
		end
		st._misses = {}
		return { quota = { revision = 2, state = envelope.state, groups = groups }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen }
	end

	-- complete, ok
	local present: {[string]: boolean} = {}
	local newHandles: {[string]: boolean} = {}
	for _, rep in ipairs(envelope.reports or {}) do
		local key = rep.provider .. "\0" .. rep.handle
		local existing = byKey[key]
		if st._retired[key] and rep.fetchedAt <= (st.unsafeThrough[rep.provider] or 0) then
			-- tombstoned: do not resurrect at or below high-water mark
		else
			if existing ~= nil then
				if rep.fetchedAt < existing.fetchedAt then
					-- stale copy: ignore
				elseif rep.fetchedAt == existing.fetchedAt then
					if normLimits(rep.limits) ~= normLimits(existing.limits) then
						st._quarantined[key] = true
						existing.availability = "ambiguous"
						existing.limits = {}
						markUnsafe(rep.provider)
					end
				else
					-- strictly newer: replace wholesale, clear quarantine
					st._quarantined[key] = nil
					st._retired[key] = nil
					st._misses[key] = nil
					local nl = {}
					for _, l in ipairs(rep.limits or {}) do
						local v = M.view(l, nowMs)
						if v then nl[#nl + 1] = v end
					end
					table.sort(nl, function(a, b)
						local ra, rb = limitRank(rep.provider, a.id), limitRank(rep.provider, b.id)
						if ra ~= rb then return ra < rb end
						return a.id < b.id
					end)
					existing.fetchedAt = rep.fetchedAt
					existing.limits = nl
					existing.availability = "fresh"
					present[key] = true
				end
			else
				local priorSeen = st._seen[rep.provider] and st._seen[rep.provider][rep.handle] or false
				if not st._seen[rep.provider] then st._seen[rep.provider] = {} end
				if not priorSeen then
					st._seen[rep.provider][rep.handle] = true
					newHandles[rep.provider] = true
				end
				if #(rep.limits or {}) == 0 then
					-- empty report for unknown handle: no group; if previously seen, retire
					if priorSeen then
						st._retired[key] = true
						markUnsafe(rep.provider)
					end
				else
					local nl = {}
					for _, l in ipairs(rep.limits or {}) do
						local v = M.view(l, nowMs)
						if v then nl[#nl + 1] = v end
					end
					table.sort(nl, function(a, b)
						local ra, rb = limitRank(rep.provider, a.id), limitRank(rep.provider, b.id)
						if ra ~= rb then return ra < rb end
						return a.id < b.id
					end)
					local g = { provider = rep.provider, handle = rep.handle, fetchedAt = rep.fetchedAt, limits = nl, availability = "fresh" }
					groups[#groups + 1] = g
					byKey[key] = g
					present[key] = true
				end
			end
		end
	end

	-- Account-change / new-handle cutoff: advance after processing so the
	-- new handle itself is not filtered, but older copies are.
	for provider in pairs(newHandles) do
		-- Only a genuine change: provider already had other handles seen.
		local count = 0
		for _ in pairs(st._seen[provider] or {}) do count = count + 1 end
		if count > 1 then markUnsafe(provider) end
	end

	-- Misses for absent prior groups (not present, not quarantined-this-cycle handled above)
	local kept = {}
	for _, g in ipairs(groups) do
		local key = g.provider .. "\0" .. g.handle
		if present[key] then
			kept[#kept + 1] = g
		elseif st._quarantined[key] then
			st._misses[key] = (st._misses[key] or 0) + 1
			if st._misses[key] >= 2 then
				st._retired[key] = true
				st._misses[key] = nil
				markUnsafe(g.provider)
			else
				g.availability = "ambiguous"
				kept[#kept + 1] = g
			end
		else
			st._misses[key] = (st._misses[key] or 0) + 1
			if st._misses[key] >= 2 then
				st._retired[key] = true
				st._misses[key] = nil
				markUnsafe(g.provider)
			else
				g.availability = availFor(g, false)
				kept[#kept + 1] = g
			end
		end
	end
	groups = kept

	-- Ordinals: stable, assigned in byte order among known handles per provider.
	local byProv: {[string]: any} = {}
	for provider, handles in pairs(st._seen) do
		local arr = {}
		for h in pairs(handles) do arr[#arr + 1] = h end
		table.sort(arr)
		byProv[provider] = arr
	end
	for _, g in ipairs(groups) do
		local arr = byProv[g.provider] or {}
		local ord = 1
		for i, h in ipairs(arr) do if h == g.handle then ord = i break end end
		g.name = (#arr > 1) and (g.provider .. " #" .. ord) or g.provider
	end

	table.sort(groups, function(a, b)
		local ra, rb = providerRank(a.provider), providerRank(b.provider)
		if ra ~= rb then return ra < rb end
		if a.provider ~= b.provider then return a.provider < b.provider end
		return (a.name or "") < (b.name or "")
	end)

	return { quota = { revision = 2, state = "ok", groups = groups }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen }
end

return M
