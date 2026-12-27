--!strict
-- Run the ledger scan outside the host VM; only a completed aggregate crosses back.
local M = {}
local windows = require("./windows")
local intervals = require("./money_intervals")

local POLL_MS = 180000
local TIMEOUT_MS = 600000
local MAX_STDOUT_BYTES = 1024 * 1024 -- worker protocol budget; below Tern's 16 MiB cap
local TIMED_OUT = "money scan timed out"
local INVALID_RESULT = "invalid money result; update plugin"
local RESULT_FIELDS: { [string]: boolean } = {
	repo = true, day = true, d7 = true, d30 = true, byRepo = true, byWindow = true,
	sub = true, entries = true, asOfMs = true, dayEndsMs = true,
}

local onPart: ((any, string?) -> ())? = nil
local windowsSource: (() -> any)? = nil
local inFlight: { watchdog: any, child: any, chunks: { string } }? = nil
local stopped = false
local pollTimer: any = nil
local pendingRequest = false
local REQUEST_DELAY_MS = 1000

local function finite(v: any): boolean
	return type(v) == "number" and v > -math.huge and v < math.huge
end

local function validBucket(v: any): boolean
	if type(v) ~= "table" or not finite(v.usd) or not finite(v.tokens) then
		return false
	end
	for key in v do
		if key ~= "usd" and key ~= "tokens" then
			return false
		end
	end
	return true
end

-- byWindow buckets additionally carry interval identity: a numeric, positive
-- resetMs marking the scanned interval's end. Totals buckets never carry it,
-- so validBucket's strict key set is deliberately not reused here.
local function validWindowBucket(v: any): boolean
	if type(v) ~= "table" or not finite(v.usd) or not finite(v.tokens) or not finite(v.resetMs) or v.resetMs <= 0 then
		return false
	end
	for key in v do
		if key ~= "usd" and key ~= "tokens" and key ~= "resetMs" then
			return false
		end
	end
	return true
end

-- Attach scan byWindow (Spend[]) onto live quota-group limits.
-- Delegates to lib/money_intervals (eligible intervals + exact five-field match).
function M.intervals(groups: any, nowMs: number, unsafeThrough: any): any
	return intervals.intervals(groups, nowMs, unsafeThrough)
end

function M.attachSpend(byWindow: any, nowMs: number, groups: any, unsafeThrough: any): ()
	intervals.attachSpend(byWindow, nowMs, groups, unsafeThrough)
end

local function resolveRepoName(): string?
	local ok, panes = pcall(tern.pane.list)
	if not ok then
		return nil
	end
	local fallback = nil
	for _, pane in panes do
		if type(pane.cwd) == "string" then
			local name = string.match(pane.cwd, "([^/]+)/*$")
			if name then
				if type(pane.program) == "string" and string.find(pane.program, "omp", 1, true) then
					return name
				end
				fallback = fallback or name
			end
		end
	end
	return fallback
end

local function readPatch(stdout: string?): any?
	if stdout == nil then
		return nil
	end
	local ok, part = pcall(tern.json.decode, stdout)
	if not ok or type(part) ~= "table" then
		return nil
	end
	for field in part do
		if not RESULT_FIELDS[field] then
			return nil
		end
	end
	local asOf, endOfDay, entries = part.asOfMs, part.dayEndsMs, part.entries
	if not finite(asOf) or asOf <= 0 or asOf % 1 ~= 0
		or not finite(endOfDay) or endOfDay <= asOf or endOfDay % 1 ~= 0
		or not finite(entries) or entries < 0 or entries % 1 ~= 0 or not finite(part.sub)
		or not validBucket(part.repo) or not validBucket(part.day) or not validBucket(part.d7) or not validBucket(part.d30)
		or type(part.byRepo) ~= "table"
	then
		return nil
	end
	for name, bucket in part.byRepo do
		if type(name) ~= "string" or not validBucket(bucket) then
			return nil
		end
	end
	if part.byWindow ~= nil then
		if type(part.byWindow) ~= "table" then return nil end
		for _, spend in part.byWindow do
			if type(spend) ~= "table" or type(spend.provider) ~= "string" or spend.provider == ""
				or type(spend.handle) ~= "string" or spend.handle == ""
				or type(spend.id) ~= "string" or spend.id == ""
				or not finite(spend.durationMs) or spend.durationMs <= 0 or spend.durationMs % 1 ~= 0
				or not finite(spend.resetMs) or spend.resetMs <= 0 or spend.resetMs % 1 ~= 0
				or not finite(spend.usd) or not finite(spend.tokens) then
				return nil
			end
			local n = 0
			for _ in pairs(spend) do n += 1 end
			if n ~= 7 then return nil end
		end
	end

	-- The worker returns all-time REPO; scope it to the active host at completion.
	-- Keep byRepo intact for the window's independent per-pane lookup.
	local repoName = resolveRepoName()
	if repoName then
		local scoped = part.byRepo[repoName]
		part.repo.usd = if scoped then scoped.usd else 0
		part.repo.tokens = if scoped then scoped.tokens else 0
		part.repoName = repoName
	end
	return part
