#!/usr/bin/env bash
# check-pins.sh — verify installed host versions match the VERSIONS.md pin
# ledger and that the asl lockstep surfaces agree. Read-only: probes only,
# never writes, reloads, installs, or creates sessions, and never prints secrets.
#
# Usage:
#   scripts/check-pins.sh [--no-probe] [-h|--help]
#
#   --no-probe  skip the omp/tern host binary probes; still run pins-sync
#               (VERSIONS.md <-> pins.ts) and lockstep (version surfaces) checks
#
# Env overrides:
#   VERSIONS_FILE  pin ledger to read (default: <repo>/VERSIONS.md)
#   ASL_REPO_DIR   repo root holding the lockstep surfaces (default: parent
#                  of this script's directory)
#   OMP_BIN        omp binary to probe (default: omp)
#   TERN_BIN       tern binary to probe (default: tern)
#   TERN_SNAPSHOT_PATH  agent-statusline.path to check (default:
#                  $TERN_PLUGINS_DIR/agent-statusline.path)
#   TERN_PLUGINS_DIR  Tern plugins dir (default: ~/Library/Application
#                  Support/Tern/plugins)
#
# Exit codes:
#   0  every check OK
#   1  any drift / missing / unparseable binary, missing pin, or lockstep mismatch
set -u

NO_PROBE=0
for arg in "$@"; do
  case "$arg" in
    -h|--help)
      sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --no-probe)
      NO_PROBE=1
      ;;
    *)
      echo "check-pins.sh: unknown argument: $arg (try --help)" >&2
      exit 1
      ;;
  esac
done

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR="${ASL_REPO_DIR:-$(dirname -- "$SCRIPT_DIR")}"
VERSIONS_FILE="${VERSIONS_FILE:-$REPO_DIR/VERSIONS.md}"
OMP_BIN="${OMP_BIN:-omp}"
TERN_BIN="${TERN_BIN:-tern}"

failures=0

# First semver (X.Y.Z) found in $1, or empty.
first_semver() {
  printf '%s' "$1" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true
}

