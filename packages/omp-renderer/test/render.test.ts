// test/render.test.ts — snapshot → ANSI rows, pinned to omp-statusline
// v0.8.12's grammar. Deterministic: TZ pinned to Asia/Jakarta (machine-local
// clock/reset rendering is part of the grammar; hardcoded fixture epochs were
// derived by EXECUTING the real formatters, never hand-computed), now injected
// per renderRows call — no global clock monkey-patching.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, mkdtempSync, writeFileSync, unlinkSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { parseSnapshot, snapshotPath, configPath, createSnapshotReader, parseRotateConfig } from "../src/read.ts";
import { renderRows, heat, paceFromOverSec, rotateOn, resetRotationState, providerFresh, degradedLine, versionLine, type SlTheme } from "../src/render.ts";
import { currentRepoName } from "../src/index.ts";
import { getSessionAccentHex, nameToHash } from "../src/accent.ts";
import { installedAslVersion } from "../src/versions.ts";
import type { AslSnapshot } from "../src/read.ts";

process.env.TZ = "Asia/Jakarta";

// Fixed fake theme: distinct truecolor code per token so tone assertions prove
// which semantic token rendered (accent ≠ dim on purpose).
const CODES: Record<string, string> = {
  dim: "108;112;134",
  accent: "88;166;255",
  success: "126;231;135",
  warning: "223;164;70",
  error: "222;88;92",
  text: "200;200;200",
};
const wrap = (code: string) => (s: string): string => `\x1b[38;2;${code}m${s}\x1b[39m`;
const dim = wrap(CODES.dim);
const acc = wrap(CODES.accent);
const ok = wrap(CODES.success);
const warn = wrap(CODES.warning);
const txt = wrap(CODES.text);
const theme: SlTheme = { fg: (token, s) => wrap(CODES[token] ?? CODES.text)(s) };
const sep = dim(" · ");

const NOW = 1795057200000; // Thu Nov 19 2026 10:00 WIB
const FIXTURE_PATH = join(dirname(fileURLToPath(import.meta.url)), "fixtures", "full-snapshot.json");
const snap = parseSnapshot(readFileSync(FIXTURE_PATH, "utf8")) as AslSnapshot;

function windowRow(glyphLabel: string, seg: string): string {
  return ` ${dim("󰚯")} ${dim(glyphLabel)} ${seg}`;
}

// Row assembly below is the hand-written grammar spec; every text/number
// literal was verified against the ported helpers at the fixture epochs.
const EXPECTED_FULL = [
  // 1 info
  ` ${dim("󰥔")} ${[dim("Thu 10:00"), dim("1 Jumādá al-ūlá 1448 (19 Nov 2026)"), dim("Jakarta")].join(sep)}`,
  // 2 prayers — past dim ✓, next green countdown, upcoming text
  ` ${dim("󰣎")} ${[dim("Fajr 04:15 ✓"), dim("Dhuhr 11:51 ✓"), ok("Asr 15:07 (5h 07m)"), txt("Maghrib 17:52"), txt("Isha 19:01")].join(sep)}`,
  // 3 money — REPO/DAY/7DAY/30DAY success-green + dim token parens
  ` ${dim("󰄬")} ${[
    `${dim("REPO")} ${ok("$68.36")} ${dim("(1.3B)")}`,
    `${dim("DAY")} ${ok("$26.50")} ${dim("(4.0M)")}`,
    `${dim("7DAY")} ${ok("$315.27")} ${dim("(4.0B)")}`,
    `${dim("30DAY")} ${ok("$492.88")} ${dim("(11.3B)")}`,
  ].join(sep)}`,
  // 4 zai windows — heat tone leading seg, pace token, dim countdown + absolute.
  // Rotation: at NOW (bucket floor(NOW/5000) % 3 === 0) the zai group is the
  // one provider block shown; GO and codex sit in the +5 s / +10 s buckets.
  windowRow("zai", `${acc("5hrs 16%/26%")}${dim(" · ")}${ok("$1.42")}${dim(" 620.0K")}${dim(" (")}${ok("30m under")}${dim(" · ")}${dim("3h 42m")}${dim(" · 13:42")}${dim(")")}`),
  windowRow("zai", `${acc("7DAY 33%/31%")}${dim(" (")}${warn("3h 22m over")}${dim(" · ")}${dim("4d 19h")}${dim(" · Tue Nov 24 05:00")}${dim(")")}`),
  // 5 versions — dim labels (accent null in tests) + dim values
  ` ${dim("󰚦")} ${[`${dim("omp")} ${dim("19.9.1")}`, `${dim("asl")} ${dim("0.1.0")}`, `${dim("tern")} ${dim("1.0.7")}`].join(sep)}`,
];

test("full snapshot → all six row kinds, exact ANSI strings", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.deepEqual(lines, EXPECTED_FULL);
});

