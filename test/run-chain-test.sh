#!/usr/bin/env bash
#
# MultiCord - rigtig to-proxy kædetest
#
#   ./test/run-chain-test.sh
#
#   Probe ──▶ A  offline mode, ip_forward     :25577
#              │
#              └──▶ B  online_mode + chained_proxy_support  :25578
#                        │
#                        └──▶ FakeBackend                   :25566
#
# Hver proxy er en rigtig instans af den patchede jar, så B modtager et
# handshake-format der virker i virkeligheden - ikke noget testen antager.
#
# Beviser:
#   1. B springer Mojang-autentisering over   ellers dør spilleren
#   2. identiteten overlever hele kæden      UUID'et i FakeBackend
#      matcher det A videresendte
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/work/BungeeCord"
JAR="$(ls -t "$WORK"/bootstrap/target/MultiCord-*.jar 2>/dev/null | head -1)"
RUN="$ROOT/test/.chain"
P_BACKEND=25566
P_DOWNSTREAM=25578
P_UPSTREAM=25577
VERSION=765
USERNAME=TestPlayer
# Spilleren forbinder til A fra 127.0.0.2, så A ser spilleren på en anden adresse
# end den, B ser A på (127.0.0.1). Kun sådan kan testen se, om B videresender
# spillerens adresse eller A's.
PLAYER_HOST=127.0.0.2

if [ ! -f "$JAR" ]; then
    echo "Fejl: proxy-jar ikke fundet. Koer foerst ./scripts/build.sh"
    exit 1
fi

# Ryd efter en tidligere, mislykket kørsel. Vi finder processerne via de porte
# de har bundet, fordi jps ikke ser dem fra Git Bash, og fordi Windows ellers
# giver "bruges af en anden proces" næste gang jar'en skal renses.
if command -v powershell >/dev/null 2>&1; then
    powershell -NoProfile -Command "
        Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
            Where-Object { \$_.LocalPort -in $P_BACKEND,$P_DOWNSTREAM,$P_UPSTREAM } |
            ForEach-Object { Stop-Process -Id \$_.OwningProcess -Force -ErrorAction SilentlyContinue }
    " >/dev/null 2>&1
    sleep 1
    rm -rf "$RUN" 2>/dev/null
fi
mkdir -p "$RUN"

# ---- classpath --------------------------------------------------------------
if [ ! -s "$RUN/cp.txt" ]; then
    ( cd "$WORK/proxy" && mvn -q -B dependency:build-classpath \
        -Dmdep.outputFile="$RUN/cp.txt" -Dmdep.includeScope=runtime >/dev/null 2>&1 )
fi
if [ ! -s "$RUN/cp.txt" ]; then
    echo "Fejl: kunne ikke bygge classpath. Er maven paa PATH?"
    exit 1
fi
CP="$WORK/protocol/target/classes:$WORK/api/target/classes:$WORK/proxy/target/classes:$(cat "$RUN/cp.txt")"

echo "==> Kompilerer testværktøjer"
if ! javac -nowarn -cp "$CP" -d "$RUN" "$ROOT/test/FakeBackend.java" "$ROOT/test/ChainedProxyProbe.java" 2>"$RUN/javac.log"; then
    echo "Fejl: testværktøjerne kompilerede ikke:"
    cat "$RUN/javac.log" | sed 's/^/    /'
    exit 1
fi

# ---- opsætning --------------------------------------------------------------

