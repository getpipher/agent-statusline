--!strict
-- Run the ledger scan outside the host VM; only a completed aggregate crosses back.
local M = {}
local windows = require("./windows")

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
local windowsSource: (() -> { { key: string, windows: { any }? } }?)? = nil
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

-- Attach scan byWindow spend onto live quota windows. Mutates window tables
-- in place; expired or unmatched windows get no usd/tokens keys at all.
function M.attachSpend(byWindow: any, now: number, providers: { { key: string, windows: { any }? } }): ()
	if type(providers) ~= "table" then
		return
	end
	for _, provider in providers do
		if type(provider) == "table" and type(provider.key) == "string" and type(provider.windows) == "table" then
			local labels = if type(byWindow) == "table" then byWindow[provider.key] else nil
			for _, w in provider.windows do
				if type(w) == "table" then
					-- Clear first: re-publishes reuse the same window tables, so a
					-- previously attached value must not survive expiry or a
					-- later scan that drops the label.
					w.usd = nil
					w.tokens = nil
					if type(labels) == "table" and type(w.label) == "string"
						and type(w.resetMs) == "number" and w.resetMs > now then
						local bucket = labels[w.label]
						-- resetMs equality ties the bucket to this exact interval:
						-- a same-label bucket scanned before the window rolled
						-- forward must not attach to the new interval.
						if validWindowBucket(bucket) and bucket.resetMs == w.resetMs then
							w.usd = bucket.usd
							w.tokens = bucket.tokens
						end
					end
				end
			end
		end
	end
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
		if type(part.byWindow) ~= "table" then
			return nil
		end
		for providerKey, labels in part.byWindow do
			if type(providerKey) ~= "string" or type(labels) ~= "table" then
				return nil
			end
			for label, bucket in labels do
				if type(label) ~= "string" or not validWindowBucket(bucket) then
					return nil
				end
			end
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
local function windowsEnv(): { [string]: string }?
	if windowsSource == nil then
		return nil
	end
	local ok, providers = pcall(windowsSource)
	if not ok or type(providers) ~= "table" then
		return nil
	end
	local spec: { [string]: { [string]: { resetMs: number, lenMs: number } } } = {}
	for _, provider in providers do
		if type(provider) == "table" and type(provider.key) == "string" and type(provider.windows) == "table" then
			local labels: { [string]: { resetMs: number, lenMs: number } }? = nil
			for _, w in provider.windows do
				if type(w) == "table" and type(w.label) == "string" and type(w.resetMs) == "number" and finite(w.resetMs) and w.resetMs > 0 then
					local okLen, len = pcall(windows.lenFor, w)
					if okLen and type(len) == "number" and finite(len) and len > 0 then
						labels = labels or {}
						labels[w.label] = { resetMs = w.resetMs, lenMs = len }
					end
				end
			end
			if labels ~= nil then
				spec[provider.key] = labels
			end
		end
	end
	if next(spec) == nil then
		return nil
	end
	local okEncode, encoded = pcall(tern.json.encode, spec)
	if not okEncode or type(encoded) ~= "string" or encoded == "" then
		return nil
	end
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

function M.setWindows(source: (() -> { { key: string, windows: { any }? } }?)?)
	windowsSource = source
end
function M.start(cb: (part: any, err: string?) -> ())
	if not stopped and onPart == nil then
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