test("windowSeg: spend segment hidden entirely when usd is undefined", () => {
  const stripped = structuredClone(snap);
  delete stripped.zai!.windows[0]!.usd;
  delete stripped.zai!.windows[0]!.tokens;
  resetRotationState();
  const lines = renderRows(stripped, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.equal(lines[3], windowRow("zai", `${acc("5hrs 16%/26%")}${dim(" (")}${ok("30m under")}${dim(" · ")}${dim("3h 42m")}${dim(" · 13:42")}${dim(")")}`));
  assert.doesNotMatch(lines[3]!, /\$1\.42|620\.0K/);
});

test("windowSeg: usd without tokens renders $ only, no token fragment or stray separator", () => {
  const stripped = structuredClone(snap);
  assert.ok(stripped.zai!.windows[0]!.tokens !== undefined, "fixture drift: zai 5hrs window lost tokens");
  delete stripped.zai!.windows[0]!.tokens;
  assert.equal(stripped.zai!.windows[0]!.usd, 1.42);
  resetRotationState();
  const lines = renderRows(stripped, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.equal(lines[3], windowRow("zai", `${acc("5hrs 16%/26%")}${dim(" · ")}${ok("$1.42")}${dim(" (")}${ok("30m under")}${dim(" · ")}${dim("3h 42m")}${dim(" · 13:42")}${dim(")")}`));
  assert.doesNotMatch(lines[3]!, /620\.0K/);
});

test("parseSnapshot: window usd/tokens are finite-only, never defaulted", () => {
  const bad = parseSnapshot(JSON.stringify({ "asl/snapshot": { seq: 1, updatedMs: NOW, zai: { windows: [{ label: "5hrs", usagePct: 10, resetMs: NOW + 1, usd: "1.42", tokens: "620" }] } } }));
  assert.equal(bad?.zai?.windows[0]?.usd, undefined);
  assert.equal(bad?.zai?.windows[0]?.tokens, undefined);
  const nullUsd = parseSnapshot(JSON.stringify({ "asl/snapshot": { seq: 1, updatedMs: NOW, zai: { windows: [{ label: "5hrs", usagePct: 10, resetMs: NOW + 1, usd: null }] } } }));
  assert.equal(nullUsd?.zai?.windows[0]?.usd, undefined);
  const zero = parseSnapshot(JSON.stringify({ "asl/snapshot": { seq: 1, updatedMs: NOW, zai: { windows: [{ label: "5hrs", usagePct: 10, resetMs: NOW + 1, usd: 1.42, tokens: 0 }] } } }));
  assert.equal(zero?.zai?.windows[0]?.usd, 1.42);
  assert.equal(zero?.zai?.windows[0]?.tokens, 0);
  const inf = parseSnapshot(`{"asl/snapshot":{"seq":1,"updatedMs":${NOW},"zai":{"windows":[{"label":"5hrs","usagePct":10,"resetMs":${NOW + 1},"usd":1e999}]}}}`);
  assert.equal(inf?.zai?.windows[0]?.usd, undefined);
});

test("stale snapshot → dim `· stale Xm` chip on info row; provider rows degrade to a reason row", () => {
  resetRotationState(); // anchor the zai block so line-shape assertions hold
  const now = snap.updatedMs + 450_000; // 7.5 min → "stale 7m"
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  // zai/GO fetched 22 min before NOW (22.5 min at `now`) → past the 6-min
  // per-provider gate: the two percentage rows collapse into ONE degraded
  // reason row (never frozen percentages as current, never silent).
  assert.equal(lines.length, EXPECTED_FULL.length - 1);
  assert.equal(lines[3], ` ${dim("󰚯")} ${dim("zai")} ${dim("stale 11m")}`);
  // Same rows, later clock: updatedMs is 09:58:00, +7m30s → the info row re-renders at 10:05.
  const fresh = ` ${dim("󰥔")} ${[dim("Thu 10:05"), dim("1 Jumādá al-ūlá 1448 (19 Nov 2026)"), dim("Jakarta")].join(sep)}`;
  assert.equal(lines[0], `${fresh}${sep}${dim("stale 7m")}`);
  // now-dependent rows: the prayers countdown subtracts elapsed since computedAtMs
  // (09:58:00) — at 10:05:30 the Asr countdown shrank from 5h 07m to 5h 01m; money and
  // versions are byte-identical to the fresh render — and no stale chip leaks
  // onto any row but info.
  assert.match(lines[1], /Asr 15:07 \(5h 01m\)/);
  assert.equal(lines[2], EXPECTED_FULL[2]);
  // "stale" appears exactly twice: the info-row chip and the degraded row.
  assert.equal(lines.filter((l) => l.includes("stale")).length, 2);
  // 5-min boundary: exactly at the threshold → fresh; a second over → chip.
  const atThreshold = renderRows(snap, { installedAsl: "0.1.0", theme, now: snap.updatedMs + 300_000 });
  assert.match(atThreshold[0], /Thu 10:03/);
  assert.doesNotMatch(atThreshold[0], /stale/);
  assert.match(renderRows(snap, { installedAsl: "0.1.0", theme, now: snap.updatedMs + 300_001 })[0], /stale 5m/);
});

test("prayer countdown subtracts elapsed since computedAtMs and crosses the escalate band", () => {
  // computedAtMs is 09:58:00; at 14:43 (4h 45m later) the raw inSec (18540 s) has 17100 s
  // elapsed → 24 min remain, inside the 30-minute escalation band → warning.
  const now = 1795057080000 + 4 * 3600_000 + 45 * 60_000;
  const lines = renderRows(snap, { installedAsl: "0.1.2", theme, now, stamp: { omp: "19.8.2", asl: "0.1.2", tern: "0.9.60" } });
  assert.match(lines[1], /Asr 15:07 \(24m\)/);
  assert.equal(lines[1], ` ${dim("󰣎")} ${[dim("Fajr 04:15 ✓"), dim("Dhuhr 11:51 ✓"), warn("Asr 15:07 (24m)"), txt("Maghrib 17:52"), txt("Isha 19:01")].join(sep)}`);
});

test("absent file → reader returns null → zero rows; parse failures keep last-good", () => {
  const dir = mkdtempSync(join(tmpdir(), "asl-test-"));
  const path = join(dir, "kv.json");
  const reader = createSnapshotReader({ path });
  reader.poll();
  assert.equal(reader.current(), null); // missing file → ZERO rows

  writeFileSync(path, readFileSync(FIXTURE_PATH, "utf8"));
  reader.poll();
  assert.equal(reader.current()?.seq, 42);

  // Torn/garbled write (mtime changes, JSON broken) → keep last-good.
  writeFileSync(path, "{not json");
  reader.poll();
  assert.equal(reader.current()?.seq, 42);

  // Valid JSON without the snapshot member → null.
  writeFileSync(path, JSON.stringify({ "asl/config": {} }));
  reader.poll();
  assert.equal(reader.current()?.seq, 42); // parse "failure" (member absent) → still last-good

  // File deleted → ZERO rows again.
  unlinkSync(path);
  reader.poll();
  assert.equal(reader.current(), null);
  rmSync(dir, { recursive: true, force: true });
});

test("parseSnapshot: malformed members degrade to absent, never throw", () => {
  assert.equal(parseSnapshot("nope"), null);
  assert.equal(parseSnapshot("5"), null);
  assert.equal(parseSnapshot(JSON.stringify({ other: 1 })), null);
  const noSeq = parseSnapshot(JSON.stringify({ "asl/snapshot": { updatedMs: 1 } }));
  assert.equal(noSeq, null);
  // nil money windows / prayer rows / malformed windows drop out gracefully.
  // sub/entries ride along in the raw snapshot but are not AslMoney fields —
  // unknown keys are ignored, never surfaced or fatal.
  const s = parseSnapshot(JSON.stringify({
    "asl/snapshot": {
      seq: 1,
      updatedMs: NOW,
      money: { repo: { usd: "x" }, day: { usd: 2 }, sub: null, entries: "7" },
      zai: { windows: [{ label: "5hrs", usagePct: 10, resetMs: NOW + 1 }, "junk", null] },
      deen: { prayers: [{ name: "Fajr", time: "04:15" }, "junk"], city: "", hijri: "1 M 1448" },
    },
  }));
  assert.ok(s);
  assert.equal(s.money?.repo, undefined);
  assert.deepEqual(s.money?.day, { usd: 2 });
  assert.equal(s.zai?.windows.length, 1);
  assert.deepEqual(s.deen?.prayers, [{ name: "Fajr", time: "04:15", past: false }]);
  assert.equal(s.deen?.city, undefined);
});

test("provider with no windows → its rows omitted (no placeholder row)", () => {
  const noZai = { ...snap, zai: { fetchedMs: 1, windows: [] } };
  const lines = renderRows(noZai, { theme, now: NOW });
  assert.equal(lines.filter((l) => l.includes(dim("zai"))).length, 0);
  // zai drops out of the cycle → GO (next in fixed order) renders in its bucket.
  assert.equal(lines.filter((l) => l.includes(dim("GO"))).length, 3);
  const noBoth = { ...snap, zai: { windows: [] }, opencode: undefined };
  const lines2 = renderRows(noBoth, { theme, now: NOW });
  assert.equal(lines2.some((l) => l.includes("5hrs")), false);
  // Degraded block: info + prayers + money only.
  assert.equal(lines2.length, 3);
});


test("mirror: status only, stopped host and unknown revision", () => {
  resetRotationState();
  const groups = [{provider:"new",handle:"a".repeat(64),name:"new",availability:"fresh",fetchedAt:NOW,
    limits:[{id:"one",label:"daily",status:"limited"}]}];
  const at = (revision:number, age:number) => renderRows(parseSnapshot(JSON.stringify({
    "asl/snapshot":{...snap,quota:{revision,state:"ok",groups}}
  }))!, {theme,now:NOW+age}).join("\n");
  assert.match(at(2,360000), /limited/);
  assert.doesNotMatch(at(2,360000), /zai|GO/);
  assert.doesNotMatch(at(2,360001), /limited/);
  assert.doesNotMatch(at(2,0).split("\n").find(line => line.includes("limited"))!, /NaN|0%|\$/);
  assert.doesNotMatch(at(3,0), /limited|zai|GO/);
});

test("limitSeg: status ok is hidden, limited still renders", () => {
  const renderStatus = (status: string) => renderRows(parseSnapshot(JSON.stringify({
    "asl/snapshot": { ...snap, quota: { revision: 2, state: "ok", groups: [{ provider: "new", handle: "a".repeat(64), name: "new", availability: "fresh", fetchedAt: NOW, limits: [{ id: "one", label: "daily", status }] }] } }
  }))!, { theme, now: NOW }).join("\n");
  assert.doesNotMatch(renderStatus("ok"), / ok\b/);
  assert.match(renderStatus("limited"), /limited/);
});
test("rotation: provider block advances one group per render, ≥5 s apart (zai → GO → codex)", () => {
  const withCodex = { ...snap, codex: { fetchedMs: NOW, windows: [{ label: "5hrs", usagePct: 25, elapsedPct: 60, paceOverSec: -6300, resetMs: NOW + 7_200_000 }] } };
  resetRotationState();
  const at = (now: number): string => renderRows(withCodex, { theme, now }).filter((l) => l.includes(dim("󰚯"))).map((l) => l.trim()).join("|");
  // First render anchors zai; renders ≥5 s later advance GO, then codex.
  assert.match(at(NOW), /zai/);
  assert.doesNotMatch(at(NOW), /GO|codex/);
  assert.match(at(NOW + 5000), /GO/);
  assert.doesNotMatch(at(NOW + 5000), /zai|codex/);
  assert.match(at(NOW + 10000), /codex/);
  assert.doesNotMatch(at(NOW + 10000), /zai|GO/);
  // The cycle wraps after the last group (compare the provider label only —
  // countdowns move with the clock, the selected provider does not).
  const prov = (now: number): string | undefined => renderRows(withCodex, { theme, now }).find((l) => l.includes(dim("zai")) || l.includes(dim("GO")) || l.includes(dim("codex")))?.match(/zai|GO|codex/)?.[0];
  assert.equal(prov(NOW + 15000), prov(NOW));
});

test("rotation: renders spaced exactly 30 s (omp widget tick) keep advancing — no harmonic lock", () => {
  // Regression: floor(now/5000) % groups advanced the bucket by 6 ≡ 0 (mod 3)
  // per 30 s tick, pinning every render to the same provider. Render-driven
  // stepping must cycle all three instead.
  // Fresh fetchedMs on every provider: the fixture's own stamps are 22 min
  // old at NOW, so without this the 6-min gate drops zai/GO and only codex
  // could cycle. Stamped at NOW: fresh for the first render, still ≤150 s
  // old at the loop's last tick.
  const withCodex = { ...snap, zai: { ...snap.zai!, fetchedMs: NOW }, opencode: { ...snap.opencode!, fetchedMs: NOW }, codex: { fetchedMs: NOW, windows: [{ label: "5hrs", usagePct: 25, elapsedPct: 60, paceOverSec: -6300, resetMs: NOW + 7_200_000 }] } };
  resetRotationState();
  const prov = (now: number): string | undefined => renderRows(withCodex, { theme, now }).find((l) => l.includes(dim("zai")) || l.includes(dim("GO")) || l.includes(dim("codex")))?.match(/zai|GO|codex/)?.[0];
  const seen = new Set<string>();
  for (let t = NOW; t <= NOW + 150_000; t += 30_000) {
    const p = prov(t);
    assert.ok(p);
    seen.add(p);
  }
  assert.equal(seen.size, 3);
});

test("rotation: stale codex degrades to a reason row, never frozen percentages", () => {
  const withCodex = { ...snap, codex: { fetchedMs: NOW - 360_001, windows: [{ label: "5hrs", usagePct: 25, elapsedPct: 60, paceOverSec: -6300, resetMs: NOW + 7_200_000 }] } };
  resetRotationState();
  // Cycle covers all three providers; codex's turn shows its reason row.
  assert.match(renderRows(withCodex, { theme, now: NOW }).join("\n"), /zai/);
  assert.equal(renderRows(withCodex, { theme, now: NOW + 5000 }).some((l) => l.includes("25%/60%")), false);
  assert.match(renderRows(withCodex, { theme, now: NOW + 10000 }).join("\n"), /codex.*stale 6m/);
  assert.equal(renderRows(withCodex, { theme, now: NOW + 10000 }).some((l) => l.includes("25%/60%")), false);
  // Freshness is codex's own fetchedMs, not the snapshot clock: fresh codex
  // rejoins the cycle with real rows (zai → GO → codex across stepped renders).
  resetRotationState();
  const freshCodex = { ...snap, codex: { fetchedMs: NOW, windows: [{ label: "5hrs", usagePct: 25, elapsedPct: 60, paceOverSec: -6300, resetMs: NOW + 7_200_000 }] } };
  renderRows(freshCodex, { theme, now: NOW });
  renderRows(freshCodex, { theme, now: NOW + 5000 });
  assert.match(renderRows(freshCodex, { theme, now: NOW + 10000 }).join("\n"), /codex/);
});

test("rotation: per-provider toggles drop providers from the cycle", () => {
  resetRotationState();
  // zai off → cycle runs GO/codex; the first render anchors on GO (first remaining group).
  const zaiOff = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, rotate: { zai: false } });
  assert.equal(zaiOff.some((l) => l.includes(dim("zai"))), false);
  assert.equal(zaiOff.filter((l) => l.includes(dim("GO"))).length, 3);
  // "off" string form behaves like false.
  assert.equal(renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, rotate: { zai: "off" } }).some((l) => l.includes(dim("zai"))), false);
  // Single remaining provider → always that provider, any bucket.
  for (const now of [NOW, NOW + 5000, NOW + 10000]) {
    const goOnly = renderRows(snap, { installedAsl: "0.1.0", theme, now, rotate: { zai: false, codex: false } });
    assert.equal(goOnly.filter((l) => l.includes(dim("GO"))).length, 3);
    assert.equal(goOnly.some((l) => l.includes(dim("zai"))), false);
  }
});

