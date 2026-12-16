#!/usr/bin/env bash
#
# MultiCord chained-proxy test
#
#   ./test/run-test.sh
#
# Starter den patchede proxy med forskellige config-flag og sender en
# syntetisk klient der ligner en upstream proxy, som har forwardet
# spilleridentitet. Derefter kontrolleres om proxyen:
#
#   1. springer Mojang-autentisering over   (vi modtager IKKE EncryptionRequest)
#   2. stadig autentiserer normalt          (vi modtager EncryptionRequest)
#
# Punkt 2 er lige sa vigtig som 1: parseren skal fejle LUKKET, saa en
# Forge-klient eller en vilkaerlig streng ikke kan slaae auth fra ved et uheld.
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/work/BungeeCord"
JAR="$(ls -t "$WORK"/bootstrap/target/MultiCord-*.jar 2>/dev/null | head -1)"
RUN="$ROOT/test/.run"
# Egne porte, så denne test kan køre side om side med run-chain-test.sh
PORT=25587
DEAD_PORT=25586

if [ ! -f "$JAR" ]; then
    echo "Fejl: proxy-jar ikke fundet. Koer foerst ./scripts/build.sh"
    exit 1
fi

# classpath til protokollen, saa proben kan bruge BungeeCords egne pakker
mkdir -p "$RUN"
if [ ! -s "$RUN/cp.txt" ]; then
    # proxy-modulet, ikke parent: det er det der har netty paa classpath
    ( cd "$WORK/proxy" && mvn -q -B dependency:build-classpath \
        -Dmdep.outputFile="$RUN/cp.txt" -Dmdep.includeScope=runtime >/dev/null 2>&1 )
fi
if [ ! -s "$RUN/cp.txt" ]; then
    echo "Fejl: kunne ikke bygge classpath."
    echo "Kør ./scripts/build.sh først - den installer modulerne i det lokale repo."
    exit 1
fi
CP="$WORK/protocol/target/classes:$WORK/api/target/classes:$WORK/proxy/target/classes:$(cat "$RUN/cp.txt")"

# Ryd processer fra en tidligere kørsel der stadig holder porten
if command -v powershell >/dev/null 2>&1; then
    powershell -NoProfile -Command "
        Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
            Where-Object { \$_.LocalPort -eq $PORT } |
            ForEach-Object { Stop-Process -Id \$_.OwningProcess -Force -ErrorAction SilentlyContinue }
    " >/dev/null 2>&1
    sleep 1
fi

echo "==> Kompilerer proben"
if ! javac -nowarn -cp "$CP" -d "$RUN" "$ROOT/test/ChainedProxyProbe.java" 2>"$RUN/javac.log"; then
    echo "Fejl: proben kompilerede ikke:"
    sed 's/^/    /' "$RUN/javac.log"
    exit 1
fi

# ---- hjælpefunktioner ------------------------------------------------------

write_config() { # $1 = chained_proxy.support (true|false), $2 = trusted_proxies (YAML-liste)
    cat > "$RUN/config.yml" <<EOF
online_mode: true
ip_forward: true
prevent_proxy_connections: false
listeners:
- host: 127.0.0.1:$PORT
  motd: 'MultiCord chained proxy test'
  players: 100
  default_server: lobby
servers:
  lobby:
    address: 127.0.0.1:$DEAD_PORT
    restricted: false
EOF

    # MultiCord's own settings live in multicord.yml, not config.yml.
    cat > "$RUN/multicord.yml" <<EOF
chained_proxy:
  support: $1
  support_downstream: false
  trusted_proxies: $2
EOF
}

start_proxy() {
    kill_port
    : > "$RUN/proxy.log"
    ( cd "$RUN" && exec java -jar "$JAR" >> "$RUN/proxy.log" 2>&1 & echo $! > "$RUN/pid" )
    for _ in $(seq 1 40); do
        if grep -q "Listening on" "$RUN/proxy.log" 2>/dev/null; then
            return 0
        fi
        sleep 0.5
    done
    return 1
}

# Dræb efter PID OG efter hvad der lytter på porten. PID'en fra
# ( ... & echo $! ) er ikke altid java-processen, så porten kan blive
# bundet og give "Address already in use" i næste scenarie.
kill_port() {
    command -v powershell >/dev/null 2>&1 || return 0
    powershell -NoProfile -Command "
        Get-NetTCPConnection -State Listen -LocalPort $PORT -ErrorAction SilentlyContinue |
            ForEach-Object { Stop-Process -Id \$_.OwningProcess -Force -ErrorAction SilentlyContinue }
    " >/dev/null 2>&1
}

stop_proxy() {
    if [ -f "$RUN/pid" ]; then
        kill -9 "$(cat "$RUN/pid")" 2>/dev/null
        rm -f "$RUN/pid"
    fi
    wait 2>/dev/null
    kill_port
    sleep 1
}

cleanup() {
    local code=$?
    stop_proxy
    exit $code
}
trap cleanup EXIT INT TERM

# $1 = label, $2 = chained_proxy_support, $3 = probe mode, $4 = forventet exit,
# $5 = trusted_proxies (standard: probens egen adresse, 127.0.0.1)
scenario() {
    local label="$1" flag="$2" mode="$3" expected="$4" trusted="${5:-[127.0.0.1]}"

    printf '\n%s\n' "--- $label (chained_proxy_support=$flag, mode=$mode, trusted=$trusted)"

    write_config "$flag" "$trusted"

    if ! start_proxy; then
        echo "  KUNNE IKKE STARTE PROXYEN:"
        tail -20 "$RUN/proxy.log" | sed 's/^/    /'
        return 1
    fi

    local out rc
    out=$(java -cp "$RUN:$CP" ChainedProxyProbe 127.0.0.1 "$PORT" 765 TestPlayer "$mode" 2>&1)
    rc=$?

    echo "$out" | sed 's/^/  /'

    stop_proxy

    if [ "$rc" -eq "$expected" ]; then
        echo "  OK"
        return 0
    fi
    echo "  FEJL - forventede exit $expected, fik $rc"
    return 1
}

# ---- testene ----------------------------------------------------------------

PASS=0
FAIL=0

echo "=============================================="
echo " MultiCord - chained proxy test"
echo "=============================================="

scenario "Gyldig data m. properties, chaining ON"  true  valid   0 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Gyldig data u. properties, chaining ON"  true  noprops 0 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Ugyldig tail, chaining ON"              true  garbage 3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Forge FML-token, chaining ON"           true  fml     3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Gyldig data, chaining OFF"              false valid   3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Ingen tail"                             true  plain   3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
# Gyldig data fra en adresse der ikke står i trusted_proxies må aldrig springe Mojang over:
# ellers kunne enhver der når proxyen direkte logge ind som hvem som helst.
scenario "Gyldig data, ukendt afsender"           true  valid   3 '[203.0.113.10]' && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Gyldig data, tom trusted_proxies"       true  valid   3 '[]'             && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Gyldig data, betroet via vaertsnavn"    true  valid   0 '[localhost]'    && PASS=$((PASS+1)) || FAIL=$((FAIL+1))

echo ""
echo "=============================================="
echo " Bestaaet: $PASS   Fejlet: $FAIL"
echo "=============================================="

[ "$FAIL" -eq 0 ]