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
printf 'omp_pin=19.7.1\ntern_pin=0.9.60\n' >"$TMP/VERSIONS.md"
mkdir -p "$TMP/repo/packages/omp-renderer/src"
printf '// pins mirror VERSIONS.md\nexport const OMP_PIN = "19.7.1";\nexport const TERN_PIN = "0.9.60";\n' >"$TMP/repo/packages/omp-renderer/src/pins.ts"
# Altered-copy tree for the lockstep-mismatch scenario.
cp -R "$TMP/repo" "$TMP/repo-drift"
printf 'version = "0.2.9"\n' >"$TMP/repo-drift/plugin.toml"
# Altered-copy tree for the pins-sync-mismatch scenario.
cp -R "$TMP/repo" "$TMP/repo-pinsdrift"
printf '// pins mirror VERSIONS.md\nexport const OMP_PIN = "19.6.1";\nexport const TERN_PIN = "0.9.60";\n' >"$TMP/repo-pinsdrift/packages/omp-renderer/src/pins.ts"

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

stub "$TMP/bin/omp-ok" 'omp/19.7.1'
stub "$TMP/bin/tern-ok" 'tern 0.9.60 (ce4a63c)'
stub "$TMP/bin/omp-drift" 'omp/19.8.0'
stub "$TMP/bin/tern-drift" 'tern 0.9.61 (deadbee)'

BASE_ENV="VERSIONS_FILE=$TMP/VERSIONS.md ASL_REPO_DIR=$TMP/repo"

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

# Real repo lockstep surfaces are all in sync (currently 0.2.10): OK expected.
run_case real-repo-lockstep 0 'lockstep:' \
  VERSIONS_FILE="$TMP/VERSIONS.md" ASL_REPO_DIR="$REPO_ROOT" \
  OMP_BIN="$TMP/bin/omp-ok" TERN_BIN="$TMP/bin/tern-ok"

if [ "$failures" -ne 0 ]; then
  echo "check-pins.test: FAIL ($failures scenario(s))"
  exit 1
fi
echo "check-pins.test: OK (all scenarios passed)"
exit 0
