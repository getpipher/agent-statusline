// test/pins.test.ts — release-blocking sync: packages/omp-renderer/src/pins.ts
// must mirror the VERSIONS.md machine block (omp_pin=/tern_pin=). This test
// runs in release.yml's Tests step before Publish on every path, including
// workflow_dispatch — that is the enforcement point.
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { OMP_PIN, TERN_PIN } from "../src/pins.ts";

function findVersionsMd(): string {
  // Test lives at packages/omp-renderer/test → repo root is ../../../VERSIONS.md.
  // Walk up a few levels as a tolerance, failing with a clear message.
  let dir = dirname(fileURLToPath(import.meta.url));
  for (let i = 0; i < 6; i++) {
    const candidate = join(dir, "VERSIONS.md");
    if (existsSync(candidate) && /^omp_pin=/m.test(readFileSync(candidate, "utf8"))) return candidate;
    dir = resolve(dir, "..");
  }
  assert.fail(
    `VERSIONS.md with ^omp_pin= not found walking up from ${dirname(fileURLToPath(import.meta.url))} ` +
      `(expected repo root at ../../../VERSIONS.md)`,
  );
}

function machinePin(text: string, key: string): string | null {
  const m = new RegExp(`^${key}=(\\S+)`, "m").exec(text);
  return m?.[1] ?? null;
}

test("pins.ts mirrors VERSIONS.md machine block (omp_pin/tern_pin)", () => {
  const path = findVersionsMd();
  const text = readFileSync(path, "utf8");
  assert.equal(machinePin(text, "omp_pin"), OMP_PIN, "omp_pin in VERSIONS.md must equal OMP_PIN in src/pins.ts");
  assert.equal(machinePin(text, "tern_pin"), TERN_PIN, "tern_pin in VERSIONS.md must equal TERN_PIN in src/pins.ts");
});
