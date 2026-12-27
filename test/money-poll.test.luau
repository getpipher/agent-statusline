local money = require("../lib/money")

local elapsed = 0
local timers, requests, events = {}, {}, {}
local epochMs = 1795057200000
local spawnError, decoded, expectedRaw, lastEncoded, lastSpawnEnv
local decodeCalls = 0
local panes = { { program = "sh", cwd = "/another/repo" }, { program = "omp", cwd = "/projects/my-repo/" } }

-- money_intervals: credits only; changed duration clears
local m = require('../lib/money_intervals')
local limits = {}
for _, id in {'xai-oauth:credits:1w','xai-oauth:product:grokbuild:1w','xai-oauth:product:grokchat:1w'} do
  table.insert(limits,{id=id,label='same',status='ok',durationMs=604800000,resetMs=epochMs+1000})
end
local groups = {{provider='xai-oauth',handle='a',name='xai',availability='fresh',fetchedAt=epochMs,limits=limits}}
local cutoffs = {}
local rows = m.intervals(groups,epochMs,cutoffs)
assert(#rows==1 and rows[1].id==limits[1].id)
rows[1].usd,rows[1].tokens=2,40
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(limits[1].usd==2 and not limits[2].usd and not limits[3].usd)
groups[1].handle='b'
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(not limits[1].usd and not limits[1].tokens)
groups[1].handle='a'
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(limits[1].usd==2)
limits[1].durationMs-=1
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(not limits[1].usd and not limits[1].tokens)
-- account_switch_blocks_rescan: A retired; even a new B result includes A's history.
groups[1].handle='b'
cutoffs['xai-oauth']=epochMs
rows[1].handle,rows[1].durationMs='b',limits[1].durationMs
assert(#m.intervals(groups,epochMs,cutoffs)==0)
m.attachSpend(rows,epochMs,groups,cutoffs)
assert(not limits[1].usd and not limits[1].tokens)
limits[1].resetMs=epochMs+1000+limits[1].durationMs
groups[1].fetchedAt=epochMs+1000
assert(#m.intervals(groups,epochMs+1000,cutoffs)==1)

-- second handle suppresses provider even when its limits are empty/expired
local second = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={{id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000}}},
  {provider='zai',handle='b',availability='fresh',fetchedAt=epochMs,limits={}}}
assert(#m.intervals(second,epochMs,{})==0)
-- ambiguous provider suppressed; stale and expired limits suppressed
local amb = {{provider='zai',handle='a',availability='ambiguous',fetchedAt=epochMs,limits={{id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000}}}}
assert(#m.intervals(amb,epochMs,{})==0)
local stale = {{provider='zai',handle='a',availability='stale',fetchedAt=epochMs-360001,limits={{id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000}}}}
assert(#m.intervals(stale,epochMs,{})==0)
local expired = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={{id='zai:credits:5h',durationMs=18000000,resetMs=epochMs}}}}
assert(#m.intervals(expired,epochMs,{})==0)
-- missing timing: no duration or no reset
local noTim = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={{id='zai:credits:5h',resetMs=epochMs+1000},{id='zai:credits:1w',durationMs=604800000}}}}
assert(#m.intervals(noTim,epochMs,{})==0)
-- independent horizons: distinct durations both eligible
local horizons = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={
  {id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000},
  {id='zai:credits:1w',durationMs=604800000,resetMs=epochMs+1000}}}}
assert(#m.intervals(horizons,epochMs,{})==2)
-- overlapping products: same interval, distinct ids, not credits -> suppressed
local overlap = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={
  {id='zai:a',durationMs=18000000,resetMs=epochMs+1000},
  {id='zai:b',durationMs=18000000,resetMs=epochMs+1000}}}}
assert(#m.intervals(overlap,epochMs,{})==0)
-- duplicate ids suppressed
local dup = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={
  {id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000},
  {id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000}}}}
assert(#m.intervals(dup,epochMs,{})==0)
-- duplicate Spend replies rejected; single reply attaches exactly once
local single = {{provider='zai',handle='a',availability='fresh',fetchedAt=epochMs,limits={{id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000}}}}
local spend = {provider='zai',handle='a',id='zai:credits:5h',durationMs=18000000,resetMs=epochMs+1000,usd=1,tokens=10}
m.attachSpend({spend,spend},epochMs,single,{})
assert(not single[1].limits[1].usd)
m.attachSpend({spend},epochMs,single,{})
assert(single[1].limits[1].usd==1 and single[1].limits[1].tokens==10)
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
		lastSpawnEnv = opts.env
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
		byWindow = { zai = { ["5hrs"] = { usd = 3.5, tokens = 120, resetMs = epochMs + 3600000 } }, opencode = { MONTH = { usd = 1, tokens = 2, resetMs = epochMs + 7 * 86400000 } } },
	}
end

local function expectFailure(index)
	local result = events[index]
	assert(result and result.patch == nil and type(result.err) == "string" and result.err ~= "", "failed scan must publish an error, not data")
	assert(not string.find(result.err, "private diagnostic", 1, true), "private error text reached the host")
	return result.err
end
money.setWindows(function()
	return { { key = "zai", windows = { { label = "5hrs", resetMs = epochMs + 3600000, lenFor = function() return 5 * 3600000 end } } } }
end)

