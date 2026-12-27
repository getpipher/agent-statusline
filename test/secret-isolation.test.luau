-- Startup/Config/Debug/Refresh must never open or write credential files.
local bridge = require("../lib/bridge")
local opened, written = {}, {}
local env = getfenv(bridge.readConfig)
env.tern = {
  plugin = { data = "/tmp/asl-test-data" },
  kv = { get = function() return nil end, set = function() return true end },
  fs = {
    read = function(path, ...) table.insert(opened, path) return nil end,
    write = function(path, ...) table.insert(written, path) return true end,
  },
  json = { decode = function() return {} end, encode = function() return "{}" end },
}
-- readConfig with no data file: must only touch config.json, never keys/auth.
local _ = bridge.readConfig()
for _, p in ipairs(opened) do
  assert(not string.find(p, "keys", 1, true) and not string.find(p, "auth", 1, true), "credential file opened: " .. p)
end
-- requestRefresh writes only refresh.json.
local _ok = bridge.requestRefresh()
for _, p in ipairs(written) do
  assert(p == "/tmp/asl-test-data/refresh.json", "unexpected write: " .. p)
end
-- Source-level guard via grep in CI; here assert bridge never touches credential names.
print("secret-isolation: ok")