test("rotateOn: undefined/true/'on' → on; false/'off' → off", () => {
  assert.equal(rotateOn(undefined), true);
  assert.equal(rotateOn(true), true);
  assert.equal(rotateOn("on"), true);
  assert.equal(rotateOn(1 as unknown as boolean), true);
  assert.equal(rotateOn(false), false);
  assert.equal(rotateOn("off"), false);
});
test("freshness: stale zai/GO degrade to a reason row, never frozen percentages", () => {
  // Regression: zai fetched ~2 h earlier with errors.zai = "no key" still
  // rendered "5hrs 21%/56%" as current — the gate was codex-only. Every
  // provider now gates on its own fetchedMs, and a stale/errored provider
  // shows ONE degraded row instead of vanishing (the host bumps updatedMs on
  // error publishes, so the global stale chip never fires for it).
  const win = (usagePct: number) => ({ label: "5hrs", usagePct, elapsedPct: 26, paceOverSec: -1800, resetMs: NOW + 7_200_000 });
  const stale = { ...snap, zai: { fetchedMs: NOW - 7_200_000, windows: [win(21)] }, opencode: { fetchedMs: NOW - 7_200_000, windows: [win(74)] } };
  resetRotationState();
  for (const t of [NOW, NOW + 5000, NOW + 10000, NOW + 15000]) {
    const lines = renderRows(stale, { theme, now: t });
    assert.equal(lines.some((l) => l.includes("21%/26%")), false, `frozen zai % must not render at ${t}`);
    assert.equal(lines.some((l) => l.includes("74%/26%")), false, `frozen GO % must not render at ${t}`);
    // A degraded row for the provider on rotation duty is always visible.
    assert.equal(lines.some((l) => l.includes(dim("zai")) || l.includes(dim("GO"))), true, `a degraded row must show at ${t}`);
  }
  resetRotationState(); // re-anchor: the loop above advanced rotation past zai
  assert.equal(renderRows(stale, { theme, now: NOW })[3], ` ${dim("󰚯")} ${dim("zai")} ${dim("stale 120m")}`);
  // Fresh data renders normally again: zai fresh, GO still stale → zai rows,
  resetRotationState();
  const zaiFresh = { ...stale, zai: { fetchedMs: NOW, windows: [win(21)] } };
  assert.match(renderRows(zaiFresh, { theme, now: NOW }).join("\n"), /5hrs 21%\/26%/);
  assert.equal(renderRows(zaiFresh, { theme, now: NOW + 5000 }).some((l) => l.includes(dim("GO"))), true);
  // Fresh GO only → first render anchors on zai's degraded row; one step
  // later GO's real rows show, then zai degrades again on the next step.
  resetRotationState();
  const goFresh = { ...stale, opencode: { fetchedMs: NOW, windows: [win(74)] } };
  assert.equal(renderRows(goFresh, { theme, now: NOW })[3], ` ${dim("󰚯")} ${dim("zai")} ${dim("stale 120m")}`);
  assert.match(renderRows(goFresh, { theme, now: NOW + 5000 }).join("\n"), /5hrs 74%\/26%/);
  assert.equal(renderRows(goFresh, { theme, now: NOW + 10000 }).some((l) => l.includes(dim("zai"))), true);
});

test("freshness: errored provider keeps last-good rows only while fresh; stale error shows the reason", () => {
  const win = { label: "5hrs", usagePct: 21, elapsedPct: 26, paceOverSec: -1800, resetMs: NOW + 7_200_000 };
  // errors.zai set but fetchedMs fresh → last-good is current enough; render.
  const freshError = { ...snap, errors: { zai: "no key" }, zai: { fetchedMs: NOW, windows: [win] } };
  resetRotationState();
  assert.match(renderRows(freshError, { theme, now: NOW }).join("\n"), /5hrs 21%\/26%/);
  // Same error, fetchedMs aged out → degraded row naming the error, no frozen %,
  // and no reliance on the global stale chip (updatedMs stays fresh on errors).
  const staleError = { ...snap, errors: { zai: "no key" }, zai: { fetchedMs: NOW - 360_001, windows: [win] } };
  resetRotationState();
  assert.equal(renderRows(staleError, { theme, now: NOW })[3], ` ${dim("󰚯")} ${dim("zai")} ${dim("no key")}`);
  assert.equal(renderRows(staleError, { theme, now: NOW }).some((l) => l.includes("21%/26%")), false);
});

test("providerFresh: 6-min ceiling on its own fetchedMs, missing/future/zero is stale", () => {
  const p = (fetchedMs: number) => ({ fetchedMs, windows: [] });
  assert.equal(providerFresh(p(NOW), NOW), true);
  assert.equal(providerFresh(p(NOW - 360_000), NOW), true); // exactly at ceiling
  assert.equal(providerFresh(p(NOW - 360_001), NOW), false); // one ms over
  assert.equal(providerFresh(p(NOW + 1), NOW), false); // future
  assert.equal(providerFresh(p(0), NOW), false);
  assert.equal(providerFresh(p(-1), NOW), false);
  assert.equal(providerFresh({ windows: [] }, NOW), false); // missing
  assert.equal(providerFresh(undefined, NOW), false);
  // Missing fetchedMs with windows present → degraded "no data" row, not %s.
  const noStamp = { ...snap, zai: { windows: [{ label: "5hrs", usagePct: 21, elapsedPct: 26, paceOverSec: -1800, resetMs: NOW + 7_200_000 }] } };
  resetRotationState();
  assert.equal(renderRows(noStamp, { theme, now: NOW })[3], ` ${dim("󰚯")} ${dim("zai")} ${dim("no data")}`);
  // No windows, no error, no stamp → contributes nothing at all.
  resetRotationState();
  const absent = { ...snap, zai: undefined, opencode: undefined, codex: undefined };
  assert.equal(renderRows(absent, { theme, now: NOW }).length, 3);
});

const codexFixture = {
  fetchedMs: NOW,
  windows: [
    { label: "5hrs", usagePct: 25, elapsedPct: 60, paceOverSec: -6300, resetMs: NOW + 7_200_000 },
    { label: "7DAY", usagePct: 0, elapsedPct: 10, paceOverSec: -60480, resetMs: NOW + 544_320_000 },
  ],
  details: { planType: "plus", creditBalance: "12.5", resetCredits: 0 },
};

function codexRows(now: number): string[] {
  // Step the render-driven rotation onto the codex group deterministically:
  // reset anchors zai, then two ≥5 s renders walk zai → GO → codex. Stale
  // rows are also gated on codex's own fetchedMs (6 min max age), independent
  // of the snapshot clock.
  const input = parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, updatedMs: now, codex: codexFixture } }));
  assert.ok(input);
  resetRotationState();
  renderRows(input, { theme, now: now - 10_000 });
  renderRows(input, { theme, now: now - 5_000 });
  return renderRows(input, { theme, now }).filter((line) => line.includes(dim("codex")));
}

test("Codex renders both quota windows without billing details", () => {
  const rows = codexRows(NOW + 10_000);
  assert.deepEqual(rows, [
    windowRow("codex", `${acc("5hrs 25%/60%")}${dim(" (")}${ok("1h 45m under")}${sep}${dim("1h 59m")}${dim(" · 12:00")}${dim(")")}`),
    windowRow("codex", `${acc("7DAY 0%/10%")}${dim(" (")}${ok("16h 48m under")}${sep}${dim("6d 7h")}${dim(" · Wed Nov 25 17:12")}${dim(")")}`),
  ]);
  const input = parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, codex: codexFixture } }));
  assert.ok(input?.codex);
  assert.equal("details" in input.codex, false);
});

