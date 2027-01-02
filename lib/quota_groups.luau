--!strict
-- Pure quota-group reconciliation. Consumes Task 1 Envelope reports.
local M = {}

local ORDER = { zai = 1, ["opencode-go"] = 2, ["openai-codex"] = 3, stencil = 4, ["xai-oauth"] = 5 }
local LEGACY = { zai = "rotZai", ["opencode-go"] = "rotOpen", ["openai-codex"] = "rotCodex", stencil = "rotStencil" }

local ALIAS: {[string]: string} = {
	["zai:credits:5h"] = "5hrs", ["zai:credits:1w"] = "7DAY",
	["openai-codex:primary"] = "5hrs", ["openai-codex:secondary"] = "7DAY",
	["stencil:5h"] = "5hrs", ["stencil:7d"] = "7DAY", ["stencil:30d"] = "30D MEDIA",
	["opencode-go:rolling-5h"] = "5hrs", ["opencode-go:weekly"] = "7DAY", ["opencode-go:monthly"] = "MONTH",
	["rolling-5h"] = "5hrs", ["weekly"] = "7DAY", ["monthly"] = "MONTH",
	["xai-oauth:credits:1w"] = "credits", ["xai-oauth:product:grokbuild:1w"] = "build", ["xai-oauth:product:grokchat:1w"] = "chat",
}
-- Alias rank per provider, then stable ID.
local RANK: {[string]: {[string]: number}} = {
	zai = { ["zai:credits:5h"] = 1, ["zai:credits:1w"] = 2 },
	["openai-codex"] = { ["openai-codex:primary"] = 1, ["openai-codex:secondary"] = 2 },
	stencil = { ["stencil:5h"] = 1, ["stencil:7d"] = 2, ["stencil:30d"] = 3 },
	["opencode-go"] = { ["rolling-5h"] = 1, ["weekly"] = 2, ["monthly"] = 3 },
	["xai-oauth"] = { ["xai-oauth:credits:1w"] = 1, ["xai-oauth:product:grokbuild:1w"] = 2, ["xai-oauth:product:grokchat:1w"] = 3 },
}

local function aliasLabel(id: string, label: string): string
	return ALIAS[id] or label
end

