-- Stencil poller tests. Run: luau test/quota-stencil.test.luau
local omp_auth = require("../lib/omp_auth")
local bridge = require("../lib/bridge")
local now = 1795057200
local tick, watchdog, fetchCb
local fetchCalls, watchdogFires, fetchArgs = 0, 0, nil
local capturedEnv = nil
local cannedBody, nativeToken, envKey = nil, nil, nil

bridge.readConfig = function() return { stencilPollMs = 180000 } end

local env = {}
env.tern = {
	json = {
		array = function(items) return items end,
		decode = function(body) return cannedBody end,
	},
	getenv = function(name)
		capturedEnv = name
		if name == "HOME" then return "/fixture/home" end
		return if name == "STENCIL_API_KEY" then envKey else nil
	end,
	timer = function(ms, callback)
		if ms == 0 or ms == 180000 then
			tick = callback
			local h = {}
			h.cancel = function() if tick == callback then tick = nil end end
			return h
		end
		watchdog = callback
		watchdogFires += 1
		local h = {}
		h.cancel = function() if watchdog == callback then watchdog = nil end end
		return h
	end,
	fetch = function(url, opts, cb)
		fetchCalls += 1
		fetchArgs = { url = url, opts = opts }
		fetchCb = cb
	end,
	process = {
		run = function(_, _, cb)
						if nativeToken ~= nil then
				cb({ status = 0, stdout = '{"access":"  ' .. nativeToken .. '  ","email":"a@b.c"}\n', stderr = "", timed_out = false })
			else
				cb({ status = 0, stdout = "", stderr = "", timed_out = false })
			end
		end,
	},
}
env.os = { time = function() return now end }

local m = require("../lib/quota_stencil")
getfenv(m.start).tern = env.tern
getfenv(m.start).os = env.os
-- Patch omp_auth's getfenv tern so readStencilToken uses fixture process.run
-- and its decode stub understands the oauth JSON shape.
getfenv(omp_auth.readStencilToken).tern = {
	process = env.tern.process,
	json = {
		decode = function(raw)
			local tok = raw:match('{"access":"%s*(.-)%s*"')
			if tok then return { access = "  " .. tok .. "  " } end
			error("bad fixture json")
		end,
	},
	getenv = env.tern.getenv,
}

local deliveries, lastPart, lastErr = 0, nil, nil
local function reset()
	fetchCalls, watchdogFires, tick, watchdog, fetchCb, fetchArgs = 0, 0, nil, nil, nil, nil
	deliveries, lastPart, lastErr = 0, nil, nil
	nativeToken, envKey, cannedBody = nil, nil, nil
end

local started = false
local function startFresh()
	reset()
	if not started then
		started = true
		m.start(function(part, err) deliveries += 1; lastPart, lastErr = part, err end)
	else
		m.refresh()
	end
	assert(tick ~= nil, "must arm a tick")
end
local function drive() tick() end

-- No token anywhere: no fetch, error delivered, re-armed.
startFresh()
drive()
assert(deliveries == 1 and lastPart == nil and lastErr == "no key" and fetchCalls == 0 and watchdog == nil,
	"no-token must not fetch, got " .. tostring(lastErr))
assert(capturedEnv == "STENCIL_API_KEY", "env fallback must be consulted")