test("Codex quota expires against its own timestamp, not the snapshot clock", () => {
  // NOW + 355 s is still fresh (≤ 6 min) AND lands in the codex rotation bucket
  // (offset ≡ +10 s mod 15 s). NOW + 370 s is past the max age AND still in a
  // codex bucket — codex degrades to a reason row instead of rendering stale.
  assert.equal(codexRows(NOW + 355_000).length, 2);
  const expired = codexRows(NOW + 370_001);
  assert.equal(expired.length, 1);
  assert.match(expired[0], /codex.*stale 6m/);
  assert.equal(expired[0].includes("25%/60%"), false);
});

const evening = new Date(2026, 10, 19, 23, 59).getTime();
const morning = new Date(2026, 10, 20, 0, 1).getTime();
const afterIsha = {
  ...snap.deen!,
  computedAtMs: evening,
  prayers: snap.deen!.prayers.map(p => ({ ...p, past: true })),
  nextPrayer: { name: "Fajr", inSec: 15360 },
};

test("a feed refresh across local midnight cannot make yesterday's prayers current", () => {
  const cached = { seq: 1, updatedMs: evening, deen: afterIsha };
  const before = renderRows(cached, { theme, now: evening }).join("\n");
  assert.match(before, /Fajr 04:15 \(4h 16m\)/);
  assert.match(before, /Isha 19:01 ✓/);
  assert.doesNotMatch(before, /prayers stale/);

  const refreshed = { ...cached, seq: 2, updatedMs: morning };
  const stale = renderRows(refreshed, { theme, now: morning }).join("\n");
  assert.match(stale, /Fri 00:01.*20 Nov 2026.*Jakarta/);
  assert.match(stale, /prayers stale/);
  assert.doesNotMatch(stale, /19 Nov|Jumādá|✓|Fajr|04:15|11:51|15:07|17:52|19:01|4h 14m/);
  // Both snapshots share `deen`. Hiding stale prayers must not mutate the cached evening data.
  assert.equal(renderRows(cached, { theme, now: evening }).join("\n"), before);

  const deen = {
    ...afterIsha, computedAtMs: morning, gregorian: "20 Nov 2026", hijri: "2 Jumādá al-ūlá 1448",
    prayers: afterIsha.prayers.map(p => ({ ...p, past: false })),
    nextPrayer: { name: "Fajr", inSec: 15240 },
  };
  const recovered = renderRows({ ...refreshed, deen }, { theme, now: morning }).join("\n");
  assert.match(recovered, /2 Jumādá al-ūlá 1448 \(20 Nov 2026\)/);
  assert.match(recovered, /Fajr 04:15 \(4h 14m\)/);
  assert.doesNotMatch(recovered, /prayers stale|✓/);
});

test("same-day computation beats a wrong stored date; fetch failure labels last-good prayers", () => {
  const current = { seq: 1, updatedMs: evening, deen: { ...afterIsha, gregorian: "18 Nov 2026" } };
  const normal = renderRows(current, { theme, now: evening });
  assert.match(normal[0], /1 Jumādá al-ūlá 1448 \(19 Nov 2026\)/);
  assert.doesNotMatch(normal[0], /prayers stale|18 Nov/);
  const failed = renderRows({ ...current, errors: { deen: "timeout" } }, { theme, now: evening });
  assert.match(failed.join("\n"), /prayers stale/);
  assert.match(failed.join("\n"), /Isha 19:01 ✓/);
});

test("legacy deen uses stored day before publication time; undated records stay stale under a fresh snapshot", () => {
  const legacy = { ...afterIsha, computedAtMs: undefined };
  for (const [deen, updatedMs] of [
    [legacy, morning],
    [{ ...legacy, gregorian: undefined }, morning],
    [{ ...afterIsha, computedAtMs: new Date(2026, 10, 21).getTime() }, morning],
  ] as const) {
    const out = renderRows({ seq: 1, updatedMs, deen }, { theme, now: morning }).join("\n");
    assert.match(out, /prayers stale/);
    assert.match(out, /20 Nov 2026/);
    assert.doesNotMatch(out, /✓|Fajr|Jumādá/);
  }
  const empty = renderRows({ seq: 1, updatedMs: morning }, { theme, now: morning });
  assert.match(empty[0], /Fri 00:01/);
  assert.doesNotMatch(empty.join("\n"), /prayers stale|✓/);
});

test("legacy deen with a same-day stored date renders current without a stale marker", () => {
  // A record that predates computedAtMs but whose stored gregorian matches the
  // local day of `now` must render un-staled: the stored day is its freshness
  // authority. The countdown elapses from the whole-snapshot updatedMs, which
  // is the fallback base for older snapshots.
  const legacyToday = { ...afterIsha, computedAtMs: undefined, gregorian: "20 Nov 2026" };
  const out = renderRows(
    { seq: 1, updatedMs: morning - 60_000, deen: legacyToday },
    { theme, now: morning },
  ).join("\n");
  assert.match(out, /1 Jumādá al-ūlá 1448 \(20 Nov 2026\)/);
  assert.match(out, /Fajr 04:15 \(4h 15m\)/);
  assert.match(out, /Isha 19:01 ✓/);
  assert.doesNotMatch(out, /prayers stale/);
});

test("the imminent prayer counts down its final seconds from computation, not publication", () => {
  const computedAtMs = new Date(2026, 10, 20, 4, 14, 1).getTime();
  const deen = {
    computedAtMs, prayers: [{ name: "Fajr", time: "04:15", past: false }],
    nextPrayer: { name: "Fajr", inSec: 59 },
  };
  for (const [elapsed, remaining] of [[0, "59s"], [58000, "1s"]] as const) {
    const now = computedAtMs + elapsed;
    const rows = renderRows({ seq: 1, updatedMs: now, deen }, { theme, now });
    assert.ok(rows[1].includes(warn(`Fajr 04:15 (${remaining})`)));
    assert.doesNotMatch(rows[1], /✓/);
  }
});

