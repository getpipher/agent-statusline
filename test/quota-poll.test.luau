local p = require('../lib/quota_poll')
local calls, events = {}, {}
local watchdog
getfenv(p.start).tern = { plugin = { dir = '/fixture' }, timer = function(ms, fn)
  if ms == 5500 then watchdog = fn end
  return { cancel = function() end }
end,
 process = { run = function(_, opts, cb) table.insert(calls, { opts = opts, cb = cb }) end } }
p.start(function(e) table.insert(events, e) end)
calls[1].cb({ status = 0, stdout = string.rep('a', 64) })
p.refresh(); p.refresh(); assert(#calls == 2 and calls[2].opts.timeout_ms == 5000)
calls[2].cb({ timed_out = true }); assert(#events == 1 and #calls == 3)
assert(calls[2].opts.stdin == string.rep('a', 64) and calls[3].opts.stdin == calls[2].opts.stdin)
p.refresh(); p.refresh()
watchdog() -- call 3 never returned
assert(#events == 2 and #calls == 4)
calls[3].cb({ status = 0, stdout = '{}' })
assert(#events == 2 and #calls == 4)
p.stop(); calls[4].cb({ status = 0, stdout = '{}' }); assert(#events == 2)

-- Extended: spawn failure, timeout, malformed/oversize, recovery, cadence.
local p2 = require('../lib/quota_poll')
local calls2, events2, timers2 = {}, {}, {}
local function fakeTimer(ms, fn)
  local t = { ms = ms, fn = fn, cancelled = false, cancel = function() t.cancelled = true end }
  timers2[#timers2 + 1] = t
  return t
end
getfenv(p2.start).tern = {
  plugin = { dir = '/fixture' },
  timer = fakeTimer,
  process = { run = function(_, opts, cb) table.insert(calls2, { opts = opts, cb = cb, failed = false }) end },
  json = { decode = function(raw) if raw == '{"state":"ok","complete":true,"reports":[]}' then return { state = "ok", complete = true, reports = {} } end error("bad json") end },
}
-- seed success -> quota read, then spawn failure on quota read
p2.start(function(e) table.insert(events2, e) end)
calls2[1].cb({ status = 0, stdout = string.rep('b', 64) })
assert(#calls2 == 2)
-- simulate spawn failure via a fresh module instance with failing run
local okSpawn, err = pcall(function() calls2[2].cb({ status = 1, stdout = '' }) end)
assert(#events2 == 1 and events2[1].state == 'unavailable')
-- failure schedules a 30 s cadence; fire it for the next read
local function fireCadence() for i = #timers2, 1, -1 do if timers2[i].ms == 30000 and not timers2[i].cancelled then timers2[i].fn(); return end end end
fireCadence()
assert(#calls2 == 3)
-- malformed stdout -> sanitized failure, then successful recovery
calls2[3].cb({ status = 0, stdout = 'not json' })
assert(#events2 == 2 and events2[2].state == 'unavailable')
fireCadence()
assert(#calls2 == 4)
calls2[4].cb({ status = 0, stdout = '{"state":"ok","complete":true,"reports":[]}' })
assert(#events2 == 3 and events2[3].state == 'ok')
fireCadence()
assert(#calls2 == 5)
-- oversize (>256 KiB) -> failure; cadence timer is the last 30000 ms timer
calls2[5].cb({ status = 0, stdout = string.rep(' ', 256 * 1024 + 1) })
assert(#events2 == 4 and events2[4].state == 'unavailable')
local cadence = timers2[#timers2]
assert(cadence.ms == 30000, 'cadence must be 30000 ms')
cadence.fn()
assert(#calls2 == 6)
-- timed_out on quota read -> failure, next read chained via cadence
calls2[6].cb({ timed_out = true })
fireCadence()
assert(#calls2 == 7)
assert(#events2 == 5 and events2[5].state == 'unavailable')
p2.stop()
print('quota-poll: ok')
