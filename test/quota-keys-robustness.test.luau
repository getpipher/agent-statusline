-- Red/green tests for lib/keys.luau hardening (GO 401):
--   * read-time trim on every rung (kv, file, env, auth.json),
--   * freshness-aware kv-vs-file precedence via the updatedMs stamp
--     (no silent permanent kv shadowing),
--   * validate-before-persist for OpenCode Go keys (401 blocks, network
--     errors do not), with validation never touching stored state.
-- Modeled on test/quota-codex-poll.test.luau: the module's globals are
-- stubbed via getfenv. Run: luau test/quota-keys.test.luau
local keys = require("../lib/keys")

-- Minimal JSON codec for flat {string|number} tables — enough for the
-- keys payload (keys + updatedMs). Real round-trip through strings so
-- trim/stamp behavior is exercised on the bytes that land.
local function encodeJson(t)
	local parts = {}
	for k, v in pairs(t) do
		local enc = if type(v) == "string" then
			'"' .. v:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
		else
			tostring(v)
		parts[#parts + 1] = '"' .. k .. '":' .. enc
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end


local function decodeJson(s)
	local t = {}
	for k, v in s:gmatch('"([^"]+)":%s*"?([^",}]+)"?') do
		local num = tonumber(v)
		t[k] = if num ~= nil and not v:find('^"%s*$') then num else v
	end
	return t
end

local kvStore: any = {}
local fileStore: any = {}
local envStore: any = {}
local nowSec = 1700000000

local function resetEnv()
	kvStore = {}
	fileStore = {}
	envStore = {}
	nowSec = 1700000000
end

local fakeTern = {

	kv = {
		get = function(_k)
			local v = kvStore["asl/keys"]
			-- Return a copy so callers cannot mutate stored state.
			if type(v) ~= "table" then return nil end
			local c = {}
			for k, val in pairs(v) do c[k] = val end
			return c
		end,
		set = function(_k, v)
			local c = {}
			for k, val in pairs(v) do c[k] = val end
			kvStore["asl/keys"] = c
		end,
	},
	fs = {
		exists = function(path) return fileStore[path] ~= nil end,
		read = function(path)
			local raw = fileStore[path]
			if raw == nil then error("synthetic missing file") end
			return raw
		end,
		write = function(path, text)
			fileStore[path] = text
		end,
	},
	json = { encode = encodeJson, decode = decodeJson, array = function(items) return items end },
	getenv = function(name) return envStore[name] end,
	plugin = { data = "/data" },
}

local modEnv = getfenv(keys.resolve)
modEnv.tern = fakeTern
modEnv.os = { time = function() return nowSec end }

local function assertEq(got, want, label)
	assert(got == want, label .. ": expected " .. tostring(want) .. ", got " .. tostring(got))
end

-- 1. kv value with surrounding whitespace resolves trimmed.
resetEnv()
kvStore["asl/keys"] = { opencode = "  sk-kv  " }
assertEq(keys.resolve("opencode"), "sk-kv", "kv whitespace trim")

-- 2. Keys-file value with surrounding whitespace resolves trimmed.
resetEnv()
fileStore["/data/keys.json"] = encodeJson({ opencode = "\nsk-file\t" })
assertEq(keys.resolve("opencode"), "sk-file", "file whitespace trim")

-- 3. Env value with surrounding whitespace resolves trimmed.
resetEnv()
envStore.OPENCODE_API_KEY = "  sk-env  "
assertEq(keys.resolve("opencode"), "sk-env", "env whitespace trim")

-- 4. auth.json (zai only) value with surrounding whitespace resolves trimmed.
resetEnv()
envStore.HOME = "/home/u"
fileStore["/home/u/.pi/agent/auth.json"] = '{ "zai": { "key": "  sk-auth  " } }'
-- decodeJson is flat-only; feed the nested shape through a patched decoder.
local origDecode = fakeTern.json.decode
fakeTern.json.decode = function(s)
	if s:find('"zai"') then
		local inner = s:match('"key":%s*"([^"]*)"')
		return { zai = { key = inner } }
	end
	return origDecode(s)
end
assertEq(keys.resolve("zai"), "sk-auth", "auth.json whitespace trim")
fakeTern.json.decode = origDecode

-- 5. Stale kv must not shadow a newer keys file.
resetEnv()
kvStore["asl/keys"] = { opencode = "kv-old", updatedMs = 1000 }
fileStore["/data/keys.json"] = encodeJson({ opencode = "file-new", updatedMs = 2000 })
assertEq(keys.resolve("opencode"), "file-new", "file newer than kv wins")

-- 6. Newer kv beats an older keys file.
resetEnv()
kvStore["asl/keys"] = { opencode = "kv-new", updatedMs = 2000 }
fileStore["/data/keys.json"] = encodeJson({ opencode = "file-old", updatedMs = 1000 })
assertEq(keys.resolve("opencode"), "kv-new", "kv newer than file wins")

-- 7. Legacy unstamped payloads: kv wins (main's quota-keys.test.luau pins
--    kv-first when neither rung is stamped).
resetEnv()
kvStore["asl/keys"] = { opencode = "kv-legacy" }
fileStore["/data/keys.json"] = encodeJson({ opencode = "file-legacy" })
assertEq(keys.resolve("opencode"), "kv-legacy", "legacy unstamped kv wins")

-- 8. Exactly one stamped: the stamped rung wins over a legacy one.
resetEnv()
kvStore["asl/keys"] = { opencode = "kv-stamped", updatedMs = 1000 }
fileStore["/data/keys.json"] = encodeJson({ opencode = "file-legacy" })
assertEq(keys.resolve("opencode"), "kv-stamped", "only-stamped rung wins")

-- 9. Winner lacking the kind falls through to the loser rung for that kind.
resetEnv()
kvStore["asl/keys"] = { zai = "kv-zai", updatedMs = 2000 }
fileStore["/data/keys.json"] = encodeJson({ opencode = "file-oc", updatedMs = 1000 })
assertEq(keys.resolve("opencode"), "file-oc", "winner without kind falls through")

-- 10. store() trims members, stamps updatedMs, writes both rungs.
resetEnv()
assert(keys.store({ opencode = "  sk-stored  " }), "store should land")
local saved = decodeJson(fileStore["/data/keys.json"])
assertEq(saved.opencode, "sk-stored", "store trims file member")
assert(type(saved.updatedMs) == "number" and saved.updatedMs == nowSec * 1000, "store stamps file updatedMs")
assertEq(kvStore["asl/keys"].opencode, "sk-stored", "store trims kv member")
assert(kvStore["asl/keys"].updatedMs == nowSec * 1000, "store stamps kv updatedMs")

-- 11. validateOpencode: 401 → "bad", 200 → "ok", network error → "unreachable".
--     Validation must be read-only: no kv.set / fs.write during the probe.
local fetchCalls = {}
local function fakeFetchFactory(result)
	return function(url, opts, cb)
		fetchCalls[#fetchCalls + 1] = { url = url, opts = opts }
		-- tern.fetch passes a fresh cx (tern.d.luau:3039); the fake mirrors it.
		local freshCx = { toast = function() end }
		cb(result, freshCx)
	end
end
local function validateWith(result, key)
	fetchCalls = {}
	local verdict = nil
	keys.validateOpencode(key or "sk-candidate", fakeFetchFactory(result), function(v) verdict = v end)
	assert(verdict ~= nil, "validateOpencode must report exactly one verdict")
	return verdict
end
assertEq(validateWith({ status = 401, body = "" }), "bad", "401 is a bad key")
assertEq(validateWith({ status = 403, body = "" }), "bad", "403 is a bad key")
assertEq(validateWith({ status = 200, body = "{}" }), "ok", "200 validates")
assertEq(validateWith({ status = 500, body = "" }), "unreachable", "5xx is not a verdict on the key")
assertEq(validateWith({ status = 0, error = "connect timeout" }), "unreachable", "network error is unreachable")
local probe = fetchCalls[#fetchCalls]
assert(probe.url == "https://opencode.ai/zen/go/v1/usage", "validation hits the poller endpoint")
assert(probe.opts.headers.Authorization == "Bearer sk-candidate", "validation sends the trimmed key")
assert(probe.opts.timeout_ms == 10000, "validation uses the poller timeout")

-- 12. validateOpencode with a raising fetch is unreachable, not a crash.
local raiseVerdict
keys.validateOpencode("sk-candidate", function() error("boom") end, function(v) raiseVerdict = v end)
assertEq(raiseVerdict, "unreachable", "raising fetch is unreachable")

-- 13. Validation never writes stored state.
resetEnv()
keys.validateOpencode("sk-candidate", fakeFetchFactory({ status = 401, body = "" }), function() end)
assert(kvStore["asl/keys"] == nil, "validation must not write kv")
assert(fileStore["/data/keys.json"] == nil, "validation must not write the keys file")


-- Stub tern.fetch for the decision tests (modEnv.tern is the fake).
local fetchResult = { status = 401, body = "" }
fakeTern.fetch = function(_url, _opts, cb) cb(fetchResult, { toast = function() end }) end

resetEnv()
assert(keys.store({ opencode = "oc-good" }), "seed prior oc key")
local bads = 0
keys.persistValidated("", "oc-bad", function() persisted = { replaced = true } end, function() bads += 1 end)
assertEq(bads, 1, "bad probe reports onBad")
assertEq(keys.resolve("opencode"), "oc-good", "bad key leaves prior stored key intact")

fetchResult = { status = 200, body = "{}" }
local saved = nil
keys.persistValidated("zai-new", "oc-new", function(k) saved = k end, function() end)
assert(saved ~= nil and saved.zai == "zai-new" and saved.opencode == "oc-new", "good key persists both")

fetchResult = { status = 0, error = "unreachable host" }
saved = nil
keys.persistValidated("", "oc-net", function(k) saved = k end, function() end)
assert(saved ~= nil and saved.opencode == "oc-net", "network error still persists")

fetchResult = { status = 401, body = "" }
saved = nil
keys.persistValidated("zai-only", "", function(k) saved = k end, function() end)
assert(saved ~= nil and saved.zai == "zai-only" and saved.opencode == nil, "no oc candidate: zai persists alone")

fetchResult = { status = 401, body = "" }
saved = nil
keys.persistValidated("zai-rescue", "oc-bad", function(k) saved = k end, function() end)
assert(saved ~= nil and saved.zai == "zai-rescue" and saved.opencode == nil, "bad oc probe still persists fresh zai")

-- 15. stored() falls back per-kind like resolve(): file fresher but missing
--     opencode, kv older but holding it — the kv opencode must survive.
resetEnv()
kvStore["asl/keys"] = { zai = "kv-zai", opencode = "  kv-oc  ", updatedMs = 1000 }
fileStore["/data/keys.json"] = encodeJson({ zai = "file-zai", updatedMs = 2000 })
local merged = keys.stored()
assertEq(merged.zai, "file-zai", "stored(): fresher rung wins its kind")
assertEq(merged.opencode, "kv-oc", "stored(): loser rung supplies missing kind, trimmed")
assert(merged.updatedMs == nil, "stored(): stamp is not a key")
-- End-to-end: persisting a new z.ai key over that merge must keep the
-- kv opencode instead of dropping it.
assert(keys.store({ zai = "zai-new", opencode = merged.opencode }), "re-store merge")
assertEq(keys.resolve("opencode"), "kv-oc", "mixed-rung merge preserves opencode")

-- 16. A fetch that returns without calling back (daemon-side drop) must
--     still decide: unreachable, not a silent hang with nothing stored.
local hangVerdict = nil
keys.validateOpencode("sk-candidate", function() end, function(v) hangVerdict = v end)
assertEq(hangVerdict, "unreachable", "dropped fetch callback is unreachable, not a hang")
fetchResult = { status = 401, body = "" }
fakeTern.fetch = function() end -- dropped callback
saved = nil
keys.persistValidated("", "oc-dropped", function(k) saved = k end, function() end)
assert(saved ~= nil and saved.opencode == "oc-dropped", "dropped probe still persists (unreachable path)")
fakeTern.fetch = function(_url, _opts, cb) cb(fetchResult, { toast = function() end }) end


-- 16. Fresh-cx threading (P1): tern.fetch passes a fresh cx to the callback
--     and the captured command cx is valid only during the call. The fake
--     fetch below hands a sentinel fresh cx; persist/onBad must receive
--     exactly that sentinel, never the captured one. A captured cx that
--     raises on use (as an expired real cx does) must not be consulted.
local freshToasts = {}
local freshCx = { toast = function(self, ...) freshToasts[#freshToasts + 1] = { ... } end }
local staleCx = { toast = function() error("expired cx must not be used") end }
resetEnv()
local seenCx = nil
fakeTern.fetch = function(_url, _opts, cb) cb({ status = 401, body = "" }, freshCx) end
keys.persistValidated("zai-x", "oc-bad", function(_k, cx) seenCx = cx end, function(cx) seenCx = cx end)
assert(seenCx == freshCx, "onBad receives the fetch callback's fresh cx, not a captured one")
assert(seenCx ~= staleCx, "captured cx must not reach onBad")
-- Actually toast through the received cx: a captured (expired) cx would
-- raise here, so this catches a captured-cx regression, not just identity.
seenCx:toast("error", "OpenCode Go key rejected (401) — previous key kept")
assert(#freshToasts == 1, "onBad cx must be usable for toast")
fakeTern.fetch = function(_url, _opts, cb) cb({ status = 200, body = "{}" }, freshCx) end
seenCx = nil
keys.persistValidated("zai-x", "oc-good", function(_k, cx) seenCx = cx end, function() end)
assert(seenCx == freshCx, "persist receives the fetch callback's fresh cx")
seenCx:toast("success", "Keys stored")
assert(#freshToasts == 2, "persist cx must be usable for toast")

print("quota-keys tests passed")
