#!/usr/bin/env bash
# Hermetic stub test for scripts/deploy-tern.sh: a fake GIT_BIN that serves a
# canned tag (rev-parse / show / archive), temp snapshot + plugins dirs; no
# network, no real git tags, no real tern, nothing written outside $TMP.
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(dirname -- "$SCRIPT_DIR")
DEPLOY="$REPO_ROOT/scripts/deploy-tern.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

failures=0
VER="0.2.42"

# --- fixtures -------------------------------------------------------------

# Repo tree the fake git archive serves.
mkdir -p "$TMP/repo/scripts" "$TMP/repo/packages/omp-renderer/src"
printf '{"version":"%s"}\n' "$VER" >"$TMP/repo/packages/omp-renderer/package.json"
printf 'version = "%s"\n' "$VER" >"$TMP/repo/plugin.toml"
printf 'local PLUGIN_VERSION = "%s"\n' "$VER" >"$TMP/repo/host.luau"
printf 'export const OMP_PIN = "19.8.14";\nexport const TERN_PIN = "1.0.4";\n' \
  >"$TMP/repo/packages/omp-renderer/src/pins.ts"
printf 'console.log("scan")\n' >"$TMP/repo/scripts/money-scan.mjs"

# Tag whose host.luau version mismatches the requested version.
mkdir -p "$TMP/repo-lockdrift"
printf 'local PLUGIN_VERSION = "0.2.41"\n' >"$TMP/repo-lockdrift/host.luau"
# Tag with no host.luau at all.
mkdir -p "$TMP/repo-nohost"
# Tag-name fixture dirs the fake git serves (tag vX -> $TMP/X).
ln -sfn "$TMP/repo" "$TMP/$VER"
ln -sfn "$TMP/repo-lockdrift" "$TMP/0.2.41"

# Fake git: rev-parse (tag existence), show <tag>:host.luau, archive <tag>.
cat >"$TMP/bin-git" <<'EOF'
#!/usr/bin/env bash
set -u
FIXTURES="${GIT_FIXTURES:?}"
KNOWN_TAGS_FILE="$FIXTURES/known-tags"
cmd=$1; shift
case "$cmd" in
  rev-parse)
    for a in "$@"; do
      case "$a" in refs/tags/*) tag=${a#refs/tags/} ;; esac
    done
    tag=${tag#v}
    if grep -qxF "$tag" "$KNOWN_TAGS_FILE" 2>/dev/null; then
      printf 'deadbee%s\n' "$tag"
      exit 0
    fi
    exit 1
    ;;
  show)
    arg=$1
    tag=${arg%%:*}; tag=${tag#v}
    file=${arg#*:}
    if [ ! -f "$FIXTURES/$tag/$file" ]; then exit 1; fi
    cat "$FIXTURES/$tag/$file"
    ;;
  archive)
    tag=${1#v}
    if [ ! -d "$FIXTURES/$tag" ]; then exit 1; fi
    tar -C "$FIXTURES/$tag" -cf - .
    ;;
  *)
    echo "fake-git: unsupported: $cmd" >&2
    exit 2
    ;;
esac
EOF
chmod +x "$TMP/bin-git"

fake_git() { # fake_git <known tags...> -> sets GIT_BIN
  printf '%s\n' "$@" >"$TMP/known-tags"
  GIT="$TMP/bin-git"
}

# --- scenario runner ------------------------------------------------------

run_deploy() { # run_deploy <name> <expected-exit> <expected-word> [extra args...]
  name=$1 want_exit=$2 want_word=$3
  shift 3
  out=$(env TERN_SNAPSHOT_BASE="$TMP/base" TERN_PLUGINS_DIR="$TMP/plugins" \
    GIT_BIN="$GIT" GIT_FIXTURES="$TMP" TERN_BIN="$TMP/bin/no-tern" \
    "$DEPLOY" "$@" 2>&1)
  code=$?
  if [ "$code" -eq "$want_exit" ] && printf '%s' "$out" | grep -q -- "$want_word"; then
    printf 'PASS %s (exit %s, saw %s)\n' "$name" "$code" "$want_word"
  else
    printf 'FAIL %s (exit %s, wanted exit %s + word %s)\n%s\n' \
      "$name" "$code" "$want_exit" "$want_word" "$out"
    failures=$((failures + 1))
  fi
}

# --- scenarios ------------------------------------------------------------

fake_git ""
run_deploy usage-only-flag 1 "usage: deploy-tern.sh" --skip-reload
run_deploy usage-no-version 1 "usage: deploy-tern.sh"

fake_git "$VER"
rm -rf "$TMP/plugins"; mkdir -p "$TMP/plugins"
run_deploy happy-skip-reload 0 "OK $VER deployed to Tern" "$VER" --skip-reload
if [ "$(cat "$TMP/plugins/agent-statusline.path" 2>/dev/null)" = "$TMP/base/agent-statusline-$VER" ]; then
  echo "PASS path-file-contents (.path -> snapshot dir)"
else
  echo "FAIL path-file-contents: $(cat "$TMP/plugins/agent-statusline.path" 2>/dev/null)"
  failures=$((failures + 1))
fi
snap_host="$TMP/base/agent-statusline-$VER/host.luau"
if [ -f "$snap_host" ] && [ -f "$TMP/base/agent-statusline-$VER/scripts/money-scan.mjs" ] \
  && grep -q "PLUGIN_VERSION = \"$VER\"" "$snap_host"; then
  echo "PASS snapshot-extract (host.luau + money-scan.mjs at $VER)"
else
  echo "FAIL snapshot-extract: snapshot incomplete at $TMP/base/agent-statusline-$VER"
  failures=$((failures + 1))
fi

fake_git "0.2.41" "$VER"
rm -rf "$TMP/base" "$TMP/plugins"
# Serve the 0.2.41 host.luau under the v0.2.42 tag name: lockstep mismatch.
ln -sfn "$TMP/repo-lockdrift" "$TMP/$VER"
run_deploy tag-version-mismatch 1 "lockstep mismatch" "$VER" --skip-reload
ln -sfn "$TMP/repo" "$TMP/$VER"

fake_git ""
run_deploy missing-tag 1 "tag v$VER not found" "$VER" --skip-reload

# Tag without host.luau: preflight git show fails (empty tag tree).
printf '%s\n' "$VER" >"$TMP/known-tags"
rm -rf "$TMP/$VER"; mkdir -p "$TMP/$VER"
run_deploy tag-no-host-luau 1 "no host.luau" "$VER" --skip-reload
fake_git ""

if [ "$failures" -ne 0 ]; then
  echo "deploy-tern.test: FAIL ($failures scenario(s))"
  exit 1
fi
echo "deploy-tern.test: OK (all scenarios passed)"
exit 0
