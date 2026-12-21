#!/usr/bin/env bash
#
# MultiCord - real two-proxy chain test
#
#   ./test/run-chain-test.sh
#
#   Probe ──▶ A  offline mode, ip_forward     :25577
#              │
#              └──▶ B  online_mode + chained_proxy_support  :25578
#                        │
#                        └──▶ FakeBackend                   :25566
#
# Each proxy is a real instance of the patched jar, so B receives a
# handshake format that works in reality - not something the test assumes.
#
# Proves:
#   1. B skips Mojang authentication      otherwise the player dies
#   2. the identity survives the whole chain   the UUID in FakeBackend
#      matches the one A forwarded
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
# The player connects to A from 127.0.0.2, so A sees the player on a different
# address than the one B sees A on (127.0.0.1). Only that way can the test see
# whether B forwards the player's address or A's.
PLAYER_HOST=127.0.0.2

if [ ! -f "$JAR" ]; then
    echo "Error: proxy jar not found. Run ./scripts/build.sh first"
    exit 1
fi

# Clean up after an earlier failed run. We find the processes via the ports
# they have bound, because jps does not see them from Git Bash, and because
# Windows otherwise says "used by another process" the next time the jar is cleaned.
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
    echo "Error: could not build classpath. Is maven on PATH?"
    exit 1
fi
CP="$WORK/protocol/target/classes:$WORK/api/target/classes:$WORK/proxy/target/classes:$(cat "$RUN/cp.txt")"

echo "==> Compiling test tools"
if ! javac -nowarn -cp "$CP" -d "$RUN" "$ROOT/test/FakeBackend.java" "$ROOT/test/ChainedProxyProbe.java" 2>"$RUN/javac.log"; then
    echo "Error: the test tools did not compile:"
    cat "$RUN/javac.log" | sed 's/^/    /'
    exit 1
fi

# ---- setup ------------------------------------------------------------------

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
    echo "  timeout: $3 did not come up"
    tail -15 "$2" 2>/dev/null | sed 's/^/    /'
    return 1
}

# --- FakeBackend
java -cp "$RUN:$CP" FakeBackend "$P_BACKEND" "$VERSION" "$RUN/backend-report.txt" \
    > "$RUN/backend.log" 2>&1 &
echo $! > "$RUN/backend.pid"
sleep 1

# --- B: the proxy we actually want to test (online mode + chained proxy support)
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
# B only trusts A, which connects from 127.0.0.1.
cat > "$RUN/downstream/multicord.yml" <<EOF
chained_proxy:
  support: true
  trusted_proxies:
    - 127.0.0.1
EOF
( cd "$RUN/downstream" && exec java -jar "$JAR" > "$RUN/downstream.log" 2>&1 & echo $! > "$RUN/downstream.pid" )
wait_for_port "$P_DOWNSTREAM" "$RUN/downstream.log" "B (downstream)" || exit 1

# --- A: upstream proxy, offline mode, forwards identity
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

# --- run
echo ""
echo "==> Probe connecting to A ($P_UPSTREAM) as '$USERNAME'"
java -Dprobe.bind="$PLAYER_HOST" -cp "$RUN:$CP" ChainedProxyProbe 127.0.0.1 "$P_UPSTREAM" "$VERSION" "$USERNAME" plain 10 \
    2>&1 | tee "$RUN/probe.out" | sed 's/^/   /'

sleep 2

# ---- verdict ---------------------------------------------------------------
echo ""
echo "=============================================="
echo " Result"
echo "=============================================="

EXPECTED=$(sed -n 's/^offline-uuid=//p' "$RUN/probe.out" 2>/dev/null)
if [ -z "$EXPECTED" ]; then
    echo "  Could not read probe output"
    exit 1
fi

if [ ! -f "$RUN/backend-report.txt" ]; then
    echo "  FAIL - FakeBackend never received a connection."
    echo "         That means B did not let the player through."
    echo ""
    echo "  --- B's log (last 20 lines) ---"
    tail -20 "$RUN/downstream.log" | sed 's/^/    /'
    exit 1
fi

RECEIVED_HOST=$(sed -n 's/^host=//p' "$RUN/backend-report.txt")
# last field in the <NUL>-separated string; cut cannot use \0 as delimiter
RECEIVED_UUID=$(echo "$RECEIVED_HOST" | sed 's/.*<NUL>//')
RECEIVED_NAME=$(sed -n 's/^name=//p' "$RUN/backend-report.txt")

echo "  name in the chain : $RECEIVED_NAME"
echo "  UUID forwarded    : $EXPECTED"
echo "  UUID received     : $RECEIVED_UUID"
echo ""

OK=1

if [ "$RECEIVED_UUID" = "$EXPECTED" ]; then
    echo "  [OK] The identity survived the whole chain"
else
    echo "  [FAIL] UUID does not match"
    OK=0
fi

# The address A saw the player on, from A's "[/ip:port] <-> InitialHandler has connected".
PLAYER_IP=$(sed -n 's|.*\[/\([0-9.]*\):[0-9]*\] <-> InitialHandler has connected.*|\1|p' "$RUN/upstream.log" | head -1)
# The address in B's ip_forward to the backend: the field before the UUID.
RECEIVED_IP=$(echo "$RECEIVED_HOST" | awk -F'<NUL>' '{ print $(NF-1) }')
echo "  IP set by A       : ${PLAYER_IP:-?}"
echo "  IP received       : $RECEIVED_IP"

if [ -n "$PLAYER_IP" ] && [ "$RECEIVED_IP" = "$PLAYER_IP" ]; then
    echo "  [OK] The player's address came all the way through, not A's"
else
    echo "  [FAIL] The backend did not get the address A saw the player on"
    OK=0
fi

if grep -q "identity forwarded by an upstream proxy" "$RUN/downstream.log" 2>/dev/null; then
    echo "  [OK] B logged that it recognised the forwarded identity"
else
    echo "  [INFO] B's FINE log line is not enabled (expected - it needs FINE level)"
fi

if grep -qi "sessionserver\|mojang_fail" "$RUN/downstream.log" 2>/dev/null; then
    echo "  [FAIL] B tried to authenticate against Mojang"
    OK=0
else
    echo "  [OK] B did not contact Mojang - auth was skipped"
fi

echo "=============================================="
exit $(( 1 - OK ))
