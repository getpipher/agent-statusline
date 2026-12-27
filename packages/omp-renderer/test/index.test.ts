// test/index.test.ts — index.ts registration flow: session_start registers
// the widget (belowEditor) and arms exactly one tick timer; omp removes
// widgets on /new, /resume and switchSession, so session_switch must
// re-register through the same renderWidget path (extensions.md) without
// doubling widgets or timers, and must rebind rendering to the new ctx.
// A repeat session_start takes that same idempotent path (bindSession in
// src/index.ts): 19.8.2 emits session_start only at runner init, but
// late-bind replay of the stored session_start makes a bare rebind unsafe.
import { test } from "node:test";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";
import agentStatusline from "../src/index.ts";

// Drift-row seam for THIS file's process: versions.ts caches ternVersion
// process-long, so pin a drifted fake tern stamp before the first
// agentStatusline() call below; render.test.ts uses explicit stamps instead.
process.env.TERM_PROGRAM = "tern";
process.env.TERM_PROGRAM_VERSION = "0.9.99";

type Handler = (event: unknown, ctx: unknown) => void;
type Pi = Parameters<typeof agentStatusline>[0];

interface FakeTimer {
  id: number;
  fn: () => void;
  ms: number;
}

interface FakeCtx {
  setWidgetCalls: { name: string; placement?: string }[];
  factories: ((tui: unknown, theme: never) => { render(): string[] })[];
  timers: FakeTimer[];
  cleared: FakeTimer[];
  active: Set<FakeTimer>;
  ctx: unknown;
}

let nextTimerId = 1;

function makeCtx(sessionName: string, opts: { omitClearTimer?: boolean; throwingClearTimer?: boolean } = {}): FakeCtx {
  const fake: FakeCtx = {
    setWidgetCalls: [],
    factories: [],
    timers: [],
    cleared: [],
    active: new Set(),
    ctx: null,
  };
  fake.ctx = {
    ui: {
      setWidget: (
        name: string,
        factory: (tui: unknown, theme: never) => { render(): string[] },
        options?: { placement?: string },
      ) => {
        fake.setWidgetCalls.push({ name, placement: options?.placement });
        fake.factories.push(factory);
      },
      notify: () => {},
    },
    sessionManager: {
      getSessionName: () => sessionName,
      getCwd: () => "/tmp/widget-repo",
    },
    setInterval: (fn: () => void, ms: number) => {
      const timer: FakeTimer = { id: nextTimerId++, fn, ms };
      fake.timers.push(timer);
      fake.active.add(timer);
      return timer;
    },
    ...(opts.omitClearTimer
      ? {}
      : {
          clearTimer: (handle: unknown) => {
            if (opts.throwingClearTimer) throw new Error("clearTimer boom");
            const timer = handle as FakeTimer;
            fake.cleared.push(timer);
            fake.active.delete(timer);
          },
        }),
  };
  return fake;
}

function makePi(): { pi: Pi; handlers: Map<string, Handler[]> } {
  const handlers = new Map<string, Handler[]>();
  const pi = {
    on: (event: string, handler: Handler) => {
      const list = handlers.get(event) ?? [];
      list.push(handler);
      handlers.set(event, list);
    },
  } as unknown as Pi;
  return { pi, handlers };
}

function fire(handlers: Map<string, Handler[]>, event: string, ctx: unknown): void {
  for (const handler of handlers.get(event) ?? []) handler({}, ctx);
}

const themeStub = { fg: (_token: string, s: string) => s, dark: true } as never;

test("session_switch handler exists and re-registers the widget on the new ctx", () => {
  const { pi, handlers } = makePi();
  agentStatusline(pi);
  assert.ok(handlers.has("session_switch"), "session_switch handler must be registered");

  const first = makeCtx("first-session");
  fire(handlers, "session_start", first.ctx);
  assert.deepStrictEqual(first.setWidgetCalls, [{ name: "asl", placement: "belowEditor" }]);

  const second = makeCtx("second-session");
  fire(handlers, "session_switch", second.ctx);
  assert.deepStrictEqual(second.setWidgetCalls, [{ name: "asl", placement: "belowEditor" }]);
  assert.strictEqual(first.setWidgetCalls.length, 1, "switch must not re-register on the stale ctx");

  // The factory handed to the new session renders through the new ctx's
  // sessionManager (rebound module-level ctx), not the first session's.
  const component = second.factories[0]?.(null, themeStub);
  assert.ok(component, "switch registration must supply a widget factory");
  assert.ok(Array.isArray(component.render()), "widget render must produce rows (possibly zero)");
});

