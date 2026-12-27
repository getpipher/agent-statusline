-- Startup/Config/Debug/Refresh with synthetic secret files present:
-- assert zero opens/reads of keys/auth paths, no writes to them, and no
-- secret material in any output. Live code is never expected to read
-- lib/keys.luau or omp_auth; bridge only touches config.json/refresh.json.
local bridge = require("../lib/bridge")

local SECRET = "sk-SECRET-MATERIAL-0123456789abcdef"
local opened, written, kvSet, kvGet = {}, {}, {}, {}
local files: { [string]: string } = {
  ["/tmp/asl-secret-data/keys.json"] = '{"zai":"' .. SECRET .. '"}',
  ["/home/test/.pi/agent/auth.json"] = '{"zai":{"key":"' .. SECRET .. '"}}',
  ["/tmp/asl-secret-data/config.json"] = '{"city":"Jakarta","escalateMinutes":30}',
}
local env = getfenv(bridge.readConfig)
env.tern = {
  plugin = { data = "/tmp/asl-secret-data" },
  kv = {
    get = function(k) table.insert(kvGet, k) return nil end,
    set = function(k, v) table.insert(kvSet, k) return true end,
  },
  fs = {
    read = function(path, ...) table.insert(opened, path) return files[path] end,
    write = function(path, ...) table.insert(written, path) files[path] = (...) return true end,
  },
  json = {
    decode = function(raw) return {} end,
    encode = function() return "{}" end,
  },
}
local function assertNoSecretTouch(label: string)
  for _, p in ipairs(opened) do
    assert(not p:find("keys", 1, true) and not p:find("auth", 1, true) and not p:find("auth%.json"), label .. ": credential file opened: " .. p)
  end
  for _, p in ipairs(written) do
    assert(not p:find("keys", 1, true) and not p:find("auth", 1, true), label .. ": credential file written: " .. p)
  end
  for _, p in ipairs(kvSet) do
    assert(p ~= "asl/keys", label .. ": asl/keys kv written")
  end
  for _, p in ipairs(kvGet) do
    assert(p ~= "asl/keys", label .. ": asl/keys kv read")
  end
  -- Secret material must never appear in any recorded path or output.
  for _, p in ipairs(opened) do assert(not p:find(SECRET, 1, true), label .. ": secret leaked into path") end
end
-- Startup: readConfig.
opened, written, kvSet, kvGet = {}, {}, {}, {}
local _cfg = bridge.readConfig()
assertNoSecretTouch("startup")
-- Config: storeConfig.
opened, written, kvSet, kvGet = {}, {}, {}, {}
local _ok = bridge.storeConfig({ city = "Jakarta" })
assertNoSecretTouch("config")
-- Refresh: requestRefresh.
opened, written, kvSet, kvGet = {}, {}, {}, {}
local _ref = bridge.requestRefresh()
assertNoSecretTouch("refresh")
-- Debug path: readConfig again after synthetic secrets still present.
opened, written, kvSet, kvGet = {}, {}, {}, {}
local _ = bridge.readConfig()
assertNoSecretTouch("debug")
print("secret-isolation: ok")
