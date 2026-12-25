--!strict
-- Native omp credential bridge (host half only): read the key stored by
-- `omp /login` from ~/.omp/agent/agent.db (SQLite auth_credentials) as
-- the top rung of the key ladder for the providers omp natively holds
-- (opencode-go, zai). The plugin's own keys file is written by Set Keys
-- and can go stale; the native row is the credential omp itself uses, so a
-- fresh /login must win over it. Plaintext rows only: salt IS NULL means
-- the JSON `data` member holds the key verbatim; salted (encrypted) rows
-- are unusable here — reported only as the category "sealed". The key
-- lives only in VM memory and the outgoing Authorization header;
-- stdout/stderr details never reach kv or logs.
local M = {}

local SQLITE3 = "/usr/bin/sqlite3"
local TIMEOUT_MS = 4000

local function dbPath(): string
	local dir = nil
	local ok, v = pcall(tern.getenv, "PI_CODING_AGENT_DIR")
	if ok and type(v) == "string" and v ~= "" then
		dir = v
	end
	if dir == nil then
		local okHome, home = pcall(tern.getenv, "HOME")
		if okHome and type(home) == "string" and home ~= "" then
			dir = home .. "/.omp/agent"
		end
	end
	return if dir ~= nil then dir .. "/agent.db" else ""
end

local function trimmedLine(s: string): string
	return (s:match("^%s*(.-)%s*$") or "")
end

-- Pure parse of `sqlite3 -readonly -batch` stdout for the two SELECTs:
-- line 1 is the plaintext row's JSON `data` (absent when no plaintext row),
-- line 2 is "1" when a salted row exists. Returns (key, category) where
-- category is nil on success, a category string on failure, and nil/nil
-- when no native credential exists at all.
local function parseStdout(stdout: string): (string?, string?)
	local lines = {}
	for line in (stdout .. "\n"):gmatch("([^\n]*)\n") do
		lines[#lines + 1] = trimmedLine(line)
	end
	-- Trailing empty fragments from a final newline carry no meaning.
	while #lines > 0 and lines[#lines] == "" do
		lines[#lines] = nil
	end
	if #lines == 0 then
		return nil, nil
	end
	local first = lines[1]
	if #lines == 1 and first == "1" then
		-- Zero-row first SELECT prints nothing (no empty line), so a lone
		-- "1" is the sealed probe alone, not JSON data.
		return nil, "sealed"
	end
	if first ~= "" then
		local ok, decoded = pcall(tern.json.decode, first)
		if not ok or type(decoded) ~= "table" or type(decoded.key) ~= "string" then
			return nil, "parse failed"
		end
		local key = trimmedLine(decoded.key)
		if key ~= "" then
			return key, nil
		end
		return nil, "parse failed"
	end
	if lines[2] == "1" then
		return nil, "sealed"
	end
	return nil, nil
end

-- Async: tern.process.run delivers exactly once via cb. A spawn raise calls
-- onDone(nil, "spawn failed") inline. Never copies stderr anywhere.
local function parseAccessStdout(stdout: string): (string?, string?)
	local lines = {}
	for line in (stdout .. "\n"):gmatch("([^\n]*)\n") do
		lines[#lines + 1] = trimmedLine(line)
	end
	while #lines > 0 and lines[#lines] == "" do
		lines[#lines] = nil
	end
	if #lines == 0 then
		return nil, nil
	end
	if #lines == 1 and lines[1] == "1" then
		return nil, "sealed"
	end
	if lines[1] ~= "" then
		local ok, decoded = pcall(tern.json.decode, lines[1])
		if not ok or type(decoded) ~= "table" or type(decoded.access) ~= "string" then
			return nil, "parse failed"
		end
		local tok = trimmedLine(decoded.access)
		if tok ~= "" then
			return tok, nil
		end
		return nil, "parse failed"
	end
	if lines[2] == "1" then
		return nil, "sealed"
	end
	return nil, nil
end

local function readToken(provider: string, onDone: (token: string?, category: string?) -> ()): ()
	local db = dbPath()
	if db == "" then
		onDone(nil, "native read failed")
		return
	end
	local ok, err = pcall(tern.process.run, {
		SQLITE3, "-readonly", "-batch", db,
		"SELECT data FROM auth_credentials WHERE provider='" .. provider .. "' AND credential_type='oauth' AND disabled_cause IS NULL AND salt IS NULL ORDER BY id DESC LIMIT 1;",
		"SELECT 1 FROM auth_credentials WHERE provider='" .. provider .. "' AND credential_type='oauth' AND disabled_cause IS NULL AND salt IS NOT NULL LIMIT 1;",
	}, { timeout_ms = TIMEOUT_MS }, function(result: any)
		if result.timed_out then
			onDone(nil, "busy timeout")
			return
		end
		if result.status ~= 0 then
			onDone(nil, "native read failed")
			return
		end
		local tok, category = parseAccessStdout(result.stdout)
		onDone(tok, category)
	end)
	if not ok then
		onDone(nil, "spawn failed")
	end
end

function M.readStencilToken(onDone: (token: string?, category: string?) -> ()): ()
	readToken("stencil", onDone)
end

local function readKey(provider: string, onDone: (key: string?, category: string?) -> ()): ()
	local db = dbPath()
	if db == "" then
		onDone(nil, "native read failed")
		return
	end
	local ok, err = pcall(tern.process.run, {
		SQLITE3,
		"-readonly",
		"-batch",
		db,
		"SELECT data FROM auth_credentials WHERE provider='" .. provider .. "' AND credential_type='api_key' AND disabled_cause IS NULL AND salt IS NULL ORDER BY id DESC LIMIT 1;",
		"SELECT 1 FROM auth_credentials WHERE provider='" .. provider .. "' AND credential_type='api_key' AND disabled_cause IS NULL AND salt IS NOT NULL LIMIT 1;",
	}, { timeout_ms = TIMEOUT_MS }, function(result: any)
		if result.timed_out then
			onDone(nil, "busy timeout")
			return
		end
		if result.status ~= 0 then
			onDone(nil, "native read failed")
			return
		end
		local key, category = parseStdout(result.stdout)
		onDone(key, category)
	end)
	if not ok then
		onDone(nil, "spawn failed")
	end
end

function M.readOpencodeKey(onDone: (key: string?, category: string?) -> ()): ()
	readKey("opencode-go", onDone)
end

function M.readZaiKey(onDone: (key: string?, category: string?) -> ()): ()
	readKey("zai", onDone)
end

return M
