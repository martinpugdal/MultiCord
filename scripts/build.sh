#!/usr/bin/env bash
#
# MultiCord build
#
#   1. henter seneste upstream BungeeCord
#   2. applicerer patches/ paa en ren kopi
#   3. bygger
#
# Opdatering af BungeeCord sker ved at køre denne igen - den resetter
# altid til seneste upstream og applicerer patches paa ny. Patches der
# ikke kan appliceres rent stopper scriptet med en konflikt, saa den
# kan resolves normalt og derefter genkøres:
#
#   cd work/BungeeCord && git am --continue
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/work/BungeeCord"
PATCHES="$ROOT/patches"
UPSTREAM="https://github.com/SpigotMC/BungeeCord.git"

echo "==> Forbereder upstream"
mkdir -p "$ROOT/work"
if [ ! -d "$WORK/.git" ]; then
    git clone "$UPSTREAM" "$WORK"
else
    git -C "$WORK" fetch origin
fi

cd "$WORK"

echo "==> Nulstiller til seneste upstream/master"
# work/ er disposable: ryd op efter et tidligere build eller en afbrudt git am
git am --abort >/dev/null 2>&1 || true
git reset --hard -q
git checkout -q -B multicord origin/master
git reset --hard -q origin/master

git config user.email "dev@multicord.local"
git config user.name "MultiCord"

echo "==> Applicerer patches"
if ! git am --3way "$PATCHES"/*.patch; then
    cat <<'EOF'

!!! Konflikt i patches !!!

    patches/ kunne ikke appliceres rent paa denne version af BungeeCord.

    Sadan loser du den:

        cd work/BungeeCord
        #   ret filerne med conflict-markoerer, saa:
        git add <filer>
        git am --continue

    Og naar du er faerdig, koer igen:

        ./scripts/build.sh

    Hvis upstream har aendret noget der ikke ligner en reel konflikt,
    overvej at tage den aendring med i den tilsvarende patch fremfor
    at lappe den i work/ - work/ er disposable, kun patches/ er sandheden.

EOF
    exit 1
fi

# Apply rebrand changes directly with sed (avoids patch format issues)
echo "==> Applicerer rebranding"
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

echo "==> Bygger"
# install, ikke bare package: testværktøjerne i test/ skal kunne resolve
# sibling-modulerne (bungeecord-api, bungeecord-protocol, ...) fra det lokale repo.
MVN_CMD="$ROOT/tools/apache-maven-3.9.11/bin/mvn"
[ -f "$MVN_CMD" ] || MVN_CMD=mvn
"$MVN_CMD" -B -DskipTests clean install

VERSION="$(sed -n 's:.*<version>\(.*\)</version>.*:\1:p' "$WORK/bootstrap/pom.xml" | head -1)"
JAR="$WORK/bootstrap/target/MultiCord-$VERSION.jar"
if [ -f "$JAR" ]; then
    echo ""
    echo "Færdig: $JAR"
else
    echo ""
    echo "Build gennemført, men jar ikke fundet på forventet sted."
fi