--!strict
-- Reconcile raw session spend against live quota groups. Pure: no tern.
local M = {}

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v > -math.huge and v < math.huge
end

-- Eligible intervals for the given groups at nowMs. Scope ambiguity is
-- counted before display/timing filters: a provider with multiple distinct
-- handles, an ambiguous group, or a duplicate limit id is suppressed whole.
function M.intervals(groups: any, nowMs: number, unsafeThrough: any): any
	local out: any = {}
	if type(groups) ~= "table" then return out end
	-- Count distinct handles per provider, before any limit filtering.
	local handles: {[string]: {[string]: boolean}} = {}
	for _, g in ipairs(groups) do
		if type(g) == "table" and type(g.provider) == "string" and type(g.handle) == "string" then
			local set = handles[g.provider] or {}
			set[g.handle] = true
			handles[g.provider] = set
		end
	end
	local function suppressed(provider: string): boolean
		local set = handles[provider]
		if set == nil then return false end
		local n = 0
		for _ in pairs(set) do n += 1 end
		return n > 1
	end
	-- Duplicate limit ids per provider suppress the provider whole.
	local seen: {[string]: {[string]: boolean}} = {}
	local dupProvider: {[string]: boolean} = {}
	for _, g in ipairs(groups) do
		if type(g) == "table" and type(g.provider) == "string" and type(g.limits) == "table" then
			local set = seen[g.provider] or {}
			for _, l in ipairs(g.limits) do
				if type(l) == "table" and type(l.id) == "string" then
					if set[l.id] then dupProvider[g.provider] = true end
					set[l.id] = true
				end
			end
			seen[g.provider] = set
		end
	end
	for _, g in ipairs(groups) do
		if type(g) == "table" and type(g.provider) == "string" and type(g.handle) == "string"
			and type(g.limits) == "table" and not suppressed(g.provider) and not dupProvider[g.provider] then
			local provider = g.provider
			-- Live age: ambiguous groups and stale/future fetches are not live.
			if g.availability ~= "ambiguous" and isFiniteNumber(g.fetchedAt)
				and nowMs - g.fetchedAt >= 0 and nowMs - g.fetchedAt <= 360000 then
				local candidates: any = {}
				for _, l in ipairs(g.limits) do
					if type(l) == "table" and type(l.id) == "string"
						and isFiniteNumber(l.durationMs) and l.durationMs > 0
						and isFiniteNumber(l.resetMs) and l.resetMs > nowMs
						and l.resetMs - l.durationMs <= nowMs
						and (provider ~= "xai-oauth" or l.id == "xai-oauth:credits:1w") then
						local cutoff = if type(unsafeThrough) == "table" then unsafeThrough[provider] else nil
						if not (isFiniteNumber(cutoff) and l.resetMs - l.durationMs <= cutoff) then
							candidates[#candidates + 1] = l
						end
					end
				end
				-- Unclear product overlaps: distinct ids sharing one interval
				-- (same duration+reset) cannot be told apart, so drop that interval.
				local byInterval: {[string]: number} = {}
				for _, l in ipairs(candidates) do
					local k = tostring(l.durationMs) .. "\0" .. tostring(l.resetMs)
					byInterval[k] = (byInterval[k] or 0) + 1
				end
				for _, l in ipairs(candidates) do
					local k = tostring(l.durationMs) .. "\0" .. tostring(l.resetMs)
					if byInterval[k] == 1 then
						out[#out + 1] = {
							provider = provider, handle = g.handle, id = l.id,
							durationMs = l.durationMs, resetMs = l.resetMs,
						}
					end
				end
			end
		end
	end
	return out
end

function M.attachSpend(byWindow: any, nowMs: number, groups: any, unsafeThrough: any): ()
	if type(groups) ~= "table" then return end
	-- Clear every attachment first, including on ineligible limits.
	for _, g in ipairs(groups) do
		if type(g) == "table" and type(g.limits) == "table" then
			for _, l in ipairs(g.limits) do
				if type(l) == "table" then
					l.usd = nil
					l.tokens = nil
				end
			end
		end
	end
	if type(byWindow) ~= "table" then return end
	local eligible = M.intervals(groups, nowMs, unsafeThrough)
	local target: {[string]: any} = {}
	for _, iv in ipairs(eligible) do
		target[iv.provider .. "\0" .. iv.handle .. "\0" .. iv.id .. "\0" .. tostring(iv.durationMs) .. "\0" .. tostring(iv.resetMs)] = iv
	end
	local counts: {[string]: number} = {}
	local byKey: {[string]: any} = {}
	for _, s in ipairs(byWindow) do
		if type(s) == "table" and type(s.provider) == "string" and type(s.handle) == "string"
			and type(s.id) == "string" and isFiniteNumber(s.durationMs) and isFiniteNumber(s.resetMs)
			and isFiniteNumber(s.usd) and isFiniteNumber(s.tokens) then
			local k = s.provider .. "\0" .. s.handle .. "\0" .. s.id .. "\0" .. tostring(s.durationMs) .. "\0" .. tostring(s.resetMs)
			if target[k] ~= nil then
				counts[k] = (counts[k] or 0) + 1
				byKey[k] = s
			end
		end
	end
	for k, iv in pairs(target) do
		if counts[k] == 1 then
			local s = byKey[k]
			for _, g in ipairs(groups) do
				if g.provider == iv.provider and g.handle == iv.handle and type(g.limits) == "table" then
					for _, l in ipairs(g.limits) do
						if l.id == iv.id and l.durationMs == iv.durationMs and l.resetMs == iv.resetMs then
							l.usd = s.usd
							l.tokens = s.tokens
						end
					end
				end
			end
		end
	end
end

return M
