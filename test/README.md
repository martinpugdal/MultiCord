# MultiCord — chained proxy test

Tests that **prove** `chained_proxy_support` works in a real chain of two
BungeeCord instances, instead of assuming the format is right.

## Run first

```bash
./scripts/build.sh      # builds the proxy and installs the modules in the local repo
```

## Two tests

### `run-chain-test.sh` — the important one

```bash
./test/run-chain-test.sh
```

Sets up three things, all real processes:

```
Probe ──▶ A  offline mode, ip_forward       :25577
              │
              └──▶ B  online_mode + chained_proxy_support   :25578
                        │
                        └──▶ FakeBackend                   :25566
```

Each proxy is an instance of the patched jar, so **B receives a handshake format
that works in reality** — not something the test made up.

Proves three things:

1. **B skips Mojang authentication.** BungeeCord has a built-in security
   check: `ServerConnector.handle(EncryptionRequest)` throws
   `QuietException("Server is online mode!")`. So if B does *not* recognise
   forwarded identity, it sends `EncryptionRequest`, and A refuses the player with
   exactly that message. The error in the log is thus *the* failure signal.

2. **The identity survives the whole chain.** `FakeBackend` is the observer at the
   other end: it reads what BungeeCord actually wrote in the handshake and compares
   the UUID with the one A forwarded.

3. **The player's address survives the whole chain.** The probe connects to A from
   `127.0.0.2`, while A connects to B from `127.0.0.1`. B has
   `trusted_proxies: [127.0.0.1]`, and the backend must receive `127.0.0.2`, not A's address.

### `run-test.sh` — negative cases

```bash
./test/run-test.sh
```

Sends a synthetic client directly to the proxy with hand-crafted handshakes.
Covers both the cases that *must* skip auth and those that must not:

| Scenario | Expected |
|---|---|
| Valid data **with** properties, chaining ON | auth skipped |
| Valid data **without** properties, chaining ON | auth skipped |
| Invalid address/UUID, chaining ON | auth runs normally |
| Forge `FML` token, chaining ON | auth runs normally |
| Valid data, chaining OFF | auth runs normally |
| Valid data from an address outside `trusted_proxies` | auth runs normally |
| Valid data, empty `trusted_proxies` | auth runs normally |
| Valid data, trusted via hostname (`localhost`) | auth skipped |
| No tail | auth runs normally |

The bottom four rows are the ones that prove **fail closed**. Without them the
auth bypass is a security hole: anyone could send a random `\0` string and get
auth turned off.

The two positive rows cover both forms of the forwarded handshake format. It is
not a cosmetic difference — `host\0address\0uuid` and `host\0address\0uuid\0properties`
are two different parsing paths, and only by testing both did we find the bug
where the short form gave wrong indexes.

### `run-guard-test.sh` — the anti-bot guard

```bash
./test/run-guard-test.sh
```

Starts the proxy with the guard enabled and counts how many real login attempts
get through for each signal (velocity, handshake latency, name blocklist,
account fanout). Every signal has a control that *must* get through, so a dead
proxy or probe cannot look like a refusal.

## Files

| File | Role |
|---|---|
| `run-chain-test.sh` | the two-proxy test |
| `run-test.sh` | negative cases |
| `ChainedProxyProbe.java` | minimal client that speaks enough of the login protocol |
| `run-guard-test.sh` | the anti-bot guard |
| `GuardProbe.java` | client that counts accepted and refused logins |
| `FakeBackend.java` | minimal backend that observes what arrives |
| `.chain/`, `.run/`, `.guard/` | runtime artifacts, deleted and recreated |

## Requirements

- `java` 21+
- `mvn` on PATH
- Git Bash (or WSL) to run the `.sh` scripts

The ports are fixed, so **two runs of the same test at once** cannot run
simultaneously. The two tests use separate port ranges and can therefore run
side by side:

| | `run-chain-test.sh` | `run-test.sh` |
|---|---|---|
| proxy A | 25577 | 25587 |
| proxy B | 25578 | — |
| backend | 25566 | — |
| dead backend | — | 25586 |

## Known limitations

- The test uses protocol `765` (1.20.4). Not tested on other versions.
- `FakeBackend` only replies with `LoginSuccess`. That is enough, because BungeeCord
  `cutThrough()`s directly on `LoginSuccess` for protocol ≥ 1.20.2.
- Skins are **not** verified through the whole chain. It requires an upstream proxy
  that sends profile properties, i.e. an online-mode chain — and a real
  Minecraft client to observe them.
- `run-test.sh` uses the synthetic probe and therefore has the same limitation:
  it tests *our* code, but not interop with a third-party proxy.
