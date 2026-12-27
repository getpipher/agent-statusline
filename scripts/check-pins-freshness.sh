#!/usr/bin/env bash
# check-pins-freshness.sh — fail a release tag whose host pins (OMP_PIN /
# TERN_PIN) are stale relative to origin/main.
#
# Issue #55: the lockstep guard in .github/workflows/release.yml only compares
# version surfaces (package.json / plugin.toml / host.luau), and
# check-pins.sh --no-probe only checks pins-sync *within* one commit. A
# stale-but-self-consistent tag (e.g. v0.2.34 pinned TERN 1.0.4 while main
# was 1.0.5) passes both and would publish a stale pin. This check compares
# the tagged checkout's pins against origin/main's pins and fails before
# Publish when they differ.
#
# Canonical pins source: packages/omp-renderer/src/pins.ts, used for BOTH
# sides. VERSIONS.md §2 (omp_pin=/tern_pin=) is the human ledger, but
# check-pins.sh pins-sync already enforces pins.ts <-> VERSIONS.md equality
# on the same commit, so pins.ts is the single machine-readable source of
# truth and comparing it on both sides is apples-to-apples.
#
# Read-only: reads the checked-out pins.ts from disk and origin/main's via
# `git show` (no checkout, no writes, no tag mutation). The caller must
# fetch origin/main first (release.yml does `git fetch ... main`); a
# missing/unreadable main ref fails CLOSED, never silently passes.
#
# Env overrides:
#   ASL_REPO_DIR  tagged checkout root (default: parent of this script's dir)
#   ASL_MAIN_REF  main ref to compare against (default: origin/main)
#   GIT_BIN       git binary (default: git)
#
# Exit codes:
#   0  both pins in the tagged checkout equal origin/main's
#   1  any pin mismatch, missing/unparseable pin on either side, or main
#      pins unreadable (fetch failure / bad ref / no pins.ts on main)
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR="${ASL_REPO_DIR:-$(dirname -- "$SCRIPT_DIR")}"
MAIN_REF="${ASL_MAIN_REF:-origin/main}"
GIT_BIN="${GIT_BIN:-git}"
PINS_REL="packages/omp-renderer/src/pins.ts"

# extract_pin <OMP_PIN|TERN_PIN> <text>: value of the anchored
# `export const KEY = "..."` declaration only — unanchored first-match
# would be fooled by a `// KEY = "..."` comment above the real pin.
extract_pin() {
  printf '%s' "$2" | sed -n "s/^export const $1[[:space:]]*=[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}

tagged_path="$REPO_DIR/$PINS_REL"
if [ ! -f "$tagged_path" ]; then
  echo "::error::pins-freshness: tagged checkout has no $PINS_REL — cannot verify pins against $MAIN_REF; failing closed (do not publish from a tag without pins)"
  exit 1
fi
tagged_content=$(cat "$tagged_path")
tagged_omp=$(extract_pin OMP_PIN "$tagged_content")
tagged_tern=$(extract_pin TERN_PIN "$tagged_content")
if [ -z "$tagged_omp" ] || [ -z "$tagged_tern" ]; then
  echo "::error::pins-freshness: tagged $PINS_REL is missing OMP_PIN/TERN_PIN (OMP_PIN=${tagged_omp:-none} TERN_PIN=${tagged_tern:-none}) — cannot verify against $MAIN_REF; failing closed"
  exit 1
fi

# Fail closed: any failure to read main's pins is a failure, never a pass.
main_content=$("$GIT_BIN" -C "$REPO_DIR" show "$MAIN_REF:$PINS_REL" 2>/dev/null) || {
  echo "::error::pins-freshness: cannot read $PINS_REL from $MAIN_REF (fetch origin/main first) — failing closed; do not publish a tag whose pins cannot be checked against main"
  exit 1
}
main_omp=$(extract_pin OMP_PIN "$main_content")
main_tern=$(extract_pin TERN_PIN "$main_content")
if [ -z "$main_omp" ] || [ -z "$main_tern" ]; then
  echo "::error::pins-freshness: $PINS_REL on $MAIN_REF is missing OMP_PIN/TERN_PIN (OMP_PIN=${main_omp:-none} TERN_PIN=${main_tern:-none}) — failing closed; repin main (pins.ts + VERSIONS.md §2) before tagging"
  exit 1
fi

fail=0
if [ "$tagged_omp" != "$main_omp" ]; then
  echo "::error::pins-freshness: OMP_PIN stale — tagged checkout pins OMP_PIN=$tagged_omp but $MAIN_REF pins OMP_PIN=$main_omp — repin first (update pins.ts + VERSIONS.md §2 on main), then re-tag from main"
  fail=1
fi
if [ "$tagged_tern" != "$main_tern" ]; then
  echo "::error::pins-freshness: TERN_PIN stale — tagged checkout pins TERN_PIN=$tagged_tern but $MAIN_REF pins TERN_PIN=$main_tern — repin first (update pins.ts + VERSIONS.md §2 on main), then re-tag from main"
  fail=1
fi
if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "::notice::pins-freshness: tagged OMP_PIN=$tagged_omp TERN_PIN=$tagged_tern match $MAIN_REF"
exit 0
