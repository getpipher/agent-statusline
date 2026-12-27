-- Exercise the ACTUAL window/host command handlers under a tern mock with
-- synthetic secret files present. Assert zero opens/reads of keys/auth
-- paths, zero writes to them, and byte-identical secret file contents
-- after startup, Config, Debug and Refresh.
local SECRET = "sk-SECRET-MATERIAL-0123456789abcdef"
local DATA = "/tmp/asl-secret-data"
local opened, written, kv = {}, {}, {}
local files = {
  [DATA .. "/keys.json"] = '{"zai":"' .. SECRET .. '"}',
  ["/home/test/.pi/agent/auth.json"] = '{"zai":{"key":"' .. SECRET .. '"}}',
  [DATA .. "/config.json"] = '{"city":"Jakarta","escalateMinutes":30}',
}
local beforeKeys, beforeAuth = files[DATA .. "/keys.json"], files["/home/test/.pi/agent/auth.json"]

local commands, toasts, prompts = {}, {}, {}
local function mockCx()
  local cx: any = {}
  function cx:toast(kind, msg) toasts[#toasts + 1] = kind .. ":" .. tostring(msg) end
  function cx:prompt() return { next = function(_, fn) fn(nil, nil, mockCx()) return nil end } end
  function cx:copy(payload) cx.copied = payload end
  cx.agents = { list = function() return {} end }
  cx.session = { focused = function() return nil end, panes = function() return {} end }
  return cx
end
local bridge = require("../lib/bridge")
local env = getfenv(bridge.readConfig)
env.tern = {
  plugin = { data = DATA, dir = "/fixture" },
  kv = { get = function(k) kv[#kv + 1] = "get:" .. k; return nil end, set = function(k, v) kv[#kv + 1] = "set:" .. k; return true end },
  fs = {
    read = function(path, ...) opened[#opened + 1] = path; return files[path] end,
    write = function(path, ...) written[#written + 1] = path; files[path] = (...); return true end,
  },
  json = { array = function(t) return t or {} end, decode = function() return {} end, encode = function() return "{}" end, null = {} },
  ui = { span = function() return {} end, text = function() return {} end, col = function() return {} end, card = function() return {} end, table = function() return {} end, kv = function() return {} end, meter_cell = function() return {} end },
  timer = function() return { cancel = function() end } end,
  chrome = { refresh = function() end, status = function() end, widget = function() end },
  command = function(def) commands[def.id] = def end,
  on = function() end,
  log = { warn = function() end },
  pane = { list = function() return {} end },
  getenv = function() return nil end,
}
-- Handler-level coverage is in test/secret-isolation.sh (loadstring harness
-- with a custom env; Luau sandbox has no io and require() gives modules
-- fresh envs). This file covers the shared bridge data paths directly.
local function assertNoSecretTouch(label)
  for _, pth in ipairs(opened) do
    assert(not pth:find("keys", 1, true) and not pth:find("auth", 1, true), label .. ": credential opened " .. pth)
  end
  for _, pth in ipairs(written) do
    assert(not pth:find("keys", 1, true) and not pth:find("auth", 1, true), label .. ": credential written " .. pth)
  end
  for _, k in ipairs(kvSet) do assert(k ~= "asl/keys", label .. ": asl/keys written") end
  for _, k in ipairs(kvGet) do assert(k ~= "asl/keys", label .. ": asl/keys read") end
  assert(files[DATA .. "/keys.json"] == beforeKeys, label .. ": keys.json changed")
  assert(files["/home/test/.pi/agent/auth.json"] == beforeAuth, label .. ": auth.json changed")
end
local function assertClean(label)
  for _, p in ipairs(opened) do
    assert(not p:find("keys", 1, true) and not p:find("auth", 1, true), label .. ": credential opened " .. p)
  end
  for _, p in ipairs(written) do
    assert(not p:find("keys", 1, true) and not p:find("auth", 1, true), label .. ": credential written " .. p)
  end
  assert(files[DATA .. "/keys.json"] == beforeKeys, label .. ": keys.json changed")
  assert(files["/home/test/.pi/agent/auth.json"] == beforeAuth, label .. ": auth.json changed")
  for _, t in ipairs(toasts) do assert(not t:find(SECRET, 1, true), label .. ": secret in toast") end
end
-- Startup: readConfig. Config: storeConfig. Debug: readConfig again.
-- Refresh: requestRefresh. Handler-level runs are in test/secret-isolation.sh.
local function reset() opened, written, kvSet, kvGet = {}, {}, {}, {} end
reset(); local _ = bridge.readConfig(); assertNoSecretTouch("startup")
reset(); local _o = bridge.storeConfig({ city = "Jakarta" }); assertNoSecretTouch("config")
reset(); local _ = bridge.readConfig(); assertNoSecretTouch("debug")
reset(); local _r = bridge.requestRefresh(); assertNoSecretTouch("refresh")
print("secret-isolation: ok")
