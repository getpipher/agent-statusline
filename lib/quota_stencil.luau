--!strict
-- Stencil (omp pass) quota poller: GET https://cloud.stencil.so/v1/usage
-- with Bearer <access JWT> (native omp OAuth credential first, then
-- STENCIL_API_KEY env). Emits the same patch shape as the other pollers:
--   { fetchedMs = <epoch ms>, windows = { {label, usagePct, elapsedPct,
--     paceOverSec, resetMs}, … } }
-- rolling5h → "5hrs" (FIVE_HOUR_MS), weekly7d → "7DAY" (WEEK_MS).
-- resetsAt is epoch seconds or milliseconds (unit unverified live; only a
-- null sample seen so far), or null; null synthesizes resetMs = now + length
-- (window assumed just started, elapsed derives to 0). Fail-soft: every
local omp_auth = require("./omp_auth")
local bridge = require("./bridge")
local windows = require("./windows")

local QUOTA_API = "https://cloud.stencil.so/v1/usage"
local DEFAULT_POLL_MS = 180000
local MIN_POLL_MS = 30000
local FETCH_TIMEOUT_MS = 10000

local M = {}
local onPart: ((part: any, err: string?) -> ())? = nil
local generation = 0
local fetchPending: number? = nil
local watchdogTimer: any = nil

local function pollMs(): number
	local cfg = bridge.readConfig()
	local v = cfg.stencilPollMs
	if type(v) == "number" and v == v and v < math.huge and v > 0 then
		return math.max(MIN_POLL_MS, math.floor(v))
	end
	return DEFAULT_POLL_MS
end

local function finiteInRange(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and v >= 0 and v <= 1
end

-- One window → patch row, or false when usedFraction is not a finite
-- number in [0,1]. resetsAt >= 1e12 is epoch ms (already resetMs);
-- smaller finite values are epoch seconds → resetMs = resetsAt * 1000.
local function addWindow(out: { any }, label: string, entry: any, lengthMs: number, now: number): boolean
	if type(entry) ~= "table" then
		return false
	end
	if not finiteInRange(entry.usedFraction) then
		return false
	end
	local usagePct = entry.usedFraction * 100
	local resetMs: number
	if type(entry.resetsAt) == "number" and entry.resetsAt == entry.resetsAt and entry.resetsAt ~= math.huge and entry.resetsAt ~= -math.huge then
		-- >= 1e12: epoch ms (1.79e12 ~ 2026); else epoch seconds (1.79e9).
		resetMs = if entry.resetsAt >= 1e12 then entry.resetsAt else entry.resetsAt * 1000
	else
		resetMs = now + lengthMs
	end
	local elapsedPct = windows.windowElapsedPercent(resetMs, lengthMs, now)
	out[#out + 1] = {
		label = label,
		usagePct = usagePct,
		elapsedPct = elapsedPct,
		paceOverSec = windows.paceSeconds(lengthMs, usagePct, elapsedPct) / 1000,
		resetMs = resetMs,
	}
	return true
end

local function parseBody(body: string, now: number): any
	local ok, parsed = pcall(tern.json.decode, body)
	if not ok or type(parsed) ~= "table" then
		return nil
	end
	local win = parsed.windows
	if type(win) ~= "table" then
		return nil
	end
	local out = tern.json.array({})
	local count = 0
	if addWindow(out, "5hrs", win.rolling5h, windows.FIVE_HOUR_MS, now) then
		count += 1
	end
	if addWindow(out, "7DAY", win.weekly7d, windows.WEEK_MS, now) then
		count += 1
	end
	if count == 0 then
		return nil
	end
	return out
end

local function handleResult(result: any): (any, string?)
	if type(result) ~= "table" then
		return nil, "stencil fetch: no response"
	end
	if result.error ~= nil then
		return nil, "stencil network: " .. tostring(result.error)
	end
	if result.status < 200 or result.status >= 300 then
		return nil, "stencil http " .. tostring(result.status)
	end
	local now = os.time() * 1000
	local windowsOut = parseBody(result.body, now)
	if not windowsOut then
		return nil, "stencil parse"
	end
	return { fetchedMs = now, windows = windowsOut }, nil
end

local scheduleNext: (number) -> ()

local function finishCycle(gen: number, patch: any, err: string?)
	if fetchPending ~= gen then
		return
	end
	fetchPending = nil
	if watchdogTimer ~= nil then
		watchdogTimer:cancel()
		watchdogTimer = nil
	end
	local cb = onPart
	if cb then
		if err ~= nil then
			pcall(cb, nil, err)
		else
			pcall(cb, patch, nil)
		end
	end
	local ok, ms = pcall(pollMs)
	local nextMs = if ok and type(ms) == "number" then ms else DEFAULT_POLL_MS
	scheduleNext(nextMs)
end

local function startCycle(gen: number)
	omp_auth.readStencilToken(function(token, _category)
		if generation ~= gen then
			return
		end
		local credential = token
		if type(credential) ~= "string" or credential == "" then
			local okEnv, envVal = pcall(tern.getenv, "STENCIL_API_KEY")
			if okEnv and type(envVal) == "string" then
				credential = (envVal:match("^%s*(.-)%s*$") or "")
			else
				credential = ""
			end
		end
		if type(credential) ~= "string" or credential == "" then
			fetchPending = gen
			finishCycle(gen, nil, "no key")
			return
		end
		fetchPending = gen
		watchdogTimer = tern.timer(FETCH_TIMEOUT_MS + 5000, function()
			if fetchPending ~= gen then
				return
			end
			watchdogTimer = nil
			finishCycle(gen, nil, "stencil fetch timeout (watchdog)")
		end)
		local ok, err = pcall(tern.fetch, QUOTA_API, {
			headers = {
				Authorization = "Bearer " .. credential,
				Accept = "application/json",
				["User-Agent"] = "agent-statusline",
			},
			timeout_ms = FETCH_TIMEOUT_MS,
		}, function(result: any)
			if generation ~= gen then
				return
			end
			local okPatch, patch, ferr = pcall(handleResult, result)
			if not okPatch then
				patch, ferr = nil, "stencil internal: " .. tostring(patch)
			end
			finishCycle(gen, patch, ferr)
		end)
		if not ok then
			finishCycle(gen, nil, "stencil internal: " .. tostring(err))
		end
	end)
end

function scheduleNext(ms: number)
	generation += 1
	local gen = generation
	tern.timer(ms, function()
		if generation ~= gen then
			return
		end
		startCycle(gen)
	end)
end

function M.start(on_part: (part: any, err: string?) -> ())
	if onPart ~= nil then
		return
	end
	onPart = on_part
	scheduleNext(0)
end

function M.fresh(data: any, now: number): boolean
	local fetched = if type(data) == "table" then data.fetchedMs else nil
	return type(fetched) == "number" and fetched > 0 and fetched <= now and now - fetched <= 6 * 60 * 1000
end

function M.refresh()
	scheduleNext(0)
end

return M
