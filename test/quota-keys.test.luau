-- Credential lookup regression tests. Run: luau test/quota-keys.test.luau
local keys = require("../lib/keys")
local data = "/fixture/plugin-data"
local home = "/fixture/home"
local file = data .. "/keys.json"
local auth = home .. "/.pi/agent/auth.json"
local pluginJson = '{"zai":"file-zai","opencode":"file-opencode"}'
local authJson = '{"zai":{"key":"auth-zai"}}'
local raised = {}

local function resolve(kind, fixture)
	local files = fixture.files or {}
	getfenv(keys.resolve).tern = {
		plugin = { data = data },
		kv = { get = function(name)
			assert(name == "asl/keys")
			if fixture.kv == raised then error("synthetic kv read detail") end
			return fixture.kv
		end },
		fs = {
			exists = function(path) return files[path] ~= nil end,
			read = function(path)
				local raw = files[path]
				if raw == nil then error("synthetic missing file") end
				if raw == raised then error("synthetic file read detail") end
				return raw
			end,
		},
		getenv = function(name)
			if name == "HOME" then return home end
			return fixture.env and fixture.env[name]
		end,
		json = { decode = function(raw)
			if raw == pluginJson then return { zai = "file-zai", opencode = "file-opencode" } end
			if raw == authJson then return { zai = { key = "auth-zai" } } end
			error("synthetic JSON parser detail")
		end },
	}
	return keys.resolve(kind)
end

local function expect(label, kind, fixture, expectedKey, expectedReason)
	local key, reason = resolve(kind, fixture)
	assert(key == expectedKey and reason == expectedReason,
		label .. ": expected diagnostic " .. tostring(expectedReason) .. ", got " .. tostring(reason))
end

expect("optional files missing", "zai", {}, nil, nil)
expect("raised kv read without a fallback", "opencode", { kv = raised }, nil, "key read failed")
expect("existing plugin key file cannot be read", "zai", { files = { [file] = raised } }, nil, "key read failed")
expect("existing auth file cannot be read", "zai", { files = { [auth] = raised } }, nil, "key read failed")
expect("invalid plugin credential JSON", "opencode", { files = { [file] = "{" } }, nil, "key read failed")
expect("invalid auth credential JSON", "zai", { files = { [auth] = "{" } }, nil, "key read failed")
expect("OpenCode ignores zai auth", "opencode", { files = { [auth] = "{" } }, nil, nil)
expect("kv wins before file and environment", "opencode", {
	kv = { opencode = "kv-opencode" }, files = { [file] = pluginJson }, env = { OPENCODE_API_KEY = "env-opencode" },
}, "kv-opencode", nil)
expect("file fallback wins before environment after kv error", "zai", {
	kv = raised, files = { [file] = pluginJson, [auth] = authJson }, env = { ZAI_API_KEY = "env-zai" },
}, "file-zai", nil)
expect("environment fallback wins before auth after file error", "zai", {
	files = { [file] = raised, [auth] = authJson }, env = { ZAI_API_KEY = "env-zai" },
}, "env-zai", nil)
expect("auth fallback wins after invalid plugin JSON", "zai", { files = { [file] = "{", [auth] = authJson } }, "auth-zai", nil)
expect("earlier failures do not leak into an ordinary miss", "zai", {}, nil, nil)

print("quota key lookup tests passed")