money.start(function(part, err)
	events[#events + 1] = { patch = part, err = err }
end)
advance(0)
assert(#requests == 1, "money start must launch a child immediately, not walk in the host")
-- ASL_WINDOWS transport: a registered window must reach the worker as an
-- encoded spec, not vanish into a nil env. The encode mock captured the spec
-- table exactly as encoded, so asserting it is equivalent to decoding.
assert(type(lastSpawnEnv) == "table" and type(lastSpawnEnv.ASL_WINDOWS) == "string" and lastSpawnEnv.ASL_WINDOWS ~= "",
	"registered windows must be sent to the worker as ASL_WINDOWS")
assert(type(lastEncoded) == "table" and type(lastEncoded.zai) == "table" and type(lastEncoded.zai["5hrs"]) == "table",
	"ASL_WINDOWS must encode the registered provider/label")
assert(lastEncoded.zai["5hrs"].resetMs == epochMs + 3600000 and lastEncoded.zai["5hrs"].lenMs == 5 * 3600000,
	"encoded spec must carry the registered window's numeric resetMs/lenMs")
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
	function(part) part.byWindow = { zai = { ["5hrs"] = { usd = 1, tokens = 1 } } } end,
	function(part) part.byWindow = { zai = { ["5hrs"] = { usd = 1, tokens = 1, resetMs = "soon" } } } end,
	function(part) part.byWindow = { zai = { ["5hrs"] = { usd = 1, tokens = 1, resetMs = -5 } } } end,
} do
	decoded = fixture()
	invalidate(decoded)
	money.refresh()
	advance(0)
	reply(#requests, 0)
	expectFailure(#requests)
end

-- Issue #51: requestPoll while a scan is in flight must survive the
-- in-flight guard — the next poll runs ~1s after the scan retires.
local R = #requests
decoded = fixture()
money.refresh()
advance(0)
assert(#requests == R + 1, "refresh must launch a worker for the race test")
money.requestPoll()
assert(#requests == R + 1, "requestPoll must not stack a second child while one is in flight")
reply(R + 1, 0)
advance(999)
assert(#requests == R + 1, "requested re-poll must not wait the full cadence")
advance(1)
assert(#requests == R + 2, "requested re-poll must run ~1s after the in-flight scan retires")
-- The pending flag must have cleared: a further request schedules another
-- quick poll, and without it the cycle returns to POLL_MS.
money.requestPoll()
reply(R + 2, 0)
advance(999)
assert(#requests == R + 2, "second request must also take the short path")
advance(1)
assert(#requests == R + 3, "second request must run after the re-poll retires")
reply(R + 3, 0)
advance(179999)
assert(#requests == R + 3, "pendingRequest must be cleared after consumption")
advance(1)
assert(#requests == R + 4, "normal cadence must resume after requests are consumed")
reply(R + 4, 0)

-- Idle requestPoll: no scan in flight — replaces the outstanding cadence
-- timer with a short one, and the canceled cadence must not double-spawn.
money.requestPoll()
advance(999)
assert(#requests == R + 4, "idle request must wait its short delay, not fire instantly")
advance(1)
assert(#requests == R + 5, "idle requestPoll must spawn promptly instead of waiting POLL_MS")
advance(180000)
assert(#requests == R + 5, "the replaced cadence timer must not fire a second spawn")
reply(R + 5, 0)

-- No request made: the cycle after finish stays at POLL_MS (unchanged).
reply(R + 5, 0)
advance(179999)
assert(#requests == R + 5, "normal cycle must stay at POLL_MS without a pending request")
advance(1)
assert(#requests == R + 6, "normal cycle must still re-arm at POLL_MS")
decoded = fixture()
reply(R + 6, 0)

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

-- byWindow buckets carry interval identity: a bucket whose resetMs differs
-- from the live window's must not attach, even with the same label.
local rolled = { label = "5hrs", resetMs = epochMs + 3600000 }
local windowBucket = { usd = 3.5, tokens = 120, resetMs = epochMs + 3600000 }
money.attachSpend({ zai = { ["5hrs"] = windowBucket } }, epochMs, { { key = "zai", windows = { rolled } } })
assert(rolled.usd == 3.5 and rolled.tokens == 120, "matching resetMs must attach spend")
local staleBucket = { usd = 9, tokens = 900, resetMs = epochMs + 3600000 + 180000 }
money.attachSpend({ zai = { ["5hrs"] = staleBucket } }, epochMs, { { key = "zai", windows = { rolled } } })
assert(rolled.usd == nil and rolled.tokens == nil, "bucket from a rolled-forward interval must not attach")
money.attachSpend({ zai = { ["5hrs"] = windowBucket } }, epochMs, { { key = "zai", windows = { rolled } } })
assert(rolled.usd == 3.5 and rolled.tokens == 120, "a fresh bucket with matching resetMs must re-attach")
money.attachSpend({ zai = { ["5hrs"] = { usd = 1, tokens = 1 } } }, epochMs, { { key = "zai", windows = { rolled } } })
assert(rolled.usd == nil and rolled.tokens == nil, "bucket without resetMs must not attach")

print("Money poll lifecycle passed")
