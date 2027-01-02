#!/usr/bin/env bash
# Handler-level secret isolation: load the real window.luau via loadstring
# with a custom env carrying a tern mock, then run Config/Debug/Refresh.
set -euo pipefail
cd "$(dirname "$0")/.."
trap 'rm -f test/.secret-harness.luau' EXIT
python3 - <<'PY'
import pathlib
src = pathlib.Path("window.luau").read_text()
assert "]]" not in src, "source contains long-bracket terminator"
harness = r'''
local SECRET = "sk-SECRET-MATERIAL-0123456789abcdef"
local DATA = "/tmp/asl-secret-data"
local opened, written, kvLog = {}, {}, {}
local lastEncoded = nil
local files = {
  [DATA .. "/keys.json"] = '{"zai":"' .. SECRET .. '"}',
  ["/home/test/.pi/agent/auth.json"] = '{"zai":{"key":"' .. SECRET .. '"}}',
  [DATA .. "/config.json"] = '{"city":"Jakarta","escalateMinutes":30}',
}
local beforeKeys, beforeAuth = files[DATA .. "/keys.json"], files["/home/test/.pi/agent/auth.json"]
local commands, toasts = {}, {}
local promptValues = { "city", "Jakarta" }
local function mockCx()
  local cx = {}
  function cx:toast(k, m) toasts[#toasts + 1] = k .. ":" .. tostring(m) end
  function cx:prompt() return { next = function(_, fn) local v = promptValues[1]; promptValues = { unpack(promptValues, 2) }; fn(v, nil, mockCx()) return nil end } end
  function cx:copy(p) cx.copied = p end
  cx.agents = { list = function() return {} end }
  cx.session = { focused = function() return nil end, panes = function() return {} end }
  return cx
end
local ternMock = {
  plugin = { data = DATA, dir = "/fixture" },
  kv = { get = function(k) kvLog[#kvLog + 1] = "get:" .. k
    if k == "asl/snapshot" then return { seq = 7, updatedMs = 1000, quota = { revision = 2, state = "ok", groups = {} }, deen = nil, money = nil, errors = {}, config = {}, zai = { token = SECRET }, extra = SECRET } end
    return nil end, set = function(k, v) kvLog[#kvLog + 1] = "set:" .. k; return true end },
  fs = {
    read = function(p, ...) opened[#opened + 1] = p; return files[p] end,
    write = function(p, ...) local contents = (...); written[#written + 1] = p; files[p] = contents; return { next = function(_, fn) fn(nil, nil, mockCx()) end } end,
  },
  json = { array = function(t) return t or {} end, decode = function() return {} end, null = {},
  encode = function(v, _pretty) lastEncoded = v; return '{"encoded":true}' end },
  timer = function(ms, fn) return { cancel = function() end } end,
  chrome = { refresh = function() end, status = function() end, widget = function() end },
  command = function(def) commands[def.id] = def end,
  on = function() end,
  log = { warn = function() end },
  pane = { list = function() return {} end },
  getenv = function() return nil end,
}
local env = {}
for k, v in pairs(getfenv(1)) do env[k] = v end
env.tern = ternMock
env.pcall = pcall; env.type = type; env.pairs = pairs; env.ipairs = ipairs
env.assert = assert; env.tostring = tostring; env.tonumber = tonumber
env.math = math; env.string = string; env.table = table; env.print = print; env.os = os
-- Shim require: map ./lib/x to the real require from the main chunk env.
local realRequire = require
env.require = function(path)
  local mapped = path
  if path:sub(1, 2) == "./" then mapped = ".." .. path:sub(2) end
  local m = realRequire(mapped)
  if mapped == "../lib/bridge" and type(m) == "table" and type(m.readConfig) == "function" then
    getfenv(m.readConfig).tern = ternMock
  end
  return m
end
local chunk = assert(loadstring(WINDOW_SOURCE, "window.luau"))
setfenv(chunk, env)
chunk()
assert(commands.config and commands.debug and commands.refresh, "handlers missing")
local function clean(label)
  for _, k in ipairs(kvLog) do assert(not k:find("asl/keys", 1, true), label .. ": asl/keys accessed: " .. k) end
  for _, p in ipairs(opened) do
    assert(not p:find("keys", 1, true) and not p:find("auth", 1, true), label .. ": opened " .. p)
  end
  for _, p in ipairs(written) do
    assert(not p:find("keys", 1, true) and not p:find("auth", 1, true), label .. ": wrote " .. p)
  end
  assert(files[DATA .. "/keys.json"] == beforeKeys, label .. ": keys.json changed")
  assert(files["/home/test/.pi/agent/auth.json"] == beforeAuth, label .. ": auth.json changed")
  for _, t in ipairs(toasts) do assert(not t:find(SECRET, 1, true), label .. ": secret in toast") end
end
opened, written, kvLog = {}, {}, {}
promptValues = { "city", "Jakarta" }
commands.config.run(mockCx()); clean("config")
assert(#toasts > 0, "config handler must toast after storing")
opened, written, kvLog = {}, {}, {}
local debugCx = mockCx()
commands.debug.run(debugCx); clean("debug")
assert(debugCx.copied ~= nil, "debug handler must copy a payload")
assert(lastEncoded ~= nil and type(lastEncoded) == "table", "debug encode input must be captured")
assert(lastEncoded.snapshot ~= nil, "debug payload must include the synthetic snapshot (safeSnap path exercised)")
assert(lastEncoded.snapshot.zai == nil and lastEncoded.snapshot.extra == nil, "debug payload must strip non-allowlisted snapshot fields")
local function containsSecret(v, seen)
  if type(v) == "string" then return v:find(SECRET, 1, true) ~= nil end
  if type(v) ~= "table" then return false end
  seen = seen or {}; if seen[v] then return false end; seen[v] = true
  for _, child in pairs(v) do if containsSecret(child, seen) then return true end end
  return false
end
assert(not containsSecret(lastEncoded), "debug payload contains secret")
opened, written, kvLog = {}, {}, {}
commands.refresh.run(mockCx()); clean("refresh")
print("secret-isolation handlers: ok")
'''
pathlib.Path("test/.secret-harness.luau").write_text("local WINDOW_SOURCE = [[" + src + "]]\n" + harness)
PY
luau test/.secret-harness.luau
