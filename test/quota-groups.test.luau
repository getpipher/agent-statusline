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
-- stale complete report counts as presence (no miss streak, no retirement)
local s1 = step(nil,{r},true)
local staleMiss1 = step(s1,{},true)
assert(#staleMiss1.quota.groups == 1)
local staleBack = Q.reconcile(staleMiss1,{state="ok",complete=true,reports={r}},t) -- same fetchedAt, identical
assert(#staleBack.quota.groups == 1 and staleBack.quota.groups[1].availability == "fresh")
local older = Q.reconcile(staleBack,{state="ok",complete=true,reports={{provider="xai-oauth",handle=r.handle,fetchedAt=t-1,limits={l}}}},t)
assert(#older.quota.groups == 1) -- stale copy is presence, not a miss
-- equal-time conflict counts as presence (quarantine, not miss/retirement)
local cf = Q.reconcile(s1,{state="ok",complete=true,reports={{provider="xai-oauth",handle=r.handle,fetchedAt=t,limits={{id="xai-oauth:credits:1w",label="Weekly",status="ok",usagePct=99,durationMs=20000,resetMs=t+10000}}}}},t)
assert(#cf.quota.groups == 1 and cf.quota.groups[1].availability == "ambiguous" and #cf.quota.groups[1].limits == 0)
local cf2 = Q.reconcile(cf,{state="ok",complete=true,reports={{provider="xai-oauth",handle=r.handle,fetchedAt=t-1,limits={l}}}},t)
assert(#cf2.quota.groups == 1) -- still present after stale copy
-- partial equal-time conflict quarantines; quarantined never replaced by partial
local pp1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local pp2 = Q.reconcile(pp1,{state="ok",complete=false,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=77,resetMs=t+500}}}}},t)
assert(pp2.quota.groups[1].availability == "ambiguous" and #pp2.quota.groups[1].limits == 0)
local pp3 = Q.reconcile(pp2,{state="ok",complete=false,reports={{provider="zai",handle="h",fetchedAt=t+1,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=77,resetMs=t+500}}}}},t+1)
assert(pp3.quota.groups[1].availability == "ambiguous" and #pp3.quota.groups[1].limits == 0)
-- partial: retired tombstoned handle not republished at/below cutoff
local rt = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="dead",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
rt = Q.reconcile(rt,{state="ok",complete=true,reports={}},t)
rt = Q.reconcile(rt,{state="ok",complete=true,reports={}},t)
assert(#rt.quota.groups == 0)
local rt2 = Q.reconcile(rt,{state="ok",complete=false,reports={{provider="zai",handle="dead",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
assert(#rt2.quota.groups == 0)
-- overlap only when distinct handles share a limit id
local dup = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="zai",handle="h1",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
  {provider="zai",handle="h1",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
}},t)
assert(dup.unsafeThrough["zai"] == nil)
-- initial multi-account: no unsafe cutoff, byte-order ordinals despite reversed report order
local multi = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="zai",handle="b",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
  {provider="zai",handle="a",fetchedAt=t,limits={{id="zai:credits:1w",label="W",status="ok",resetMs=t+500}}},
}},t)
assert(multi.unsafeThrough["zai"] == nil and #multi.quota.groups == 2)
assert(multi.quota.groups[1].handle == "a" and multi.quota.groups[1].name == "zai")
assert(multi.quota.groups[2].handle == "b" and multi.quota.groups[2].name == "zai #2")
-- quarantine -> retirement -> newer rejoin (complete): clears flags, advances cutoff once
local q1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local q2 = Q.reconcile(q1,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=99,resetMs=t+500}}}}},t)
assert(q2.quota.groups[1].availability == "ambiguous")
q2 = Q.reconcile(q2,{state="ok",complete=true,reports={}},t)
q2 = Q.reconcile(q2,{state="ok",complete=true,reports={}},t)
assert(#q2.quota.groups == 0)
local q3 = Q.reconcile(q2,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t+1,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t+1)
assert(#q3.quota.groups == 1 and q3.quota.groups[1].availability == "fresh" and q3.unsafeThrough["zai"] == t+1 and not q3._retired["zai\0h"])
-- quarantine -> retirement -> newer rejoin (partial): same
local p1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
p1 = Q.reconcile(p1,{state="ok",complete=false,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=99,resetMs=t+500}}}}},t)
assert(p1.quota.groups[1].availability == "ambiguous")
p1 = Q.reconcile(p1,{state="ok",complete=true,reports={}},t)
p1 = Q.reconcile(p1,{state="ok",complete=true,reports={}},t)
assert(#p1.quota.groups == 0)
local p3 = Q.reconcile(p1,{state="ok",complete=false,reports={{provider="zai",handle="h",fetchedAt=t+1,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t+1)
assert(#p3.quota.groups == 1 and p3.quota.groups[1].availability == "fresh" and p3.unsafeThrough["zai"] == t+1)
-- partial new handle: name assigned and groups sorted
local pn = Q.reconcile(nil,{state="ok",complete=false,reports={
  {provider="xai-oauth",handle="x",fetchedAt=t,limits={{id="xai-oauth:credits:1w",label="W",status="ok",resetMs=t+500}}},
  {provider="zai",handle="z",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
}},t)
assert(pn.quota.groups[1].provider == "zai" and pn.quota.groups[1].name == "zai" and pn.quota.groups[2].provider == "xai-oauth")
-- partial empty-limits report for retired handle above cutoff must NOT clear tombstone
local rt1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="dead",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
rt1 = Q.reconcile(rt1,{state="ok",complete=true,reports={}},t)
rt1 = Q.reconcile(rt1,{state="ok",complete=true,reports={}},t)
assert(#rt1.quota.groups == 0 and rt1._retired["zai\0dead"] == true)
local rt2 = Q.reconcile(rt1,{state="ok",complete=false,reports={{provider="zai",handle="dead",fetchedAt=t+10,limits={}}}},t+10)
assert(#rt2.quota.groups == 0 and rt2._retired["zai\0dead"] == true and rt2.unsafeThrough["zai"] == t)
local rt3 = Q.reconcile(rt2,{state="ok",complete=false,reports={{provider="zai",handle="dead",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
assert(#rt3.quota.groups == 0)
-- same-timestamp ambiguity -> complete recovery restores limits, advances cutoff
local a1 = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="zai",handle="keep",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
  {provider="zai",handle="drop",fetchedAt=t,limits={{id="zai:credits:1w",label="W",status="ok",resetMs=t+500}}},
}},t)
local a2 = Q.reconcile(a1,{state="ok",complete=false,reports={{provider="zai",handle="keep",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local drop = nil
for _, g in ipairs(a2.quota.groups) do if g.handle == "drop" then drop = g end end
assert(drop ~= nil and drop.availability == "ambiguous" and #drop.limits == 0)
local a3 = Q.reconcile(a2,{state="ok",complete=true,reports={{provider="zai",handle="drop",fetchedAt=t,limits={{id="zai:credits:1w",label="W",status="ok",resetMs=t+500}}}},},t)
local restored = nil
for _, g in ipairs(a3.quota.groups) do if g.handle == "drop" then restored = g end end
assert(restored ~= nil and restored.availability == "fresh" and #restored.limits == 1 and restored.limits[1].label == "7DAY")
assert(a3.unsafeThrough["zai"] == t)
-- empty-partial: no groups published, quarantine preserved for later verified recovery
local e1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local e2 = Q.reconcile(e1,{state="ok",complete=false,reports={}},t)
assert(#e2.quota.groups == 1 and e2.quota.groups[1].availability == "ambiguous" and #e2.quota.groups[1].limits == 0 and e2._ambiguous["zai\0h"] == true and e2._rawLimits["zai\0h"] ~= nil)
local e3 = Q.reconcile(e2,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
assert(#e3.quota.groups == 1 and e3.quota.groups[1].availability == "fresh" and #e3.quota.groups[1].limits == 1)
-- stale complete report refreshes age availability (not fresh)
local sc1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+360001}}}}},t)
local sc2 = Q.reconcile(sc1,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t-1,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+360001}}}}},t+360001)
assert(sc2.quota.groups[1].availability == "stale" and #sc2.quota.groups == 1)
-- equal-time partial replay after age expiry shows stale, not fresh
local eq1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+360001}}}}},t)
local eq2 = Q.reconcile(eq1,{state="ok",complete=false,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+360001}}}}},t+360001)
assert(eq2.quota.groups[1].availability == "stale")
-- equal-time view-equal partial after quarantine stays ambiguous
local qc1 = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local qc2 = Q.reconcile(qc1,{state="ok",complete=true,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",usagePct=99,resetMs=t+500}}}}},t)
assert(qc2.quota.groups[1].availability == "ambiguous")
local qc3 = Q.reconcile(qc2,{state="ok",complete=false,reports={{provider="zai",handle="h",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
assert(qc3.quota.groups[1].availability == "ambiguous")
-- two consecutive partials then complete same-timestamp recovery restores limits
local tp1 = Q.reconcile(nil,{state="ok",complete=true,reports={
  {provider="zai",handle="keep",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}},
  {provider="zai",handle="drop",fetchedAt=t,limits={{id="zai:credits:1w",label="W",status="ok",resetMs=t+500}}},
}},t)
local tp2 = Q.reconcile(tp1,{state="ok",complete=false,reports={{provider="zai",handle="keep",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local tp3 = Q.reconcile(tp2,{state="ok",complete=false,reports={{provider="zai",handle="keep",fetchedAt=t,limits={{id="zai:credits:5h",label="D",status="ok",resetMs=t+500}}}}},t)
local restored2 = nil
for _, g in ipairs(tp3.quota.groups) do if g.handle == "drop" then restored2 = g end end
assert(restored2 ~= nil and restored2.availability == "ambiguous" and #restored2.limits == 0 and tp3._rawLimits["zai\0drop"] ~= nil)
local tp4 = Q.reconcile(tp3,{state="ok",complete=true,reports={{provider="zai",handle="drop",fetchedAt=t,limits={{id="zai:credits:1w",label="W",status="ok",resetMs=t+500}}}},},t)
local r2 = nil
for _, g in ipairs(tp4.quota.groups) do if g.handle == "drop" then r2 = g end end
assert(r2 ~= nil and r2.availability == "fresh" and #r2.limits == 1 and r2.limits[1].label == "7DAY")
assert(Q.displayLabel("opencode-go") == "GO")
assert(Q.displayLabel("openai-codex", "openai-codex #2") == "codex #2")
assert(Q.displayLabel("xai-oauth") == "xai")
assert(Q.displayLabel("zai") == "zai")
assert(Q.displayLabel("opencode-go", "GO #2") == "GO #2")
assert(Q.displayLabel("opencode-go", "opencode-go") == "GO")
assert(Q.displayLabel("stencil") == "stencil")
assert(Q.displayLabel("unknown") == "unknown")

-- xai credits/build dedup: drop build only on exact triple match
local function xaiLimits(limits)
  local res = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="xai-oauth",handle="x",fetchedAt=t,limits=limits}}},t)
  return res.quota.groups[1].limits
end
local function xlim(id, usagePct, resetMs, durationMs)
  return {id=id,label=id,status="ok",usagePct=usagePct,resetMs=resetMs,durationMs=durationMs}
end
-- (a) identical triple: build dropped, credits kept
local dup = xaiLimits({xlim("xai-oauth:credits:1w",100,t+10000,2592000000), xlim("xai-oauth:product:grokbuild:1w",100,t+10000,2592000000), xlim("xai-oauth:product:grokchat:1w",50,t+10000,2592000000)})
assert(#dup == 2 and dup[1].id == "xai-oauth:credits:1w" and dup[2].id == "xai-oauth:product:grokchat:1w")
-- (b) divergent usagePct: both kept
assert(#xaiLimits({xlim("xai-oauth:credits:1w",42,t+10000,2592000000), xlim("xai-oauth:product:grokbuild:1w",10,t+10000,2592000000)}) == 2)
-- (c) divergent resetMs: both kept
assert(#xaiLimits({xlim("xai-oauth:credits:1w",100,t+10000,2592000000), xlim("xai-oauth:product:grokbuild:1w",100,t+20000,2592000000)}) == 2)
-- (d) divergent durationMs: both kept
assert(#xaiLimits({xlim("xai-oauth:credits:1w",100,t+10000,2592000000), xlim("xai-oauth:product:grokbuild:1w",100,t+10000,604800000)}) == 2)
-- (e) build without credits: build kept
local buildOnly = xaiLimits({xlim("xai-oauth:product:grokbuild:1w",100,t+10000,2592000000)})
assert(#buildOnly == 1 and buildOnly[1].id == "xai-oauth:product:grokbuild:1w")
-- (f) build missing usagePct while credits complete: build kept
local missing = xaiLimits({xlim("xai-oauth:credits:1w",100,t+10000,2592000000), {id="xai-oauth:product:grokbuild:1w",label="build",status="ok",resetMs=t+10000,durationMs=2592000000}})
assert(#missing == 2)
-- stencil:30d aliases to 30D MEDIA and orders after 7DAY
local stencil = Q.reconcile(nil,{state="ok",complete=true,reports={{provider="stencil",handle="s",fetchedAt=t,limits={
  {id="stencil:30d",label="omp pass media",status="ok",resetMs=t+2592000000,durationMs=2592000000},
  {id="stencil:7d",label="week",status="ok",resetMs=t+500},
  {id="stencil:5h",label="day",status="ok",resetMs=t+500},
}}}},t)
assert(stencil.quota.groups[1].limits[2].label == "7DAY" and stencil.quota.groups[1].limits[3].label == "30D MEDIA")
assert(Q.view({id="stencil:30d",label="omp pass media",status="ok",resetMs=t+2592000000,durationMs=2592000000,usagePct=34},t).label == "30D MEDIA")
-- media pool: no elapsedPct/paceOverSec, other fields copy through
local media = Q.view({id="stencil:30d",label="omp pass media",status="ok",resetMs=t+2592000000,durationMs=2592000000,usagePct=34},t)
assert(media.elapsedPct == nil and media.paceOverSec == nil and media.usagePct == 34 and media.durationMs == 2592000000 and media.resetMs == t+2592000000 and media.status == "ok")
-- 7d with same shape still gets pace fields
local week = Q.view({id="stencil:7d",label="week",status="ok",resetMs=t+2592000000,durationMs=2592000000,usagePct=34},t)
assert(week.elapsedPct ~= nil and week.paceOverSec ~= nil)
print("quota-groups: ok")
