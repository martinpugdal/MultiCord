#!/usr/bin/env bash
#
# MultiCord patch-eksport
#
#   ./scripts/export-patches.sh
#
# Laeser alle commits der er lavet oven paa upstream/master i BungeeCord/
# og skriver dem ud som patches/*.patch - en patch per commit, i den rækkefølge
# de skal appliceres.
#
# Dette er den eneste fil-type der skal versioneres. BungeeCord/ er en arbejdskopi
# til at redigere i; den kan altid slettes og gendannes med scripts/build.sh.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLONE="$ROOT/BungeeCord"
PATCHES="$ROOT/patches"
UPSTREAM="master"

if [ ! -d "$CLONE/.git" ]; then
    echo "Fejl: $CLONE er ikke et git-repo."
    echo "Klon BungeeCord derhen, eller brug scripts/build.sh, som klarer det for dig."
    exit 1
fi

cd "$CLONE"

if [ -n "$(git status --porcelain)" ]; then
    cat <<'EOF'
Fejl: BungeeCord/ har ucommittede ændringer.

    git status

Commit først - patches dannes af commits, ikke af arbejdskopien:

    git add -A && git commit -m "din beskrivelse"

EOF
    exit 1
fi

git fetch -q upstream "$UPSTREAM" || git fetch -q origin "$UPSTREAM" || true

BASE="upstream/$UPSTREAM"
git rev-parse --verify "$BASE" >/dev/null 2>&1 || BASE="$UPSTREAM"

COUNT=$(git rev-list --count "$BASE"..HEAD)
EXISTING=$(ls -1 "$PATCHES"/*.patch 2>/dev/null | wc -l | tr -d ' ')

if [ "$COUNT" -eq 0 ]; then
    if [ "$EXISTING" -gt 0 ]; then
        cat <<EOF
Fejl: BungeeCord/ er ikke længere foran $BASE, men patches/ indeholder $EXISTING patch(es).

    Det betyder sandsynligvis at BungeeCord/ er blevet nulstillet, og at
    patches/ er den ENESTE kopi af ændringerne. Intet er slettet.

    Gendan BungeeCord/ fra patches:

        git -C BungeeCord reset --hard $BASE
        git -C BungeeCord am --3way $PATCHES/*.patch

EOF
        exit 1
    fi
    echo "Ingen ændringer i forhold til $BASE - intet at eksportere."
    exit 0
fi

echo "==> Eksporterer $COUNT commit(s) fra BungeeCord/ til patches/"

# Generer i en midlertidig mappe og verificér antallet FØR vi rører patches/.
# Rettes der bare efter, kan et uheld slette den eneste kopi af ændringerne.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git format-patch -q "$BASE"..HEAD -o "$TMP"

GENERATED=$(ls -1 "$TMP"/*.patch 2>/dev/null | wc -l | tr -d ' ')
if [ "$GENERATED" -ne "$COUNT" ]; then
    echo "Fejl: forventede $COUNT patches, fik $GENERATED. patches/ er urørt."
    exit 1
fi

rm -f "$PATCHES"/*.patch
mv "$TMP"/*.patch "$PATCHES/"

echo ""
echo "Patches:"
ls -1 "$PATCHES"

echo ""
echo "Verificér at de stadig applicerer rent oven på en ren upstream:"
echo "    ./scripts/build.sh"