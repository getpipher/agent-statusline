--!strict
-- Poll omp quota reports via scripts/quota-reports.mjs. The private seed is
-- generated once per start and sent only as child stdin; failures are
-- emitted as sanitized unavailable envelopes (never raw stdout/errors).
local M = {}

local POLL_MS = 30000
local TIMEOUT_MS = 5000
local WATCHDOG_MS = 5500
local MAX_STDOUT_BYTES = 256 * 1024

local emit: ((any) -> ())? = nil
local runNext: () -> ()
local generation = 0
local seed: string? = nil
local attempt: any = nil
local pending = false
local cadenceTimer: any = nil
local stopped = true

local function failureEnvelope(): any
	return { state = "unavailable", complete = false, reports = {} }
end

local function validEnvelope(v: any): boolean
	if type(v) ~= "table" then return false end
	if v.state ~= "ok" and v.state ~= "unavailable" and v.state ~= "incompatible" then return false end
	if type(v.complete) ~= "boolean" or type(v.reports) ~= "table" then return false end
	for _, r in ipairs(v.reports) do
		if type(r) ~= "table" or type(r.provider) ~= "string" or r.provider == ""
			or type(r.handle) ~= "string" or r.handle == ""
			or type(r.fetchedAt) ~= "number" or r.fetchedAt <= 0 or r.fetchedAt % 1 ~= 0
			or type(r.limits) ~= "table" then
			return false
		end
		for _, l in ipairs(r.limits) do
			if type(l) ~= "table" or type(l.id) ~= "string" or l.id == "" or type(l.label) ~= "string" then
				return false
			end
		end
	end
	return true
end

local function trim(s: string): string
	return (string.gsub(s, "^%s+", "")) :: string and (string.gsub(s, "%s+$", "")) :: string
end

local function finish(att: any, outcome: any?, isFailure: boolean)
	if attempt ~= att or att.done then return end
	att.done = true
	if att.watchdog ~= nil then
		pcall(function() att.watchdog:cancel() end)
		att.watchdog = nil
	end
	attempt = nil
	if not stopped and att.gen == generation then
		if outcome ~= nil then
			local cb = emit
			if cb ~= nil then pcall(cb, outcome) end
		elseif isFailure then
			local cb = emit
			if cb ~= nil then pcall(cb, failureEnvelope()) end
		end
	end
	if stopped or att.gen ~= generation then return end
	if pending then
		pending = false
		runNext()
	else
		if cadenceTimer ~= nil then pcall(function() cadenceTimer:cancel() end) end
		local gen = generation
		cadenceTimer = tern.timer(POLL_MS, function()
			if stopped or gen ~= generation then return end
			cadenceTimer = nil
			runNext()
		end)
	end
end

local startSeed: () -> ()
local startQuota: () -> ()
runNext = function()
	if stopped or attempt ~= nil then
		if attempt ~= nil then pending = true end
		return
	end
	if seed == nil then
		startSeed()
	else
		startQuota()
	end
end

startSeed = function()
	local att: any = { gen = generation, done = false, watchdog = nil, kind = "seed" }
	attempt = att
	local function onDone(result: any)
		if attempt ~= att or att.done then return end
		if type(result) ~= "table" then finish(att, nil, true) return end
		if result.timed_out then finish(att, nil, true) return end
		if result.status ~= 0 or type(result.stdout) ~= "string" then finish(att, nil, true) return end
		local hex = trim(result.stdout)
		if #hex ~= 64 or not string.match(hex, "^[0-9a-f]+$") then
			finish(att, nil, true) return
		end
		seed = hex
		-- Seed completion is not an envelope: chain straight to a quota read.
		att.done = true
		if att.watchdog ~= nil then pcall(function() att.watchdog:cancel() end) end
		attempt = nil
		if not stopped and att.gen == generation then runNext() end
	end
	att.watchdog = tern.timer(WATCHDOG_MS, function()
		if attempt == att and not att.done then finish(att, nil, true) end
	end)
	local ok, err = pcall(tern.process.run, { "node", "-e", "process.stdout.write(require('node:crypto').randomBytes(32).toString('hex'))" }, { timeout_ms = TIMEOUT_MS }, onDone)
	if not ok then
		-- Spawn failure: report as a sanitized failure (unless watchdog won).
		finish(att, nil, true)
		_ = err
	end
end

startQuota = function()
	local att: any = { gen = generation, done = false, watchdog = nil, kind = "quota" }
	attempt = att
	local function onDone(result: any)
		if attempt ~= att or att.done then return end
		if type(result) ~= "table" then finish(att, nil, true) return end
		if result.timed_out then finish(att, nil, true) return end
		if result.status ~= 0 or type(result.stdout) ~= "string" then finish(att, nil, true) return end
		if #result.stdout > MAX_STDOUT_BYTES then finish(att, nil, true) return end
		local ok, decoded = pcall(tern.json.decode, result.stdout)
		if not ok or not validEnvelope(decoded) then finish(att, nil, true) return end
		finish(att, decoded, false)
	end
	att.watchdog = tern.timer(WATCHDOG_MS, function()
		if attempt == att and not att.done then finish(att, nil, true) end
	end)
	local ok, err = pcall(tern.process.run, { "node", "--disable-warning=ExperimentalWarning", tern.plugin.dir .. "/scripts/quota-reports.mjs" }, { stdin = seed, timeout_ms = TIMEOUT_MS }, onDone)
	if not ok then finish(att, nil, true); _ = err end
end

function M.start(cb: (any) -> ())
	if not stopped then return end
	stopped = false
	generation += 1
	emit = cb
	seed = nil
	pending = false
	runNext()
end

function M.refresh()
	if stopped then return end
	if attempt ~= nil then pending = true return end
	if cadenceTimer ~= nil then pcall(function() cadenceTimer:cancel() end); cadenceTimer = nil end
	runNext()
end

function M.stop()
	stopped = true
	generation += 1
	emit = nil
	seed = nil
	pending = false
	if cadenceTimer ~= nil then pcall(function() cadenceTimer:cancel() end); cadenceTimer = nil end
	if attempt ~= nil then
		local att = attempt
		attempt = nil
		att.done = true
		if att.watchdog ~= nil then pcall(function() att.watchdog:cancel() end) end
	end
end

return M
