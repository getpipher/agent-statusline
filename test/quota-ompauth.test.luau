-- Native omp credential bridge tests. Run: luau test/quota-ompauth.test.luau
-- Stubs tern.process.run / getenv / tern.json.decode via getfenv and drives
-- lib/omp_auth.readOpencodeKey with canned ProcessResult tables. No real
-- key material is ever used.
local omp_auth = require("../lib/omp_auth")

local captured
local canned
local raiseSpawn = false
local envVars = { HOME = "/fixture/home" }

local function decodeStub(raw)
	if raw == '{"key":"  fixture-key  "}' then
		return { key = "  fixture-key  " }
	end
	if raw == '{"other":"x"}' then
		return { other = "x" }
	end
	error("synthetic JSON parser detail")
end

local function setEnv(result)
	canned = result
	raiseSpawn = false
	getfenv(omp_auth.readOpencodeKey).tern = {
		process = {
			run = function(argv, opts, cb)
				captured = { argv = argv, opts = opts }
				if raiseSpawn then error("synthetic spawn detail") end
				cb(canned)
			end,
		},
		json = { decode = decodeStub },
		getenv = function(name)
			return envVars[name]
		end,
	}
end

local function run()
	local gotKey, gotCategory
	omp_auth.readOpencodeKey(function(key, category)
		gotKey, gotCategory = key, category
	end)
	return gotKey, gotCategory
end

local function expect(label, expectedKey, expectedCategory)
	local key, category = run()
	assert(key == expectedKey and category == expectedCategory,
		label .. ": expected " .. tostring(expectedKey) .. "/" .. tostring(expectedCategory)
		.. ", got " .. tostring(key) .. "/" .. tostring(category))
end

-- argv shape: readonly flag, db path from HOME, both SQL filters.
setEnv({ status = 0, stdout = '{"key":"  fixture-key  "}\n', stderr = "", timed_out = false })
expect("plaintext extraction", "fixture-key", nil)
do
	local argv = captured.argv
	assert(argv[1] == "/usr/bin/sqlite3" and argv[2] == "-readonly" and argv[3] == "-batch",
		"argv head must be sqlite3 -readonly -batch")
	assert(argv[4] == "/fixture/home/.omp/agent/agent.db", "db path from HOME: " .. tostring(argv[4]))
	assert(argv[5]:find("provider='opencode-go'", 1, true) ~= nil
		and argv[5]:find("credential_type='api_key'", 1, true) ~= nil
		and argv[5]:find("disabled_cause IS NULL", 1, true) ~= nil
		and argv[5]:find("salt IS NULL", 1, true) ~= nil
		and argv[5]:find("ORDER BY id DESC LIMIT 1", 1, true) ~= nil,
		"plaintext query must filter provider/type/disabled/salt and order by id desc")
	assert(argv[6]:find("provider='opencode-go'", 1, true) ~= nil
		and argv[6]:find("salt IS NOT NULL", 1, true) ~= nil
		and argv[6]:find("LIMIT 1", 1, true) ~= nil,
		"sealed probe must look for a salted row")
	assert(captured.opts.timeout_ms == 4000, "timeout_ms must be 4000")
end

-- PI_CODING_AGENT_DIR overrides HOME.
envVars.PI_CODING_AGENT_DIR = "/fixture/agentdir"
setEnv({ status = 0, stdout = '{"key":"  fixture-key  "}\n', stderr = "", timed_out = false })
run()
assert(captured.argv[4] == "/fixture/agentdir/agent.db",
	"PI_CODING_AGENT_DIR must win: " .. tostring(captured.argv[4]))
envVars.PI_CODING_AGENT_DIR = nil

-- sealed row only (no plaintext, probe line == "1") falls through as sealed.
setEnv({ status = 0, stdout = "1\n", stderr = "", timed_out = false })
expect("sealed only", nil, "sealed")

-- Plaintext key AND a sealed row present: key wins, sealed line ignored.
setEnv({ status = 0, stdout = '{"key":"  fixture-key  "}\n1\n', stderr = "", timed_out = false })
expect("plaintext plus sealed", "fixture-key", nil)

-- empty stdout: absent.
setEnv({ status = 0, stdout = "", stderr = "", timed_out = false })
expect("empty", nil, nil)

-- undecodable plaintext line.
setEnv({ status = 0, stdout = "{not json\n", stderr = "", timed_out = false })
expect("decode failure", nil, "parse failed")

-- decoded but no .key.
setEnv({ status = 0, stdout = '{"other":"x"}\n', stderr = "", timed_out = false })
expect("missing key member", nil, "parse failed")

-- non-zero status.
setEnv({ status = 1, stdout = "", stderr = "synthetic stderr secret", timed_out = false })
expect("non-zero status", nil, "native read failed")

-- timed out.
setEnv({ status = -1, stdout = "", stderr = "", timed_out = true })
expect("timeout", nil, "busy timeout")

-- spawn raise.
setEnv({ status = 0, stdout = "", stderr = "", timed_out = false })
raiseSpawn = true
expect("spawn raise", nil, "spawn failed")

-- readZaiKey selects provider='zai' and returns the trimmed key.
setEnv({ status = 0, stdout = '{"key":"  fixture-key  "}\n', stderr = "", timed_out = false })
omp_auth.readZaiKey(function(key, category)
	assert(key == "fixture-key" and category == nil,
		"zai read: expected fixture-key/nil, got " .. tostring(key) .. "/" .. tostring(category))
	assert(captured.argv[5]:find("provider='zai'", 1, true) ~= nil,
		"zai query must filter provider='zai'")
end)

print("quota omp auth tests passed")