test("escalation band: next prayer inside escalateMinutes tints warning", () => {
  const soon = {
    ...snap,
    deen: { ...snap.deen!, nextPrayer: { name: "Asr", inSec: 900 } },
  };
  const lines = renderRows(soon, { theme, now: NOW });
  // inSec 900 computed at computedAtMs (09:58:00) → at NOW (10:00:00) 120 s elapsed → 13m left.
  assert.equal(lines[1], ` ${dim("󰣎")} ${[dim("Fajr 04:15 ✓"), dim("Dhuhr 11:51 ✓"), warn("Asr 15:07 (13m)"), txt("Maghrib 17:52"), txt("Isha 19:01")].join(sep)}`);
  // Out of the band → success (covered by the full case at 5h 07m); custom band width honored.
  const wide = renderRows(soon, { theme, now: NOW, escalateMinutes: 10 });
  assert.match(wide[1], /\x1b\[38;2;126;231;135mAsr 15:07 \(13m\)/);
});

test("parseSnapshot: config.escalateMinutes accepts finite positive numbers only", () => {
  const raw = JSON.parse(readFileSync(FIXTURE_PATH, "utf8"));
  raw["asl/snapshot"].config = { escalateMinutes: 12 };
  assert.equal(parseSnapshot(JSON.stringify(raw))?.config?.escalateMinutes, 12);
  raw["asl/snapshot"].config = { escalateMinutes: "x" };
  assert.equal(parseSnapshot(JSON.stringify(raw))?.config?.escalateMinutes, undefined);
  raw["asl/snapshot"].config = { escalateMinutes: -5 };
  assert.equal(parseSnapshot(JSON.stringify(raw))?.config?.escalateMinutes, undefined);
  raw["asl/snapshot"].config = "garbage";
  assert.equal(parseSnapshot(JSON.stringify(raw))?.config, undefined);
});

test("escalation band: snapshot config narrows the band without env override", () => {
  const soon = {
    ...snap,
    deen: { ...snap.deen!, nextPrayer: { name: "Asr", inSec: 900 } },
  };
  const withConfig = Object.assign({}, soon, { config: { escalateMinutes: 12 } });
  // 13m left: outside a 12m band → success; inside the 30m default → warning.
  assert.match(renderRows(withConfig, { theme, now: NOW })[1], /\x1b\[38;2;126;231;135mAsr 15:07 \(13m\)/);
  assert.match(renderRows(soon, { theme, now: NOW })[1], /\x1b\[38;2;223;164;70mAsr 15:07 \(13m\)/);
  // Snapshot config also wins over an explicit caller override.
  assert.match(renderRows(withConfig, { theme, now: NOW, escalateMinutes: 60 })[1], /\x1b\[38;2;126;231;135mAsr 15:07 \(13m\)/);
});

test("parseSnapshot: byRepo keeps valid money windows, skips invalid ones", () => {
  const raw = JSON.parse(readFileSync(FIXTURE_PATH, "utf8"));
  raw["asl/snapshot"].money.byRepo = {
    "agent-statusline": { usd: 6.78587754, tokens: 63823195 },
    "other-repo": { usd: 12.5 },
    "bad-usd": { usd: "x", tokens: 10 },
    "null-window": null,
    "string-window": "junk",
  };
  const parsed = parseSnapshot(JSON.stringify(raw));
  assert.ok(parsed);
  assert.deepEqual(parsed.money?.byRepo, {
    "agent-statusline": { usd: 6.78587754, tokens: 63823195 },
    "other-repo": { usd: 12.5 },
  });
  // Every pre-existing money field survives the byRepo parse unchanged.
  assert.deepEqual(parsed.money?.repo, { usd: 68.36, tokens: 1300000000 });
  assert.equal(parsed.money?.repoName, "agent-statusline");
  assert.deepEqual(parsed.money?.day, { usd: 26.5, tokens: 4000000 });
  assert.deepEqual(parsed.money?.d7, { usd: 315.27, tokens: 4000000000 });
  assert.deepEqual(parsed.money?.d30, { usd: 492.88, tokens: 11300000000 });
});

const scopedMoney = {
  ...snap.money!,
  byRepo: { "agent-statusline": { usd: 6.78587754, tokens: 63823195 } },
};
const EXPECTED_SCOPED = ` ${dim("󰄬")} ${[
  `${dim("REPO")} ${ok("$6.79")} ${dim("(63.8M)")}`,
  `${dim("DAY")} ${ok("$26.50")} ${dim("(4.0M)")}`,
  `${dim("7DAY")} ${ok("$315.27")} ${dim("(4.0B)")}`,
  `${dim("30DAY")} ${ok("$492.88")} ${dim("(11.3B)")}`,
].join(sep)}`;

test("renderRows: matching repo renders that bucket's $/tokens", () => {
  const scoped = { ...snap, money: scopedMoney };
  assert.equal(renderRows(scoped, { theme, now: NOW, repo: "agent-statusline" })[2], EXPECTED_SCOPED);
});

test("renderRows: unknown/missing repo falls back to the global REPO window", () => {
  const scoped = { ...snap, money: scopedMoney };
  assert.equal(renderRows(scoped, { theme, now: NOW, repo: "not-a-known-repo" })[2], EXPECTED_FULL[2]);
  assert.equal(renderRows(scoped, { theme, now: NOW })[2], EXPECTED_FULL[2]);
  assert.equal(renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, repo: "agent-statusline" })[2], EXPECTED_FULL[2]);
  // A bucket with a non-finite usd is not a valid window → global wins.
  const invalid = { ...scoped, money: { ...scopedMoney, byRepo: { "agent-statusline": { usd: Number.NaN } } } };
  assert.equal(renderRows(invalid, { theme, now: NOW, repo: "agent-statusline" })[2], EXPECTED_FULL[2]);
});

function moneyRows(asOfMs: unknown, dayEndsMs: unknown, updatedMs: number): (now: number) => string | undefined {
  const snapshot = parseSnapshot(JSON.stringify({
    "asl/snapshot": {
      seq: 42,
      updatedMs,
      money: {
        asOfMs, dayEndsMs,
        byRepo: { "current-repo": { usd: 6.79, tokens: 63_800_000 } },
        repo: { usd: 15 },
        day: { usd: 0, tokens: 912_500_000 },
        d7: { usd: 0, tokens: 0 },
        d30: { usd: 15 },
      },
    },
  }));
  assert.ok(snapshot);
  return (now) => renderRows(snapshot, { theme: { fg: (_, s) => s }, now, repo: "current-repo" })[1];
}

const LOCAL_MIDNIGHT = Date.parse("2026-12-22T00:00:00+05:30");
const FOLLOWING_HOUR = Date.parse("2026-12-21T19:00:00Z");
const NEXT_LOCAL_MIDNIGHT = LOCAL_MIDNIGHT + 86_400_000;
const MONEY_CURRENT = " 󰄬 REPO $6.79 (63.8M) · DAY $0.00 (912.5M) · 7DAY $0.00 (0) · 30DAY $15.00";

test("money: last night's 912.5M cannot render as today's total despite a fresh global publish", () => {
  const prior = Date.parse("2026-12-21T19:21:00+05:30");
  assert.equal(moneyRows(prior, LOCAL_MIDNIGHT, LOCAL_MIDNIGHT)(LOCAL_MIDNIGHT), " 󰄬 money stale 279m");
});

test("money: fractional-hour midnight expires only DAY, at the exact millisecond", () => {
  const rowAt = moneyRows(LOCAL_MIDNIGHT - 10, LOCAL_MIDNIGHT, LOCAL_MIDNIGHT - 10);
  assert.equal(rowAt(LOCAL_MIDNIGHT - 1), MONEY_CURRENT);
  assert.equal(rowAt(LOCAL_MIDNIGHT),
    " 󰄬 REPO $6.79 (63.8M) · DAY updating · 7DAY $0.00 (0) · 30DAY $15.00");
});

test("money: UTC-hour change expires only 7DAY/30DAY, at the exact millisecond", () => {
  const rowAt = moneyRows(FOLLOWING_HOUR - 1, NEXT_LOCAL_MIDNIGHT, FOLLOWING_HOUR - 1);
  assert.equal(rowAt(FOLLOWING_HOUR - 1), MONEY_CURRENT);
  assert.equal(rowAt(FOLLOWING_HOUR),
    " 󰄬 REPO $6.79 (63.8M) · DAY $0.00 (912.5M) · 7DAY updating · 30DAY updating");
});

test("money: exact 15m limit is usable, then even same-hour windows become stale", () => {
  const asOf = FOLLOWING_HOUR + 1;
  const rowAt = moneyRows(asOf, NEXT_LOCAL_MIDNIGHT, asOf + 900_000);
  assert.equal(rowAt(asOf + 900_000), MONEY_CURRENT);
  assert.equal(rowAt(asOf + 900_001), " 󰄬 money stale 15m");
});

test("money: legacy, malformed, impossible, and future scan stamps do not render as current", () => {
  const now = LOCAL_MIDNIGHT;
  assert.equal(moneyRows(undefined, undefined, now)(now), " 󰄬 money updating");
  assert.equal(moneyRows(String(now), NEXT_LOCAL_MIDNIGHT, now)(now), " 󰄬 money updating");
  assert.equal(moneyRows(now, now, now)(now), " 󰄬 money updating");
  assert.equal(moneyRows(now + 1, NEXT_LOCAL_MIDNIGHT, now)(now), " 󰄬 money updating");
});

test("money: a recorded scan error renders even before any ledger arrives", () => {
  const theme: SlTheme = { fg: (_, s) => s };
  const env = { theme, now: NOW };
  const empty = { seq: 1, updatedMs: NOW };
  assert.equal(renderRows(empty, env).length, 1);
  assert.equal(renderRows({ ...empty, errors: { money: "scan failed" } }, env)[1], " 󰄬 money scan failed");
  assert.equal(renderRows({ ...empty, money: snap.money, errors: { money: "scan failed" } }, env)[1], " 󰄬 money scan failed");
});

test("renderRows: no repo passed preserves today's exact full output", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.deepEqual(lines, EXPECTED_FULL);
});

test("pin drift: stamp at pins → NO warning row", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.equal(lines.some((l) => l.includes("pins drift")), false);
});

test("pin drift: omp mismatch → warning row with both versions, after versions line", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.8.4", asl: "0.1.0", tern: "1.0.7" } });
  const drift = lines.filter((l) => l.includes("pins drift"));
  assert.equal(drift.length, 1);
  assert.equal(drift[0], ` ${warn("⚠ pins drift: omp 19.8.4 ≠ 19.9.1 — VERSIONS.md §4")}`);
  assert.equal(lines[lines.indexOf(drift[0]) - 1], lines[lines.length - 2]); // adjacent after versions
  assert.equal(lines[lines.length - 1], drift[0]);
});

test("pin drift: tern mismatch only → row carries the tern leg only", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "0.9.60" } });
  const drift = lines.filter((l) => l.includes("pins drift"));
  assert.equal(drift.length, 1);
  assert.equal(drift[0], ` ${warn("⚠ pins drift: tern 0.9.60 ≠ 1.0.7 — VERSIONS.md §4")}`);
});

test("pin drift: tern unknown + omp at pin → no drift claim, no row", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: null } });
  assert.equal(lines.some((l) => l.includes("pins drift")), false);
});

// Drift-row visibility window (index.ts stamps an anchor at every bind and
// closes it 60 s after session open; the gate lands here as driftVisible).
test("pin drift window: drift + fresh session → row present (driftVisible defaults true)", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.8.0", asl: "0.1.0", tern: "1.0.7" } });
  assert.equal(lines.filter((l) => l.includes("pins drift")).length, 1);
});

test("pin drift window: drift + window closed (>60s) → row absent", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.8.0", asl: "0.1.0", tern: "1.0.7" }, driftVisible: false });
  assert.equal(lines.some((l) => l.includes("pins drift")), false);
});

test("pin drift window: no drift → never present regardless of window state", () => {
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" }, driftVisible: false });
  assert.equal(lines.some((l) => l.includes("pins drift")), false);
  assert.deepEqual(lines, EXPECTED_FULL);
});

