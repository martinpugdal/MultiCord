#!/usr/bin/env bash
#
# MultiCord build
#
#   1. fetches the latest upstream BungeeCord
#   2. applies patches/ on a clean copy
#   3. builds and installs into ~/.m2
#
#   ./scripts/build.sh
#
# Updating BungeeCord happens by running this again - it always resets to the
# latest upstream and re-applies the patches. A patch that cannot be applied
# cleanly stops the script with a conflict, which can then be resolved normally
# and re-run:
#
#   cd work/BungeeCord && git am --continue
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/work/BungeeCord"
PATCHES="$ROOT/patches"
UPSTREAM="https://github.com/SpigotMC/BungeeCord.git"

echo "==> Preparing upstream"
mkdir -p "$ROOT/work"
if [ ! -d "$WORK/.git" ]; then
    git clone "$UPSTREAM" "$WORK"
else
    git -C "$WORK" fetch origin
fi

cd "$WORK"

echo "==> Resetting to the latest upstream/master"
# work/ is disposable: clean up after an earlier build or an interrupted git am
git am --abort >/dev/null 2>&1 || true
git reset --hard -q
git checkout -q -B multicord origin/master
git reset --hard -q origin/master

git config user.email "dev@multicord.local"
git config user.name "MultiCord"

echo "==> Applying patches"
if ! git am --3way "$PATCHES"/*.patch; then
    cat <<'EOF'

!!! Patch conflict !!!

    patches/ could not be applied cleanly on this version of BungeeCord.

    How to resolve it:

        cd work/BungeeCord
        #   fix the files with conflict markers, then:
        git add <files>
        git am --continue

    And when you are done, run again:

        ./scripts/build.sh

    If upstream changed something that does not look like a real conflict,
    consider taking that change into the corresponding patch instead of
    patching it in work/ - work/ is disposable, only patches/ is the truth.

EOF
    exit 1
fi

# Apply rebrand changes directly with sed (avoids patch format issues)
echo "==> Applying rebranding"
sed -i 's/<finalName>[^<]*<\/finalName>/<finalName>MultiCord-${project.version}<\/finalName>/' bootstrap/pom.xml
sed -i 's/BungeeCord requires Java 17/MultiCord requires Java 17/' bootstrap/src/main/java/net/md_5/bungee/Bootstrap.java
sed -i 's/BungeeCord Logger Thread/MultiCord Logger Thread/' log/src/main/java/net/md_5/bungee/log/LogDispatcher.java
sed -i 's/<name>BungeeCord-Proxy<\/name>/<name>MultiCord-Proxy<\/name>/' proxy/pom.xml
sed -i 's/Cannot use BungeeCord in directory with ! in path\./Cannot use MultiCord in directory with ! in path./' proxy/src/main/java/net/md_5/bungee/BungeeCord.java
sed -i 's/return "BungeeCord";/return "MultiCord";/' proxy/src/main/java/net/md_5/bungee/BungeeCord.java
sed -i 's/Enabled BungeeCord version/Enabled MultiCord version/' proxy/src/main/java/net/md_5/bungee/BungeeCordLauncher.java
sed -i 's/This server is running BungeeCord version/This server is running MultiCord version/' proxy/src/main/java/net/md_5/bungee/command/CommandBungee.java
sed -i 's/BungeeCord has been reloaded\./MultiCord has been reloaded./g' proxy/src/main/java/net/md_5/bungee/command/CommandReload.java
sed -i 's/Please restart BungeeCord ASAP\./Please restart MultiCord ASAP./' proxy/src/main/java/net/md_5/bungee/command/CommandReload.java
sed -i 's/Just another BungeeCord - Forced Host/Just another MultiCord - Forced Host/' proxy/src/main/java/net/md_5/bungee/conf/YamlConfig.java
sed -i 's/Another Bungee server/Another MultiCord server/' proxy/src/main/java/net/md_5/bungee/conf/YamlConfig.java

echo "==> Building"
# install, not just package: the test tools in test/ must be able to resolve
# the sibling modules (bungeecord-api, bungeecord-protocol, ...) from the local repo.
MVN_CMD="$ROOT/tools/apache-maven-3.9.11/bin/mvn"
[ -f "$MVN_CMD" ] || MVN_CMD=mvn
"$MVN_CMD" -B -DskipTests clean install

# The rebranding only exists for the jar - undo it so work/ is clean again
# (export-patches.sh refuses to export from a dirty tree).
git checkout -- .

VERSION="$(sed -n 's:.*<version>\(.*\)</version>.*:\1:p' "$WORK/bootstrap/pom.xml" | head -1)"
JAR="$WORK/bootstrap/target/MultiCord-$VERSION.jar"
if [ -f "$JAR" ]; then
    echo ""
    echo "Done: $JAR"
else
    echo ""
    echo "Build finished, but the jar was not found where expected."
fi