test("session_start then session_switch leaves exactly one timer (old cleared, new armed)", () => {
  const { pi, handlers } = makePi();
  agentStatusline(pi);

  const first = makeCtx("first-session");
  fire(handlers, "session_start", first.ctx);
  assert.strictEqual(first.timers.length, 1);
  assert.strictEqual(first.active.size, 1);

  const second = makeCtx("second-session");
  fire(handlers, "session_switch", second.ctx);
  assert.deepStrictEqual(first.cleared, first.timers, "switch must clear the previous timer handle");
  assert.strictEqual(first.active.size, 0);
  assert.strictEqual(second.timers.length, 1, "switch must arm exactly one timer on the new ctx");
  assert.strictEqual(second.active.size, 1);
  assert.strictEqual(second.timers[0]?.ms, 30_000);

  // The armed tick renders through the CURRENT (new) ctx.
  second.timers[0]?.fn();
  assert.strictEqual(second.setWidgetCalls.length, 2, "tick after switch must render via the new ctx");
  assert.strictEqual(first.setWidgetCalls.length, 1, "tick after switch must not render via the stale ctx");
});

test("repeat session_start re-registers on the new ctx and leaves exactly one timer", () => {
  const { pi, handlers } = makePi();
  agentStatusline(pi);

  const first = makeCtx("first-session");
  fire(handlers, "session_start", first.ctx);
  assert.deepStrictEqual(first.setWidgetCalls, [{ name: "asl", placement: "belowEditor" }]);
  assert.strictEqual(first.timers.length, 1);

  const again = makeCtx("restarted-host");
  fire(handlers, "session_start", again.ctx);

  // Repeat start takes the same idempotent path as session_switch (see
  // bindSession in src/index.ts): widget re-registered on the NEW ctx
  // (same-name setWidget replaces host-side), previous timer cleared via
  // the ctx that created it, exactly one timer armed on the new ctx.
  assert.deepStrictEqual(again.setWidgetCalls, [{ name: "asl", placement: "belowEditor" }]);
  assert.strictEqual(first.setWidgetCalls.length, 1, "repeat start must not re-register on the stale ctx");
  assert.deepStrictEqual(first.cleared, first.timers, "repeat start must clear the previous timer handle");
  assert.strictEqual(first.active.size, 0);
  assert.strictEqual(again.timers.length, 1, "repeat start must arm exactly one timer on the new ctx");
  assert.strictEqual(again.timers[0]?.ms, 30_000);
  assert.strictEqual(first.active.size + again.active.size, 1, "exactly one active timer across ctxs");

  const component = again.factories[0]?.(null, themeStub);
  assert.ok(component, "repeat start registration must supply a widget factory");
  assert.ok(Array.isArray(component.render()), "widget render must produce rows (possibly zero)");

  again.timers[0]?.fn();
  assert.strictEqual(again.setWidgetCalls.length, 2, "tick after repeat start must render via the new ctx");
  assert.strictEqual(first.setWidgetCalls.length, 1, "tick after repeat start must not render via the stale ctx");
});

test("session_switch before any session_start starts exactly once", () => {
  const { pi, handlers } = makePi();
  agentStatusline(pi);

  const only = makeCtx("only-session");
  fire(handlers, "session_switch", only.ctx);
  assert.deepStrictEqual(only.setWidgetCalls, [{ name: "asl", placement: "belowEditor" }]);
  assert.strictEqual(only.timers.length, 1);

  const next = makeCtx("next-session");
  fire(handlers, "session_switch", next.ctx);
  assert.strictEqual(next.setWidgetCalls.length, 1);
  assert.strictEqual(only.cleared.length, 1, "second switch clears the first timer");
  assert.strictEqual(next.timers.length, 1);
});

test("ctx with setInterval but no clearTimer falls back to clearable global timer", () => {
  const realSetInterval = globalThis.setInterval;
  const realClearInterval = globalThis.clearInterval;
  const globalArmed: { unref?: () => void }[] = [];
  const globalCleared: unknown[] = [];
  globalThis.setInterval = ((_fn: () => void, _ms: number) => {
    const handle = { unref: () => {} };
    globalArmed.push(handle);
    return handle;
  }) as unknown as typeof setInterval;
  globalThis.clearInterval = ((handle: unknown) => {
    globalCleared.push(handle);
  }) as unknown as typeof clearInterval;
  try {
    const { pi, handlers } = makePi();
    agentStatusline(pi);
    const partial = makeCtx("partial-ctx", { omitClearTimer: true });
    fire(handlers, "session_start", partial.ctx);
    assert.strictEqual(partial.timers.length, 0, "setInterval without clearTimer must not arm via ctx (unclearable)");
    assert.strictEqual(globalArmed.length, 1, "must fall back to the global timer");

    const second = makeCtx("second-session");
    fire(handlers, "session_switch", second.ctx);
    assert.deepStrictEqual(globalCleared, globalArmed, "rebind must clear the global fallback handle");
    assert.strictEqual(second.timers.length, 1, "rebind arms exactly one timer on the new ctx");
    assert.strictEqual(second.active.size, 1);
  } finally {
    globalThis.setInterval = realSetInterval;
    globalThis.clearInterval = realClearInterval;
  }
});

test("clearTimer throwing during disarm still leaves exactly one active timer on the new ctx", () => {
  const { pi, handlers } = makePi();
  agentStatusline(pi);
  const first = makeCtx("throwing-ctx", { throwingClearTimer: true });
  fire(handlers, "session_start", first.ctx);
  assert.strictEqual(first.active.size, 1);

  const second = makeCtx("second-session");
  fire(handlers, "session_switch", second.ctx); // must not throw
  assert.strictEqual(second.timers.length, 1, "switch arms exactly one timer on the new ctx despite clear throw");
  assert.strictEqual(second.active.size, 1);
});