cleanup() {
    local code=$?
    for f in "$RUN"/*.pid; do
        [ -f "$f" ] || continue
        kill -9 "$(cat "$f")" 2>/dev/null
        rm -f "$f"
    done
    wait 2>/dev/null
    exit $code
}
trap cleanup EXIT INT TERM

wait_for_port() { # $1 = port, $2 = logfile, $3 = label
    for _ in $(seq 1 60); do
        if grep -qi "listening on" "$2" 2>/dev/null; then
            return 0
        fi
        sleep 0.5
    done
    echo "  timeout: $3 kom ikke op"
    tail -15 "$2" 2>/dev/null | sed 's/^/    /'
    return 1
}

# --- FakeBackend
java -cp "$RUN:$CP" FakeBackend "$P_BACKEND" "$VERSION" "$RUN/backend-report.txt" \
    > "$RUN/backend.log" 2>&1 &
echo $! > "$RUN/backend.pid"
sleep 1

# --- B: den proxy vi faktisk vil teste (online mode + chained proxy support)
mkdir -p "$RUN/downstream"
cat > "$RUN/downstream/config.yml" <<EOF
online_mode: true
ip_forward: true
prevent_proxy_connections: false
listeners:
- host: 127.0.0.1:$P_DOWNSTREAM
  motd: 'B'
  players: 100
  default_server: backend
servers:
  backend:
    address: 127.0.0.1:$P_BACKEND
    restricted: false
EOF
# MultiCord's own settings live in multicord.yml, not config.yml.
# B stoler kun på A, som forbinder fra 127.0.0.1.
cat > "$RUN/downstream/multicord.yml" <<EOF
chained_proxy:
  support: true
  trusted_proxies:
    - 127.0.0.1
EOF
( cd "$RUN/downstream" && exec java -jar "$JAR" > "$RUN/downstream.log" 2>&1 & echo $! > "$RUN/downstream.pid" )
wait_for_port "$P_DOWNSTREAM" "$RUN/downstream.log" "B (downstream)" || exit 1

# --- A: upstream proxy, offline mode, forwarder identitet
mkdir -p "$RUN/upstream"
cat > "$RUN/upstream/config.yml" <<EOF
online_mode: false
ip_forward: true
prevent_proxy_connections: false
listeners:
- host: 127.0.0.1:$P_UPSTREAM
  motd: 'A'
  players: 100
  default_server: b
servers:
  b:
    address: 127.0.0.1:$P_DOWNSTREAM
    restricted: false
EOF
( cd "$RUN/upstream" && exec java -jar "$JAR" > "$RUN/upstream.log" 2>&1 & echo $! > "$RUN/upstream.pid" )
wait_for_port "$P_UPSTREAM" "$RUN/upstream.log" "A (upstream)" || exit 1

# --- kør
echo ""
echo "==> Probe forbinder til A ($P_UPSTREAM) som '$USERNAME'"
java -Dprobe.bind="$PLAYER_HOST" -cp "$RUN:$CP" ChainedProxyProbe 127.0.0.1 "$P_UPSTREAM" "$VERSION" "$USERNAME" plain 10 \
    2>&1 | tee "$RUN/probe.out" | sed 's/^/   /'

sleep 2

# ---- vurder ---------------------------------------------------------------
echo ""
echo "=============================================="
echo " Resultat"
echo "=============================================="

EXPECTED=$(sed -n 's/^offline-uuid=//p' "$RUN/probe.out" 2>/dev/null)
if [ -z "$EXPECTED" ]; then
    echo "  Kunne ikke laese probe-output"
    exit 1
fi

if [ ! -f "$RUN/backend-report.txt" ]; then
    echo "  FEJL - FakeBackend modtog aldrig nogen forbindelse."
    echo "         Det betyder at B ikke slap spilleren gennem."
    echo ""
    echo "  --- B's log (sidste 20 linjer) ---"
    tail -20 "$RUN/downstream.log" | sed 's/^/    /'
    exit 1
fi

RECEIVED_HOST=$(sed -n 's/^host=//p' "$RUN/backend-report.txt")
# sidste felt i den <NUL>-separerede streng; cut kan ikke tage \0 som delimiter
RECEIVED_UUID=$(echo "$RECEIVED_HOST" | sed 's/.*<NUL>//')
RECEIVED_NAME=$(sed -n 's/^name=//p' "$RUN/backend-report.txt")

echo "  navn i kæden      : $RECEIVED_NAME"
echo "  UUID videresendt  : $EXPECTED"
echo "  UUID modtaget     : $RECEIVED_UUID"
echo ""

OK=1

if [ "$RECEIVED_UUID" = "$EXPECTED" ]; then
    echo "  [OK] Identiteten overlevede hele kæden"
else
    echo "  [FEJL] UUID stemmer ikke"
    OK=0
fi

# Den adresse A så spilleren på, fra A's "[/ip:port] <-> InitialHandler has connected".
PLAYER_IP=$(sed -n 's|.*\[/\([0-9.]*\):[0-9]*\] <-> InitialHandler has connected.*|\1|p' "$RUN/upstream.log" | head -1)
# Adressen i B's ip_forward til backend: feltet foer UUID'et.
RECEIVED_IP=$(echo "$RECEIVED_HOST" | awk -F'<NUL>' '{ print $(NF-1) }')
echo "  IP set af A       : ${PLAYER_IP:-?}"
echo "  IP modtaget       : $RECEIVED_IP"

if [ -n "$PLAYER_IP" ] && [ "$RECEIVED_IP" = "$PLAYER_IP" ]; then
    echo "  [OK] Spillerens adresse kom helt frem, ikke A's"
else
    echo "  [FEJL] Backend fik ikke den adresse A saa spilleren paa"
    OK=0
fi

if grep -q "identity forwarded by an upstream proxy" "$RUN/downstream.log" 2>/dev/null; then
    echo "  [OK] B loggede at den genkendte forwarded identitet"
else
    echo "  [INFO] B's FINE-loglinje er ikke aktiveret (forventet - den kræver FINE-niveau)"
fi

if grep -qi "sessionserver\|mojang_fail" "$RUN/downstream.log" 2>/dev/null; then
    echo "  [FEJL] B forsogte at autentisere mod Mojang"
    OK=0
else
    echo "  [OK] B kontaktede ikke Mojang - auth blev sprunget over"
fi

echo "=============================================="
exit $(( 1 - OK ))