-- Drop grokbuild only when credits shares its weekly window exactly on
-- usagePct/resetMs/durationMs (all present on both); any divergence or
-- missing field keeps both. Preserves order of remaining limits.
local function dedupXaiBuild(nl: any): any
	local credits: any, build: any
	for _, v in ipairs(nl) do
		if v.id == "xai-oauth:credits:1w" then credits = v
		elseif v.id == "xai-oauth:product:grokbuild:1w" then build = v end
	end
	if credits == nil or build == nil then return nl end
	if credits.usagePct == nil or credits.resetMs == nil or credits.durationMs == nil then return nl end
	if build.usagePct == nil or build.resetMs == nil or build.durationMs == nil then return nl end
	if credits.usagePct ~= build.usagePct or credits.resetMs ~= build.resetMs or credits.durationMs ~= build.durationMs then return nl end
	local out = {}
	for _, v in ipairs(nl) do if v ~= build then out[#out + 1] = v end end
	return out
end

local DISPLAY_ALIAS: {[string]: string} = { ["opencode-go"] = "GO", ["openai-codex"] = "codex", ["xai-oauth"] = "xai" }

-- Presentation alias for a raw provider id, preserving any " #N" ordinal
-- suffix from `name` regardless of its prefix. Idempotent: already-mapped
-- names ("GO #2") round-trip unchanged. Snapshot g.name stays raw.
function M.displayLabel(provider: string, name: string?): string
	local base = DISPLAY_ALIAS[provider] or provider
	local suffix = (name or ""):match(" #%d+$")
	return if suffix then base .. suffix else base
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
	if limit.durationMs ~= nil and limit.durationMs > 0 and limit.resetMs ~= nil and limit.id ~= "stencil:30d" then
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

-- Normalize through view filtering so expired/unbounded limits do not create
-- phantom equal-time conflicts.
local function normViewed(provider: string, limits: any, nowMs: number): string
	local arr = {}
	for _, l in ipairs(limits or {}) do
		local v = M.view(l, nowMs)
		if v then table.insert(arr, v) end
	end
	table.sort(arr, function(a: any, b: any) local ra, rb = limitRank(provider, a.id), limitRank(provider, b.id) if ra ~= rb then return ra < rb end return a.id < b.id end)
	-- Dedup before normalizing so a raw (3-entry) report compares equal
	-- to its deduped stored form (2 entries), preventing phantom
	-- equal-time quarantines for identical-triple credits/build.
	local normed = {}
	for _, v in ipairs(dedupXaiBuild(arr)) do
		table.insert(normed, table.concat({ v.id or "", v.status or "", tostring(v.usagePct), tostring(v.durationMs), tostring(v.resetMs) }, "\1"))
	end
	table.sort(normed)
	return table.concat(normed, "\2")
end

function M.reconcile(previous: any, envelope: any, nowMs: number): any
	local function deepCopyTbl(v: any): any
		if type(v) ~= "table" then return v end
		local out: any = {}
		for k, val in pairs(v) do out[k] = deepCopyTbl(val) end
		return out
	end
	local st: any = {}
	if previous ~= nil then
		st.unsafeThrough = deepCopyTbl(previous.unsafeThrough) or {}
		st._misses = deepCopyTbl(previous._misses) or {}
		st._ordinals = deepCopyTbl(previous._ordinals) or {}
		st._retired = deepCopyTbl(previous._retired) or {}
		st._quarantined = deepCopyTbl(previous._quarantined) or {}
		st._ambiguous = deepCopyTbl(previous._ambiguous) or {}
		st._rawLimits = deepCopyTbl(previous._rawLimits) or {}
		st._seen = deepCopyTbl(previous._seen) or {}
	else
		st.unsafeThrough, st._misses, st._ordinals = {}, {}, {}
		st._retired, st._quarantined, st._seen = {}, {}, {}
		st._ambiguous, st._rawLimits = {}, {}
	end
	local function ageAvail(fetchedAt: number): string
		local age = nowMs - fetchedAt
		if age < 0 then return "degraded" end
		if age > 360000 then return "stale" end
		return "fresh"
	end
	local groups = {}
	if previous ~= nil and previous.quota ~= nil then
		for _, g in ipairs(previous.quota.groups or {}) do
		local ng = deepCopyTbl(g)
		groups[#groups + 1] = ng
	end
	end
	local byKey: {[string]: any} = {}
	for _, g in ipairs(groups) do byKey[g.provider .. "\0" .. g.handle] = g end

	local function markUnsafe(provider: string)
		st.unsafeThrough[provider] = math.max(st.unsafeThrough[provider] or 0, nowMs)
	end
	local function finalize(gs: any): any
		-- Assign ordinals to unassigned handles in byte order; preserve existing.
		local pending: {[string]: any} = {}
		for _, g in ipairs(gs) do
			local prov = st._ordinals[g.provider]
			if prov == nil or prov[g.handle] == nil then
				pending[g.provider] = pending[g.provider] or {}
				pending[g.provider][#pending[g.provider] + 1] = g.handle
			end
		end
		for provider, handles in pairs(pending) do
			local prov = st._ordinals[provider] or {}
			local maxOrd = 0
			for _, o in pairs(prov) do if o > maxOrd then maxOrd = o end end
			table.sort(handles)
			for _, h in ipairs(handles) do maxOrd = maxOrd + 1; prov[h] = maxOrd end
			st._ordinals[provider] = prov
		end
		for _, g in ipairs(gs) do
			local ord = st._ordinals[g.provider][g.handle]
			g.name = (ord > 1) and (g.provider .. " #" .. ord) or g.provider
		end
		table.sort(gs, function(a, b)
			local ra, rb = providerRank(a.provider), providerRank(b.provider)
			if ra ~= rb then return ra < rb end
			if a.provider ~= b.provider then return a.provider < b.provider end
			local oa = st._ordinals[a.provider][a.handle] or 0
			local ob = st._ordinals[b.provider][b.handle] or 0
			if oa ~= ob then return oa < ob end
			return a.handle < b.handle
		end)
		return gs
	end
	local function availFor(g: any, fresh: boolean): string
		if st._quarantined[g.provider .. "\0" .. g.handle] then return "ambiguous" end
		if fresh then return ageAvail(g.fetchedAt) end
		return ageAvail(g.fetchedAt) == "fresh" and "degraded" or ageAvail(g.fetchedAt)
	end

	if envelope.state ~= "ok" or envelope.complete == false and envelope.state ~= "ok" then
		-- handled below; fallthrough guard
	end

	if envelope.state == "ok" and envelope.complete == false then
		local matched: {[string]: boolean} = {}
		local function sortedViews(provider: string, limits: any): any
			local nl = {}
			for _, l in ipairs(limits or {}) do local v = M.view(l, nowMs) if v then nl[#nl + 1] = v end end
			table.sort(nl, function(a, b) local ra, rb = limitRank(provider, a.id), limitRank(provider, b.id) if ra ~= rb then return ra < rb end return a.id < b.id end)
			return dedupXaiBuild(nl)
		end
		for _, rep in ipairs(envelope.reports or {}) do
			local key = rep.provider .. "\0" .. rep.handle
			local g = byKey[key]
			if g ~= nil then
				matched[key] = true
				st._misses[key] = nil
				if st._quarantined[key] or st._ambiguous[key] then
					g.availability = "ambiguous"
				elseif rep.fetchedAt > g.fetchedAt then
					g.limits = sortedViews(rep.provider, rep.limits); g.fetchedAt = rep.fetchedAt
					st._ambiguous[key] = nil; st._rawLimits[key] = nil
					g.availability = ageAvail(rep.fetchedAt)
				elseif rep.fetchedAt == g.fetchedAt and normViewed(rep.provider, rep.limits, nowMs) ~= normViewed(rep.provider, g.limits, nowMs) then
					st._quarantined[key] = true
					g.availability = "ambiguous"; g.limits = {}
					markUnsafe(rep.provider)
				else
					if st._quarantined[key] or st._ambiguous[key] then g.availability = "ambiguous" else g.availability = ageAvail(g.fetchedAt) end
				end
			elseif st._retired[key] and rep.fetchedAt <= (st.unsafeThrough[rep.provider] or 0) then
				matched[key] = true -- tombstoned: do not republish
			else
				if not st._seen[rep.provider] then st._seen[rep.provider] = {} end
				if not st._seen[rep.provider][rep.handle] then st._seen[rep.provider][rep.handle] = true end
				if #(rep.limits or {}) > 0 then
					local wasRetired = st._retired[key] ~= nil
					local wasQuarantined = st._quarantined[key] ~= nil or st._ambiguous[key] ~= nil
					if wasRetired or wasQuarantined then
						st._retired[key] = nil; st._quarantined[key] = nil; st._ambiguous[key] = nil; st._rawLimits[key] = nil
						markUnsafe(rep.provider)
					end
					local ng = { provider = rep.provider, handle = rep.handle, fetchedAt = rep.fetchedAt, limits = sortedViews(rep.provider, rep.limits), availability = ageAvail(rep.fetchedAt) }
					groups[#groups + 1] = ng; byKey[key] = ng
				end
				matched[key] = true
			end
		end
		if #groups == 0 then
			return { quota = { revision = 2, state = "unavailable", groups = {} }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen, _ambiguous = st._ambiguous, _rawLimits = st._rawLimits }
		end
		for _, g in ipairs(groups) do
			local key = g.provider .. "\0" .. g.handle
			if not matched[key] then
				if st._rawLimits[key] == nil then st._rawLimits[key] = deepCopyTbl(g.limits) end
				st._ambiguous[key] = true
				g.availability = "ambiguous"; g.limits = {}
				markUnsafe(g.provider)
			end
		end
		st._misses = {}
		groups = finalize(groups)
		return { quota = { revision = 2, state = "ok", groups = groups }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen, _ambiguous = st._ambiguous, _rawLimits = st._rawLimits }
	end

	if envelope.state ~= "ok" then
		for _, g in ipairs(groups) do
			g.availability = availFor(g, false)
			if g.availability ~= "ambiguous" then g.limits = g.limits end
		end
		st._misses = {}
		return { quota = { revision = 2, state = envelope.state, groups = groups }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen, _ambiguous = st._ambiguous, _rawLimits = st._rawLimits }
	end

	-- complete, ok
	local present: {[string]: boolean} = {}
	local newHandles: {[string]: boolean} = {}
	local hadPrior: {[string]: boolean} = {}
	for prov in pairs(st._seen) do hadPrior[prov] = true end
	for _, rep in ipairs(envelope.reports or {}) do
		local key = rep.provider .. "\0" .. rep.handle
		local existing = byKey[key]
		if st._retired[key] and rep.fetchedAt <= (st.unsafeThrough[rep.provider] or 0) then
			-- tombstoned: do not resurrect at or below high-water mark
		else
			if existing ~= nil then
				if rep.fetchedAt < existing.fetchedAt then
					st._misses[key] = nil
					if st._quarantined[key] or st._ambiguous[key] then existing.availability = "ambiguous" else existing.availability = ageAvail(existing.fetchedAt) end
					present[key] = true
				elseif rep.fetchedAt == existing.fetchedAt then
					if st._ambiguous[key] then
						local stored = st._rawLimits[key]
						local nl = {}
						for _, l in ipairs(rep.limits or {}) do local v = M.view(l, nowMs) if v then nl[#nl + 1] = v end end
						table.sort(nl, function(a, b) local ra, rb = limitRank(rep.provider, a.id), limitRank(rep.provider, b.id) if ra ~= rb then return ra < rb end return a.id < b.id end)
						local matches = stored ~= nil and normViewed(rep.provider, nl, nowMs) == normViewed(rep.provider, stored, nowMs)
						st._ambiguous[key] = nil; st._rawLimits[key] = nil
						if matches then
							existing.limits = dedupXaiBuild(nl)
							existing.availability = ageAvail(existing.fetchedAt)
							markUnsafe(rep.provider)
						else
							st._quarantined[key] = true
							existing.availability = "ambiguous"; existing.limits = {}
							markUnsafe(rep.provider)
						end
						st._misses[key] = nil; present[key] = true
					elseif normViewed(rep.provider, rep.limits, nowMs) ~= normViewed(rep.provider, existing.limits, nowMs) then
						st._quarantined[key] = true
						existing.availability = "ambiguous"
						existing.limits = {}
						markUnsafe(rep.provider)
						st._misses[key] = nil
						present[key] = true
					else
						st._misses[key] = nil
						existing.availability = ageAvail(existing.fetchedAt)
						present[key] = true
					end
				else
					-- strictly newer: replace wholesale, clear quarantine
					if #(rep.limits or {}) == 0 then
						st._quarantined[key] = nil; st._ambiguous[key] = nil; st._rawLimits[key] = nil
						st._retired[key] = true
						st._misses[key] = nil
						markUnsafe(rep.provider)
						-- drop group below
						existing.fetchedAt = rep.fetchedAt
						existing.limits = {}
						existing._drop = true
					else
						local wasQuarantined = st._quarantined[key] ~= nil
						local wasAmbiguous = st._ambiguous[key] ~= nil
						st._quarantined[key] = nil; st._ambiguous[key] = nil; st._rawLimits[key] = nil
						st._retired[key] = nil
						st._misses[key] = nil
						if wasQuarantined or wasAmbiguous then markUnsafe(rep.provider) end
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
					existing.limits = dedupXaiBuild(nl)
					existing.availability = ageAvail(rep.fetchedAt)
					present[key] = true
				end
			end
			else
				local priorSeen = st._seen[rep.provider] and st._seen[rep.provider][rep.handle] or false
				if not st._seen[rep.provider] then st._seen[rep.provider] = {} end
				if not priorSeen then
					st._seen[rep.provider][rep.handle] = true
					if hadPrior[rep.provider] then newHandles[rep.provider] = true end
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
					local wasRetired = st._retired[key] ~= nil
					local wasQuarantined = st._quarantined[key] ~= nil or st._ambiguous[key] ~= nil
					st._quarantined[key] = nil; st._ambiguous[key] = nil; st._rawLimits[key] = nil
					if wasRetired or wasQuarantined then
						st._retired[key] = nil
						markUnsafe(rep.provider)
					end
					local g = { provider = rep.provider, handle = rep.handle, fetchedAt = rep.fetchedAt, limits = dedupXaiBuild(nl), availability = ageAvail(rep.fetchedAt) }
					groups[#groups + 1] = g
					byKey[key] = g
					present[key] = true
				end
			end
		end
	end

	-- Overlapping scopes: same provider, distinct handles sharing a limit id.
	local byProvIds: {[string]: {[string]: string}} = {}
	for _, rep in ipairs(envelope.reports or {}) do
		byProvIds[rep.provider] = byProvIds[rep.provider] or {}
		for _, l in ipairs(rep.limits or {}) do
			local first = byProvIds[rep.provider][l.id]
			if first ~= nil and first ~= rep.handle then markUnsafe(rep.provider) end
			if first == nil then byProvIds[rep.provider][l.id] = rep.handle end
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
		if g._drop then
			-- retired by newer empty report
		elseif present[key] then
			kept[#kept + 1] = g
		elseif st._quarantined[key] or st._ambiguous[key] then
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

	groups = finalize(groups)
	return { quota = { revision = 2, state = "ok", groups = groups }, unsafeThrough = st.unsafeThrough, _misses = st._misses, _ordinals = st._ordinals, _retired = st._retired, _quarantined = st._quarantined, _seen = st._seen, _ambiguous = st._ambiguous, _rawLimits = st._rawLimits }
end

return M
