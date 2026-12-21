#!/usr/bin/env bash
#
# MultiCord chained-proxy test
#
#   ./test/run-test.sh
#
# Starts the patched proxy with different config flags and sends a
# synthetic client that looks like an upstream proxy which forwarded
# player identity. Then it checks whether the proxy:
#
#   1. skips Mojang authentication      (we do NOT receive EncryptionRequest)
#   2. still authenticates normally     (we DO receive EncryptionRequest)
#
# Point 2 is as important as 1: the parser must fail CLOSED, so a
# Forge client or an arbitrary string cannot turn auth off by accident.
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/work/BungeeCord"
JAR="$(ls -t "$WORK"/bootstrap/target/MultiCord-*.jar 2>/dev/null | head -1)"
RUN="$ROOT/test/.run"
# Own ports, so this test can run alongside run-chain-test.sh
PORT=25587
DEAD_PORT=25586

if [ ! -f "$JAR" ]; then
    echo "Error: proxy jar not found. Run ./scripts/build.sh first"
    exit 1
fi

# classpath for the protocol, so the probe can use BungeeCord's own packets
mkdir -p "$RUN"
if [ ! -s "$RUN/cp.txt" ]; then
    # the proxy module, not the parent: it is the one with netty on the classpath
    ( cd "$WORK/proxy" && mvn -q -B dependency:build-classpath \
        -Dmdep.outputFile="$RUN/cp.txt" -Dmdep.includeScope=runtime >/dev/null 2>&1 )
fi
if [ ! -s "$RUN/cp.txt" ]; then
    echo "Error: could not build classpath."
    echo "Run ./scripts/build.sh first - it installs the modules in the local repo."
    exit 1
fi
CP="$WORK/protocol/target/classes:$WORK/api/target/classes:$WORK/proxy/target/classes:$(cat "$RUN/cp.txt")"

# Clear processes from an earlier run that still hold the port
if command -v powershell >/dev/null 2>&1; then
    powershell -NoProfile -Command "
        Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
            Where-Object { \$_.LocalPort -eq $PORT } |
            ForEach-Object { Stop-Process -Id \$_.OwningProcess -Force -ErrorAction SilentlyContinue }
    " >/dev/null 2>&1
    sleep 1
fi

echo "==> Compiling the probe"
if ! javac -nowarn -cp "$CP" -d "$RUN" "$ROOT/test/ChainedProxyProbe.java" 2>"$RUN/javac.log"; then
    echo "Error: the probe did not compile:"
    sed 's/^/    /' "$RUN/javac.log"
    exit 1
fi

# ---- helpers ----------------------------------------------------------------

write_config() { # $1 = chained_proxy.support (true|false), $2 = trusted_proxies (YAML list)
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

# Kill by PID AND by whatever is listening on the port. The PID from
# ( ... & echo $! ) is not always the java process, so the port can stay
# bound and give "Address already in use" in the next scenario.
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

# $1 = label, $2 = chained_proxy_support, $3 = probe mode, $4 = expected exit,
# $5 = trusted_proxies (default: the probe's own address, 127.0.0.1)
scenario() {
    local label="$1" flag="$2" mode="$3" expected="$4" trusted="${5:-[127.0.0.1]}"

    printf '\n%s\n' "--- $label (chained_proxy_support=$flag, mode=$mode, trusted=$trusted)"

    write_config "$flag" "$trusted"

    if ! start_proxy; then
        echo "  COULD NOT START THE PROXY:"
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
    echo "  FAIL - expected exit $expected, got $rc"
    return 1
}

# ---- the tests ---------------------------------------------------------------

PASS=0
FAIL=0

echo "=============================================="
echo " MultiCord - chained proxy test"
echo "=============================================="

scenario "Valid data w. properties, chaining ON"   true  valid   0 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Valid data w/o properties, chaining ON"  true  noprops 0 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Invalid tail, chaining ON"               true  garbage 3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Forge FML token, chaining ON"            true  fml     3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Valid data, chaining OFF"                false valid   3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "No tail"                                true  plain   3 && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
# Valid data from an address not in trusted_proxies must never skip Mojang:
# otherwise anyone reaching the proxy directly could log in as anyone.
scenario "Valid data, unknown sender"              true  valid   3 '[203.0.113.10]' && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Valid data, empty trusted_proxies"       true  valid   3 '[]'             && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
scenario "Valid data, trusted via hostname"        true  valid   0 '[localhost]'    && PASS=$((PASS+1)) || FAIL=$((FAIL+1))

echo ""
echo "=============================================="
echo " Passed: $PASS   Failed: $FAIL"
echo "=============================================="

[ "$FAIL" -eq 0 ]
