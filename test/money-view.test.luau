local view = require("../lib/money_view")

local function check(name, money, err, now, expectedDay, expectedRolling, expectedReason)
	local flags, reason = view.state(money, err, now)
	assert(reason == expectedReason, name .. ": reason was " .. tostring(reason))
	if expectedDay == nil then
		assert(flags == nil, name .. ": unusable money had current windows")
	else
		assert(flags ~= nil, name .. ": usable money was hidden")
		assert(flags.day == expectedDay, name .. ": DAY freshness was wrong")
		assert(flags.rolling == expectedRolling, name .. ": rolling freshness was wrong")
	end
end

-- UTC 18:30 is midnight in UTC+05:30; the rolling bucket changes at 19:00 UTC.
-- Use explicit epochs so these checks don't depend on the test runner's local TZ.
local midnight = 1797877800000 -- 2026-12-21T18:30:00Z
local hour = midnight + 1_800_000
local nextMidnight = midnight + 86_400_000
local dayEdge = { asOfMs = midnight - 1, dayEndsMs = midnight }
local hourEdge = { asOfMs = hour - 1, dayEndsMs = nextMidnight }

check("before midnight", dayEdge, nil, midnight - 1, true, true, nil)
check("at midnight", dayEdge, nil, midnight, false, true, nil)
check("before rolling cutoff", hourEdge, nil, hour - 1, true, true, nil)
check("at rolling cutoff", hourEdge, nil, hour, true, false, nil)
local current = { asOfMs = hour, dayEndsMs = nextMidnight }
check("15m inclusive", current, nil, hour + 900_000, true, true, nil)
check("one ms beyond max age", current, nil, hour + 900_001, nil, nil, "stale 15m")
check("a whole prior evening", { asOfMs = midnight - 279 * 60_000, dayEndsMs = midnight }, nil, midnight, nil, nil, "stale 279m")
check("no result yet", nil, nil, hour, nil, nil, nil)
check("error before any result", nil, "scan failed", hour, nil, nil, "scan failed")
check("error over a last-good result", current, "scan failed", hour, nil, nil, "scan failed")
check("legacy", { day = { usd = 0, tokens = 912_500_000 } }, nil, hour, nil, nil, "updating")
for _, precision in { 1, 500, 999 } do
	check("same observed second +" .. precision, { asOfMs = hour + precision, dayEndsMs = nextMidnight }, nil, hour, true, true, nil)
end
check("next observed second", { asOfMs = hour + 1_000, dayEndsMs = nextMidnight }, nil, hour, nil, nil, "updating")
check("future scan", current, nil, hour - 1, nil, nil, "updating")
check("inverted stamps", { asOfMs = hour, dayEndsMs = hour }, nil, hour, nil, nil, "updating")
check("infinite end", { asOfMs = hour, dayEndsMs = math.huge }, nil, hour, nil, nil, "updating")
check("NaN scan", { asOfMs = 0 / 0, dayEndsMs = nextMidnight }, nil, hour, nil, nil, "updating")

print("money view: freshness and cutoff cases passed")
