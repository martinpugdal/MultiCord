# MultiCord

A BungeeCord fork focused on **chained proxy support** and **application-layer DDoS protection**.

## Features

### Chained Proxy Support
MultiCord is designed to run behind another proxy (BungeeCord, Velocity, Waterfall, etc.).
When `chained_proxy.support: true` in `multicord.yml`, the proxy correctly interprets the
player identity forwarded by the upstream proxy, so authentication works correctly and
the real client IP is available for logging and moderation.

### Anti-Bot Guard (`antibot` section)

A scored, decaying threat model — not a list of independent on/off checks.

| Concept | Description |
|---|---|
| **Providers** | Measure one kind of suspicion (velocity, handshake latency, account fanout, name reputation). Each reports a 0..1 severity. |
| **Weights** | Each provider has a weight (velocity 10, latency 10, accounts 12, names 30). Severity × weight = points. |
| **Decay** | Points lose half their weight every `half_life` ms. A burst clears itself; sustained abuse accumulates. |
| **Thresholds** | `refuse_at` = drop this connection. `ban_at` = block the address for `ban_duration`. |
| **No automatic Bedrock bypass** | The common "Floodgate attribute" check never fires in a standard setup. Whitelist Geyser's ingress IP instead. |

### Config: `multicord.yml`

All MultiCord-specific settings live here — **not** in `config.yml`. This file is written once
(from a bundled template) and **never overwritten**, so your comments and customisations
survive upgrades. Missing options are logged at startup and fall back to code defaults.

```yaml
chained_proxy:
  support: false                    # Are we behind another proxy?
  support_downstream: false         # Are we in front of another proxy?
  handshake_max_length: 255         # Auto-raised to 2048 when support=true

antibot:
  enabled: false                    # Master switch
  verdict:
    refuse_at: 25.0                 # Score to drop a connection
    ban_at: 50.0                    # Score to block the address
    half_life: 30000                # ms for score to lose half its weight
    ban_duration: 600000            # ms to keep an address blocked
    idle_timeout: 600000            # ms before an idle address is forgotten
  budget:
    connections_per_second: 3       # New logins per second per address
    pings_per_second: 3             # Server list pings per second per address
    handshake_ms: 900               # Max handshake round-trip before suspicion
    accounts_per_address: 3         # Max distinct usernames per address
  lists:
    address_whitelist: []           # CIDR, globs, or exact IPs
    name_whitelist: []              # Exact usernames that bypass everything
    name_blocklist: []              # Names or globs, e.g. ["badbot", "spam*"]
  firewall:
    ipset: false                    # Requires Linux, root, ipset binary
    set_name: multicord             # iptables -A INPUT -m set --match-set multicord src -j DROP
```

### Providers

| Provider | Signal | Weight | What it measures |
|---|---|---|---|
| `velocity` | `VELOCITY` | 10 | Connections/sec or pings/sec over budget |
| `handshake_latency` | `HANDSHAKE_LATENCY` | 10 | Handshake round-trip > `handshake_ms` |
| `account_fanout` | `ACCOUNT_FANOUT` | 12 | Distinct usernames from one address > `accounts_per_address` |
| `name_reputation` | `NAME_REPUTATION` | 30 | Username matches `name_blocklist` |

A connection is inspected **twice**: once during handshake (velocity, latency) and once after
the login packet (accounts, names). A per-connection token prevents double-scoring.

### Geyser / Bedrock

**There is no automatic Bedrock detection.** The widely cited "Floodgate attribute" check
sets its attribute on Floodgate's channel — which runs on the *backend* Spigot server.
The BungeeCord proxy never sees that channel, so the check never fires.

**Instead:** Find Geyser's egress IP and add it to `antibot.lists.address_whitelist` (supports CIDR).
That works reliably.

### Building

```bash
./scripts/build.sh
```

Requires JDK 21, git and Maven. The script clones upstream BungeeCord into `work/`,
applies `patches/` and builds `work/BungeeCord/bootstrap/target/MultiCord-*.jar`.

### Testing

```bash
./test/run-chain-test.sh     # Real two-proxy chain
./test/run-test.sh           # Single-proxy scenarios
./test/run-guard-test.sh     # Guard-specific scenarios (see below)
```

#### Guard test (`run-guard-test.sh`)

Sends real protocol packets against a running proxy with the guard enabled:

| Scenario | Config | Expected |
|---|---|---|
| `velocity` | 5 connections in 1s, budget 2/s | All refused after 2 |
| `pass` | Single connection, high budgets | Accepted |

Run manually:
```bash
cd test && ./run-guard-test.sh
```

### CI

GitHub Actions workflow at `.github/workflows/ci.yml` runs the full verify pipeline on every push.

### License

MultiCord is a set of patches on [BungeeCord](https://github.com/SpigotMC/BungeeCord)
and is released under BungeeCord's own license (BSD-style, with an added clause on
commercial hosting services). See `LICENSE`.
