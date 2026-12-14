# Send telemetry to two stacks

By default each app exports straight to its configured endpoint. Dual-stack
setup instead points every app at a local forwarder, which copies telemetry to
two Grafana Cloud stacks: Alloy for native and backend OTLP, nginx for Flutter
and React Native Faro payloads. Saved app settings are preserved.

Prerequisites: Python 3.10+, a C compiler, OpenSSL and PCRE2 headers, and a
running Docker engine (unless you use `--backend none`).

- macOS: `brew install openssl@3 pcre2`
- Debian/Ubuntu: `sudo apt-get install build-essential libssl-dev libpcre2-dev unzip`

## Setup

From the repository root:

```bash
python3 Mobiles/telemetry/setup.py
```

Setup reuses your saved destinations (or asks for them once), installs the
forwarding tools if missing, starts one QuickPizza backend on port `3333`, and
activates build configs for all four apps on both iOS and Android. Services run
until teardown; you launch the apps yourself.

The backend image `quickpizza-mobile-local:development` is built from this
checkout on every start (Docker reuses cached layers). Export `QUICKPIZZA_IMAGE`
to use an existing image instead. If you already run the standalone backend,
stop it first with `docker stop quickpizza`: both use port `3333`.

Then build and run the apps:

| App | After setup |
| --- | --- |
| Flutter in Cursor / VS Code | Open the repo root, choose **Flutter (debug)**, select your device, press **F5**. The active config is picked automatically. |
| Flutter from terminal | `Mobiles/flutter/scripts/run-ios.sh` or `run-android.sh`; both pick the active config. |
| React Native | Restart Metro with `--reset-cache`, then rebuild/run. One Metro serves both platforms. |
| Native Android | Sync Gradle in Android Studio, then rebuild/run. |
| Native iOS | Rebuild/run in Xcode. |

Several apps can run against one setup; build the two Flutter platforms one
after the other. One active setup per checkout. Emulators and simulators only.

## Options

```bash
# Forwarding only, when you manage the backend yourself.
python3 Mobiles/telemetry/setup.py --backend none

# No prompts; use a private destination file (or - for stdin).
python3 Mobiles/telemetry/setup.py --non-interactive \
  --destinations /path/to/destinations.json
```

`--backend none` keeps the backend addresses in your saved app configs and does
not redirect your backend's telemetry; see [Backend scope](DETAILS.md#backend-scope).
Destination JSON can also come from `MOBILE_TELEMETRY_DESTINATIONS`. Append
`-- COMMAND ARG...` to wrap a run with automatic teardown.

## GitHub Actions

Manual, scheduled and `main` telemetry runs always use both stacks. PR
forwarding tests use local recorders and need no secrets. The workflow needs two
Vault secrets, both read from field `value`:

- `ci/repo/grafana/mobile-o11y-demo/mobile_telemetry_destinations`: the whole
  destination JSON as one string, including both `cloud` objects, with literal
  values (no `${ENV_VAR}` placeholders).
- `openai_api_key`: the OpenAI key for the [e2e runner](../e2e/README.md).

**Release + source map upload (CI only):** the `mobile_demo_telemetry` workflow
builds **native Android** and **React Native (Android)** as **release** when dev
**endpoint**, **stack id**, and the matching **app id** are set (API keys are not
required to compile release). **`faro-cli`** uploads symbols/maps to **dev** and
(optionally) **prod** after the build (`android upload`, `metro upload` for RN
JS). Release builds do **not** pass `FARO_SOURCEMAP_*` into Gradle/Metro in CI. If
dev endpoint/stack/app id are incomplete, those apps use **`assembleDebug`** (E2E
telemetry still runs; no obfuscation).

**React Native Android:** a successful `faro-cli android upload` can still log
`[Faro] WARNING` and skip **`libreactnative.so`** on each ABI (decompressed ELF
**> 64 MiB** per library). JS maps and R8 `mapping.txt` uploads are unaffected;
native stacks inside React Native’s core `.so` may stay unsymbolicated in Frontend
Observability. Details: [RN source maps — Android native `.so` uploads](../react-native/SOURCE_MAPS.md#android-native-so-uploads).

**A. GitHub Actions environment `mobile-demo-telemetry` — variables** (non-secret):

| Variable | Example / role |
| --- | --- |
| `FARO_SOURCEMAP_DEV_ENDPOINT` | `https://faro-api-dev-us-east-0.grafana-dev.net/faro/api/v1` (no `/app/…/sourcemaps`) |
| `FARO_SOURCEMAP_DEV_STACK_ID` | Stack id for `mobileo11y.grafana-dev.net` |
| `FARO_SOURCEMAP_DEV_ANDROID_APP_ID` | FE O11y app id — **QuickPizza_Android** on dev |
| `FARO_SOURCEMAP_DEV_RN_APP_ID` | FE O11y app id — **QuickPizza_ReactNative** on dev |
| `FARO_SOURCEMAP_PROD_ENDPOINT` | `https://faro-api-prod-eu-west-2.grafana.net/faro/api/v1` |
| `FARO_SOURCEMAP_PROD_STACK_ID` | Stack id for `mobileo11y.grafana.net` |
| `FARO_SOURCEMAP_PROD_ANDROID_APP_ID` | **QuickPizza_Android** on prod |
| `FARO_SOURCEMAP_PROD_RN_APP_ID` | **QuickPizza_ReactNative** on prod |

Reusable workflows map those GitHub names to generic job env
(`FARO_SOURCEMAP_DEV_APP_ID`, `FARO_SOURCEMAP_PROD_APP_ID`, and `DEV_APP_ID` /
`PROD_APP_ID` in shell steps) so upload/build logic stays identical per app.

Delete any legacy `FARO_SOURCEMAP_PRIMARY_*` / `FARO_SOURCEMAP_SECONDARY_*` variables
after migrating to the names above.

**B. Vault** (paths unchanged; the workflow maps them to dev/prod env names in the job):

| Env var set by workflow | Vault path (field `value` = token with `sourcemaps:write`) |
| --- | --- |
| `FARO_SOURCEMAP_DEV_API_KEY` | `faro_sourcemap_primary_api_key` |
| `FARO_SOURCEMAP_PROD_API_KEY` | `faro_sourcemap_secondary_api_key` |

Per stack, **endpoint** and **stack id** are shared; Android native and React
Native each have their own **app id** on that stack.

**Upload checklist:** Vault dev API key is required for dev `faro-cli` steps; prod
key for prod steps. Set all `FARO_SOURCEMAP_PROD_*` variables when prod should
receive maps. Until prod is ready, leave prod variables empty — dev release
builds still run and dev uploads still apply when the dev API key is present.

**Upload failures vs E2E:** each `faro-cli` upload uses `continue-on-error`. A
gate step then fails the job only when **every configured stack** (dev and/or prod)
failed; if at least one stack upload succeeds, the Android emulator E2E still runs
so live telemetry reaches both stacks via dual-stack forwarding. Symbolication in
FO uses whichever uploads succeeded for that build.

[JSON fields](DETAILS.md#destination-json) ·
[Update endpoints or rotate tokens](DETAILS.md#update-an-endpoint-or-rotate-a-token)

## Teardown

Let apps flush their SDKs, stop them, then:

```bash
python3 Mobiles/telemetry/teardown.py
```

Forwarding drains and stops, and so does the managed backend. Saved destinations
and Docker volumes are kept. Installed apps keep the endpoint they were built
with: rebuild/reinstall them (restart Metro, sync native Android) to return to
direct export. See [Troubleshooting](DETAILS.md#troubleshooting).
