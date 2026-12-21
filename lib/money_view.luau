--!strict
-- Window and host get wall time from os.time, at whole-second precision.
local M = {}
local HOUR_MS = 3_600_000
local MAX_AGE_MS = 15 * 60_000

function M.state(money: any, err: any, nowMs: number): ({ day: boolean, rolling: boolean }?, string?)
	if type(err) == "string" and err ~= "" then
		return nil, err
	end
	if type(money) ~= "table" then
		return nil, nil
	end
	local asOf, dayEnds = money.asOfMs, money.dayEndsMs
	-- These comparisons reject NaN, infinities, zero and impossible stamp order.
	-- A worker stamp within the observed second is not necessarily in the future.
	if type(asOf) ~= "number" or not (asOf > 0 and math.floor(asOf / 1000) <= math.floor(nowMs / 1000))
		or type(dayEnds) ~= "number" or not (dayEnds > asOf and dayEnds < math.huge) then
		return nil, "updating"
	end
	local age = nowMs - asOf
	if age > MAX_AGE_MS then
		return nil, "stale " .. math.floor(age / 60_000) .. "m"
	end
	return {
		day = nowMs < dayEnds,
		rolling = math.floor(nowMs / HOUR_MS) == math.floor(asOf / HOUR_MS),
	}, nil
end

return M
