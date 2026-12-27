-- Quota group reconciliation tests. Run: luau test/quota-groups.test.luau
local Q = require("../lib/quota_groups")
local t = 1795057200000
local l = {id="xai-oauth:credits:1w",label="Weekly",status="ok",usagePct=42,durationMs=20000,resetMs=t+10000}
local r = {provider="xai-oauth",handle=string.rep("a",64),fetchedAt=t,limits={l}}
local function step(s, reports, complete)
    return Q.reconcile(s,{state="ok",complete=complete,reports=reports},t)
end
local a = step(nil,{r},true)
assert(a.quota.groups[1].limits[1].label == "credits")
local b = step(step(a,{},false),{},true)
assert(#b.quota.groups == 1)
local c = step(b,{},true)
assert(#step(c,{r},true).quota.groups == 0)
assert(Q.view(l,t).elapsedPct == 50 and Q.view(l,t+10000) == nil)
assert(Q.view(l,t).paceOverSec == -1.6)
local newer = table.clone(r)
newer.fetchedAt = t+1
local rejoined = Q.reconcile(c,{state="ok",complete=true,reports={newer}},t+1)
assert(#rejoined.quota.groups == 1)
assert(not Q.enabled({rotOpen=false},"opencode-go"))
assert(Q.enabled({rotOpen=false, rotateSubs={["opencode-go"]=true}},"opencode-go"))

-- aliases, ordering, spend stripping, expiry
local z = {provider="zai",handle="h1",fetchedAt=t,limits={
  {id="zai:credits:1w",label="W",status="ok",usagePct=10,durationMs=1000,resetMs=t+500,usd=9,tokens=9},
  {id="zai:credits:5h",label="D",status="ok",usagePct=10,durationMs=1000,resetMs=t+500},
  {id="xai-oauth:product:grokchat:1w",label="C",status="ok",resetMs=t+500},
}}
local zs = Q.reconcile(nil,{state="ok",complete=true,reports={z}},t)
assert(zs.quota.groups[1].limits[1].label == "5hrs" and zs.quota.groups[1].limits[2].label == "7DAY")
assert(zs.quota.groups[1].limits[1].usd == nil and zs.quota.groups[1].limits[1].tokens == nil)
local go = {provider="opencode-go",handle="g1",fetchedAt=t,limits={
  {id="monthly",label="M",status="ok",resetMs=t+500},
  {id="weekly",label="W",status="ok",resetMs=t+500},
  {id="rolling-5h",label="R",status="ok",resetMs=t+500},
}}
local gs = Q.reconcile(nil,{state="ok",complete=true,reports={go}},t)
assert(gs.quota.groups[1].limits[1].label=="5hrs" and gs.quota.groups[1].limits[2].label=="7DAY" and gs.quota.groups[1].limits[3].label=="MONTH")
-- expired limit dropped, pace without usage omitted, elapsed bounds
assert(Q.view({id="x",label="x",status="ok",durationMs=1000,resetMs=t},t) == nil)
assert(Q.view({id="x",label="x",status="ok",durationMs=1000,resetMs=t+1000},t).paceOverSec == nil)
assert(Q.view({id="x",label="x",status="ok",durationMs=1000,resetMs=t+1000},t).elapsedPct == 0)
-- equal-time conflict quarantines; strictly newer recovers
local c1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local c2 = Q.reconcile(c1,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=99,resetMs=t+500}}}}},t)
assert(c2.quota.groups[1].availability == "ambiguous" and #c2.quota.groups[1].limits == 0)
local c3 = Q.reconcile(c2,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t+1,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=99,resetMs=t+500}}}}},t+1)
assert(c3.quota.groups[1].availability == "fresh" and c3.quota.groups[1].limits[1].usagePct == 99)
-- failure interrupts miss streak
local f1 = Q.reconcile(nil,{state="ok",complete=true,reports={r}},t)
local f2 = Q.reconcile(f1,{state="ok",complete=true,reports={}},t)
local f3 = Q.reconcile(f2,{state="unavailable",complete=false,reports={}},t)
local f4 = Q.reconcile(f3,{state="ok",complete=true,reports={}},t)
assert(#f4.quota.groups == 1)
-- ambiguity with no prior group -> global unavailable
local amb = Q.reconcile(nil,{state="ok",complete=false,reports={}},t)
assert(amb.quota.state == "unavailable" and #amb.quota.groups == 0)
-- legacy enabled mappings
assert(Q.enabled({},"zai") and Q.enabled({rotZai="off"},"zai") == false)
assert(Q.enabled({rotCodex=false},"openai-codex") == false)
assert(Q.enabled({rotateSubs={zai=false}},"zai") == false)
-- provider ordering
local ord = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="xai-oauth",handle="x",fetchedAt=t,limits={{id="xai-oauth:credits:1w",label="W",status="ok",resetMs=t+500}}},
  {provider="zai",handle="z",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
}},t)
assert(ord.quota.groups[1].provider == "zai")
-- idempotent replay: identical same-timestamp report is not a miss
local s1 = step(nil,{r},true)
local s2 = step(s1,{r},true)
local s3 = step(s2,{r},true)
assert(#s3.quota.groups == 1 and s3.quota.groups[1].availability == "fresh")
-- purity: previous state untouched by reconcile
local snap = #s1.quota.groups
local _ = step(s1,{},true)
assert(#s1.quota.groups == snap and s1.quota.groups[1].availability == "fresh")
-- stale startup: age > 360000 is stale, future fetchedAt is degraded
local stale = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t-360001,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
assert(stale.quota.groups[1].availability == "stale")
local fut = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t+1,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
assert(fut.quota.groups[1].availability == "degraded")
-- strictly-newer empty retires active group immediately
local e1 = step(nil,{r},true)
local e2 = Q.reconcile(e1,{state="ok",complete=true,reports={{provider="xai-oauth",handle=r.handle,fetchedAt=t+1,limits={}}}},t+1)
assert(#e2.quota.groups == 0 and e2.unsafeThrough["xai-oauth"] == t+1)
-- A -> two complete misses -> B cutoff at B discovery
local A = {provider="zai",handle="A",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}
local st1 = Q.reconcile(nil,{state="ok",complete=true,reports={A}},t)
local st2 = Q.reconcile(st1,{state="ok",complete=true,reports={}},t)
local st3 = Q.reconcile(st2,{state="ok",complete=true,reports={}},t)
assert(#st3.quota.groups == 0)
local B = {provider="zai",handle="B",fetchedAt=t+2,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}
local st4 = Q.reconcile(st3,{state="ok",complete=true,reports={B}},t+2)
assert(st4.unsafeThrough["zai"] == t+2 and #st4.quota.groups == 1)
-- overlapping scopes advance cutoff
local ov = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="zai",handle="h1",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
  {provider="zai",handle="h2",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
}},t)
assert(ov.unsafeThrough["zai"] == t)
-- partial: matched retains, unmatched ambiguous
local p1 = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="zai",handle="h1",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
  {provider="zai",handle="h2",fetchedAt=t,limits={{id="zai:credits:1w",label="W",status="ok",resetMs=t+500}}},
}},t)
local p2 = Q.reconcile(p1,{state="ok",complete=false,reports={{provider="zai",handle="h1",fetchedAt=t+1,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t+1)
assert(#p2.quota.groups == 2)
for _, g in ipairs(p2.quota.groups) do
  if g.handle == "h1" then assert(#g.limits == 1 and g.availability == "fresh") else assert(g.availability == "ambiguous" and #g.limits == 0) end
end
print("quota-groups: ok")
