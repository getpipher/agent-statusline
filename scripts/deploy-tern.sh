#!/usr/bin/env bash
# deploy-tern.sh — deploy the Tern-side plugin snapshot for a released version.
# Cuts a frozen snapshot dir from the v<version> tag (git archive), flips
# agents-statusline.path to it, and reloads the plugin. Automates the manual
# 0.2.31/0.2.32 deploy flow (issue #50); run after npm + omp plugin install.
#
# Usage:
#   scripts/deploy-tern.sh <version> [--skip-reload]
#
#   --skip-reload  cut the snapshot and flip .path, but skip the tern reload
#
# Env overrides:
#   TERN_SNAPSHOT_BASE  parent dir for snapshot dirs
#                       (default: ~/local-dev/getpipher)
#   TERN_PLUGINS_DIR    Tern plugins dir holding agent-statusline.path
#                       (default: ~/Library/Application Support/Tern/plugins)
#   TERN_BIN            tern binary for the reload (default: tern)
#   GIT_BIN             git wrapper for tag/archive/show calls (default: git)
#
# Exit codes:
#   0  snapshot cut, .path flipped (+ reload, unless --skip-reload)
#   1  usage error, missing tag, tag/version lockstep mismatch, extract or
#      verify failure, or reload failure
set -u

fail() {
  echo "deploy-tern: $1" >&2
  exit 1
}

VERSION=""
SKIP_RELOAD=0
for arg in "$@"; do
  case "$arg" in
    --skip-reload)
      SKIP_RELOAD=1
      ;;
    -*)
      fail "unknown argument: $arg (usage: deploy-tern.sh <version> [--skip-reload])"
      ;;
    *)
      if [ -n "$VERSION" ]; then
        fail "unexpected extra argument: $arg"
      fi
      VERSION=$arg
      ;;
  esac
done
[ -n "$VERSION" ] || fail "usage: deploy-tern.sh <version> [--skip-reload] (version required)"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) fail "version must be X.Y.Z semver, got: $VERSION" ;;
esac

SNAPSHOT_BASE="${TERN_SNAPSHOT_BASE:-$HOME/local-dev/getpipher}"
PLUGINS_DIR="${TERN_PLUGINS_DIR:-$HOME/Library/Application Support/Tern/plugins}"
TERN_BIN="${TERN_BIN:-tern}"
GIT_BIN="${GIT_BIN:-git}"
TAG="v$VERSION"
PATH_FILE="$PLUGINS_DIR/agent-statusline.path"
SNAPSHOT_DIR="$SNAPSHOT_BASE/agent-statusline-$VERSION"

# One small seam for all git interaction: tests stub via GIT_BIN.
git_tag_exists() { "$GIT_BIN" rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null; }
git_show() { "$GIT_BIN" show "$TAG:$1"; }
git_archive_extract() { "$GIT_BIN" archive "$TAG" | tar -x -C "$1"; }

plugin_version_from() {
  sed -n 's/.*PLUGIN_VERSION[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$1" | head -n 1
}

# 1. Preflight: tag exists and its host.luau carries the exact version
#    (tag/lockstep guard — never deploy a tag that disagrees with the triple).
git_tag_exists || fail "tag $TAG not found in this repo — tag the release first"
tag_host=$(mktemp)
trap 'rm -f "$tag_host"' EXIT
if ! git_show host.luau >"$tag_host" 2>/dev/null; then
  fail "tag $TAG has no host.luau — not a lockstep release tag"
fi
tag_ver=$(plugin_version_from "$tag_host")
[ "$tag_ver" = "$VERSION" ] || fail "tag $TAG host.luau PLUGIN_VERSION=${tag_ver:-none} != $VERSION — lockstep mismatch, fix the triple and re-tag"

# 2. Cut the frozen snapshot dir (fresh extract every time).
rm -rf "$SNAPSHOT_DIR"
mkdir -p "$SNAPSHOT_DIR"
if ! git_archive_extract "$SNAPSHOT_DIR"; then
  fail "git archive $TAG extraction into $SNAPSHOT_DIR failed"
fi

# 3. Post-extract verify the snapshot itself.
snap_host="$SNAPSHOT_DIR/host.luau"
[ -f "$snap_host" ] || fail "snapshot $SNAPSHOT_DIR has no host.luau after extract"
snap_ver=$(plugin_version_from "$snap_host")
[ "$snap_ver" = "$VERSION" ] || fail "snapshot host.luau PLUGIN_VERSION=${snap_ver:-none} != $VERSION"
[ -f "$SNAPSHOT_DIR/scripts/money-scan.mjs" ] || fail "snapshot $SNAPSHOT_DIR is missing scripts/money-scan.mjs"

# 4. Flip the .path file and read it back.
mkdir -p "$PLUGINS_DIR"
printf '%s\n' "$SNAPSHOT_DIR" >"$PATH_FILE" || fail "failed writing $PATH_FILE"
path_read=$(cat "$PATH_FILE" 2>/dev/null) || path_read=""
[ "$path_read" = "$SNAPSHOT_DIR" ] || fail ".path read-back mismatch: wrote $SNAPSHOT_DIR, read back ${path_read:-<empty>}"
echo "deploy-tern: .path -> $SNAPSHOT_DIR"

# 5. Reload the plugin so the Tern host picks up the snapshot.
if [ "$SKIP_RELOAD" -eq 1 ]; then
  echo "deploy-tern: reload skipped (--skip-reload)"
else
  reload_out=$("$TERN_BIN" plugin reload agent-statusline 2>&1) || \
    fail "tern plugin reload failed: ${reload_out:-<no output>}"
  if printf '%s' "$reload_out" | grep -qF "$VERSION"; then
    echo "deploy-tern: reload banner confirmed $VERSION"
  else
    echo "deploy-tern: reload output could not be confirmed (no $VERSION in banner) — showing it:"
    printf '%s\n' "$reload_out"
    echo "deploy-tern: continuing anyway — verify the banner in Tern"
  fi
fi

echo "OK $VERSION deployed to Tern"
exit 0
