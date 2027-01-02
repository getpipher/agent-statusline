-- Quota view preparation tests. Run: luau test/quota-view.test.luau
local v = require("../lib/quota_view")
local groups = require("../lib/quota_groups")
local bridge = require("../lib/bridge")

local function lim(id, label, usagePct, resetMs, extra)
	local l = { id = id, label = label, status = "ok", usagePct = usagePct, resetMs = resetMs }
	if extra then for k, val in pairs(extra) do l[k] = val end end
	return l
end

-- Brief red case: opted-out status remains inspectable in the panel.
local q = { revision = 2, state = "ok", groups = {{ provider = "new", handle = "a", name = "new",
	fetchedAt = 1000, availability = "fresh", limits = {{ id = "lim", label = "cap", status = "blocked" }} }} }
local c = v.merge({ city = "Solo", rotOpen = false, rotCodex = false, rotateSubs = { gone = false } }, { new = false })
assert(c.rotateSubs["opencode-go"] == false and c.rotateSubs["openai-codex"] == false)
local f = v.frame(q, c, 1000)
assert(#f.turns == 0 and #f.slots == 0 and f.choices[1] == "new")
assert(f.panel[1].usage == "blocked" and not f.panel[1].cost)
assert(c.city == "Solo" and c.rotateSubs.gone == false)
local unknown = table.clone(q)
unknown.revision = 3
assert(#v.frame(unknown, {}, 1000).turns == 0)
assert(#v.frame(q, {}, 361000).turns == 1 and #v.frame(q, {}, 361001).turns == 0)

-- merge materializes legacy preferences and preserves the input config.
local src = { rotZai = false, rotStencil = "off", rotateSubs = { keep = true } }
local merged = v.merge(src, { stencil = true })
assert(merged.rotateSubs.zai == false and merged.rotateSubs.stencil == true and merged.rotateSubs.keep == true)
assert(merged.rotateSubs["opencode-go"] == true and merged.rotateSubs["openai-codex"] == true)
assert(src.rotateSubs.zai == nil and src.rotateSubs.stencil == nil)
assert(v.merge({ rotOpen = false }, {}).rotateSubs["opencode-go"] == false)
assert(v.merge({}, {}).rotateSubs["xai-oauth"] == true)
assert(v.merge({}, { ["xai-oauth"] = false }).rotateSubs["xai-oauth"] == false)

-- Malformed config / rotateSubs normalize to {} instead of crashing.
assert(v.merge(nil, {}).rotateSubs.zai == true)
assert(v.merge("junk", {}).rotateSubs.zai == true)
assert(v.merge({ rotateSubs = "junk" }, {}).rotateSubs.zai == true)
assert(v.merge({ rotateSubs = 42, rotOpen = false }, {}).rotateSubs["opencode-go"] == false)

-- Age gate is symmetric: future fetches are not live; stale is panel-only.
local future = { revision = 2, state = "ok", groups = {{ provider = "zai", handle = "h", name = "zai",
	fetchedAt = 2000, availability = "fresh", limits = { lim("zai:credits:5h", "5h", 10, 100000) } }} }
assert(#v.frame(future, {}, 1000).turns == 0)

-- Degraded groups stay visible, marked; stale/ambiguous are panel-only with reasons.
local degraded = { revision = 2, state = "ok", groups = {{ provider = "zai", handle = "h", name = "zai",
	fetchedAt = 1000, availability = "degraded", limits = { lim("zai:credits:5h", "5h", 42, 100000, { durationMs = 100000 }) } }} }
local df = v.frame(degraded, {}, 1000)
assert(#df.turns == 1 and df.turns[1].degraded == true and df.turns[1].rows[1].usage == 42)
assert(df.turns[1].rows[1].pace == nil or type(df.turns[1].rows[1].pace) == "string")
local stale = table.clone(degraded); stale.groups = table.clone(degraded.groups)
stale.groups[1] = table.clone(degraded.groups[1]); stale.groups[1].availability = "stale"
local sf = v.frame(stale, {}, 1000)
assert(#sf.turns == 0 and #sf.slots == 0 and sf.panel[1].reason == "stale")
local amb = table.clone(degraded); amb.groups = table.clone(degraded.groups)
amb.groups[1] = table.clone(degraded.groups[1]); amb.groups[1].availability = "ambiguous"
assert(v.frame(amb, {}, 1000).panel[1].reason == "ambiguous")

-- Countdown-only row (no usage): no bar, no pace, reset countdown present.
local cd = { revision = 2, state = "ok", groups = {{ provider = "zai", handle = "h", name = "zai",
	fetchedAt = 1000, availability = "fresh", limits = { { id = "zai:credits:5h", label = "5h", status = "ok", resetMs = 1000 + 3600000 } } }} }
local cdf = v.frame(cd, {}, 1000)
assert(#cdf.turns == 1 and cdf.turns[1].bar == nil and cdf.turns[1].rows[1].reset == "1h 0m" and cdf.turns[1].rows[1].pace == nil)

-- Usage without pace data (no durationMs): no heat, so no bar.
local noPace = { revision = 2, state = "ok", groups = {{ provider = "zai", handle = "h", name = "zai",
	fetchedAt = 1000, availability = "fresh", limits = { lim("zai:credits:5h", "5h", 42, 100000) } }} }
local npf = v.frame(noPace, {}, 1000)
assert(#npf.turns == 1 and npf.turns[1].rows[1].usage == 42 and npf.turns[1].rows[1].heat == nil and npf.turns[1].bar == nil)

local day = 86400000
local function utc(year, month, date)
	return os.time({ year = year, month = month, day = date, hour = 13, min = 42, sec = 17 }) * 1000 + 321
end

local function monthTurn(provider, limit, now)
	local quota = { revision = 2, state = "ok", groups = {{ provider = provider, handle = "h", name = provider,
		fetchedAt = now, availability = "fresh", limits = { limit } }} }
	return v.frame(quota, {}, now).turns[1]
end

local febReset = utc(2026, 2, 28)
local function goMonth(durationMs, usagePct, resetMs, id)
	local reset = resetMs or febReset
	local now = reset - 14 * day
	local limit = lim(id or "monthly", "MONTH", usagePct, reset, { durationMs = durationMs })
	local turn = monthTurn("opencode-go", limit, now)
	local row = turn.rows[1]
	assert(turn.name == "GO" and row.label == "MONTH")
	assert(row.usage == usagePct and row.reset == "14d 0h")
	assert(limit.durationMs == durationMs)
	local view = groups.view(limit, now)
	if durationMs == nil then
		assert(view.durationMs == nil and view.elapsedPct == nil and view.paceOverSec == nil)
		assert(row.heat == nil and turn.bar == nil and row.cost == nil)
	else
		assert(row.estimatedElapsed == nil)
	end
	return view, row
end

-- Calendar estimates are display-only, even when rounded usage and elapsed match.
for _, case in ipairs({
	{ febReset, 25, "~55%", "~9d 6h under" },
	{ febReset, 55, "~55%", "~1h 12m over", "opencode-go:monthly" },
	{ utc(2026, 3, 30), 25, "~53%", "~8d 12h under" }, -- Feb 28
	{ utc(2024, 3, 29), 25, "~52%", "~7d 18h under" }, -- Feb 29
	{ utc(2026, 1, 14), 25, "~55%", "~9d 6h under" }, -- Dec 14
}) do
	local _, row = goMonth(nil, case[2], case[1], case[5])
	assert(row.estimatedElapsed == case[3] and row.pace == case[4], tostring(case[1]) .. ": " .. tostring(row.pace))
end

local function noEstimate(provider, limit, now)
	local row = monthTurn(provider, limit, now).rows[1]
	assert(row.estimatedElapsed == nil and row.pace == nil and row.heat == nil)
end

local start = utc(2026, 1, 28)
local monthly = lim("monthly", "MONTH", 25, febReset)
noEstimate("opencode-go", monthly, start - 1)
assert(monthTurn("opencode-go", monthly, start).rows[1].estimatedElapsed == "~0%")
assert(monthTurn("opencode-go", monthly, febReset) == nil)
local mid = febReset - 14 * day
noEstimate("zai", monthly, mid)
noEstimate("opencode-go", lim("other", "MONTH", 25, febReset), mid)
noEstimate("opencode-go", lim("monthly", "MONTH", nil, febReset), mid)
noEstimate("opencode-go", lim("monthly", "MONTH", 25, nil), mid)
noEstimate("opencode-go", lim("monthly", "MONTH", 25, febReset, { durationMs = 0 }), mid)
noEstimate("opencode-go", lim("monthly", "MONTH", 25, febReset, { durationMs = day }), mid)
noEstimate("opencode-go", lim("monthly", "MONTH", 0/0, febReset), mid)

-- GO MONTH uses the supplied duration, not a fixed or calendar month.
local short, shortRow = goMonth(28 * 86400000, 25)
assert(short.elapsedPct == 50 and short.paceOverSec == -604800)
assert(shortRow.pace == "7d 0h under" and shortRow.heat == "accent")
local long, longRow = goMonth(31 * 86400000, 25)
assert(math.abs(long.elapsedPct - 54.83871) < 0.00001 and math.abs(long.paceOverSec + 799200) < 0.001)
-- Compute pace from the full elapsed fraction, not the rounded 55% display value.
assert(longRow.pace == "9d 6h under", "31-day GO MONTH: expected 9d 6h under, got " .. tostring(longRow.pace))
assert(longRow.heat == "accent")

-- 17/31 days elapsed rounds to 55%, but 55% usage is already over pace.
local over, overRow = goMonth(31 * 86400000, 55)
assert(math.abs(over.paceOverSec - 4320) < 0.001)
assert(overRow.pace == "1h 12m over" and overRow.heat == "warn")

-- xAI trio: only the credits row carries Cost; slots are money-free.
local xai = { revision = 2, state = "ok", groups = {{ provider = "xai-oauth", handle = "h", name = "xai", fetchedAt = 1000, availability = "fresh",
	limits = {
		lim("xai-oauth:credits:1w", "credits", 10, 100000, { durationMs = 100000, usd = 1.5, tokens = 42 }),
		lim("xai-oauth:product:grokbuild:1w", "build", 20, 100000, { durationMs = 100000, usd = 2.5, tokens = 43 }),
		lim("xai-oauth:product:grokchat:1w", "chat", 30, 100000, { durationMs = 100000, usd = 3.5, tokens = 44 }),
	} }} }
local xf = v.frame(xai, {}, 1000)
assert(#xf.turns == 1 and #xf.turns[1].rows == 3)
assert(xf.turns[1].rows[1].cost ~= nil and xf.turns[1].rows[1].cost.usd == 1.5)
assert(xf.turns[1].rows[2].cost == nil and xf.turns[1].rows[3].cost == nil)
assert(#xf.slots == 1 and xf.slots[1].usd == nil and xf.slots[1].tokens == nil and xf.slots[1].cost == nil)
assert(xf.panel[1].name == "xai" and xf.turns[1].name == "xai" and xf.slots[1].name == "xai")
assert(xf.panel[1].provider == "xai-oauth" and xf.turns[1].provider == "xai-oauth")
local ord = v.frame({ revision = 2, state = "ok", groups = {{ provider = "opencode-go", handle = "h", name = "opencode-go #2", fetchedAt = 1000, availability = "fresh", limits = { lim("rolling-5h", "5h", 10, 100000) } }} }, {}, 1000)
assert(ord.panel[1].name == "GO #2" and ord.turns[1].name == "GO #2" and ord.slots[1].name == "GO #2" and ord.panel[1].provider == "opencode-go")
assert(xf.turns[1].bar ~= nil and xf.turns[1].bar.usagePct == 10) -- synchronized bar/card: first row

-- Bar reflects first row heat/pace; non-xAI attached spend surfaces as Cost.
local zf = v.frame({ revision = 2, state = "ok", groups = {{ provider = "zai", handle = "h", name = "zai",
	fetchedAt = 1000, availability = "fresh", limits = { lim("zai:credits:5h", "5h", 95, 100000, { durationMs = 100000, usd = 4.25, tokens = 7 }) } }} }, {}, 1000)
assert(zf.turns[1].bar.heat == "error" and zf.turns[1].rows[1].cost.usd == 4.25)
assert(zf.turns[1].rows[1].pace ~= nil)

-- stencil:30d media row: label 30D MEDIA, no pace (elapsed suppressed via M.view), spend + reset kept.
local mD = 2592000000
local mDGroup = { provider = "stencil", handle = "h", name = "stencil", fetchedAt = 1000, availability = "fresh",
	limits = { lim("stencil:30d", "omp pass media", 34, 1000 + mD, { durationMs = mD, usd = 0.11, tokens = 3700000000 }) } }
local mf = v.frame({ revision = 2, state = "ok", groups = { mDGroup } }, {}, 1000)
assert(#mf.turns == 1 and #mf.turns[1].rows == 1)
local mrow = mf.turns[1].rows[1]
assert(mrow.label == "30D MEDIA" and mrow.usage == 34)
assert(mrow.pace == nil and mrow.heat == nil)
assert(mrow.reset ~= nil and mrow.cost ~= nil and mrow.cost.usd == 0.11 and mrow.cost.tokens == 3700000000)

-- selectTurn: reorder retains handle until advance; removal falls back; zero choices.
local turns = { { handle = "a" }, { handle = "b" }, { handle = "c" } }
assert(v.selectTurn(turns, "b", false) == turns[2])
assert(v.selectTurn({ { handle = "c" }, { handle = "a" }, { handle = "b" } }, "b", false).handle == "b")
assert(v.selectTurn(turns, "b", true).handle == "c")
assert(v.selectTurn(turns, "c", true).handle == "a")
assert(v.selectTurn(turns, "gone", true).handle == "a")
assert(v.selectTurn(turns, nil, false) == turns[1])
assert(v.selectTurn({}, "a", false) == nil)
-- Zero turns: selection is nil (window clears widgetQuotaBar on nil).
assert(v.selectTurn({}, nil, true) == nil)
local fmt = require("../lib/format")
assert(fmt.formatSpan(0) == "0m")
assert(#v.frame({ revision = 2, state = "ok", groups = {} }, {}, 1000).choices == 0)
assert(#v.frame(nil, {}, 1000).turns == 0)

-- Bridge: structural read-back over distinct nested tables.
local stored, registry, counter, tamper, failWrite = nil, {}, 0, false, false
local function deepCopy(vv)
	if type(vv) ~= "table" then return vv end
	local out = {}
	for k, val in pairs(vv) do out[k] = deepCopy(val) end
	return out
end
getfenv(bridge.storeConfig).tern = {
	plugin = { data = "/data" },
	kv = { set = function() end },
	json = {
		encode = function(cfg) counter += 1; local key = "enc" .. counter; registry[key] = cfg; return key end,
		decode = function(key)
			local copy = deepCopy(registry[key])
			if tamper and type(copy.rotateSubs) == "table" and type(copy.rotateSubs.nested) == "table" then
				copy.rotateSubs.nested.x = 99
			end
			return copy
		end,
	},
	fs = {
		write = function(path, contents) stored = contents; return { next = function(_, fn) if failWrite then fn(nil, "boom", nil) else fn(nil, nil, nil) end end } end,
		read = function(path) return stored end,
	},
}
local function storeOnce(cfg: any): boolean
	local landed: boolean? = nil
	bridge.storeConfig(cfg, function(v) landed = v end)
	assert(landed ~= nil, "storeConfig done must fire")
	return landed :: boolean
end
assert(storeOnce({ city = "Solo", rotateSubs = { zai = false, nested = { x = 1 } } }))
tamper = true
assert(storeOnce({ city = "Solo", rotateSubs = { zai = false, nested = { x = 1 } } }) == false)
tamper = false
assert(storeOnce({ city = "Solo", rotateSubs = { zai = false, nested = { x = 1 } } }))
failWrite = true
assert(storeOnce({ city = "Solo", rotateSubs = { zai = false, nested = { x = 1 } } }) == false)
failWrite = false
