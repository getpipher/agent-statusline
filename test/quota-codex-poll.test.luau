local codex = require("../lib/quota_codex")
local windows = require("../lib/windows")
local now = 1795057200
local pending, timer, decoded
local requests = 0
local moduleEnv = getfenv(codex.start)
moduleEnv.os = { time = function() return now end }
moduleEnv.tern = {
	json = { array = function(items) return items end, decode = function() return decoded end },
	process = { run = function(_, _, callback)
		assert(not pending, "overlapping Codex requests")
		requests += 1
		pending = callback
	end },
	timer = function(ms, callback)
		assert(ms == 180000, "unexpected cadence")
		assert(not timer, "overlapping Codex timers")
		timer = callback
		return { cancel = function() timer = nil end }
	end,
}

local patch, diagnostic
codex.start(function(part, err)
	patch, diagnostic = part, err
end)
assert(requests == 1, "start should poll immediately")
local function reply(status, payload)
	decoded = { status = status, payload = payload }
	local callback = assert(pending)
	pending = nil
	callback({ status = 0, stdout = "fixture" })
end

codex.refresh()
assert(requests == 1, "refresh during a request should coalesce")
reply("ok", {
	planType = "unknown", resetCredits = 0,
	bucket = {
		primary = { usedPercent = 0, windowDurationMins = 60, resetsAt = now + 1800 },
		secondary = { usedPercent = -1, windowDurationMins = 10080, resetsAt = now + 1800 },
		planType = "plus", credits = { balance = "12.5" },
	},
})
assert(not diagnostic and patch.fetchedMs == now * 1000 and #patch.windows == 1)
local row = patch.windows[1]
assert(row.label == "60m" and row.usagePct == 0 and row.resetMs == (now + 1800) * 1000)
assert(row.elapsedPct == 50 and row.paceOverSec == -1800 and windows.lenFor(row) == 3600000)
assert(patch.details.planType == "plus" and patch.details.creditBalance == "12.5" and patch.details.resetCredits == 0)
assert(codex.fresh(patch, now * 1000 + 360000) and not codex.fresh(patch, now * 1000 + 360001))
local tick = assert(timer)
timer = nil
tick()
assert(requests == 2, "scheduled timer should trigger another request")
reply("error")
assert(not patch and diagnostic == "Codex quota unavailable", "transient failures preserve host last good")

codex.refresh()
assert(requests == 3 and timer, "idle refresh must start now and re-arm the cadence")
reply("ok", { planType = "team", bucket = { credits = { balance = "12.5", unlimited = true } } })
assert(#patch.windows == 0 and patch.details.planType == "team" and patch.details.creditBalance == "Unlimited")
assert(patch.details.resetCredits == nil and diagnostic == nil)

codex.refresh()
reply("unavailable")
assert(#patch.windows == 0 and not patch.details and not patch.fetchedMs and not diagnostic)
print("Codex poll lifecycle passed")
