-- Run the real poller on a cache hit. Model Jakarta's UTC+7 wall clock
-- independently of the runner's timezone.
local deen = require("../lib/deen")
local bridge = require("../lib/bridge")
local offset = 7 * 3600
local midnight = 1767225600 - offset -- 2026-01-01 00:00 in Jakarta
local now = midnight
local cache = {
	key = "Jakarta|Indonesia|auto|2026-01-01",
	fetchedAt = midnight * 1000,
	data = {
		prayers = { Fajr = "04:16", Dhuhr = "12:00", Asr = "15:00", Maghrib = "18:00", Isha = "19:00" },
		timezone = "Asia/Jakarta",
		hijri = "12 Rajab 1447",
	},
	tomorrowHijri = "13 Rajab 1447",
}
local wake, delay
local host = {
	kv = { get = function(key)
		if key == "asl/deen" then return cache end
		if key == "asl/config" then return { city = "Jakarta", country = "Indonesia", method = "auto" } end
		return nil
	end },
	timer = function(ms, callback)
		wake, delay = callback, ms
		return { cancel = function() end }
	end,
}
getfenv(bridge.readConfig).tern = host
local env = getfenv(deen.start)
env.tern = host
env.os = {
	time = function() return now end,
	date = function(fmt, epoch) return os.date("!" .. fmt, epoch + offset) end,
}

local patch, failure
deen.start(function(part, err) patch, failure = part, err end)
local function at(h, m, s)
	now = midnight + h * 3600 + m * 60 + s
	patch, failure, delay = nil, nil, nil
	wake()
	assert(patch, failure or "poll did not emit a patch")
	assert(patch.computedAtMs == now * 1000, "countdown has the wrong anchor")
	return patch.nextPrayer, patch.prayers
end

-- The -59s wake refreshes the countdown, not the checkmark. Once inside
-- that minute the next wake is the wall time, not a one-second polling loop.
for _, case in { { 0, 60, 1000 }, { 1, 59, 59000 }, { 59, 1, 1000 } } do
	local np, prayers = at(4, 15, case[1])
	local label = string.format("04:15:%02d", case[1])
	assert(not prayers[1].past, label .. " checked Fajr early")
	assert(np.name == "Fajr" and np.inSec == case[2], label .. " lost the Fajr countdown")
	assert(delay == case[3], label .. " scheduled the wrong wake")
end

-- Adhan and past are both exposed as a checkmark; neither may remain next.
for _, elapsed in { { 16, 0 }, { 16, 1 }, { 25, 0 }, { 25, 1 }, { 26, 0 } } do
	local np, prayers = at(4, elapsed[1], elapsed[2])
	assert(prayers[1].past and not prayers[2].past and np.name == "Dhuhr", "Fajr must flip at 04:16")
	assert(delay == 900000, "a distant prayer must respect the 15-minute cap")
end

local np, prayers = at(18, 59, 59)
assert(prayers[1].past and not prayers[5].past, "wrapped to tomorrow before Isha")
assert(np.name == "Isha" and np.inSec == 1 and delay == 1000, "lost the final second of Isha")
np, prayers = at(19, 0, 0)
assert(prayers[5].past and not prayers[1].past, "Isha must hand off to tomorrow's Fajr")
assert(np.name == "Fajr" and np.inSec == 33360, "expected 9h16m to tomorrow's Fajr")
at(23, 59, 50)
assert(delay == 11000, "local midnight + 1s must beat the prayer and cadence cap")
print("deen timing: ok")
