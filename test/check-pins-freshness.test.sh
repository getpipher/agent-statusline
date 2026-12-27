#!/usr/bin/env bash
# Hermetic test for scripts/check-pins-freshness.sh: local bare origin +
# clones with canned pins.ts files; no network, no npm, no real omp/tern.
# Covers issue #55: (a) stale tag pins != origin/main pins -> fail,
# (b) matching pins -> pass, (c) pins-sync (check-pins.sh) still enforced,
# (d) unreadable/missing main pins -> fail closed, never silently pass.
# Asserts exit codes AND message words per scenario.
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(dirname -- "$SCRIPT_DIR")
CHECK="$REPO_ROOT/scripts/check-pins-freshness.sh"
CHECK_PINS="$REPO_ROOT/scripts/check-pins.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
export GIT_CONFIG_NOSYSTEM=1

failures=0

write_pins() { # write_pins <dir> <OMP_PIN> <TERN_PIN>
  mkdir -p "$1/packages/omp-renderer/src"
  printf '// pins mirror VERSIONS.md\nexport const OMP_PIN = "%s";\nexport const TERN_PIN = "%s";\n' "$2" "$3" \
    >"$1/packages/omp-renderer/src/pins.ts"
}

commit_all() { # commit_all <dir> <message>
  git -C "$1" add -A >/dev/null 2>&1
  git -C "$1" -c commit.gpgsign=false commit -q -m "$2" >/dev/null 2>&1
}

# Bare origin; a "main" clone pushes the current pins (OMP 19.8.14, TERN 1.0.5).
git init -q --bare -b main "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/main" 2>/dev/null
write_pins "$TMP/main" 19.8.14 1.0.5
commit_all "$TMP/main" "main pins"
git -C "$TMP/main" push -q origin main

