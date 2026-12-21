#!/usr/bin/env bash
#
# MultiCord Guard integration test
#
#   ./test/run-guard-test.sh
#
# Sends real login attempts at a proxy with the guard enabled and counts how
# many get through. The proxy runs online_mode, so an accepted attempt is one
# that receives an EncryptionRequest - no backend needed.
#
# Every signal has a control that MUST get through. Without it, a dead
# proxy or probe would look like a guard that refuses.
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$ROOT/work/BungeeCord"
JAR="$(ls -t "$WORK"/bootstrap/target/MultiCord-*.jar 2>/dev/null | head -1)"
RUN="$ROOT/test/.guard"
PORT=25597
VERSION=769

if [ ! -f "$JAR" ]; then
    echo "Error: proxy jar not found. Run ./scripts/build.sh first"
    exit 1
fi

mkdir -p "$RUN"
if [ ! -s "$RUN/cp.txt" ]; then
    ( cd "$WORK/proxy" && mvn -q -B dependency:build-classpath \
        -Dmdep.outputFile="$RUN/cp.txt" -Dmdep.includeScope=runtime >/dev/null 2>&1 )
fi
if [ ! -s "$RUN/cp.txt" ]; then
    echo "Error: could not build classpath. Is maven on PATH?"
    exit 1
fi
CP="$WORK/protocol/target/classes:$WORK/api/target/classes:$WORK/proxy/target/classes:$(cat "$RUN/cp.txt")"

echo "==> Compiling the probe"
if ! javac -nowarn -encoding UTF-8 -cp "$CP" -d "$RUN" "$ROOT/test/GuardProbe.java" 2>"$RUN/javac.log"; then
    echo "Error: the probe did not compile:"
    sed 's/^/    /' "$RUN/javac.log"
    exit 1
fi

# connection_throttle is off: it would refuse before the guard sees anything.
cat > "$RUN/config.yml" <<YAML
online_mode: true
connection_throttle: -1
listeners:
- host: 127.0.0.1:$PORT
  motd: guard
  default_server: lobby
servers:
  lobby:
    address: 127.0.0.1:25596
    restricted: false
YAML

PROXY_PID=""

stop_proxy() {
    if [ -n "$PROXY_PID" ]; then
        kill -9 "$PROXY_PID" 2>/dev/null
        wait "$PROXY_PID" 2>/dev/null
        PROXY_PID=""
    fi
}
trap stop_proxy EXIT

# Budgets are high by default, so each scenario can only trigger its own signal.
# $1 = enabled  $2 = connections_per_second  $3 = handshake_ms  $4 = accounts_per_address
start_proxy() {
    stop_proxy
    cat > "$RUN/multicord.yml" <<YAML
antibot:
  enabled: $1
  verdict:
    refuse_at: 5.0
    ban_at: 10.0
  budget:
    connections_per_second: $2
    pings_per_second: 1
    handshake_ms: $3
    accounts_per_address: $4
  lists:
    name_blocklist: ["badbot0", "spam*", "*_raid*"]
YAML
    cd "$RUN" || exit 1
    : > proxy.log
    java -jar "$JAR" > proxy.log 2>&1 < /dev/null &
    PROXY_PID=$!
    for _ in $(seq 1 60); do
        if grep -q "Listening on" proxy.log; then
            return 0
        fi
        sleep 0.5
    done
    echo "  COULD NOT START THE PROXY:"
    tail -20 proxy.log | sed 's/^/    /'
    exit 1
}

PASS=0
FAIL=0

# $1 = name  $2 = count  $3 = name prefix  $4 = hold in ms
# $5 = minimum accepted  $6 = maximum accepted
expect() {
    local out accepted
    out=$(java -cp "$RUN:$CP" GuardProbe 127.0.0.1 "$PORT" "$VERSION" "$2" 0 "$3" "$4" 2>&1)
    accepted=$(echo "$out" | sed -n 's/^RESULT accepted=\([0-9]*\).*/\1/p')
    if [ -n "$accepted" ] && [ "$accepted" -ge "$5" ] && [ "$accepted" -le "$6" ]; then
        echo "  OK    $1: $accepted of $2 accepted"
        PASS=$((PASS+1))
    else
        echo "  FAIL  $1: expected $5-$6 of $2 accepted"
        echo "$out" | tail -15 | sed 's/^/          /'
        tail -10 "$RUN/proxy.log" | sed 's/^/          proxy: /'
        FAIL=$((FAIL+1))
    fi
}

echo "=== MultiCord Guard Integration Test ==="

echo "--- Velocity (budget 2/s)"
start_proxy false 2 60000 1000
expect "control, guard off" 20 Flood 0 20 20
start_proxy true 2 60000 1000
expect "20 connections in a row" 20 Flood 0 1 10

echo "--- Handshake latency (budget 1000 ms)"
start_proxy true 1000 1000 1000
expect "control, fast handshake" 1 Quick 0 1 1
expect "handshake after 2500 ms" 1 Slow 2500 0 0

echo "--- Name blocklist (badbot0, spam*, *_raid*)"
start_proxy true 1000 60000 1000
expect "control, ordinary name" 1 Player 0 1 1
expect "control, spam in the middle of the name" 1 NoSpam 0 1 1
expect "blocked name" 1 badbot 0 0 0
# New proxy for each: the address is banned after the first refusal.
start_proxy true 1000 60000 1000
expect "wildcard at the end, different casing" 1 SpamBot 0 0 0
start_proxy true 1000 60000 1000
expect "wildcard at both ends" 1 x_raid 0 0 0

echo "--- Account fanout (budget 2)"
start_proxy true 1000 60000 2
expect "5 names from the same address" 5 Alt 0 2 2

echo ""
echo "Passed: $PASS   Failed: $FAIL"
[ "$FAIL" -eq 0 ]
