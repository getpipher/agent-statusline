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
print('quota-poll: ok')
