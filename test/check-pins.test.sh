#!/usr/bin/env bash
# Hermetic stub test for scripts/check-pins.sh: canned omp/tern binaries and
# temp pin/lockstep trees; no network, no real omp/tern, no installs.
# Lockstep mismatch uses ASL_REPO_DIR pointing at a temp tree with altered
# surface files. Asserts exit codes AND verdict words per scenario.
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(dirname -- "$SCRIPT_DIR")
CHECK="$REPO_ROOT/scripts/check-pins.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

failures=0

stub() { # stub <path> <version-output>
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$2" >"$1"
  chmod +x "$1"
}

mkdir -p "$TMP/bin" "$TMP/repo/packages/omp-renderer"
printf '{"version":"0.2.10"}\n' >"$TMP/repo/packages/omp-renderer/package.json"
printf 'version = "0.2.10"\n' >"$TMP/repo/plugin.toml"
printf 'local PLUGIN_VERSION = "0.2.10"\n' >"$TMP/repo/host.luau"
printf 'omp_pin=19.8.2\ntern_pin=0.9.60\n' >"$TMP/VERSIONS.md"
mkdir -p "$TMP/repo/packages/omp-renderer/src"
printf '// pins mirror VERSIONS.md\nexport const OMP_PIN = "19.8.2";\nexport const TERN_PIN = "0.9.60";\n' >"$TMP/repo/packages/omp-renderer/src/pins.ts"
# Altered-copy tree for the lockstep-mismatch scenario.
cp -R "$TMP/repo" "$TMP/repo-drift"
printf 'version = "0.2.9"\n' >"$TMP/repo-drift/plugin.toml"
# Altered-copy tree for the pins-sync-mismatch scenario.
cp -R "$TMP/repo" "$TMP/repo-pinsdrift"
# Decoy-comment tree: decoy `// OMP_PIN`/`// TERN_PIN` lines above the real
# anchored declarations (values differ from VERSIONS.md). Anchored
# extraction must ignore them; unanchored first-match would pick the decoys
# and report pins-sync MISMATCH.
printf '// pins mirror VERSIONS.md\nexport const OMP_PIN = "19.8.0";\nexport const TERN_PIN = "0.9.60";\n' >"$TMP/repo-pinsdrift/packages/omp-renderer/src/pins.ts"
cp -R "$TMP/repo" "$TMP/repo-decoy"
printf '// OMP_PIN = "9.9.9";\n// TERN_PIN = "9.9.9";\n// pins mirror VERSIONS.md\nexport const OMP_PIN = "19.8.2";\nexport const TERN_PIN = "0.9.60";\n' >"$TMP/repo-decoy/packages/omp-renderer/src/pins.ts"

# Tern snapshot fixtures for the tern_snapshot check (compares the .path
# target's PLUGIN_VERSION against the renderer version). The OK fixture uses
# the real repo's renderer version so the same fixture serves both the temp
# repo tree and the real-repo scenario on CI (where no machine .path exists).
REPO_RENDERER_VERSION=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_ROOT/packages/omp-renderer/package.json" | head -n 1)
mkdir -p "$TMP/plugins" "$TMP/snapshot-ok/scripts"
printf 'local PLUGIN_VERSION = "0.2.10"\n' >"$TMP/snapshot-ok/host.luau"
printf 'console.log("scan")\n' >"$TMP/snapshot-ok/scripts/money-scan.mjs"
printf '%s\n' "$TMP/snapshot-ok" >"$TMP/plugins/agent-statusline.path"
# Second OK fixture at the real repo's renderer version, for the real-repo
# scenario (CI has no machine .path, so every scenario pins TERN_SNAPSHOT_PATH).
mkdir -p "$TMP/snapshot-repo"
printf 'local PLUGIN_VERSION = "%s"\n' "$REPO_RENDERER_VERSION" >"$TMP/snapshot-repo/host.luau"
printf '%s\n' "$TMP/snapshot-repo" >"$TMP/plugins/agent-statusline-repo.path"
# Drifting snapshot: .path points at a stale version.
mkdir -p "$TMP/snapshot-drift"
printf 'local PLUGIN_VERSION = "0.2.9"\n' >"$TMP/snapshot-drift/host.luau"
printf '%s\n' "$TMP/snapshot-drift" >"$TMP/plugins/agent-statusline-drift.path"
# Snapshot with no host.luau at all.
mkdir -p "$TMP/snapshot-empty"
printf '%s\n' "$TMP/snapshot-empty" >"$TMP/plugins/agent-statusline-empty.path"