test("accent wraps glyphs + labels only; values keep semantic tokens", () => {
  const A = (t: string): string => `[A:${t}:A]`;
  const lines = renderRows(snap, { installedAsl: "0.1.0", theme, now: NOW, accent: A, stamp: {} });
  assert.match(lines[0], /^ \[A:󰥔:A\] /);
  assert.match(lines[2], /\[A:REPO:A\] \x1b\[38;2;126;231;135m\$68\.36/);
  assert.match(lines[3], /^ \[A:󰚯:A\] \[A:zai:A\] /);
  // No stamp segments known → version row omitted entirely (no placeholder lie).
  assert.equal(lines.some((l) => l.includes("asl 0.1.0")), false);
});

test("window edges: >100% reads 100%+, zero pace reads `0m under`, heat bands", () => {
  const over = { ...snap, zai: { fetchedMs: NOW, windows: [{ label: "7DAY", usagePct: 105, elapsedPct: 45, paceOverSec: 0, resetMs: NOW + 60_000 }] }, opencode: undefined };
  const lines = renderRows(over, { theme, now: NOW });
  assert.match(lines[3], /\x1b\[38;2;222;88;92m7DAY 100%\+\/45%/);
  assert.match(lines[3], /\x1b\[38;2;126;231;135m0m under/);
  assert.equal(heat(69), "accent");
  assert.equal(heat(70), "warning");
  assert.equal(heat(89), "warning");
  assert.equal(heat(90), "error");
  assert.deepEqual(paceFromOverSec(90 * 60), { text: "1h 30m over", token: "warning" });
  assert.deepEqual(paceFromOverSec(-90 * 60), { text: "1h 30m under", token: "success" });
  assert.deepEqual(paceFromOverSec(0), { text: "0m under", token: "success" });
  assert.deepEqual(paceFromOverSec(3 * 86400 + 7200), { text: "3d 2h over", token: "warning" });
});

test("currentRepoName: session cwd wins over the process fallback", () => {
  const session = { sessionManager: { getCwd: () => "/Users/rector/local-dev/getpipher/agent-statusline" } };
  assert.equal(currentRepoName(session, "/Users/rector/local-dev/rextorsec"), "agent-statusline");
  assert.equal(currentRepoName(null, "/Users/rector/local-dev/rextorsec"), "rextorsec");
  assert.equal(currentRepoName({ sessionManager: {} }, "/Users/rector/local-dev/rextorsec"), "rextorsec");
});

test("accent port: golden vectors pin the oh-my-pi/catppuccin drift guard", () => {
  // Pinned against dark-catppuccin inputs (same vectors as omp-statusline
  // test/accent.test.ts). accent.ts is a verbatim port — if these fail, either
  // the port drifted or upstream tuned the algorithm → re-verify and re-pin.
  const INPUTS = {
    accentHex: "#fab387",
    colorHexes: ["#f5e0dc", "#f5c2e7", "#cba6f7", "#f38ba8", "#fab387", "#f9e2af", "#a6e3a1", "#94e2d5", "#89dceb", "#74c7ec", "#89b4fa", "#b4befe", "#cdd6f4"],
  };
  assert.equal(getSessionAccentHex("omp-statusline", INPUTS), "#5eddf5");
  assert.equal(getSessionAccentHex("gmtrade-hunt", INPUTS), "#6bda2b");
  assert.equal(getSessionAccentHex("getlumos", INPUTS), "#95cef2");
  assert.equal(getSessionAccentHex("omp-statusline", INPUTS), getSessionAccentHex("omp-statusline", { ...INPUTS }));
  assert.equal(nameToHash("a"), 177604); // 5381<<5 +5381 ^ 97, 32-bit
});

test("snapshotPath ladder: TERN_CONFIG_DIR → darwin → linux XDG → win32", () => {
  const K = "plugin-data/agent-statusline/kv.json";
  assert.equal(snapshotPath({ TERN_CONFIG_DIR: "/cfg" }, "darwin", "/h"), `/cfg/${K}`);
  assert.equal(snapshotPath({}, "darwin", "/h"), `/h/Library/Application Support/Tern/${K}`);
  assert.equal(snapshotPath({ XDG_STATE_HOME: "/s" }, "linux", "/h"), `/s/tern/${K}`);
  assert.equal(snapshotPath({}, "linux", "/h"), `/h/.local/state/tern/${K}`);
  assert.equal(snapshotPath({ LOCALAPPDATA: "/l" }, "win32", "/h"), `/l/Tern/${K}`);
  assert.equal(snapshotPath({}, "win32", "/h"), `/h/AppData/Local/Tern/${K}`);
  assert.equal(snapshotPath({}, "freebsd", "/h"), `/h/.local/state/tern/${K}`);
  // Defaults read the real process env.
  const real = snapshotPath();
  assert.equal(typeof real, "string");
  assert.match(real, /plugin-data\/agent-statusline\/kv\.json$/);
});

test("configPath shares the snapshot ladder, kv.json → config.json", () => {
  const C = "plugin-data/agent-statusline/config.json";
  assert.equal(configPath({ TERN_CONFIG_DIR: "/cfg" }, "darwin", "/h"), `/cfg/${C}`);
  assert.equal(configPath({}, "darwin", "/h"), `/h/Library/Application Support/Tern/${C}`);
  assert.equal(configPath({ XDG_STATE_HOME: "/s" }, "linux", "/h"), `/s/tern/${C}`);
  assert.equal(configPath({}, "win32", "/h"), `/h/AppData/Local/Tern/${C}`);
});

test("parseRotateConfig: absent/garbled → all on; rot* keys parse to the rotate shape", () => {
  assert.deepEqual(parseRotateConfig(null), {});
  assert.deepEqual(parseRotateConfig("{not json"), {});
  assert.deepEqual(parseRotateConfig("[]"), {});
  assert.deepEqual(parseRotateConfig("{}"), {});
  assert.deepEqual(parseRotateConfig(JSON.stringify({ rotZai: false })), { zai: false });
  assert.deepEqual(parseRotateConfig(JSON.stringify({ rotOpen: "off", rotCodex: false })), { opencode: "off", codex: false });
  // Unknown keys ignored; truthy forms carried through (rotateOn decides).
  assert.deepEqual(parseRotateConfig(JSON.stringify({ rotZai: true, junk: 1 })), { zai: true });
});

test("reader: config.json mtime poll feeds rotate() into renders", () => {
  const dir = mkdtempSync(join(tmpdir(), "asl-cfg-"));
  const kv = join(dir, "kv.json");
  const cfg = join(dir, "config.json");
  const reader = createSnapshotReader({ path: kv, configPath: cfg });
  reader.poll();
  assert.deepEqual(reader.rotate(), {}); // absent config → all on
  writeFileSync(kv, readFileSync(FIXTURE_PATH, "utf8"));
  writeFileSync(cfg, JSON.stringify({ rotZai: false }));
  reader.poll();
  assert.deepEqual(reader.rotate(), { zai: false });
  const lines = renderRows(reader.current()!, { theme, now: NOW, rotate: reader.rotate() });
  assert.equal(lines.some((l) => l.includes(dim("zai"))), false);
  // Garbled rewrite → fail-soft back to all-on (absent semantics), not a throw.
  writeFileSync(cfg, "{not json");
  reader.poll();
  assert.deepEqual(reader.rotate(), {});
  // Config deleted → all-on again.
  unlinkSync(cfg);
  reader.poll();
  assert.deepEqual(reader.rotate(), {});
  rmSync(dir, { recursive: true, force: true });
});

const stencilFixture = {
  fetchedMs: NOW,
  windows: [
    { label: "5hrs", usagePct: 25, elapsedPct: 60, paceOverSec: -6300, resetMs: NOW + 7_200_000 },
    { label: "7DAY", usagePct: 0, elapsedPct: 10, paceOverSec: -60480, resetMs: NOW + 544_320_000 },
  ],
};

test("stencil renders both quota windows when fresh", () => {
  const input = parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, updatedMs: NOW, stencil: stencilFixture } }));
  assert.ok(input?.stencil);
  resetRotationState();
  renderRows(input, { theme, now: NOW - 10_000 });
  renderRows(input, { theme, now: NOW - 5_000 });
  const rows = renderRows(input, { theme, now: NOW }).filter((line) => line.includes("stencil"));
  assert.equal(rows.length, 2);
  assert.match(rows[0], /5hrs 25%\/60%/);
  assert.match(rows[1], /7DAY 0%\/10%/);
});

test("stencil rounds fractional percents to whole percents", () => {
  const frac = { fetchedMs: NOW, windows: [{ label: "5hrs", usagePct: 3.86, elapsedPct: 0.4, paceOverSec: 540, resetMs: NOW + 7_200_000 }] };
  const input = parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, updatedMs: NOW, stencil: frac } }));
  assert.ok(input?.stencil);
  resetRotationState();
  renderRows(input, { theme, now: NOW - 10_000 });
  renderRows(input, { theme, now: NOW - 5_000 });
  const rows = renderRows(input, { theme, now: NOW }).filter((line) => line.includes("stencil"));
  assert.equal(rows.length, 1);
  assert.match(rows[0], /5hrs 4%\/0%/);
  assert.doesNotMatch(rows[0], /3\.86|0\.4%/);
});

test("stencil degrades when errored and disappears when rotStencil is off", () => {
  const errInput = parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, stencil: stencilFixture, errors: { stencil: "stencil no key" } } }));
  assert.ok(errInput);
  assert.equal(errInput.errors?.stencil, "stencil no key");
  const line = degradedLine(theme, "stencil", errInput.stencil, errInput.errors?.stencil, NOW, null);
  assert.match(line, /stencil/);
  assert.match(line, /stencil no key/);
  const off = parseRotateConfig(JSON.stringify({ rotStencil: false }));
  assert.equal(off.stencil, false);
  resetRotationState();
  const lines = renderRows(errInput, { theme, now: NOW + 10_000, rotate: off });
  assert.equal(lines.some((l) => l.includes("stencil")), false);
});

const mkQuotaSnap = (quota: unknown, extra: Record<string, unknown> = {}) =>
  parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, ...extra, quota } }))!;
