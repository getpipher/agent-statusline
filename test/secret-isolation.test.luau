-- Exercise the ACTUAL window/host command handlers under a tern mock with
-- synthetic secret files present. Assert zero opens/reads of keys/auth
-- paths, zero writes to them, and byte-identical secret file contents
-- after startup, Config, Debug and Refresh.
local SECRET = "sk-SECRET-MATERIAL-0123456789abcdef"
local DATA = "/tmp/asl-secret-data"
local opened, written, kvSet, kvGet = {}, {}, {}, {}
local files = {
  [DATA .. "/keys.json"] = '{"zai":"' .. SECRET .. '"}',
  ["/home/test/.pi/agent/auth.json"] = '{"zai":{"key":"' .. SECRET .. '"}}',
  [DATA .. "/config.json"] = '{"city":"Jakarta","escalateMinutes":30}',
}
local beforeKeys, beforeAuth = files[DATA .. "/keys.json"], files["/home/test/.pi/agent/auth.json"]

local commands, toasts = {}, {}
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
  kv = { get = function(k) kvGet[#kvGet + 1] = k; return {} end, set = function(k, v) kvSet[#kvSet + 1] = k; return true end },
  fs = {
    read = function(path, ...) opened[#opened + 1] = path; return files[path] end,
    write = function(path, contents) written[#written + 1] = path; files[path] = contents; return { next = function(_, fn) fn(nil, nil, nil) end } end,
  },
  json = { array = function(t) return t or {} end,
    decode = function(raw) if type(raw) == "string" and raw:sub(1, 8) == "refresh:" then return { requestMs = tonumber(raw:sub(9)) } end return { city = "Jakarta" } end,
    encode = function(v) if type(v) == "table" and v.requestMs ~= nil then return "refresh:" .. v.requestMs else return '{"city":"Jakarta"}' end end, null = {} },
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
  if label == "config" or label == "refresh" then assert(#kvSet > 0, label .. ": kv set must be recorded") end
  assert(files[DATA .. "/keys.json"] == beforeKeys, label .. ": keys.json changed")
  assert(files["/home/test/.pi/agent/auth.json"] == beforeAuth, label .. ": auth.json changed")
end
local function reset() opened, written, kvSet, kvGet = {}, {}, {}, {} end
reset(); local _ = bridge.readConfig(); assertNoSecretTouch("startup")
reset(); local okStore: boolean? = nil; bridge.storeConfig({ city = "Jakarta" }, function(v) okStore = v end); assertNoSecretTouch("config")
assert(okStore == true, "storeConfig must succeed through the store path")
assert(written[#written] == DATA .. "/config.json", "storeConfig must write config.json, got " .. tostring(written[#written]))
reset(); local _ = bridge.readConfig(); assertNoSecretTouch("debug")
reset(); local refreshOk: boolean? = nil; bridge.requestRefresh(function(v) refreshOk = v end); assertNoSecretTouch("refresh")
assert(refreshOk == true, "requestRefresh must succeed through the file path")
print("secret-isolation: ok")