# run_case_flag <name> <expected-exit> <expected-word> <check-pins arg> <env assignments...>
run_case_flag() {
  name=$1 want_exit=$2 want_word=$3 flag=$4
  shift 4
  out=$(env "$@" "$CHECK" "$flag" 2>&1)
  code=$?
  if [ "$code" -eq "$want_exit" ] && printf '%s' "$out" | grep -q -- "$want_word"; then
    printf 'PASS %s (exit %s, saw %s)\n' "$name" "$code" "$want_word"
  else
    printf 'FAIL %s (exit %s, wanted exit %s + word %s)\n%s\n' "$name" "$code" "$want_exit" "$want_word" "$out"
    failures=$((failures + 1))
  fi
}

# run_case <name> <expected-exit> <expected-word> <env assignments...>
run_case() {
  name=$1 want_exit=$2 want_word=$3
  shift 3
  out=$(env "$@" "$CHECK" 2>&1)
  code=$?
  if [ "$code" -eq "$want_exit" ] && printf '%s' "$out" | grep -q -- "$want_word"; then
    printf 'PASS %s (exit %s, saw %s)\n' "$name" "$code" "$want_word"
  else
    printf 'FAIL %s (exit %s, wanted exit %s + word %s)\n%s\n' "$name" "$code" "$want_exit" "$want_word" "$out"
    failures=$((failures + 1))
  fi
}

stub "$TMP/bin/omp-ok" 'omp/19.8.2'
stub "$TMP/bin/tern-ok" 'tern 0.9.60 (ce4a63c)'
stub "$TMP/bin/omp-drift" 'omp/19.8.0'
stub "$TMP/bin/tern-drift" 'tern 0.9.61 (deadbee)'

BASE_ENV="VERSIONS_FILE=$TMP/VERSIONS.md ASL_REPO_DIR=$TMP/repo TERN_SNAPSHOT_PATH=$TMP/plugins/agent-statusline.path"

run_case match 0 OK \
  $BASE_ENV OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"

run_case omp-drift 1 DRIFT \
  $BASE_ENV OMP_BIN="$TMP/bin/omp-drift" TERN_BIN="$TMP/bin/tern-ok"

run_case tern-drift 1 DRIFT \
  $BASE_ENV OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-drift"

run_case tern-missing 1 MISSING \
  $BASE_ENV OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-nonexistent"

run_case lockstep-mismatch 1 MISMATCH \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo-drift" \
  OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"

run_case pins-mismatch 1 'pins-sync:' \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo-pinsdrift" \
  OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"

# Real repo pins + lockstep surfaces are all in sync: OK expected.
run_case_flag real-repo-lockstep 0 'lockstep:' --no-probe \
  VERSIONS_FILE="$REPO_ROOT/VERSIONS.md" ASL_REPO_DIR="$REPO_ROOT" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline-repo.path"

# --no-probe: skips host binary probes only (absent binaries must not fail),
# while pins-sync and lockstep checks still run and gate the exit code.
run_case_flag no-probe-consistent 0 'check-pins: OK' --no-probe \
  $BASE_ENV OMP_BIN="$TMP/bin/omp-nonexistent" TERN_BIN="$TMP/bin/tern-nonexistent"

run_case_flag no-probe-pins-mismatch 1 'pins-sync:' --no-probe \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo-pinsdrift" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline.path" \
  OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"

run_case_flag no-probe-lockstep-mismatch 1 'lockstep:' --no-probe \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo-drift" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline.path" \
  OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"
run_case_flag pins-decoy-comments-ignored 0 'pins-sync:' --no-probe \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo-decoy" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline.path" \
  OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"
# Negative control: the OLD unanchored extractor on the decoy fixture must
# yield 9.9.9, proving the decoy is a real trap for unanchored extraction.
old_extracted=$(sed -n 's/.*OMP_PIN[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$TMP/repo-decoy/packages/omp-renderer/src/pins.ts" | head -n 1)
if [ "$old_extracted" = "9.9.9" ]; then
  printf 'PASS decoy-negative-control (old unanchored extractor yields 9.9.9)\n'
else
  printf 'FAIL decoy-negative-control (old extractor yielded %s, wanted 9.9.9)\n' "${old_extracted:-none}"
  failures=$((failures + 1))
fi

# tern_snapshot scenarios (filesystem-only; run under --no-probe).
run_case_flag snapshot-ok 0 'tern_snapshot:.*OK' --no-probe \
  $BASE_ENV

run_case_flag snapshot-drift 1 'tern_snapshot:.*DRIFT' --no-probe \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline-drift.path"

run_case_flag snapshot-path-missing 0 'tern_snapshot:.*SKIP' --no-probe \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline-absent.path"

run_case_flag snapshot-host-luau-missing 1 'tern_snapshot:.*MISSING' --no-probe \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$TMP/repo" \
  TERN_SNAPSHOT_PATH="$TMP/plugins/agent-statusline-empty.path"

if [ "$failures" -ne 0 ]; then
  echo "check-pins.test: FAIL ($failures scenario(s))"
  exit 1
fi
echo "check-pins.test: OK (all scenarios passed)"
exit 0
