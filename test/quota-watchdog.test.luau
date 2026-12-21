-- Watchdog / re-arm regression test for lib/quota_zai.luau and
-- lib/quota_opencode.luau: a fetch callback that never arrives must fail the
-- cycle (error delivered, poll re-armed, generation superseded), never leave
-- the poller silent. Modeled on test/quota-codex-poll.test.luau: each
-- module's globals are stubbed via getfenv, timers are captured, fetch
-- callbacks are fired by hand. Run: luau test/quota-watchdog.test.luau
local keys = require("../lib/keys")
local bridge = require("../lib/bridge")

local now = 1795057200
local tick, watchdog, fetchCb
local fetchCalls, watchdogFires = 0, 0

local function makeEnv(keyValue, pollMsValue)
	local env = {}
	env.tern = {
		kv = { get = function() return nil end, set = function() end },
		fs = { read = function() return nil end },
		json = { array = function(items) return items end, decode = function() return nil end, encode = function() return "{}" end },
		getenv = function() return nil end,
		plugin = { data = "" },
		timer = function(ms, callback)
			if ms == 0 or ms == pollMsValue then
				tick = callback
				local handle = {}
				handle.cancel = function()
					if tick == callback then tick = nil end
				end
				return handle
			end
			watchdog = callback
			watchdogFires += 1
			local handle = {}
			handle.cancel = function()
				if watchdog == callback then watchdog = nil end
			end
			return handle
		end,
		fetch = function(_, _, cb)
			fetchCalls += 1
			fetchCb = cb
			return nil
		end,
	}
	env.os = { time = function() return now end }
	env.keyValue = keyValue
	return env
end

-- keys.resolve / bridge.readConfig are module-table functions; patch them
-- before the poller modules are first required (Luau loads once per process).
local keyOverride, pollOverride
keys.resolve = function(_kind)
	if keyOverride ~= nil then return keyOverride end
	return nil
end
bridge.readConfig = function()
	if pollOverride ~= nil then return pollOverride end
	return {}
end

local function runCase(modPath, env, kind, label)
	fetchCalls, watchdogFires, tick, watchdog, fetchCb = 0, 0, nil, nil, nil
	keyOverride = env.keyValue
	pollOverride = if kind == "zai" then { zaiPollMs = 180000 } else { opencodePollMs = 180000 }
	local m = require(modPath)
	getfenv(m.start).tern = env.tern
	getfenv(m.start).os = env.os
	local deliveries, lastErr = 0, nil
	m.start(function(part, err)
		deliveries += 1
		lastErr = err
	end)
	assert(tick ~= nil, label .. ": start must arm the first tick")
	tick()
	tick = nil
	assert(fetchCalls == 1 and fetchCb ~= nil, label .. ": first cycle must fetch")
	assert(watchdog ~= nil, label .. ": watchdog must be armed while fetch is in flight")
	-- Simulate the lost callback: fire the watchdog instead of the fetch cb.
	watchdog()
	assert(deliveries == 1 and lastErr ~= nil and lastErr:find("watchdog", 1, true) ~= nil,
		label .. ": watchdog must deliver an error, got " .. tostring(lastErr))
	assert(tick ~= nil, label .. ": watchdog must re-arm the poll")
	-- A late fetch callback for the failed cycle must be dropped (no double
	-- delivery, no resurrection, generation superseded by the re-arm).
	local cb = fetchCb
	cb({ status = 200, body = "{}" })
	assert(deliveries == 1, label .. ": late callback must not double-deliver")
	-- The re-armed tick starts a fresh cycle (fetch #2, watchdog re-armed).
	tick()
	tick = nil
	assert(fetchCalls == 2 and fetchCb ~= nil and watchdog ~= nil, label .. ": re-armed cycle must fetch again")
	-- A normally-delivering fetch delivers exactly once.
	local goodCb = fetchCb
	goodCb({ status = 200, body = "{}" })
	assert(deliveries == 2, label .. ": successful fetch must deliver exactly once")
	print(label .. ": watchdog + re-arm OK")
end

runCase("../lib/quota_zai", makeEnv("test-zai-key", 180000), "zai", "zai")
runCase("../lib/quota_opencode", makeEnv("test-opencode-key", 180000), "opencode", "opencode")

print("quota watchdog tests passed")