# Value of the first ^<key>= line in the VERSIONS file, or empty.
pin_value() {
  [ -f "$VERSIONS_FILE" ] || return 0
  sed -n "s/^$1=//p" "$VERSIONS_FILE" | head -n 1 | tr -d ' \r\t"'\''`'
}

# probe <label> <bin> <pin>: print the check line, bump failures on trouble.
probe() {
  label=$1 bin=$2 pin=$3
  found=""
  if command -v "$bin" >/dev/null 2>&1 || [ -x "$bin" ]; then
    out=$("$bin" --version 2>/dev/null | head -n 1) || out=""
    found=$(first_semver "$out")
  fi
  if [ -z "$pin" ]; then
    printf '%s: pin=MISSING found=%s MISSING\n' "$label" "${found:-none}"
    failures=$((failures + 1))
  elif [ -z "$found" ]; then
    printf '%s: pin=%s found=none MISSING\n' "$label" "$pin"
    failures=$((failures + 1))
  elif [ "$found" = "$pin" ]; then
    printf '%s: pin=%s found=%s OK\n' "$label" "$pin" "$found"
  else
    printf '%s: pin=%s found=%s DRIFT\n' "$label" "$pin" "$found"
    failures=$((failures + 1))
  fi
}

if [ "$NO_PROBE" -eq 0 ]; then
  probe omp "$OMP_BIN" "$(pin_value omp_pin)"
  probe tern "$TERN_BIN" "$(pin_value tern_pin)"
fi

# pins-sync: src/pins.ts must mirror the VERSIONS.md machine block (the
# runtime drift warning compares against pins.ts; test/pins.test.ts is the
# release-blocking enforcement, this is the secondary copy). Read-only.
pins_ts="$REPO_DIR/packages/omp-renderer/src/pins.ts"
omp_ts_pin=""
tern_ts_pin=""
if [ -f "$pins_ts" ]; then
  omp_ts_pin=$(sed -n 's/^export const OMP_PIN[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$pins_ts" | head -n 1)
  tern_ts_pin=$(sed -n 's/^export const TERN_PIN[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$pins_ts" | head -n 1)
fi
omp_md_pin=$(pin_value omp_pin)
tern_md_pin=$(pin_value tern_pin)
printf 'pins-sync: VERSIONS omp_pin=%s tern_pin=%s pins.ts OMP_PIN=%s TERN_PIN=%s' \
  "${omp_md_pin:-none}" "${tern_md_pin:-none}" "${omp_ts_pin:-none}" "${tern_ts_pin:-none}"
if [ -n "$omp_md_pin" ] && [ -n "$tern_md_pin" ] && [ "$omp_md_pin" = "$omp_ts_pin" ] && [ "$tern_md_pin" = "$tern_ts_pin" ]; then
  printf ' OK\n'
else
  printf ' MISMATCH\n'
  failures=$((failures + 1))
fi

# Lockstep surfaces (extraction mirrors .github/workflows/release.yml guard).
renderer_ver=""
plugin_ver=""
host_ver=""
if [ -f "$REPO_DIR/packages/omp-renderer/package.json" ]; then
  renderer_ver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_DIR/packages/omp-renderer/package.json" | head -n 1)
fi
if [ -f "$REPO_DIR/plugin.toml" ]; then
  plugin_ver=$(sed -n 's/^version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_DIR/plugin.toml" | head -n 1)
fi
if [ -f "$REPO_DIR/host.luau" ]; then
  host_ver=$(sed -n 's/.*PLUGIN_VERSION[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_DIR/host.luau" | head -n 1)
fi

printf 'lockstep: renderer(packages/omp-renderer/package.json)=%s plugin.toml=%s host.luau PLUGIN_VERSION=%s' \
  "${renderer_ver:-none}" "${plugin_ver:-none}" "${host_ver:-none}"
if [ -n "$renderer_ver" ] && [ "$renderer_ver" = "$plugin_ver" ] && [ "$renderer_ver" = "$host_ver" ]; then
  printf ' OK\n'
else
  printf ' MISMATCH\n'
  failures=$((failures + 1))
fi

# tern_snapshot: the frozen Tern snapshot dir (via agent-statusline.path) must
# carry the same PLUGIN_VERSION as the lockstep triple's renderer leg.
# Filesystem-only — runs under --no-probe too. Read-only. No .path file
# (machine without a Tern deploy, e.g. CI) is a neutral SKIP; a present .path
# whose target lacks host.luau/PLUGIN_VERSION is MISSING; version mismatch is
# DRIFT.
snap_ver=""
snapshot_path="${TERN_SNAPSHOT_PATH:-${TERN_PLUGINS_DIR:-$HOME/Library/Application Support/Tern/plugins}/agent-statusline.path}"
snapshot_target=""
if [ -f "$snapshot_path" ]; then
  snapshot_target=$(head -n 1 "$snapshot_path" | tr -d ' \r')
  snap_host="$snapshot_target/host.luau"
  if [ -f "$snap_host" ]; then
    snap_ver=$(sed -n 's/.*PLUGIN_VERSION[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$snap_host" | head -n 1)
  fi
fi
printf 'tern_snapshot: path=%s target=%s PLUGIN_VERSION=%s' \
  "${snapshot_path:-none}" "${snapshot_target:-none}" "${snap_ver:-none}"
if [ -z "$snapshot_target" ]; then
  printf ' SKIP (no agent-statusline.path — no Tern snapshot deployed)\n'
elif [ -z "$snap_ver" ]; then
  printf ' MISSING\n'
  failures=$((failures + 1))
elif [ -n "$renderer_ver" ] && [ "$snap_ver" = "$renderer_ver" ]; then
  printf ' OK\n'
else
  printf ' DRIFT\n'
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "check-pins: FAIL ($failures check(s) failed) — on drift, re-audit per VERSIONS.md §4 and update pins there"
  exit 1
fi
echo "check-pins: OK (all pins and lockstep surfaces match)"
exit 0
