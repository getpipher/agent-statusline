local view = require("../lib/deen_view")

-- Locate local New Year from a fixed UTC range so the same one-second
-- rollover exercises os.date("*t") in every runner TZ.
local utc = 1798761600 -- 2027-01-01 00:00 UTC
local midnight
for t = utc - 14 * 3600, utc + 12 * 3600, 900 do
	if os.date("%Y-%m-%d %H:%M", t) == "2027-01-01 00:00" then
		midnight = t * 1000
		break
	end
end
assert(midnight, "missing local New Year fixture")

local evening = table.freeze({
	city = "Jakarta",
	gregorian = "31 Dec 2026",
	hijri = "22 Rajab",
	computedAtMs = midnight - 61_000,
	prayers = table.freeze({
		table.freeze({ name = "Fajr", time = "04:16", past = false }),
		table.freeze({ name = "Isha", time = "19:10", past = true }),
	}),
	nextPrayer = table.freeze({ name = "Fajr", inSec = 15421 }),
})
local snap = table.freeze({ deen = evening, updatedMs = midnight - 1000 })
local dawn = { deen = { computedAtMs = midnight, nextPrayer = { name = "Fajr", inSec = 15360 } } }
assert(view.state(dawn, midnight + 15_301_000).countdown == "59s", "rounded the final minute down to zero")
assert(view.state(dawn, midnight + 15_359_000).countdown == "1s", "marked Fajr early")
local elapsed = view.state(dawn, midnight + 15_361_000)
assert(elapsed.remainingSec == 0, "delayed poll produced a negative countdown")

local fresh = view.state(snap, midnight - 1000)
assert(not fresh.marker and fresh.gregorian == "31 Dec 2026")
assert(fresh.hijri == "22 Rajab" and fresh.prayers[2].past)
assert(fresh.nextPrayer.name == "Fajr" and fresh.remainingSec == 15361, "unrelated publish reset countdown")

local failed = view.state({ deen = evening, updatedMs = midnight - 1000, errors = { deen = "offline" } }, midnight - 1000)
assert(failed.marker == "prayers stale", "fetch failure masked by last-good")
assert(failed.prayers[2].past and failed.hijri == "22 Rajab" and failed.remainingSec == 15361)

local function checkStale(name, deen, updatedMs)
	local d = view.state({ deen = deen, updatedMs = updatedMs }, midnight)
	assert(d.gregorian == "01 Jan 2027" and d.city == "Jakarta", name .. ": missing current date or city")
	assert(d.marker == "prayers stale", name .. ": no stale marker")
	assert(d.prayers == nil and d.hijri == nil, name .. ": leaked old times, checks or Hijri")
	assert(d.nextPrayer == nil and d.remainingSec == nil, name .. ": leaked next prayer")
	assert(d.countdown == nil, name .. ": leaked countdown")
end
checkStale("midnight with other feeds fresh", evening, midnight)
local legacy = table.clone(evening)
legacy.computedAtMs = nil
checkStale("stored date before global update", legacy, midnight)
legacy.gregorian = nil
checkStale("only global update available", legacy, midnight - 1000)
checkStale("undated record with fresh global update", legacy, midnight)
legacy.gregorian = "01 Jan 2027"
legacy.computedAtMs = midnight + 86_400_000
checkStale("future computation outranks stored date", legacy, midnight)

-- Same-day legacy positive (#70): a record that predates computedAtMs but whose
-- stored date matches the local day of `now` renders un-staled, and its
-- countdown elapses from the global update time.
local legacyToday = table.clone(evening)
legacyToday.computedAtMs = nil
legacyToday.gregorian = "01 Jan 2027"
local current = view.state({ deen = legacyToday, updatedMs = midnight - 1000 }, midnight)
assert(not current.marker and current.gregorian == "01 Jan 2027", "same-day legacy record wrongly staled")
assert(current.city == "Jakarta" and current.hijri == "22 Rajab", "same-day legacy record lost city or Hijri")
assert(current.prayers and current.prayers[1].name == "Fajr" and current.prayers[2].past,
	"same-day legacy record lost prayer rows")
assert(current.nextPrayer.name == "Fajr" and current.remainingSec == 15420,
	"legacy countdown must elapse from the global update, not a missing computedAtMs")
assert(current.countdown ~= nil, "same-day legacy record lost countdown")

local empty = view.state({}, midnight)
assert(not empty.marker and empty.prayers == nil, "missing deen is not stale")
print("deen view: local rollover, freshness and countdown cases passed")
