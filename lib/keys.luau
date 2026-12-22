--!strict
-- API-key ladder for the quota pollers (host reads; the window half stores).
-- Every rung is trimmed at read time: pastes carry whitespace that would
-- otherwise land in "Bearer …" and 401 at the API (the store path trims too,
-- but keys that arrived via env, auth.json, or a pre-trim write must not be
-- trusted to be clean). Resolution order:
--   1. The fresher of tern.kv "asl/keys" and the keys file, by the
--      updatedMs stamp store() writes into both. A stale kv entry no
--      longer shadows a newer file value forever (and vice versa); a
--      stamped rung beats an unstamped (legacy) one; equal stamps or
--      both unstamped fall to kv — the precedence main's quota-keys
--      regression tests pin. The winning rung's kind wins; if it lacks
--      the kind, the losing rung is tried before falling through.
--   2. Environment: ZAI_API_KEY / OPENCODE_API_KEY (the daemon's env).
--   3. zai only: $HOME/.pi/agent/auth.json — same fallback file omp-statusline
--      resolves (src/index.ts PI_AUTH_JSON); shape is quota/zai.ts readZaiKey:
--      a JSON object whose "zai" member holds {"key": "<string>"}.
-- Resolved fresh on every call. A failed read is reported only when no rung
-- returns a key; provider and filesystem error details never leave the ladder.
-- The keys file holds plaintext secrets in the user-scoped Tern state dir —
-- same at-rest model as ~/.pi/agent/auth.json (mode 600, user-owned dir).
-- OpenCode Go usage endpoint (lib/quota_opencode.luau's QUOTA_API); kept
-- local so validation probes exactly what the poller fetches.
local OPCODE_GO_QUOTA_API = "https://opencode.ai/zen/go/v1/usage"
local M = {}

-- Native omp credential cache (opencode only): set asynchronously by
-- lib/quota_opencode.luau from lib/omp_auth.readOpencodeKey before each
-- resolve. Presence is tri-state: nil here means "not yet read this cycle"
-- (fall through to the rungs below exactly as before); a set key is the top
-- rung; a set nil key with a category means "native read done, no key" and
-- the category is folded into the final reason only when no rung yields.
local nativeKeys: any = { zai = { set = false, key = nil, category = nil }, opencode = { set = false, key = nil, category = nil } }

local function setNative(kind: string, key: string?, category: string?): ()
	nativeKeys[kind] = { set = true, key = key, category = category }
end

function M.setNativeOpencode(key: string?, category: string?): ()
	setNative("opencode", key, category)
end

function M.setNativeZai(key: string?, category: string?): ()
	setNative("zai", key, category)
end

-- Where the keys file lives: the plugin's own data dir (tern.plugin.data —
-- the same directory that holds kv.json), so the path is host-independent.
local function keysFilePath(): (string, boolean)
	local okData, data = pcall(function()
		return tern.plugin.data
	end)
	if okData and type(data) == "string" and data ~= "" then
		return data .. "/keys.json", false
	end
	return "", not okData
end

-- Window-side entry point: the designed kv write (best-effort — the shared
-- whole-file rewrite can lose the rename race to a host write; asl/keys in
-- particular has not been observed landing), then the keys file ALWAYS, and
-- the file write is self-verifying: read back, decode, compare every member.
-- Returns true only when the file provably holds the payload, so callers can
-- gate their success toast on a channel that demonstrably landed — the
-- verified file bridge remains load-bearing despite kv sometimes landing.
function M.store(keys: any): boolean
	local payload: any = {}
	for member, value in keys do
		if type(value) == "string" then
			local t = value:match("^%s*(.-)%s*$")
			payload[member] = if t ~= nil then t else value
		else
			payload[member] = value
		end
	end
	-- updatedMs is the freshness stamp resolve() compares across rungs;
	-- seconds*1000, matching the requestRefresh stamp shape in lib/bridge.
	payload.updatedMs = os.time() * 1000
	pcall(tern.kv.set, "asl/keys", payload)
	local path = keysFilePath()
	if path == "" then
		return false
	end
	if not pcall(tern.fs.write, path, tern.json.encode(payload)) then
		return false
	end
	local okRead, raw = pcall(tern.fs.read, path)
	if not okRead or type(raw) ~= "string" then
		return false
	end
	local okJson, parsed = pcall(tern.json.decode, raw)
	if not okJson or type(parsed) ~= "table" then
		return false
	end
	for member, value in payload do
		if parsed[member] ~= value then
			return false
		end
	end
	return true
end

local ENV_NAMES: { [string]: string } = {
	zai = "ZAI_API_KEY",
	opencode = "OPENCODE_API_KEY",
}

local function trimmed(v: any): string?
	if type(v) ~= "string" then
		return nil
	end
	local t = v:match("^%s*(.-)%s*$")
	return if t ~= nil and t ~= "" then t else nil
end

-- Rung 1 sources. tern.kv.get can raise on read errors (stale mtime reread,
-- invalid JSON), so both go through pcall. Returns the parsed payload table
-- (or nil) plus the failed flag, so resolve() can compare updatedMs stamps
-- and fall back per-kind.
local function kvPayload(): (any?, boolean)
	local ok, keys = pcall(tern.kv.get, "asl/keys")
	if not ok or type(keys) ~= "table" then
		return nil, not ok
	end
	return keys, false
end

local function readKeyFile(path: string): (any, boolean)
	-- Missing optional files are normal, but Tern's fs.read raises on absence.
	local okExists, exists = pcall(tern.fs.exists, path)
	if not okExists or not exists then
		return nil, not okExists
	end
	local okRead, raw = pcall(tern.fs.read, path)
	if not okRead or type(raw) ~= "string" then
		return nil, not okRead
	end
	local okJson, parsed = pcall(tern.json.decode, raw)
	if not okJson or type(parsed) ~= "table" then
		return nil, not okJson
	end
	return parsed, false
end

-- Keys file written by the window half. Same fail-soft shape as kvPayload.
local function filePayload(): (any?, boolean)
	local path, failed = keysFilePath()
	if path == "" then
		return nil, failed
	end
	return readKeyFile(path)
end

-- A usable updatedMs stamp, or nil for legacy payloads written before
-- store() stamped. Non-finite / non-number stamps count as unstamped.
local function stampOf(payload: any): number?
	local v = payload.updatedMs
	return if type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge then v else nil
end

-- Rung 3: daemon environment.
local function envKey(kind: string): (string?, boolean)
	local ok, v = pcall(tern.getenv, ENV_NAMES[kind])
	if not ok then
		return nil, true
	end
	return trimmed(v), false
end

-- Rung 4 (zai only): $HOME/.pi/agent/auth.json with {"zai":{"key":"…"}}.
local function authJsonKey(kind: string): (string?, boolean)
	if kind ~= "zai" then
		return nil, false
	end
	local okHome, home = pcall(tern.getenv, "HOME")
	if not okHome or type(home) ~= "string" or home == "" then
		return nil, not okHome
	end
	local parsed, failed = readKeyFile(home .. "/.pi/agent/auth.json")
	local zai = parsed and parsed.zai
	if type(zai) ~= "table" then
		return nil, failed
	end
	return trimmed(zai.key), false
end

-- Pick the fresher of the two payload rungs: a stamped rung beats an
-- unstamped one, newer stamp beats older; equal stamps or both unstamped
-- fall to kv (main's pinned precedence). Returns first/second payloads and
-- whether either read failed.
local function pickRungs(): (any?, any?, boolean)
	local kv, kvFailed = kvPayload()
	local file, fileFailed = filePayload()
	local failed = kvFailed or fileFailed
	if kv ~= nil and file ~= nil then
		local ks, fs = stampOf(kv), stampOf(file)
		if fs ~= nil and (ks == nil or fs > ks) then
			return file, kv, failed
		end
		return kv, file, failed
	end
	return kv, file, failed
end

function M.resolve(kind: "zai" | "opencode"): (string?, string?)
	if kind ~= "zai" and kind ~= "opencode" then
		return nil, nil
	end
	if nativeKeys[kind].set and nativeKeys[kind].key ~= nil then
		return nativeKeys[kind].key, nil
	end
	local first, second, failed = pickRungs()
	local key = (if first ~= nil then trimmed(first[kind]) else nil)
		or (if second ~= nil then trimmed(second[kind]) else nil)
	local envKeyValue, envFailed = envKey(kind)
	if key then
		return key, nil
	end
	failed = failed or envFailed
	local authKey, authFailed = authJsonKey(kind)
	if envKeyValue then
		return envKeyValue, nil
	end
	failed = failed or authFailed
	if authKey then
		return authKey, nil
	end
	if failed then
		return nil, "key read failed"
	end
	if nativeKeys[kind].set and nativeKeys[kind].category ~= nil then
		return nil, nativeKeys[kind].category
	end
	return nil, nil
end

-- The currently stored payload, preferring the fresher rung the same way
-- resolve() does, with the same per-kind fallback: a kind the winner lacks
-- comes from the loser, trimmed, so a partial write (fresher file missing
-- opencode, older kv holding it) never drops a key on the next merge.
-- Window-side: Set Keys merges from this, not from kv alone. Read-only;
-- returns a fresh table (callers may mutate it before store()).
function M.stored(): any
	local first, second = pickRungs()
	local out: any = {}
	for _, rung in ipairs({ first, second }) do
		if rung ~= nil then
			for k, v in rung do
				if k ~= "updatedMs" and out[k] == nil then
					local t = trimmed(v)
					if t ~= nil then
						out[k] = t
					end
				end
			end
		end
	end
	return out
end

-- Validate a candidate OpenCode Go key against the same endpoint the poller
-- uses, before anything is persisted. fetchFn defaults to tern.fetch and
-- takes the poller's (url, opts, cb) shape; onDone receives "ok" (any 2xx),
-- "bad" (401/403: the key itself is rejected), or "unreachable" (network
-- error, non-2xx non-auth status, raise, or empty key). Pure probe: writes
-- no kv/file state. Exactly one verdict, even if fetchFn raises.
-- The fetch callback receives a fresh cx (tern.d.luau:3039); callers that
-- need to toast must use that fresh cx, never a captured one.
function M.validateOpencode(key: string, fetchFn: any?, onDone: (verdict: string, cx: any?) -> ()): ()
	local k = trimmed(key)
	if k == nil then
		onDone("bad", nil)
		return
	end
	local fetch = if fetchFn ~= nil then fetchFn else tern.fetch
	local done = false
	local function finish(verdict: string, cx: any?)
		if not done then
			done = true
			onDone(verdict, cx)
		end
	end
	local ok = pcall(fetch, OPCODE_GO_QUOTA_API, {
		headers = {
			Authorization = "Bearer " .. k,
			Accept = "application/json",
		},
		timeout_ms = 10000,
	}, function(result: any, cx: any?)
		if type(result) ~= "table" or result.error ~= nil then
			finish("unreachable", cx)
		elseif type(result.status) == "number" and result.status >= 200 and result.status < 300 then
			finish("ok", cx)
		elseif result.status == 401 or result.status == 403 then
			finish("bad", cx)
		else
			finish("unreachable", cx)
		end
	end)
	if not ok then
		finish("unreachable", nil)
	end
end

-- Window-side decision: validate a candidate opencode key before anything
-- is persisted, then hand the surviving key set to persist(keys). persist
-- receives the fresh callback cx (or nil) so it can toast safely.
-- A "bad" probe (401/403) stores nothing for opencode — the previous key
-- survives because persist never runs for it — and surfaces onBad;
-- "ok" and "unreachable" (network errors must not block a user whose key
-- is right) both persist. zai is independent: a bad opencode probe still
-- persists a fresh zai. persist runs at most once, and only when something
-- survives.
function M.persistValidated(zai: string, oc: string, persist: (keys: any, cx: any?) -> (), onBad: (cx: any?) -> ()): ()
	local function save(ocValue: string, cx: any?)
		local extra: any = {}
		if zai ~= "" then
			extra.zai = zai
		end
		if ocValue ~= "" then
			extra.opencode = ocValue
		end
		if next(extra) ~= nil then
			persist(extra, cx)
		end
	end
	if oc == "" then
		save("", nil)
		return
	end
	M.validateOpencode(oc, nil, function(verdict: string, cx: any?)
		if verdict == "bad" then
			onBad(cx)
			save("", cx)
			return
		end
		save(oc, cx)
	end)
end

return M
