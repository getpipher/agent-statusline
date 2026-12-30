--!strict
local format = require("./format")
local M = {}

-- Other feeds advance updatedMs without replacing the last good prayer schedule.
function M.state(snapshot: any, now: number): any
	local d = snapshot.deen
	if type(d) ~= "table" then
		return {}
	end
	local today = format.formatGregorian(now)
	local view: any = { city = d.city, gregorian = today }
	local computed = if type(d.computedAtMs) == "number" then d.computedAtMs else nil
	local updated = if type(snapshot.updatedMs) == "number" then snapshot.updatedMs else now
	local day = if computed then format.formatGregorian(computed)
		elseif type(d.gregorian) == "string" then d.gregorian
		else nil
	local err = if type(snapshot.errors) == "table" then snapshot.errors.deen else nil
	if day ~= today or (type(err) == "string" and err ~= "") then
		view.marker = "prayers stale"
	end
	if day ~= today then
		return view
	end

	view.hijri = d.hijri
	view.prayers = d.prayers
	local np = d.nextPrayer
	if type(np) == "table" and type(np.name) == "string" and type(np.inSec) == "number" then
		local elapsed = math.floor((now - (computed or updated)) / 1000)
		local seconds = math.max(0, np.inSec - elapsed)
		view.nextPrayer = np
		view.remainingSec = seconds
		view.countdown = if seconds > 0 and seconds < 60 then seconds .. "s" else format.formatReset(now + seconds * 1000, now)
	end
	return view
end

return M