-- Env key only: fetch with Bearer + User-Agent, null resetsAt synthesis.
startFresh(); envKey = "  sk-omp-fixture  "; drive()
assert(fetchCalls == 1 and fetchCb ~= nil and watchdog ~= nil, "env key must fetch")
assert(fetchArgs.url == "https://cloud.stencil.so/v1/usage", "endpoint")
assert(fetchArgs.opts.headers.Authorization == "Bearer sk-omp-fixture", "trimmed bearer")
assert(fetchArgs.opts.headers["User-Agent"] ~= nil and fetchArgs.opts.headers.Accept == "application/json", "UA+Accept")
cannedBody = {
	windows = {
		rolling5h = { usedFraction = 0.25, resetsAt = nil, state = "ok" },
		weekly7d = { usedFraction = 0.5, resetsAt = now + 86400, state = "ok" },
	},
}
fetchCb({ status = 200, body = "fixture" })
assert(deliveries == 1 and lastErr == nil and lastPart, "fetch must deliver patch, err=" .. tostring(lastErr))
assert(lastPart.fetchedMs == now * 1000 and #lastPart.windows == 2)
local w5, w7 = lastPart.windows[1], lastPart.windows[2]
assert(w5.label == "5hrs" and w5.usagePct == 25 and w5.elapsedPct == 0 and w5.resetMs == now * 1000 + 5 * 3600000, "null resetsAt 5h synthesis")
assert(w7.label == "7DAY" and w7.usagePct == 50 and w7.resetMs == (now + 86400) * 1000, "finite resetsAt")
assert(w7.elapsedPct == 86 and w7.paceOverSec == (7*24*3600*1000*(50-86)/100)/1000, "elapsed/pace math")

-- resetsAt in milliseconds must produce the same resetMs as seconds.
startFresh(); envKey = "sk-omp-fixture"; drive()
cannedBody = {
	windows = {
		rolling5h = { usedFraction = 0.25, resetsAt = (now + 3600) * 1000, state = "ok" },
		weekly7d = { usedFraction = 0.5, resetsAt = (now + 86400) * 1000, state = "ok" },
	},
}
fetchCb({ status = 200, body = "fixture" })
assert(lastPart ~= nil and #lastPart.windows == 2, "ms resetsAt must parse")
assert(lastPart.windows[1].resetMs == (now + 3600) * 1000, "ms resetsAt 5h passthrough")
assert(lastPart.windows[2].resetMs == (now + 86400) * 1000 and lastPart.windows[2].elapsedPct == 86, "ms resetsAt 7DAY matches seconds form")

-- Native OAuth token beats env.
startFresh(); nativeToken = "jwt-fixture"; envKey = "sk-should-not-win"; drive()
assert(fetchArgs.opts.headers.Authorization == "Bearer jwt-fixture", "native oauth token wins")

-- Bad usedFraction dropped; both dropped -> parse error.
startFresh(); envKey = "sk-omp-fixture"; drive()
cannedBody = { windows = { rolling5h = { usedFraction = 1.5, resetsAt = nil }, weekly7d = { usedFraction = 0.5, resetsAt = now + 3600 } } }
fetchCb({ status = 200, body = "fixture" })
assert(lastPart ~= nil and #lastPart.windows == 1 and lastPart.windows[1].label == "7DAY", "out-of-range fraction dropped")
startFresh(); envKey = "sk-omp-fixture"; drive()
cannedBody = { windows = { rolling5h = { usedFraction = "x", resetsAt = nil }, weekly7d = { usedFraction = 2, resetsAt = nil } } }
fetchCb({ status = 200, body = "fixture" })
assert(lastPart == nil and lastErr == "stencil parse", "both dropped must be parse error")

-- Watchdog: never-arriving fetch fails cycle, late callback dropped, re-arm.
startFresh(); envKey = "sk-omp-fixture"; drive()
assert(watchdog ~= nil, "watchdog armed")
local late = fetchCb
watchdog()
assert(lastErr ~= nil and lastErr:find("watchdog", 1, true) ~= nil, "watchdog error")
assert(tick ~= nil, "watchdog re-arms")
late({ status = 200, body = "fixture" })
assert(lastErr ~= nil, "late callback must not deliver")

-- fresh(): 6-minute fetchedMs gate used by host.luau panelWindows.
assert(m.fresh({ fetchedMs = now }, now), "fresh at fetch instant")
assert(m.fresh({ fetchedMs = now - 6 * 60 * 1000 }, now), "fresh at 6-min boundary")
assert(not m.fresh({ fetchedMs = now - 6 * 60 * 1000 - 1 }, now), "stale past 6 min")
assert(not m.fresh({ fetchedMs = now + 1 }, now), "future fetchedMs is stale")
assert(not m.fresh(nil, now) and not m.fresh({}, now) and not m.fresh({ fetchedMs = 0 }, now), "missing/zero fetchedMs is stale")

print("quota stencil tests passed")