const quotaGroups = [
  { provider: "xai-oauth", handle: "h1", name: "xai", availability: "fresh", fetchedAt: NOW, limits: [
    { id: "xai-oauth:credits:1w", label: "credits", status: "ok", usagePct: 42, durationMs: 604_800_000, resetMs: NOW + 3_600_000, usd: 1.25, tokens: 100_000 },
    { id: "xai-oauth:product:grokbuild:1w", label: "build", status: "ok", usagePct: 10, durationMs: 604_800_000, resetMs: NOW + 3_600_000 },
    { id: "xai-oauth:product:grokchat:1w", label: "chat", status: "limited", usagePct: 20, durationMs: 604_800_000, resetMs: NOW + 3_600_000 },
  ]},
  { provider: "zai", handle: "hz", name: "zai", availability: "fresh", fetchedAt: NOW, limits: [
    { id: "zai:credits:5h", label: "5hrs", status: "ok", usagePct: 16, durationMs: 18_000_000, resetMs: NOW + 13_320_000 },
  ]},
];

test("mirror: xai three rows, spend only on credits, rotation timing 4999/5000/30000", () => {
  resetRotationState();
  const snapQ = mkQuotaSnap({ revision: 2, state: "ok", groups: quotaGroups });
  const at = (t: number) => renderRows(snapQ, { theme, now: t }).join("\n");
  const first = at(NOW);
  assert.match(first, /credits 42%/); assert.match(first, /\$1\.25/); assert.match(first, /100\.0K/);
  assert.match(first, /build 10%/); assert.doesNotMatch(first.split("\n").find((l) => l.includes("build"))!, /\$/);
  assert.match(first, /chat 20%/);
  assert.doesNotMatch(at(NOW + 4999), /zai/);
  assert.match(at(NOW + 5000), /5hrs 16%/);
  assert.doesNotMatch(at(NOW + 5000), /credits/);
  // unchanged snapshot tick at 30s advances again, not locked
  assert.match(at(NOW + 30_000), /credits 42%/);
  // repeated same-now renders preserve cursor (no advance)
  resetRotationState();
  assert.match(at(NOW), /credits 42%/);
  assert.match(at(NOW), /credits 42%/);
  assert.match(at(NOW), /credits 42%/);
  // spend hidden when interval bound missing, even with usd present
  const noInterval = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "xai-oauth", handle: "h", name: "xai", availability: "fresh", fetchedAt: NOW, limits: [{ id: "c", label: "credits", status: "ok", usagePct: 42, usd: 1.25, tokens: 100_000 }] }] });
  resetRotationState();
  assert.doesNotMatch(renderRows(noInterval, { theme, now: NOW }).join("\n"), /\$1\.25/);
});

test("mirror: reset-only limit shows countdown/local time, no fabricated usage/pace/spend; expired hidden", () => {
  resetRotationState();
  const snapQ = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "new", handle: "a".repeat(64), name: "new", availability: "fresh", fetchedAt: NOW,
    limits: [{ id: "r", label: "daily", status: "ok", resetMs: NOW + 3_600_000 }, { id: "old", label: "old", status: "ok", resetMs: NOW - 1 }] }] });
  const out = renderRows(snapQ, { theme, now: NOW }).join("\n");
  const daily = out.split("\n").find((l) => l.includes("daily"))!;
  assert.match(daily, /1h 0m/); assert.doesNotMatch(daily, /NaN|0%|\$|under|over/);
  assert.doesNotMatch(out, /\bold\b/);
});

const monthReset = Date.parse("2026-02-28T20:37:51.456Z");
function goMonthRow({
  provider = "opencode-go", resetMs = monthReset, now = resetMs - 14 * 86_400_000, ...limit
}: {
  provider?: string; resetMs?: number; now?: number; id?: string; usagePct?: number; durationMs?: number;
} = {}, rowTheme: SlTheme = { fg: (_, text) => text }): string {
  const snapshot: AslSnapshot = {
    seq: 1, updatedMs: now,
    quota: { revision: 2, state: "ok", groups: [{
      provider, handle: "h1", name: "GO", availability: "fresh", fetchedAt: now,
      limits: [{ id: "monthly", label: "MONTH", status: "ok", usagePct: 25, resetMs, usd: 1.25, tokens: 100_000, ...limit }],
    }] },
  };
  resetRotationState();
  return renderRows(snapshot, { theme: rowTheme, now }).find((line) => line.includes("MONTH")) ?? "";
}

test("mirror: GO MONTH marks only estimated elapsed and pace, never unlocks spend", () => {
  const row = goMonthRow();
  assert.equal(goMonthRow({ durationMs: undefined }), row);
  assert.match(row, /\bGO\b/);
  assert.match(row, /MONTH 25%\/~55%/);
  assert.match(row, /~9d 6h under/);
  assert.match(row, / · 14d 0h · /);
  assert.doesNotMatch(row, /\$|100\.0K/);
});

test("mirror: estimated over-pace stays neutral; only actual usage drives heat", () => {
  const row = goMonthRow({ id: "opencode-go:monthly", usagePct: 55 }, theme);
  assert.ok(row.includes(acc("MONTH 55%") + dim("/~55%")));
  assert.ok(row.includes(dim("~1h 12m over")));
  assert.doesNotMatch(row, /\$|100\.0K/);
  const row70 = goMonthRow({ usagePct: 70 }, theme);
  assert.ok(row70.includes(warn("MONTH 70%") + dim("/~55%")));
  assert.ok(row70.includes(dim("~4d 16h over")));
});

test("mirror: GO MONTH clamps the previous UTC date across short months and year rollover", () => {
  for (const [date, elapsed, pace] of [
    ["2026-03-30", "~53%", "~8d 12h under"],
    ["2024-03-29", "~52%", "~7d 18h under"],
    ["2026-01-14", "~55%", "~9d 6h under"],
  ] as const) {
    const row = goMonthRow({ resetMs: Date.parse(`${date}T20:37:51.456Z`) });
    assert.ok(row.includes(`MONTH 25%/${elapsed}`), row);
    assert.ok(row.includes(pace), row);
    assert.match(row, / · 14d 0h · /);
  }
});

test("mirror: estimates require GO monthly identity, usage and an active interval", () => {
  const start = Date.parse("2026-01-28T20:37:51.456Z");
  assert.equal(goMonthRow({ now: monthReset }), "");
  for (const options of [
    { provider: "zai" }, { id: "other" }, { now: start - 1 },
    { durationMs: 0 }, { durationMs: 7 * 86_400_000 },
  ]) {
    const row = goMonthRow(options);
    assert.match(row, /MONTH 25%/);
    assert.doesNotMatch(row, /~|\/|over|under|\$|100\.0K/);
  }
  const resetOnly = goMonthRow({ usagePct: undefined });
  assert.match(resetOnly, /14d 0h/);
  assert.doesNotMatch(resetOnly, /~|%|over|under|\$|100\.0K/);
  assert.match(goMonthRow({ now: start }), /MONTH 25%\/~0%/);
});

test("mirror: GO MONTH uses the supplied 28- or 31-day duration for elapsed and pace", () => {
  const february = goMonthRow({ durationMs: 28 * 86_400_000 });
  assert.match(february, /MONTH 25%\/50%/);
  assert.match(february, /\b7d 0h under\b/);
  const longer = goMonthRow({ durationMs: 31 * 86_400_000 });
  assert.match(longer, /MONTH 25%\/55%/);
  assert.match(longer, /\b9d 6h under\b/);
  for (const row of [february, longer]) {
    assert.match(row, /\bGO\b/);
    assert.match(row, / · 14d 0h · /);
    assert.doesNotMatch(row, /~/);
    assert.match(row, /\$1\.25.*100\.0K/);
  }
  const exact = goMonthRow({ durationMs: 31 * 86_400_000, usagePct: 55 }, theme);
  assert.ok(exact.includes(warn("1h 12m over")));
});

function stencilQuotaRow(limit: Record<string, unknown>): string {
  const snapshot = mkQuotaSnap({ revision: 2, state: "ok", groups: [{
    provider: "stencil", handle: "h1", name: "stencil", availability: "fresh", fetchedAt: NOW,
    limits: [{ id: "stencil:30d", label: "omp pass media", status: "ok", usagePct: 34, durationMs: 2_592_000_000, resetMs: NOW + 2_592_000_000, ...limit }],
  }] });
  resetRotationState();
  return renderRows(snapshot, { theme: { fg: (_: string, text: string) => text }, now: NOW })
    .find((line) => line.includes("34%")) ?? "";
}

test("mirror: stencil:30d renders usage-only — no elapsed suffix or pace, spend kept", () => {
  const row = stencilQuotaRow({ usd: 0, tokens: 962_000 });
  assert.match(row, /omp pass media 34%/);
  assert.match(row, /30d 0h/); // reset countdown stays
  assert.match(row, /\$0\.00.*962\.0K/); // spend gates on the real interval, not elapsed
  assert.doesNotMatch(row, /\/\d+%/);
  assert.doesNotMatch(row, /under|over/);
});

