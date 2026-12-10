--!strict
local windows = require("./windows")

local M = {}

-- Keep raw App Server messages inside the short-lived helper. Only the quota
-- fields below cross back into Tern; child stderr is never captured.
local HELPER = [==[
const { spawn } = require('node:child_process');
const { createInterface } = require('node:readline');

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const nonempty = value => typeof value === 'string' && value.trim() !== '' ? value : undefined;

function quotaWindow(value) {
  if (!isRecord(value)) return;
  const { usedPercent, windowDurationMins, resetsAt } = value;
  if (Number.isFinite(usedPercent) && Number.isFinite(windowDurationMins) && Number.isFinite(resetsAt)) {
    return { usedPercent, windowDurationMins, resetsAt };
  }
}

function quotaPayload(result, planType) {
  const legacy = result.rateLimits;
  const bucket = result.rateLimitsByLimitId?.codex ??
    (isRecord(legacy) && (legacy.limitId == null || legacy.limitId === 'codex') ? legacy : undefined);
  const count = result.rateLimitResetCredits?.availableCount;
  const payload = { planType, resetCredits: Number.isInteger(count) && count >= 0 ? count : undefined };
  if (isRecord(bucket)) {
    const credits = bucket.credits;
    payload.bucket = {
      primary: quotaWindow(bucket.primary),
      secondary: quotaWindow(bucket.secondary),
      planType: nonempty(bucket.planType),
      credits: isRecord(credits) ? {
        balance: nonempty(credits.balance),
        unlimited: typeof credits.unlimited === 'boolean' ? credits.unlimited : undefined,
      } : undefined,
    };
  }
  return payload;
}

const child = spawn('codex', ['app-server'], { stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true });
const lines = createInterface({ input: child.stdout, crlfDelay: Infinity });
let outcome;
let expectedId = 0;
let planType;
const deadline = setTimeout(() => finish('error'), 7000);

function finish(status, payload) {
  if (outcome) return;
  outcome = { status, payload };
  clearTimeout(deadline);
  lines.close();
  child.stdin.end();
  // This helper owns a dedicated server. Don't let a stuck server survive
  // the deadline, even if it ignores EOF or SIGTERM.
  if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  child.stdout.destroy();
}

function send(message) {
  child.stdin.write(JSON.stringify(message) + '\n');
}

child.on('error', error => finish(error.code === 'ENOENT' ? 'unavailable' : 'error'));
child.stdin.on('error', () => finish('error'));
lines.on('error', () => finish('error'));
child.on('close', () => {
  finish('error'); // An early exit is failure, regardless of the exit code.
  process.stdout.write(JSON.stringify(outcome) + '\n');
});
child.once('spawn', () => send({
  id: 0, method: 'initialize', params: { clientInfo: { name: 'agent_statusline', version: '1' } },
}));

lines.on('line', line => {
  if (outcome) return;
  let response;
  try {
    response = JSON.parse(line);
  } catch {
    return finish('error');
  }
  if (!isRecord(response)) return finish('error');
  if (response.id !== expectedId) return; // Notifications and unrelated replies.
  if (response.error != null || !isRecord(response.result)) return finish('error');

  if (expectedId === 0) {
    expectedId = 1;
    send({ method: 'initialized', params: {} });
    send({ id: 1, method: 'account/read', params: { refreshToken: false } });
  } else if (expectedId === 1) {
    const account = response.result.account;
    if (account?.type !== 'chatgpt') return finish('unavailable');
    planType = nonempty(account.planType);
    expectedId = 2;
    send({ id: 2, method: 'account/rateLimits/read' });
  } else {
    finish('ok', quotaPayload(response.result, planType));
  }
});
]==]

type RequestCallback = (status: "ok" | "unavailable" | "error", payload: any) -> ()

