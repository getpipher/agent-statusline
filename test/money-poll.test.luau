local money = require("../lib/money")

local elapsed = 0
local timers, requests, events = {}, {}, {}
local epochMs = 1795057200000
local spawnError, decoded, expectedRaw, lastEncoded
local decodeCalls = 0
local panes = { { program = "sh", cwd = "/another/repo" }, { program = "omp", cwd = "/projects/my-repo/" } }
local moduleEnv = getfenv(money.start)
local privateDiagnostic = "private diagnostic"
moduleEnv.tern = {
	plugin = { dir = "/test/agent-statusline" },
	getenv = function(name) return if name == "HOME" then "/test/home" else nil end,
	pane = { list = function() return panes end },
	log = { warn = function() error("unexpected publish warning", 0) end },
	json = { decode = function(raw)
		decodeCalls += 1
		if expectedRaw ~= nil then
			assert(raw == expectedRaw, "chunks were lost or reordered")
		end
		if raw == "malformed" then error("private diagnostic", 0) end
		return decoded
	end, encode = function(value)
		lastEncoded = value
		return "encoded"
	end },
	process = { spawn = function(argv, opts)
		assert(argv[1] == "node" and argv[2] == "/test/agent-statusline/scripts/money-scan.mjs")
		assert(argv[3] == "/test/home/.omp/agent/sessions" and #argv == 3)
		assert(opts.split == "chunks")
		assert(opts.env == nil or (type(opts.env) == "table" and type(opts.env.ASL_WINDOWS) == "string"), "ASL_WINDOWS env must be a string when present")
		if opts.env then
			local spec = lastEncoded
			assert(type(spec) == "table", "ASL_WINDOWS must encode a windows spec table")
			for _, labels in spec do
				for _, win in labels do
					assert(type(win.resetMs) == "number" and type(win.lenMs) == "number", "window spec entries need numeric resetMs/lenMs")
				end
			end
		end
		for _, prior in requests do
			assert(not prior.live, "new worker started while a prior worker was still running")
		end
		local request = { opts = opts, pid = #requests + 1, live = not spawnError }
		requests[#requests + 1] = request
		if spawnError then error(spawnError, 0) end
		return { pid = request.pid, kill = function(_, signal)
			assert(request.live, "tried to kill an exited worker")
			request.killed = signal
			request.live = false
			-- Model already-queued delivery during cancellation.
			opts.exit({ pid = request.pid, status = -1, stderr = privateDiagnostic })
		end }
	end },
	timer = function(delay, callback)
		local timer = { at = elapsed + delay, callback = callback }
		timers[#timers + 1] = timer
		return { cancel = function() timer.callback = nil end }
	end,
}

local function advance(ms)
	local target = elapsed + ms
	while true do
		local nextTimer
		for _, timer in timers do
			if timer.callback and timer.at <= target and (not nextTimer or timer.at < nextTimer.at) then
				nextTimer = timer
			end
		end
		if not nextTimer then break end
		elapsed = nextTimer.at
		local callback = nextTimer.callback
		nextTimer.callback = nil
		callback()
	end
	elapsed = target
end

local function stdout(index, chunk)
	requests[index].opts.stdout(chunk)
end

local function exit(index, status)
	local request = requests[index]
	request.live = false
	request.opts.exit({ pid = request.pid, status = status, stderr = privateDiagnostic })
end

local function reply(index, status, raw)
	stdout(index, raw or "fixture")
	exit(index, status)
end

local function fixture()
	local now = epochMs + elapsed
	return {
		repo = { usd = 36, tokens = 900 },
		day = { usd = 8, tokens = 100 },
		d7 = { usd = 10, tokens = 130 },
		d30 = { usd = 14, tokens = 180 },
		byRepo = { ["my-repo"] = { usd = 20, tokens = 600 }, ["repo"] = { usd = 16, tokens = 300 } },
		sub = 9, entries = 42, asOfMs = now - 200, dayEndsMs = now + 3600000,
		byWindow = { zai = { ["5hrs"] = { usd = 3.5, tokens = 120 } }, opencode = { MONTH = { usd = 1, tokens = 2 } } },
	}
end

local function expectFailure(index)
	local result = events[index]
	assert(result and result.patch == nil and type(result.err) == "string" and result.err ~= "", "failed scan must publish an error, not data")
	assert(not string.find(result.err, "private diagnostic", 1, true), "private error text reached the host")
	return result.err
end
money.setWindows(function()
	return { { key = "zai", windows = { { label = "5hrs", resetMs = epochMs + 3600000 } } } }
end)

money.start(function(part, err)
	events[#events + 1] = { patch = part, err = err }
end)
advance(0)
assert(#requests == 1, "money start must launch a child immediately, not walk in the host")
assert(#events == 0, "pending scans must not publish a patch")

local otherCallback = false
moduleEnv.tern.timer(500, function() otherCallback = true end)
advance(500)
assert(otherCallback and #events == 0, "worker must not block unrelated host callbacks")
for _ = 1, 4 do money.refresh() end
advance(0)
assert(#requests == 1, "refreshes must coalesce while the child is in flight")

decoded = fixture()
expectedRaw = "{ \"fixture\": true }\n"
stdout(1, "{ \"fix")
stdout(1, "ture\": true ")
stdout(1, "}\n")
assert(#events == 0 and decodeCalls == 0, "partial stdout must not decode or publish before successful exit")
exit(1, 0)
expectedRaw = nil
exit(1, 0)
local result = events[1]
local patch = result and result.patch
assert(patch and not result.err and #events == 1, "completed valid scan must publish exactly once")
assert(patch.byWindow.zai["5hrs"].usd == 3.5 and patch.byWindow.opencode.MONTH.tokens == 2, "byWindow must survive readPatch")
assert(patch.repoName == "my-repo" and patch.repo.usd == 20 and patch.byRepo.repo.tokens == 300, "keep pane-scoped REPO and all repo totals")
assert(patch.day.tokens == 100 and patch.d7.usd == 10 and patch.d30.tokens == 180 and patch.sub == 9 and patch.entries == 42)
assert(patch.asOfMs == epochMs + 300 and patch.dayEndsMs == epochMs + 3600500, "freshness stamps must survive without projection or rounding")
advance(179999)
assert(#requests == 1, "cadence must be measured from completion, not launch")
advance(1)
assert(#requests == 2, "poll did not re-arm on success")

-- Lost callbacks must still terminate the owned process before its poll slot
-- can be reused.
advance(600000)
assert(requests[2].killed == "kill", "watchdog must kill the worker whose completion was lost")
assert(#requests == 2, "watchdog must not launch a second child before finishing the attempt")
assert(expectFailure(2):match("timed out"), "missing callback should signal a timeout")
advance(180000)
assert(#requests == 3, "callback loss must still re-arm the poll")
decoded = fixture()
reply(2, 0)
assert(#events == 2, "superseded completion must not publish while the new child is pending")
panes = {}
reply(3, 0)
assert(events[3].patch.repo.usd == 36 and events[3].patch.repoName == nil and not events[3].err, "no pane should use all-time REPO")

-- Idle refresh bypasses the cadence. The canceled cadence timer must not
-- launch a second child when the next deadline is reached.
advance(1000)
money.refresh()
advance(0)
assert(#requests == 4, "idle refresh must start immediately")
reply(4, -1)
expectFailure(4)
advance(179000)
assert(#requests == 4, "refresh must not leave the older cadence timer in force")
advance(1000)
assert(#requests == 5, "signaled child exit must still re-arm the poll")
decoded = fixture()
reply(5, 1)
expectFailure(5)

money.refresh()
advance(0)
reply(6, 0, "malformed")
expectFailure(6)

money.refresh()
advance(0)
local beforeOversize = decodeCalls
stdout(7, string.rep(" ", 1024 * 1024))
assert(#events == 6 and requests[7].live, "exactly 1 MiB must not terminate the worker")
stdout(7, "\n")
assert(requests[7].killed == "kill", "over-budget worker must be stopped immediately")
reply(7, 0)
assert(#events == 7 and decodeCalls == beforeOversize, "over-budget stdout must not decode or settle twice")
expectFailure(7)

for _, invalidate in {
	function(part) part.dayEndsMs = part.asOfMs end,
	function(part) part.asOfMs = nil end,
	function(part) part.byRepo.repo.tokens = math.huge end,
	function(part) part.d30 = nil end,
	function(part) part.byWindow = { zai = { ["5hrs"] = { usd = "x", tokens = 1 } } } end,
} do
	decoded = fixture()
	invalidate(decoded)
	money.refresh()
	advance(0)
	reply(#requests, 0)
	expectFailure(#requests)
end

spawnError = "private diagnostic (os error 2)"
money.refresh()
advance(0)
assert(expectFailure(#requests):find("Node 24", 1, true), "missing Node must have an install hint")
spawnError = nil
local retry = #requests + 1
advance(180000)
assert(#requests == retry, "synchronous spawn failure must still re-arm the poll")
decoded = fixture()
reply(retry, 0, string.rep(" ", 1024 * 1024 - 1) .. "\n")
assert(events[retry].patch and not events[retry].err, "a completed retry must clear the failure")

local stalePoll = timers[#timers].callback
money.refresh()
local last = #requests
assert(last == retry + 1 and requests[last].live, "refresh must launch a worker before unload")
local staleWatchdog = timers[#timers].callback
stdout(last, "fixture")
money.stop()
assert(requests[last].killed == "kill", "unload must kill the active worker")
for _, timer in timers do
	assert(timer.callback == nil, "unload must leave no active money timer")
end
reply(last, 0)
staleWatchdog()
stalePoll()
money.refresh()
money.start(function() error("stopped worker published", 0) end)
advance(2 * 600000)
assert(#requests == last and #events == retry, "a stopped poller must ignore late callbacks and never re-arm")

-- attachSpend: fresh windows get spend, expired windows keep no usd/tokens keys.
local fresh = { label = "5hrs", resetMs = epochMs + 3600000 }
local expired = { label = "5hrs", resetMs = epochMs - 1 }
money.attachSpend(fixture().byWindow, epochMs, { { key = "zai", windows = { fresh, expired } } })
assert(fresh.usd == 3.5 and fresh.tokens == 120, "fresh window must attach byWindow spend")
assert(expired.usd == nil and expired.tokens == nil, "expired window must not attach spend")
local nilCase = { label = "5hrs", resetMs = epochMs + 3600000 }
money.attachSpend(fixture().byWindow, epochMs, { { key = "zai", windows = { nilCase } } })
assert(nilCase.usd == 3.5 and nilCase.tokens == 120, "nil-byWindow case must start attached")
money.attachSpend(nil, epochMs, { { key = "zai", windows = { nilCase } } })
assert(nilCase.usd == nil and nilCase.tokens == nil, "nil byWindow must clear previously attached spend")

-- Repeated publish against the same window table must clear spend once the
-- window expires or a later scan drops its label.
local reused = { label = "5hrs", resetMs = epochMs + 3600000 }
money.attachSpend(fixture().byWindow, epochMs, { { key = "zai", windows = { reused } } })
assert(reused.usd == 3.5 and reused.tokens == 120, "first attach must set spend")
money.attachSpend(fixture().byWindow, epochMs + 3600000, { { key = "zai", windows = { reused } } })
assert(reused.usd == nil and reused.tokens == nil, "re-publish after expiry must clear spend")
money.attachSpend(fixture().byWindow, epochMs, { { key = "zai", windows = { reused } } })
assert(reused.usd == 3.5, "re-attach before expiry must restore spend")
money.attachSpend({ zai = {} }, epochMs, { { key = "zai", windows = { reused } } })
assert(reused.usd == nil and reused.tokens == nil, "dropped label must clear spend")
money.attachSpend({}, epochMs, { { key = "zai", windows = { reused } } })
assert(reused.usd == nil and reused.tokens == nil, "missing provider must clear spend")

print("Money poll lifecycle passed")