test("repeat bind polls the snapshot before re-rendering (fresh data without a tick)", () => {
  const dir = mkdtempSync(join(tmpdir(), "asl-poll-test-"));
  const prevEnv = process.env.TERN_CONFIG_DIR;
  process.env.TERN_CONFIG_DIR = dir;
  try {
    const { pi, handlers } = makePi();
    agentStatusline(pi);
    const first = makeCtx("first-session");
    fire(handlers, "session_start", first.ctx);
    const firstComponent = first.factories[0]?.(null, themeStub);
    assert.ok(firstComponent);
    assert.deepStrictEqual(firstComponent.render(), [], "no snapshot file yet → zero rows");

    // Snapshot lands after first paint; no tick fires.
    const pluginData = join(dir, "plugin-data", "agent-statusline");
    mkdirSync(pluginData, { recursive: true });
    writeFileSync(
      join(pluginData, "kv.json"),
      JSON.stringify({ "asl/snapshot": { seq: 7, updatedMs: Date.now() } }),
    );

    const second = makeCtx("second-session");
    fire(handlers, "session_switch", second.ctx);
    const secondComponent = second.factories[0]?.(null, themeStub);
    assert.ok(secondComponent, "switch registration must supply a widget factory");
    assert.ok(
      secondComponent.render().length > 0,
      "repeat bind must reader.poll() before renderWidget so new data shows immediately",
    );
  } finally {
    if (prevEnv === undefined) delete process.env.TERN_CONFIG_DIR;
    else process.env.TERN_CONFIG_DIR = prevEnv;
    rmSync(dir, { recursive: true, force: true });
  }
});

test("drift window: row shows on fresh bind, drops >60s later at a tick, rebind resets", () => {
  const dir = mkdtempSync(join(tmpdir(), "asl-drift-window-test-"));
  const prevEnv = process.env.TERN_CONFIG_DIR;
  process.env.TERN_CONFIG_DIR = dir;
  const realNow = Date.now;
  let t = 1_000_000_000_000;
  Date.now = () => t;
  try {
    const pluginData = join(dir, "plugin-data", "agent-statusline");
    mkdirSync(pluginData, { recursive: true });
    writeFileSync(join(pluginData, "kv.json"), JSON.stringify({ "asl/snapshot": { seq: 1, updatedMs: t } }));
    const { pi, handlers } = makePi();
    agentStatusline(pi);

    const first = makeCtx("first-session");
    fire(handlers, "session_start", first.ctx);
    const c1 = first.factories[0]?.(null, themeStub);
    assert.ok(c1);
    assert.ok(c1.render().some((l) => l.includes("pins drift")), "fresh bind inside the 60s window → drift row present");

    t += 61_000; // window closed
    first.timers[0]?.fn(); // 30s tick re-render
    assert.equal(c1.render().some((l) => l.includes("pins drift")), false, "after the window closes, the next render drops the row");

    const second = makeCtx("second-session");
    fire(handlers, "session_switch", second.ctx); // /new//resume path: anchor re-stamped
    const c2 = second.factories[0]?.(null, themeStub);
    assert.ok(c2);
    assert.ok(c2.render().some((l) => l.includes("pins drift")), "rebind restarts the 60s window → drift row present again");
  } finally {
    Date.now = realNow;
    if (prevEnv === undefined) delete process.env.TERN_CONFIG_DIR;
    else process.env.TERN_CONFIG_DIR = prevEnv;
    rmSync(dir, { recursive: true, force: true });
  }
});

test("widget renders revision 2 quota group through the file reader", () => {
  const dir = mkdtempSync(join(tmpdir(), "asl-quota-test-"));
  const prevEnv = process.env.TERN_CONFIG_DIR;
  process.env.TERN_CONFIG_DIR = dir;
  try {
    const { pi, handlers } = makePi();
    agentStatusline(pi);
    const pluginData = join(dir, "plugin-data", "agent-statusline");
    mkdirSync(pluginData, { recursive: true });
    const now = Date.now();
    writeFileSync(join(pluginData, "kv.json"), JSON.stringify({ "asl/snapshot": {
      seq: 1, updatedMs: now,
      quota: { revision: 2, state: "ok", groups: [{ provider: "new", handle: "a".repeat(64), name: "new", availability: "fresh", fetchedAt: now,
        limits: [{ id: "one", label: "daily", status: "limited" }] }] },
    } }));
    const ctx = makeCtx("quota-session");
    fire(handlers, "session_start", ctx.ctx);
    const component = ctx.factories[0]?.(null, themeStub);
    assert.ok(component);
    const out = component.render().join("\n");
    assert.match(out, /limited/);
    assert.doesNotMatch(out, /zai|GO/);
  } finally {
    if (prevEnv === undefined) delete process.env.TERN_CONFIG_DIR; else process.env.TERN_CONFIG_DIR = prevEnv;
    rmSync(dir, { recursive: true, force: true });
  }
});