local function request(callback: RequestCallback)
	local started, reason = pcall(tern.process.run, { "node", "-e", HELPER }, { timeout_ms = 10000 }, function(result: any)
		if result.status ~= 0 or result.timed_out then
			callback("error", nil)
			return
		end
		local decoded, reply = pcall(tern.json.decode, result.stdout)
		if decoded and type(reply) == "table" then
			if reply.status == "ok" and type(reply.payload) == "table" then
				callback("ok", reply.payload)
				return
			elseif reply.status == "unavailable" then
				callback("unavailable", nil)
				return
			end
		end
		callback("error", nil)
	end)
	if not started then
		-- Tern reports a missing executable synchronously (Rust's ENOENT).
		-- Never forward the raw launch error to the host or snapshot.
		local missing = type(reason) == "string" and string.find(reason, "(os error 2)", 1, true) ~= nil
		callback(if missing then "unavailable" else "error", nil)
	end
end

local POLL_MS = 180000
local MAX_AGE_MS = 2 * POLL_MS
local onPatch: ((any, string?) -> ())? = nil
local inFlight = false
local pollTimer: any = nil

local function quotaWindow(raw: any, now: number): any?
	if type(raw) ~= "table" then
		return nil
	end
	local usage, minutes, reset = raw.usedPercent, raw.windowDurationMins, raw.resetsAt
	if type(usage) ~= "number" or not (usage >= 0 and usage < math.huge)
		or type(minutes) ~= "number" or not (minutes > 0 and minutes % 1 == 0)
		or type(reset) ~= "number" or not (reset > 0)
	then
		return nil
	end
	local durationMs, resetMs = minutes * 60000, reset * 1000
	if durationMs == math.huge or resetMs == math.huge then
		return nil
	end
	local elapsedPct = windows.windowElapsedPercent(resetMs, durationMs, now)
	return {
		label = if minutes == 300 then "5hrs" elseif minutes == 10080 then "7DAY" else tostring(minutes) .. "m",
		usagePct = usage,
		elapsedPct = elapsedPct,
		paceOverSec = windows.paceSeconds(durationMs, usage, elapsedPct) / 1000,
		resetMs = resetMs,
		durationMs = durationMs,
	}
end

local function normalize(payload: any, now: number): any
	local rows: { any } = tern.json.array({})
	local details: any = { resetCredits = payload.resetCredits }
	local planType = payload.planType
	local bucket = payload.bucket
	if type(bucket) == "table" then
		local primary = quotaWindow(bucket.primary, now)
		local secondary = quotaWindow(bucket.secondary, now)
		if primary then
			rows[#rows + 1] = primary
		end
		if secondary then
			rows[#rows + 1] = secondary
		end
		if planType == nil or planType == "unknown" then
			planType = bucket.planType
		end
		local credits = bucket.credits
		if type(credits) == "table" then
			details.creditBalance = if credits.unlimited == true then "Unlimited" else credits.balance
		end
	end
	details.planType = if planType == "unknown" then nil else planType
	return { fetchedMs = now, windows = rows, details = if next(details) then details else nil }
end

function M.fresh(data: any, now: number): boolean
	local fetched = if type(data) == "table" then data.fetchedMs else nil
	return type(fetched) == "number" and fetched > 0 and fetched <= now and now - fetched <= MAX_AGE_MS
end

local function poll()
	local emit = onPatch
	if inFlight or emit == nil then
		return
	end
	if pollTimer then
		pollTimer:cancel()
		pollTimer = nil
	end
	inFlight = true
	request(function(status, payload)
		local part, err
		if status == "ok" then
			part = normalize(payload, os.time() * 1000)
		elseif status == "unavailable" then
			part = { windows = tern.json.array({}) }
		else
			err = "Codex quota unavailable"
		end
		pcall(emit, part, err)
		inFlight = false
	end)
	pollTimer = tern.timer(POLL_MS, function()
		pollTimer = nil
		poll()
	end)
end

function M.start(emit: (any, string?) -> ())
	if onPatch == nil then
		onPatch = emit
		poll()
	end
end

M.refresh = poll
return M