# Fresh tagged checkout from origin with locally-committed pins (simulates a
# tag push checked out by actions/checkout; origin/main stays as pushed).
tagged_with() { # tagged_with <name> <OMP_PIN> <TERN_PIN> -> prints dir
  dest="$TMP/$1"
  git clone -q "$TMP/origin.git" "$dest" 2>/dev/null
  write_pins "$dest" "$2" "$3"
  commit_all "$dest" "tagged pins"
  printf '%s' "$dest"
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

# (b) matching pins on both sides -> pass.
tagged_match=$(tagged_with tagged-match 19.8.14 1.0.5)
git -C "$tagged_match" fetch -q origin main
run_case match 0 'pins-freshness:.*match' \
  ASL_REPO_DIR="$tagged_match" ASL_MAIN_REF=origin/main

# (a) stale TERN_PIN on the tag (the v0.2.34 incident: tag 1.0.4, main 1.0.5).
tagged_stale_tern=$(tagged_with tagged-stale-tern 19.8.14 1.0.4)
git -C "$tagged_stale_tern" fetch -q origin main
run_case stale-tern 1 'TERN_PIN stale' \
  ASL_REPO_DIR="$tagged_stale_tern" ASL_MAIN_REF=origin/main

# (a) stale OMP_PIN on the tag.
tagged_stale_omp=$(tagged_with tagged-stale-omp 19.8.13 1.0.5)
git -C "$tagged_stale_omp" fetch -q origin main
run_case stale-omp 1 'OMP_PIN stale' \
  ASL_REPO_DIR="$tagged_stale_omp" ASL_MAIN_REF=origin/main

# Read-only: a freshness run must not dirty the tagged checkout or move HEAD.
before_head=$(git -C "$tagged_match" rev-parse HEAD)
env ASL_REPO_DIR="$tagged_match" ASL_MAIN_REF=origin/main "$CHECK" >/dev/null 2>&1 || true
if [ "$(git -C "$tagged_match" rev-parse HEAD)" = "$before_head" ] \
   && [ -z "$(git -C "$tagged_match" status --porcelain)" ]; then
  printf 'PASS readonly (HEAD and worktree unchanged)\n'
else
  printf 'FAIL readonly (HEAD/worktree changed by freshness check)\n'
  failures=$((failures + 1))
fi

# (d) main ref unreadable (fetch never happened / ref gone) -> fail closed.
run_case main-ref-unreadable 1 'failing closed' \
  ASL_REPO_DIR="$tagged_match" ASL_MAIN_REF=origin/no-such-ref
# Decoy comments: `// OMP_PIN`/`// TERN_PIN` lines above the real anchored
# declarations must not change the extracted pins (both sides equal main's).
tagged_decoy=$(tagged_with tagged-decoy 19.8.14 1.0.5)
printf '// OMP_PIN = "9.9.9";\n// TERN_PIN = "9.9.9";\n' >"$TMP/decoy-head"
cat "$TMP/decoy-head" "$tagged_decoy/packages/omp-renderer/src/pins.ts" \
  >"$TMP/decoy-pins.ts" && mv "$TMP/decoy-pins.ts" "$tagged_decoy/packages/omp-renderer/src/pins.ts"
git -C "$tagged_decoy" add -A >/dev/null 2>&1
git -C "$tagged_decoy" -c commit.gpgsign=false commit -q -m "decoy comments" >/dev/null 2>&1
git -C "$tagged_decoy" fetch -q origin main
run_case decoy-comments-ignored 0 'pins-freshness:.*match' \
  ASL_REPO_DIR="$tagged_decoy" ASL_MAIN_REF=origin/main
# Negative control: the OLD unanchored extractor on this fixture must yield
# the decoy 9.9.9 (proving the decoy is a real trap, not a shape check).
old_extracted=$(sed -n 's/.*OMP_PIN[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$tagged_decoy/packages/omp-renderer/src/pins.ts" | head -n 1)
if [ "$old_extracted" = "9.9.9" ]; then
  printf 'PASS decoy-negative-control (old unanchored extractor yields 9.9.9)\n'
else
  printf 'FAIL decoy-negative-control (old extractor yielded %s, wanted 9.9.9)\n' "${old_extracted:-none}"
  failures=$((failures + 1))
fi
if grep -q '^// TERN_PIN = "9.9.9"' "$tagged_decoy/packages/omp-renderer/src/pins.ts" \
   && grep -q '^export const TERN_PIN = "1.0.5"' "$tagged_decoy/packages/omp-renderer/src/pins.ts"; then
  printf 'PASS decoy-fixture-shape (decoy above real pin)\n'
else
  printf 'FAIL decoy-fixture-shape\n'
  failures=$((failures + 1))
fi

# checkout@v4-replica: single-ref refspec fetch of only the tag, detached
# HEAD at the tag, no origin/main. The workflow's exact explicit-refspec
# fetch line must populate origin/main so the guard can run; the old plain
# `git fetch origin main` must NOT (negative control).
replica() { # replica <dir> -> detached checkout of tag v0.2.99 from origin
  git init -q -b main "$1"
  git -C "$1" remote add origin "$TMP/origin.git"
  git -C "$1" config remote.origin.fetch '+refs/tags/v0.2.99:refs/tags/v0.2.99'
  git -C "$1" fetch -q --no-tags --depth 1 origin '+refs/tags/v0.2.99:refs/tags/v0.2.99'
  git -C "$1" checkout -q --detach 'refs/tags/v0.2.99' 2>/dev/null
}
# Tag origin/main's current HEAD (pins 19.8.14 / 1.0.5) as v0.2.99.
git -C "$TMP/main" tag -a v0.2.99 -m "v0.2.99"
git -C "$TMP/main" push -q origin v0.2.99

replica "$TMP/replica-explicit"
if git -C "$TMP/replica-explicit" fetch -q --no-tags --depth 1 origin '+refs/heads/main:refs/remotes/origin/main' \
   && git -C "$TMP/replica-explicit" rev-parse --verify -q origin/main >/dev/null; then
  printf 'PASS replica-explicit-refspec-populates-origin-main\n'
else
  printf 'FAIL replica-explicit-refspec-populates-origin-main\n'
  failures=$((failures + 1))
fi
run_case replica-explicit-guard 0 'pins-freshness:.*match' \
  ASL_REPO_DIR="$TMP/replica-explicit" ASL_MAIN_REF=origin/main

replica "$TMP/replica-old"
if git -C "$TMP/replica-old" fetch -q --no-tags --depth 1 origin main 2>/dev/null \
   && git -C "$TMP/replica-old" rev-parse --verify -q origin/main >/dev/null; then
  printf 'FAIL replica-old-fetch-should-not-populate-origin-main (old line populated it)\n'
  failures=$((failures + 1))
else
  printf 'PASS replica-old-fetch-negative-control (old plain fetch leaves origin/main unpopulated)\n'
fi
run_case replica-old-guard 1 'failing closed' \
  ASL_REPO_DIR="$TMP/replica-old" ASL_MAIN_REF=origin/main

# (d) main has no pins.ts at all -> fail closed.
git clone -q "$TMP/origin.git" "$TMP/main-nopins" 2>/dev/null
git -C "$TMP/main-nopins" rm -q packages/omp-renderer/src/pins.ts
commit_all "$TMP/main-nopins" "drop pins.ts"
git -C "$TMP/main-nopins" push -q origin main
tagged_nopins_main=$(tagged_with tagged-nopins-main 19.8.14 1.0.5)
git -C "$tagged_nopins_main" fetch -q origin main
run_case main-pins-missing 1 'failing closed' \
  ASL_REPO_DIR="$tagged_nopins_main" ASL_MAIN_REF=origin/main

# (d) tagged checkout itself lacks pins.ts -> fail closed.
mkdir -p "$TMP/tagged-no-file"
run_case tagged-pins-missing 1 'failing closed' \
  ASL_REPO_DIR="$TMP/tagged-no-file" ASL_MAIN_REF=origin/main

# (c) pins-sync still enforced by check-pins.sh: pins.ts drift vs VERSIONS.md
# must fail even when the freshness comparison would pass.
mkdir -p "$TMP/sync"
printf 'omp_pin=19.8.14\ntern_pin=1.0.5\n' >"$TMP/sync/VERSIONS.md"
mkdir -p "$TMP/sync/repo/packages/omp-renderer/src"
printf '{"version":"0.2.35"}\n' >"$TMP/sync/repo/packages/omp-renderer/package.json"
printf 'version = "0.2.35"\n' >"$TMP/sync/repo/plugin.toml"
printf 'local PLUGIN_VERSION = "0.2.35"\n' >"$TMP/sync/repo/host.luau"
printf 'export const OMP_PIN = "19.8.13";\nexport const TERN_PIN = "1.0.5";\n' \
  >"$TMP/sync/repo/packages/omp-renderer/src/pins.ts"
out=$(env VERSIONS_FILE="$TMP/sync/VERSIONS.md" ASL_REPO_DIR="$TMP/sync/repo" \
  TERN_SNAPSHOT_PATH="$TMP/sync/absent.path" "$CHECK_PINS" --no-probe 2>&1)
code=$?
if [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q 'pins-sync:'; then
  printf 'PASS pins-sync-still-enforced (exit %s, saw pins-sync:)\n' "$code"
else
  printf 'FAIL pins-sync-still-enforced (exit %s, wanted exit 1 + pins-sync:)\n%s\n' "$code" "$out"
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "check-pins-freshness.test: FAIL ($failures scenario(s))"
  exit 1
fi
echo "check-pins-freshness.test: OK (all scenarios passed)"
exit 0