test("mirror: anchored stencil:7d still renders elapsed and pace", () => {
  const row = stencilQuotaRow({ id: "stencil:7d", label: "omp pass", durationMs: 604_800_000, resetMs: NOW + 2 * 86_400_000 });
  // elapsed = (now − (reset − duration)) / duration = 5d / 7d → 71%
  assert.match(row, /omp pass 34%\/71%/);
  assert.match(row, /under|over/);
});
test("mirror: stale/ambiguous degraded, persisted off and explicit re-enable via rotateSubs", () => {

  const g = [{ provider: "xai-oauth", handle: "h", name: "xai", availability: "ambiguous", fetchedAt: NOW, limits: [] }];
  resetRotationState();
  const out = renderRows(mkQuotaSnap({ revision: 2, state: "ok", groups: g }), { theme, now: NOW }).join("\n");
  assert.doesNotMatch(out, /ambiguous|xai/);
  // degraded is hidden: window rows still render, no `degraded` text.
  const degraded = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "xai-oauth", handle: "h", name: "xai", availability: "degraded", fetchedAt: NOW + 60_000, limits: [{ id: "c", label: "credits", status: "ok", usagePct: 42, durationMs: 604_800_000, resetMs: NOW + 3_600_000 }] }] });
  resetRotationState();
  const dout = renderRows(degraded, { theme, now: NOW }).join("\n");
  assert.match(dout, /credits 42%/); assert.doesNotMatch(dout, /degraded/);
  // fresh group whose limits all expired renders nothing.
  const expired = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "new", handle: "a".repeat(64), name: "new", availability: "fresh", fetchedAt: NOW, limits: [{ id: "o", label: "old", status: "ok", resetMs: NOW - 1 }] }] });
  resetRotationState();
  assert.doesNotMatch(renderRows(expired, { theme, now: NOW }).join("\n"), /\bnew\b|old/);
  // persisted off: rotateSubs beats legacy rot* (legacy absent) -> hidden; re-enable flips.
  const snapQ = mkQuotaSnap({ revision: 2, state: "ok", groups: quotaGroups });
  resetRotationState();
  assert.doesNotMatch(renderRows(snapQ, { theme, now: NOW, rotate: parseRotateConfig(JSON.stringify({ rotateSubs: { "xai-oauth": false } })) }).join("\n"), /credits/);
  resetRotationState();
  const reenabled = parseRotateConfig(JSON.stringify({ rotZai: false, rotateSubs: { zai: true, "xai-oauth": false } }));
  assert.match(renderRows(snapQ, { theme, now: NOW, rotate: reenabled }).join("\n"), /5hrs 16%/);
  // limitSeg displays aliased label, not raw windowLabel
  const wl = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "xai-oauth", handle: "h", name: "xai", availability: "fresh", fetchedAt: NOW, limits: [{ id: "xai-oauth:credits:1w", label: "credits", windowLabel: "Weekly", status: "ok", usagePct: 42 }] }] });
  resetRotationState();
  const wlOut = renderRows(wl, { theme, now: NOW }).join("\n");
  assert.match(wlOut, /credits 42%/); assert.doesNotMatch(wlOut, /Weekly/);
  // ordinal suffix preserved
  const ord = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "zai", handle: "b", name: "zai #2", availability: "fresh", fetchedAt: NOW, limits: [{ id: "zai:credits:5h", label: "5hrs", status: "ok", usagePct: 16 }] }] });
  resetRotationState();
  assert.match(renderRows(ord, { theme, now: NOW }).join("\n"), /zai #2/);
});

test("mirror: zero candidates renders prayer/money only, no legacy fallback on malformed quota", () => {
  resetRotationState();
  const out = renderRows(mkQuotaSnap({ revision: 2, state: "ok", groups: [] }), { theme, now: NOW }).join("\n");
  assert.match(out, /Fajr/); assert.match(out, /\$68\.36/); assert.doesNotMatch(out, /zai|GO/);
  assert.equal(parseSnapshot(JSON.stringify({ "asl/snapshot": { ...snap, quota: { revision: 2, state: "bogus", groups: [] } } })), null);
});

test("mirror: suppressed groups do not occupy rotation slots; degraded-empty renders nothing", () => {
  const suppressed = { provider: "xai-oauth", handle: "h-sup", name: "xai", availability: "ambiguous", fetchedAt: NOW, limits: [{ id: "c", label: "credits", status: "ok", usagePct: 42 }] };
  const visible = { provider: "zai", handle: "hz", name: "zai", availability: "fresh", fetchedAt: NOW, limits: [{ id: "zai:credits:5h", label: "5hrs", status: "ok", usagePct: 16, durationMs: 18_000_000, resetMs: NOW + 13_320_000 }] };
  resetRotationState();
  const out = renderRows(mkQuotaSnap({ revision: 2, state: "ok", groups: [suppressed, visible] }), { theme, now: NOW }).join("\n");
  assert.match(out, /5hrs 16%/); assert.doesNotMatch(out, /credits/);
  const degradedEmpty = mkQuotaSnap({ revision: 2, state: "ok", groups: [{ provider: "xai-oauth", handle: "h", name: "xai", availability: "degraded", fetchedAt: NOW, limits: [] }] });
  resetRotationState();
  assert.doesNotMatch(renderRows(degradedEmpty, { theme, now: NOW }).join("\n"), /degraded/);
});

test("fixture migration: legacy rows, then revision-2 group only (baseline reader shows no quota)", async () => {
  const raw = readFileSync(FIXTURE_PATH, "utf8");
  const parsed = JSON.parse(raw);
  const legacy = parseSnapshot(raw)!;
  const legacyLines = renderRows(legacy, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.deepEqual(legacyLines, EXPECTED_FULL);
  const migrated = structuredClone(parsed);
  delete migrated["asl/snapshot"].zai;
  delete migrated["asl/snapshot"].opencode;
  delete migrated["asl/snapshot"].errors;
  migrated["asl/snapshot"].quota = { revision: 2, state: "ok", groups: [{ provider: "new", handle: "a".repeat(64), name: "new", availability: "fresh", fetchedAt: NOW, limits: [{ id: "one", label: "daily", status: "limited", usagePct: 42, durationMs: 86400000, resetMs: NOW + 3600000 }] }] };
  const migratedJson = JSON.stringify(migrated);
  const newSnap = parseSnapshot(migratedJson)!;
  assert.equal(newSnap.seq, legacy.seq);
  assert.equal(newSnap.updatedMs, legacy.updatedMs);
  assert.deepEqual(newSnap.money, legacy.money);
  assert.deepEqual(newSnap.deen, legacy.deen);
  const newLines = renderRows(newSnap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.match(newLines.join("\n"), /limited/);
  assert.doesNotMatch(newLines.join("\n"), /zai|GO/);
  // Baseline (de53f00) reader/renderer: no quota rows, unrelated rows unchanged.
  // Isolated de53f00 baseline, committed in-repo (test/fixtures/baseline-de53f00/).
  const baseDir = join(dirname(fileURLToPath(import.meta.url)), "fixtures", "baseline-de53f00");
  const baseline = await import(baseDir + "/read.ts");
  const baselineRender = await import(baseDir + "/render.ts");
  const baseSnap = baseline.parseSnapshot(migratedJson)!;
  const baseLines = baselineRender.renderRows(baseSnap, { installedAsl: "0.1.0", theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" }, driftVisible: false });
  assert.doesNotMatch(baseLines.join("\n"), /limited|quota/);
  assert.equal(baseLines[0], legacyLines[0]);
  assert.equal(baseLines[1], legacyLines[1]);
  assert.equal(baseLines[2], legacyLines[2]);
  assert.equal(baseLines.at(-1), legacyLines.at(-1));
});

// Restart hint (#72): the versions row is the process-lifetime stamp — after an
// upgrade the stamp goes stale until restart. versionLine surfaces an
// installed-version hint only when the RUNNING asl version is known; unknown
// legs make no claim (mirrors driftLine).
test("versionLine: stamp.asl stale vs installedAsl → dim restart hint after tern segment", () => {
  const out = versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null, "0.2.42")!;
  assert.match(out, /\(asl 0\.2\.42 installed · restart to update\)/);
  const hint = dim("(asl 0.2.42 installed · restart to update)");
  assert.ok(out.includes(hint), "hint is dim-styled");
  assert.ok(out.includes(dim("1.0.7") + sep + hint), "hint appended after tern segment");
  assert.ok(versionLine(theme, { asl: "0.2.41" }, null, "0.2.42")!.includes(dim("0.2.41") + sep + dim("(asl 0.2.42 installed · restart to update)")));
  assert.match(versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: null }, null, "0.2.42")!, /restart/);
  assert.equal(versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null, ""), versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null));
});

test("versionLine: installedAsl matches stamp.asl → no hint", () => {
  const base = versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null);
  const out = versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null, "0.2.41")!;
  assert.equal(out, base);
  assert.doesNotMatch(out, /restart/);
});

test("versionLine: installedAsl null/undefined → no hint", () => {
  const base = versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null)!;
  assert.equal(versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null, null), base);
  assert.equal(versionLine(theme, { omp: "19.9.1", asl: "0.2.41", tern: "1.0.7" }, null, undefined), base);
});

test("versionLine: stamp.asl unknown + installedAsl set → no hint (unknown leg makes no claim)", () => {
  const out = versionLine(theme, { omp: "19.9.1", asl: null, tern: "1.0.7" }, null, "0.2.42")!;
  assert.doesNotMatch(out, /restart/);
});

// Wiring coverage: renderRows WITHOUT an installedAsl override reads the real
// installed version (fallback → installedAslVersion()), so a stamp whose asl
// leg ≠ installed version renders the hint. Assert against the imported value
// so this stays green regardless of the package version on disk.
test("renderRows: no installedAsl override → hint when stamp.asl differs from installed", (t) => {
  const installed = installedAslVersion();
  if (!installed || installed === "0.1.0") { t.skip("installed version not contrastable with fixture stamp"); return; }
  const lines = renderRows(snap, { theme, now: NOW, stamp: { omp: "19.9.1", asl: "0.1.0", tern: "1.0.7" } });
  assert.match(lines.at(-1)!, new RegExp(`\\(asl ${installed.replaceAll(".", "\\.")} installed · restart to update\\)`));
});