end

local function retireAttempt(killChild: boolean)
	local attempt = inFlight
	if attempt then
		-- A kill can trigger exit delivery; retire before touching the handles.
		inFlight = nil
		attempt.watchdog:cancel()
		table.clear(attempt.chunks)
		if killChild and attempt.child then
			attempt.child:kill("kill")
		end
	end
end

-- Build the ASL_WINDOWS spec from the host's current quota windows. Returns
-- nil when nothing is known yet or encoding fails; the scan then emits no
-- byWindow (existing totals behavior is unchanged).
local function epochMs(): number
	return os.time() * 1000
end

local function windowsEnv(): { [string]: string }?
	if windowsSource == nil then return nil end
	local ok, scope = pcall(windowsSource)
	if not ok or type(scope) ~= "table" then return nil end
	local groups, unsafeThrough = scope[1], scope[2]
	if type(groups) ~= "table" then return nil end
	local ivs = intervals.intervals(groups, epochMs(), unsafeThrough)
	if #ivs == 0 then
		return { ASL_WINDOWS = "[]" }
	end
	local okEncode, encoded = pcall(tern.json.encode, tern.json.array(ivs))
	if not okEncode or type(encoded) ~= "string" or encoded == "" then return nil end
	return { ASL_WINDOWS = encoded }
end

local function poll()
	local emit = onPart
	if stopped or emit == nil or inFlight ~= nil then
		return
	end
	if pollTimer then
		pollTimer:cancel()
		pollTimer = nil
	end

	local chunks: { string } = {}
	local attempt = { watchdog = nil :: any, child = nil :: any, chunks = chunks }
	local bytes = 0
	local function finish(part: any, err: string?, killChild: boolean)
		if inFlight ~= attempt then
			return -- a late callback must not settle a new attempt
		end
		retireAttempt(killChild)
		-- Issue #51: a re-poll requested while this scan was in flight must
		-- run right after it retires, not a full cycle later.
		local delay = POLL_MS
		if pendingRequest then
			pendingRequest = false
			delay = REQUEST_DELAY_MS
		end
		local nextTimer: any
		nextTimer = tern.timer(delay, function()
			if pollTimer == nextTimer then
				pollTimer = nil
				poll()
			end
		end)
		pollTimer = nextTimer
		if not pcall(emit, part, err) then
			tern.log.warn("money result publish failed")
		end
	end

	attempt.watchdog = tern.timer(TIMEOUT_MS, function()
		finish(nil, TIMED_OUT, true)
	end)
	inFlight = attempt

	local home = tern.getenv("HOME")
	if home == nil or home == "" then
		finish(nil, "set HOME for money scans", false)
		return
	end
	local env = windowsEnv()
	local started, childOrError = pcall(tern.process.spawn, {
		"node", tern.plugin.dir .. "/scripts/money-scan.mjs", home .. "/.omp/agent/sessions",
	}, {
		split = "chunks",
		env = env,
		stdout = function(chunk: string)
			if inFlight ~= attempt or chunk == "" then
				return
			end
			bytes += #chunk
			if bytes > MAX_STDOUT_BYTES then
				finish(nil, INVALID_RESULT, true)
				return
			end
			chunks[#chunks + 1] = chunk
		end,
		exit = function(result: any)
			if inFlight ~= attempt then
				return
			end
			if result.status ~= 0 then
				finish(nil, "scan failed; check Node 24 and sessions", false)
			else
				local part = readPatch(if #chunks <= 1 then chunks[1] else table.concat(chunks))
				finish(part, if part then nil else INVALID_RESULT, false)
			end
		end,
	})
	if started then
		attempt.child = childOrError
	else
		local missing = type(childOrError) == "string" and string.find(childOrError, "(os error 2)", 1, true) ~= nil
		finish(nil, if missing then "install Node 24 for money" else "cannot start money scan; check Node 24", false)
	end
end

-- A quota patch can land with windows while the startup scan (which cannot
-- see them yet) is running. While a scan is in flight, flag a short-delay
-- re-poll: the flag survives the in-flight guard and is consumed in
-- finish(). Idle, just replace the outstanding cadence timer directly —
-- the flag must stay clear or finish would schedule a duplicate poll.
function M.requestPoll()
	if inFlight ~= nil then
		pendingRequest = true
		return
	end
	if stopped or onPart == nil then
		return
	end
	if pollTimer then
		pollTimer:cancel()
		pollTimer = nil
	end
	local nextTimer: any
	nextTimer = tern.timer(REQUEST_DELAY_MS, function()
		if pollTimer == nextTimer then
			pollTimer = nil
			poll()
		end
	end)
	pollTimer = nextTimer
end

function M.setWindows(source: (() -> any)?)
	windowsSource = source
end
function M.start(cb: (part: any, err: string?) -> ())
	if onPart == nil then
		onPart = cb
		poll()
	end
end

function M.stop()
	stopped = true
	onPart = nil
	if pollTimer then
		pollTimer:cancel()
		pollTimer = nil
	end
	retireAttempt(true)
end

M.refresh = poll
return M
