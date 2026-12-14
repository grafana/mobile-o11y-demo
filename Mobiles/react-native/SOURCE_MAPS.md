# React Native source maps

Release builds run Hermes bytecode, so device stack traces point at bytecode
offsets. Frontend Observability maps them back to `src/` files when it has a
source map for that exact build, uploaded under the same bundle id that the app
reports as `meta.app.bundleId`.

A release build does this in four steps:

1. Metro bundles the JS with `@grafana/faro-metro-plugin` (`metro.config.js`),
   which bakes in the bundle id.
2. Hermes compiles the bundle to bytecode.
3. `compose-source-maps.js` merges the Metro and Hermes maps into one composed
   map. Only the composed map resolves device frames.
4. `faro-cli metro upload` uploads the composed map under the bundle id. On
   Android a Gradle step runs it. On iOS the committed Xcode phase
   `[Faro] Upload composed source map (Release)` runs it.

Plugin details: [`@grafana/faro-metro-plugin` README](https://github.com/grafana/faro-javascript-bundler-plugins/blob/main/packages/faro-metro-plugin/README.md).

## Configure

```bash
cp -n sourcemaps.config.example.json sourcemaps.config.json   # gitignored
```

| Env var | `sourcemaps.config.json` key | Value |
| --- | --- | --- |
| — | `appName` | Must stay `QuickPizza_ReactNative`, the `app.name` in `src/bootstrap.ts`. |
| `FARO_SOURCEMAP_ENDPOINT` | `endpoint` | From **Frontend Observability → your app → Settings → Source maps** (not the collector URL). |
| `FARO_SOURCEMAP_APP_ID` | `appId` | Same page. |
| `FARO_SOURCEMAP_STACK_ID` | `stackId` | Same page. |
| `FARO_SOURCEMAP_API_KEY` | `apiKey` | Access policy token with `sourcemaps:write` (add `sourcemaps:read` / `sourcemaps:delete` to list or remove maps). Without it the API returns `401 invalid scope requested`. |
| `FARO_BUNDLE_ID` | — | iOS only. One stable id per shipped build. |

Env vars override the JSON values. The iOS upload phase reads **only** env vars,
from the shell or from the gitignored `ios/.xcode.env.local`.

**Bundle ids:** Android derives `applicationId@versionCode@versionName` from the
Faro Gradle plugin and writes it to `android/app/build/faro/bundle-id-release.txt`.
Local release builds default to `com.grafana.quickpizza.rn@1@1.0.0` (distinct from
native Android's `com.grafana.quickpizza.android@1@1.0.0`). **Mobile telemetry CI**
sets `versionCode` from the UTC hour bucket and varies `versionName` hourly via
`resolve-demo-app-version.mjs` so scheduled/dispatch runs do not all share `@1@1.0.0`.
The RN build uploads
both the JS map and the native R8 symbols under that id. On iOS, set
`FARO_BUNDLE_ID` yourself. Changing the id means uploading a new map.

## Android native `.so` uploads

Release Android also uploads **native** debug symbols (from
`native-debug-symbols.zip`) with `faro-cli android upload`, alongside the composed
JS map. That is separate from the Metro/Hermes pipeline above.

`faro-cli` splits the zip per CPU ABI. For each shared library it checks the
**decompressed ELF size**. Libraries larger than **64 MiB** are **skipped** for
symbol upload and **not indexed** on the server for native stack resolution (the
archive step may still list them; they are dropped before ingest). The rest of
the upload can still succeed. The tool logs a line like:

```text
[Faro] WARNING: Native symbols uploaded, but 1 library was skipped because the decompressed ELF exceeded the per-library size limit: arm64-v8a/libreactnative.so (106.5 MiB > 64 MiB limit).
```

On current React Native releases, **`libreactnative.so`** is almost always above
that limit on every ABI, so it is typically **not** uploaded. Do not treat a
green upload step as full native coverage.

| Still symbolicated (same build id) | Usually not symbolicated |
| --- | --- |
| JS / Hermes frames (`metro upload`) | Native frames inside `libreactnative.so` |
| Java / Kotlin after R8 (`mapping.txt`) | |
| Other smaller `.so` files under the limit | |

Check local Gradle output or the CI step **Upload React Native Android symbols**
(`--verbose`) for `[Faro] WARNING` lines. This limit comes from the Faro upload
tooling, not from QuickPizza app code.

## Build and upload

Run from `Mobiles/react-native/`. `ENABLE_FARO_PAYLOAD_DIAGNOSTICS=true` makes
the app log `[Faro diagnostics]` payloads, which you need for verification.

```bash
export FARO_SOURCEMAP_ENDPOINT="https://faro-api-<region>.grafana.net/faro/api/v1"
export FARO_SOURCEMAP_APP_ID="<app-id>"
export FARO_SOURCEMAP_STACK_ID="<stack-id>"
export FARO_SOURCEMAP_API_KEY="<token>"
export ENABLE_FARO_PAYLOAD_DIAGNOSTICS=true

# Android
yarn android --mode=release

# iOS (SOURCEMAP_FILE is already set on the Release configuration)
export FARO_BUNDLE_ID="$(git rev-parse --short HEAD)-$(date +%s)"
yarn ios --mode Release
```

Composed map paths:

- Android: `android/app/build/generated/sourcemaps/react/release/index.android.bundle.map`
- iOS: `$(DERIVED_FILE_DIR)/main.jsbundle.map` (under `~/Library/Developer/Xcode/DerivedData`)

On Android a failed upload fails the build, but missing credentials, map or
bundle-id file only skip it: the build succeeds and logs a
`[Faro] Skipping composed source map upload — <reason>` line, so check the build
output for it, since a green build does not prove an upload.
Unset `FARO_BUNDLE_ID` before an Android release build; an iOS-style value is not
a valid Android release identity and fails the build. On iOS it only logs a warning; a
`[Faro] Skipping composed source map upload` line names the reason: not a Release
build, upload disabled, `@grafana/faro-metro-plugin` not installed, map missing, or a
`FARO_*` var missing. The iOS script also reads `ios/.xcode.env.local`, so the exports
can live there. Set `FARO_SKIP_SOURCEMAP_UPLOAD=1` to skip the upload while iterating.

To port the iOS upload to another React Native app, add a user-defined build setting
`SOURCEMAP_FILE = $(DERIVED_FILE_DIR)/main.jsbundle.map` to the app target's Release
configuration (Xcode: **Build Settings → + → Add User-Defined Setting**) and run
`pod install`. Without it the composed map is not written where the upload looks for it.

To re-upload manually (Android example):

```bash
npx faro-cli metro upload \
  --map android/app/build/generated/sourcemaps/react/release/index.android.bundle.map \
  --endpoint "$FARO_SOURCEMAP_ENDPOINT" \
  --app-id "$FARO_SOURCEMAP_APP_ID" \
  --stack-id "$FARO_SOURCEMAP_STACK_ID" \
  --api-key "$FARO_SOURCEMAP_API_KEY" \
  --bundle-id "$(cat android/app/build/faro/bundle-id-release.txt)"
```

## Verify

1. Install the release build, then tap **Debug → Exceptions → Handled exception**.
2. Check the payload: `adb logcat -d | rg '\[Faro diagnostics\]'` or
   `npx react-native log-ios | rg 'Faro diagnostics'`. The `[init]` line shows
   `meta.app.bundleId`. The `[exception]` frames name `index.android.bundle` or
   `main.jsbundle`.
3. Check the map locally with `scripts/verify-sourcemap.js`:

   ```bash
   node scripts/verify-sourcemap.js --android-release --logcat
   # If logcat rotated: add --logcat-clear --logcat-wait 15000, then trigger the exception within 15 s
   node scripts/verify-sourcemap.js --ios-release --ios-log   # or --ios-log path/to/simulator.log
   ```

   | Verdict | Meaning | Next step |
   | --- | --- | --- |
   | **PASS** | At least one device frame resolves into `src/`. | Upload (or rely on the build step) and check Grafana. `node_modules/react-native` frames are normal. |
   | **FAIL** | No frame resolves, and the composed map has empty or flattened mappings. | Often an outdated `@grafana/faro-metro-plugin`. Upgrade it, then rebuild (Android: `( cd android && ./gradlew :app:createBundleReleaseJsAndAssets --rerun-tasks )`). |
   | **WARN** | The map has mappings, but no frame resolves into `src/`. | The frames probably come from another build. Reinstall, re-trigger, rerun. |

   The script checks frames against the map. It does not compare bundle ids, so
   confirm separately that the diagnostics `bundleId` matches the upload.
4. In Frontend Observability, open the error. Frames should point at `src/...`.
   The collector caches stack-trace lookups for up to about 30 minutes, so test
   with an error the build has not sent before, such as
   **Debug → Unhandled exception**.
