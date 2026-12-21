--!strict
-- API-key ladder for the quota pollers (host reads; the window half stores).
-- Resolution order:
--   1. tern.kv "asl/keys" — {zai="…", opencode="…"}, the designed window→host
--      bridge. tern.kv is a shared whole-file rewrite (later rename wins,
--      per Tern docs), so window writes race the host's rewrite instead of
--      never landing: asl/config and asl/refresh-request have landed via
--      window kv, but asl/keys has NOT been observed in the persisted
--      store — this rung stays best-effort.
--   2. Keys FILE — <tern.plugin.data>/keys.json (the dir that holds kv.json),
--      written by the window half alongside the kv write and read back to
--      verify. The channel callers bet on; M.store returns whether it landed.
--   3. Environment: ZAI_API_KEY / OPENCODE_API_KEY (the daemon's env).
--   4. zai only: $HOME/.pi/agent/auth.json — same fallback file omp-statusline
--      resolves (src/index.ts PI_AUTH_JSON); shape is quota/zai.ts readZaiKey:
--      a JSON object whose "zai" member holds {"key": "<string>"}.
-- Resolved fresh on every call. A failed read is reported only when no rung
-- returns a key; provider and filesystem error details never leave the ladder.
-- The keys file holds plaintext secrets in the user-scoped Tern state dir —
-- same at-rest model as ~/.pi/agent/auth.json (mode 600, user-owned dir).
local M = {}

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
	pcall(tern.kv.set, "asl/keys", keys)
	local path = keysFilePath()
	if path == "" then
		return false
	end
	if not pcall(tern.fs.write, path, tern.json.encode(keys)) then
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
	for member, value in keys do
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

local function nonEmptyString(v: any): string?
	if type(v) == "string" and v ~= "" then
		return v
	end
	return nil
end

-- Rung 1: shared kv store. tern.kv.get can raise on read errors (stale mtime
-- reread, invalid JSON), so it goes through pcall.
local function kvKey(kind: string): (string?, boolean)
	local ok, keys = pcall(tern.kv.get, "asl/keys")
	if not ok or type(keys) ~= "table" then
		return nil, not ok
	end
	return nonEmptyString(keys[kind]), false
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

-- Rung 2: keys file written by the window half.
local function fileKey(kind: string): (string?, boolean)
	local path, failed = keysFilePath()
	if path == "" then
		return nil, failed
	end
	local parsed, readFailed = readKeyFile(path)
	return nonEmptyString(parsed and parsed[kind]), readFailed
end

-- Rung 3: daemon environment.
local function envKey(kind: string): (string?, boolean)
	local ok, v = pcall(tern.getenv, ENV_NAMES[kind])
	if not ok then
		return nil, true
	end
	return nonEmptyString(v), false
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
	return nonEmptyString(zai.key), false
end

local KEY_SOURCES = { kvKey, fileKey, envKey, authJsonKey }

function M.resolve(kind: "zai" | "opencode"): (string?, string?)
	if kind ~= "zai" and kind ~= "opencode" then
		return nil, nil
	end
	local failed = false
	for _, lookup in ipairs(KEY_SOURCES) do
		local key, readFailed = lookup(kind)
		if key then
			return key, nil
		end
		failed = failed or readFailed
	end
	return nil, if failed then "key read failed" else nil
end

return M
