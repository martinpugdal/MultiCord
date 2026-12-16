# MultiCord — chained proxy test

Test der **beviser** at `chained_proxy_support` virker i en rigtig kæde af to
BungeeCord-instanser, fremfor at antage at formatet er rigtigt.

## Først kør

```bash
./scripts/build.sh      # bygger proxyen og installer modulerne i det lokale repo
```

## To test

### `run-chain-test.sh` — den vigtigste

```bash
./test/run-chain-test.sh
```

Sætter tre ting op, alle rigtige processer:

```
Probe ──▶ A  offline mode, ip_forward       :25577
              │
              └──▶ B  online_mode + chained_proxy_support   :25578
                        │
                        └──▶ FakeBackend                   :25566
```

Hver proxy er en instans af den patchede jar, så **B modtager et handshake-format
der virker i virkeligheden** — ikke noget testen har fundet på.

Beviser to ting:

1. **B springer Mojang-autentisering over.** BungeeCord har en indbygget sikkerheds-
   check: `ServerConnector.handle(EncryptionRequest)` kaster
   `QuietException("Server is online mode!")`. Så hvis B *ikke* genkender
   forwarded identitet, sender den `EncryptionRequest`, og A afviser spilleren med
   præcis den besked. Fejlen i loggen er altså *selve* fejlsignalet.

2. **Identiteten overlever hele kæden.** `FakeBackend` er observatøren i den anden
   ende: den læser det BungeeCord faktisk skrev i handshaket og sammenligner UUID'et
   med det A videresendte.

3. **Spillerens adresse overlever hele kæden.** Proben forbinder til A fra
   `127.0.0.2`, mens A forbinder til B fra `127.0.0.1`. B står med
   `trusted_proxies: [127.0.0.1]`, og backend skal modtage `127.0.0.2`, ikke A's adresse.

### `run-test.sh` — negative tilfælde

```bash
./test/run-test.sh
```

Sender en syntetisk klient direkte til proxyen med håndkrafted handshakes.
Dækker både de tilfælde der *skal* slå auth fra, og dem der ikke må:

| Scenarie | Forventet |
|---|---|
| Gyldig data **med** properties, chaining ON | auth springes over |
| Gyldig data **uden** properties, chaining ON | auth springes over |
| Ugyldig adresse/UUID, chaining ON | auth kører normalt |
| Forge `FML`-token, chaining ON | auth kører normalt |
| Gyldig data, chaining OFF | auth kører normalt |
| Gyldig data fra en adresse uden for `trusted_proxies` | auth kører normalt |
| Gyldig data, tom `trusted_proxies` | auth kører normalt |
| Gyldig data, betroet via værtsnavn (`localhost`) | auth springes over |
| Ingen tail | auth kører normalt |

De fire nederste rækker er dem, der beviser **fail closed**. Uden dem er
auth-bypass'en et sikkerhedshul: hvem som helst kunne sende en tilfældig `\0`-streng
og få auth slået fra.

De to positive rækker dækker begge former af det videresendte handshake-format.
Det er ikke en kosmetisk forskel — `host\0adresse\0uuid` og
`host\0adresse\0uuid\0properties` er to forskellige parsingsveje, og kun ved at
teste begge fandt vi den fejl hvor den korte form gav forkerte indeks.

### `run-guard-test.sh` — anti-bot guarden

```bash
./test/run-guard-test.sh
```

Starter proxyen med guarden slået til og tæller hvor mange rigtige
login-forsøg der slipper igennem for hvert signal (velocity, handshake latency,
name blocklist, account fanout). Hvert signal har en kontrol der *skal* slippe
igennem, så en død proxy eller probe ikke kan ligne en afvisning.

## Filer

| Fil | Rolle |
|---|---|
| `run-chain-test.sh` | to-proxy testen |
| `run-test.sh` | negative tilfælde |
| `ChainedProxyProbe.java` | minimal klient der taler nok af login-protokollen |
| `run-guard-test.sh` | anti-bot guarden |
| `GuardProbe.java` | klient der tæller accepterede og afviste logins |
| `FakeBackend.java` | minimal backend der observerer hvad der ankommer |
| `.chain/`, `.run/`, `.guard/` | kørselstidsartefakter, slettes og genskabes |

## Krav

- `java` 21+
- `mvn` på PATH
- Git Bash (eller WSL) til at køre `.sh`-scripts

Portene er faste, så **to kørseler af samme test på én gang** kan ikke løbe
samtidigt. De to tests bruger hver sit portområde og kan derfor køre side om side:

| | `run-chain-test.sh` | `run-test.sh` |
|---|---|---|
| proxy A | 25577 | 25587 |
| proxy B | 25578 | — |
| backend | 25566 | — |
| død backend | — | 25586 |

## Kendte begrænsninger

- Testen bruger protokol `765` (1.20.4). Ikke testet på andre versioner.
- `FakeBackend` svarer kun med `LoginSuccess`. Det er nok, fordi BungeeCord
  `cutThrough()` direkte på `LoginSuccess` for protokol ≥ 1.20.2.
- Skins er **ikke** verificeret igennem hele kæden. Det kræver en upstream-proxy
  der sender profile-properties, altså en online-mode-kæde — og en rigtig
  Minecraft-klient til at observere dem.
- `run-test.sh` bruger den syntetiske probe og har derfor samme begrænsning:
  den tester *vores* kode, men ikke interop med en tredjeparts-proxy.