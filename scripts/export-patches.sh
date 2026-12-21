#!/usr/bin/env bash
#
# MultiCord patch export
#
#   ./scripts/export-patches.sh
#
# Reads every commit made on top of upstream/master in work/BungeeCord/
# and writes them out as patches/*.patch - one patch per commit, in the order
# they must be applied.
#
# This is the only file type that is versioned. work/BungeeCord/ is a working
# copy to edit in; it can always be deleted and recreated with scripts/build.sh.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLONE="$ROOT/work/BungeeCord"
PATCHES="$ROOT/patches"
UPSTREAM="master"

if [ ! -d "$CLONE/.git" ]; then
    echo "Error: $CLONE is not a git repository."
    echo "Clone BungeeCord there, or use scripts/build.sh, which does it for you."
    exit 1
fi

cd "$CLONE"

if [ -n "$(git status --porcelain)" ]; then
    cat <<'EOF'
Error: work/BungeeCord/ has uncommitted changes.

    git status

Commit first - patches are made from commits, not from the working copy:

    git add -A && git commit -m "your description"

EOF
    exit 1
fi

git fetch -q upstream "$UPSTREAM" 2>/dev/null || git fetch -q origin "$UPSTREAM" || true

BASE="upstream/$UPSTREAM"
git rev-parse --verify "$BASE" >/dev/null 2>&1 || BASE="origin/$UPSTREAM"
git rev-parse --verify "$BASE" >/dev/null 2>&1 || BASE="$UPSTREAM"

COUNT=$(git rev-list --count "$BASE"..HEAD)
EXISTING=$(ls -1 "$PATCHES"/*.patch 2>/dev/null | wc -l | tr -d ' ')

if [ "$COUNT" -eq 0 ]; then
    if [ "$EXISTING" -gt 0 ]; then
        cat <<EOF
Error: work/BungeeCord/ is no longer ahead of $BASE, but patches/ contains $EXISTING patch(es).

    This probably means work/BungeeCord/ was reset, and that
    patches/ is the ONLY copy of the changes. Nothing has been deleted.

    Restore work/BungeeCord/ from patches:

        git -C work/BungeeCord reset --hard $BASE
        git -C work/BungeeCord am --3way $PATCHES/*.patch

EOF
        exit 1
    fi
    echo "No changes relative to $BASE - nothing to export."
    exit 0
fi

echo "==> Exporting $COUNT commit(s) from work/BungeeCord/ to patches/"

# Generate in a temporary directory and verify the count BEFORE touching patches/.
# Editing afterwards can let an accident delete the only copy of the changes.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git format-patch -q "$BASE"..HEAD -o "$TMP"

GENERATED=$(ls -1 "$TMP"/*.patch 2>/dev/null | wc -l | tr -d ' ')
if [ "$GENERATED" -ne "$COUNT" ]; then
    echo "Error: expected $COUNT patches, got $GENERATED. patches/ is untouched."
    exit 1
fi

rm -f "$PATCHES"/*.patch
mv "$TMP"/*.patch "$PATCHES/"

echo ""
echo "Patches:"
ls -1 "$PATCHES"

echo ""
echo "Verify that they still apply cleanly on top of a clean upstream:"
echo "    ./scripts/build.sh"
