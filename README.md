# MultiCord

A BungeeCord fork focused on **chained proxy support** and **application-layer DDoS protection**.

## Features

### Chained Proxy Support
MultiCord can run behind another BungeeCord/MultiCord proxy that has `ip_forward: true`.
List that proxy under `chained_proxy.trusted_proxies` in `multicord.yml` (IP, CIDR or
hostname). A connection from a trusted proxy has its forwarded identity accepted: Mojang
authentication is skipped, and the player's address becomes the forwarded one, so plugins,
bans and this proxy's own `ip_forward` see the player instead of the proxy in front. An
address the front proxy rewrites (for example to mask it) therefore reaches the backend.

Every other connection authenticates normally, so players can still join the proxy
directly. The list is empty by default, which means nothing is trusted.

- Hostnames are resolved at startup and every minute, off the connection path. A failed
  lookup keeps the last known addresses. A provider can move its front proxy by changing DNS.
- Trusted proxies bypass `connection_throttle`, since every player behind them shares one
  address. The anti-bot guard judges them by their forwarded address instead.
- Only list proxies you trust: a trusted proxy can log in as any player.

### Proxy Commands per Server

A plugin can turn proxy commands off for players on one server with
`ServerInfo.setDisabledCommands(...)`. A command that is off there is not run by the
proxy but sent on to the server, so a game server can keep its own `/server` or
`/start`. It is also left out of the proxy's entries in the client's command list and
tab completion. Names are lowercase command names or aliases; the global
`disabled_commands` in `config.yml` still applies on top.

The list takes effect for the next command a player sends. The command list a client
shows is sent when it joins a server, so it updates on the next join. Nothing is
stored by MultiCord: the plugin sets the list whenever it builds the `ServerInfo`.

### Commands Without Permission

When a player runs a proxy command they have no permission for, it is sent on to the
server they are on, as if the proxy did not have it. The server runs its own command of
that name, or answers that it does not know it. Tab completion goes the same way. Set
`commands.forward_without_permission: false` in `multicord.yml` to have the proxy tell the
player they have no permission instead, as BungeeCord does.

The server sees the whole line. A plugin keeps a command with private arguments on the
proxy by returning `false` from `Command.isForwardedWithoutPermission()`.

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
  support: true                     # Accept forwarded identity from trusted_proxies
  trusted_proxies: []               # IPs, CIDR or hostnames of the proxies in front of us
  support_downstream: false         # Are we in front of another proxy?
  handshake_max_length: 255         # Auto-raised to 2048 when support=true and trusted_proxies is set

commands:
  forward_without_permission: true  # The server gets commands a player may not use on the proxy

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

On Windows PowerShell, `.\scripts\build.ps1` does the same.

Requires JDK 21, git and Maven. The script clones upstream BungeeCord into `work/`,
applies `patches/` and builds `work/BungeeCord/bootstrap/target/MultiCord-*.jar`.
It runs Maven `install`, so the API and the other modules stay in `~/.m2` and
`mavenLocal()` works without network.

### Using the API

Locally, after building, add `mavenLocal()` and depend on
`net.md-5:bungeecord-api:26.1-R0.1-SNAPSHOT` with scope `provided`.

Shared builds come from [JitPack](https://jitpack.io), which builds this repo
directly from git tags - no credentials:

```xml
<repository>
    <id>jitpack</id>
    <url>https://jitpack.io</url>
</repository>
```

```xml
<dependency>
    <groupId>com.github.mchub-dk.MultiCord</groupId>
    <artifactId>bungeecord-api</artifactId>
    <version>1.0.0</version> <!-- tag, commit hash or master-SNAPSHOT -->
    <scope>provided</scope>
</dependency>
```

The first request for a version triggers the build on JitPack; track it at
`https://jitpack.io/#mchub-dk/MultiCord`. `jitpack.yml` runs `scripts/build.sh`,
and the root `pom.xml` exists only so JitPack can find the artifacts in `~/.m2`.

### Releases

Releases use MultiCord's own semver: tags are `MAJOR.MINOR.PATCH` (`1.0.0`,
`1.1.0`, ...), independent of the BungeeCord version. The upstream base is
noted in the release notes. Pushing a tag builds the proxy jar and attaches
it to a GitHub Release:

```bash
git tag 1.0.0
git push origin 1.0.0
```

JitPack builds the API from the same tag. Download `MultiCord-*.jar` from the
Releases page and run it like BungeeCord:

```bash
java -jar MultiCord-*.jar
```

It needs Java 17+ and a `config.yml` next to it (written on first start). The jar
name carries the internal BungeeCord version (e.g. `MultiCord-26.1-R0.1-SNAPSHOT.jar`),
not the release tag. In MCHub the jar is renamed to `bungee.jar` (see MCHub's `SETUP.md`).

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
`.github/workflows/publish.yml` builds the proxy jar on `master` and cuts a Release for tags.
The API is published by JitPack from the same tags - no separate publish step.

### License

MultiCord is a set of patches on [BungeeCord](https://github.com/SpigotMC/BungeeCord)
and is released under BungeeCord's own license (BSD-style, with an added clause on
commercial hosting services). See `LICENSE`.
