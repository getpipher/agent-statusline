-- Watchdog / re-arm regression test for lib/quota_zai.luau and
-- lib/quota_opencode.luau: a fetch callback that never arrives must fail the
-- cycle (error delivered, poll re-armed, generation superseded), never leave
-- the poller silent. Modeled on test/quota-codex-poll.test.luau: each
-- module's globals are stubbed via getfenv, timers are captured, fetch
-- callbacks are fired by hand. Run: luau test/quota-watchdog.test.luau
local keys = require("../lib/keys")
local omp_auth = require("../lib/omp_auth")
local bridge = require("../lib/bridge")

local now = 1795057200
local tick, watchdog, fetchCb
local fetchCalls, watchdogFires = 0, 0

local function makeEnv(keyValue, pollMsValue, quotaResponse)
	local env = {}
	env.tern = {
		kv = { get = function() return nil end, set = function() end },
		fs = { read = function() return nil end },
		json = {
			array = function(items) return items end,
			decode = function(body) return if body == "response" then quotaResponse else nil end,
			encode = function() return "{}" end,
		},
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
		end,
		process = {
			run = function(_, _, cb)
				cb({ status = 0, stdout = "", stderr = "", timed_out = false })
			end,
		},
	}
	env.os = { time = function() return now end }
	env.keyValue = keyValue
	return env
end

-- keys.resolve / bridge.readConfig are module-table functions; patch them
-- before the poller modules are first required (Luau loads once per process).
local keyOverride, keyError, pollOverride
keys.resolve = function(_kind)
	return keyOverride, keyError
end
bridge.readConfig = function()
	if pollOverride ~= nil then return pollOverride end
	return {}
end

local function runCase(modPath, env, kind, label)
	fetchCalls, watchdogFires, tick, watchdog, fetchCb = 0, 0, nil, nil, nil
	keyOverride, keyError = nil, nil
	pollOverride = if kind == "zai" then { zaiPollMs = 180000 } else { opencodePollMs = 180000 }
	local m = require(modPath)
	getfenv(omp_auth.readOpencodeKey).tern = env.tern
	getfenv(omp_auth.readOpencodeKey).getenv = function() return nil end
	getfenv(omp_auth.readZaiKey).tern = env.tern
	getfenv(omp_auth.readZaiKey).getenv = function() return nil end
	getfenv(m.start).tern = env.tern
	getfenv(m.start).os = env.os
	getfenv(m.start).bridge = bridge
	local deliveries, lastPart, lastErr = 0, nil, nil
	m.start(function(part, err)
		deliveries += 1
		lastPart, lastErr = part, err
	end)
	assert(tick ~= nil, label .. ": start must arm the first tick")
	tick()
	assert(deliveries == 1 and lastPart == nil and lastErr == "no key" and fetchCalls == 0 and watchdog == nil,
		label .. ": absent key must not start a fetch")
	keyError = "key read failed"
	assert(tick ~= nil, label .. ": absent key must re-arm the poll")
	tick()
	assert(deliveries == 2 and lastPart == nil and lastErr == "key read failed" and fetchCalls == 0 and watchdog == nil,
		label .. ": raised lookup must emit its diagnostic without fetching, got " .. tostring(lastErr))
	keyOverride, keyError = env.keyValue, nil
	assert(tick ~= nil, label .. ": failed key lookup must re-arm the poll")
	tick()
	tick = nil
	assert(fetchCalls == 1 and fetchCb ~= nil, label .. ": first cycle with a key must fetch")
	assert(watchdog ~= nil, label .. ": watchdog must be armed while fetch is in flight")
	-- Simulate the lost callback: fire the watchdog instead of the fetch cb.
	watchdog()
	assert(deliveries == 3 and lastErr ~= nil and lastErr:find("watchdog", 1, true) ~= nil,
		label .. ": watchdog must deliver an error, got " .. tostring(lastErr))
	assert(tick ~= nil, label .. ": watchdog must re-arm the poll")
	-- A late fetch callback for the failed cycle must be dropped (no double
	-- delivery, no resurrection, generation superseded by the re-arm).
	local cb = fetchCb
	cb({ status = 200, body = "{}" })
	assert(deliveries == 3, label .. ": late callback must not double-deliver")
	-- The re-armed tick starts a fresh cycle (fetch #2, watchdog re-armed).
	tick()
	tick = nil
	assert(fetchCalls == 2 and fetchCb ~= nil and watchdog ~= nil, label .. ": re-armed cycle must fetch again")
	-- A good fetch delivers once and clears the previous error.
	local goodCb = fetchCb
	goodCb({ status = 200, body = "response" })
	assert(deliveries == 4 and lastErr == nil and lastPart and lastPart.windows[1].usagePct == 10,
		label .. ": successful fetch must deliver a patch without the previous error")
	print(label .. ": key diagnostics + watchdog + re-arm OK")
end

runCase("../lib/quota_zai", makeEnv("test-zai-key", 180000, {
	code = 200, success = true, data = { level = "pro", limits = {
		{ unit = 3, number = 5, usage = 100, currentValue = 10, remaining = 90, percentage = 10,
			nextResetTime = (now + 3600) * 1000 },
	} },
}), "zai", "zai")
runCase("../lib/quota_opencode", makeEnv("test-opencode-key", 180000, {
	usage = { rolling = { percent = 10, resetsAt = "2026-11-19T05:00:00Z" } },
}), "opencode", "opencode")

print("quota watchdog tests passed")
