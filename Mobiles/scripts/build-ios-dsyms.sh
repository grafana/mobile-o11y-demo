#!/usr/bin/env bash
# Build Release iOS binaries and collect app dSYM bundles for all three QuickPizza iOS demos.
#
# Builds use Release with DEBUG_INFORMATION_FORMAT=dwarf-with-dsym passed to xcodebuild.
# Debug builds intentionally use "dwarf" only — Cmd+R in Xcode will not create *.app.dSYM.
#
# Architectures:
#   - Device (iphoneos) dSYMs are arm64 only — there is no x86_64 on physical devices.
#   - Simulator dSYMs include x86_64 only when the .app is a fat binary (arm64 + x86_64).
#     Use generic/platform=iOS Simulator and ONLY_ACTIVE_ARCH=NO (this script does both).
#     Building for one simulator UUID (Xcode Cmd+R, sim-run.sh) yields arm64-only dSYM on Apple Silicon.
#
# A dSYM only symbolicates the binary from the same build (matching UUID). These dSYMs match the
# unsigned .app printed next to each one, not an app built or installed another way. For crashes
# from an installed app, use the .dSYM produced by that build and check it with dwarfdump --uuid.
#
# Usage (from repo root or anywhere):
#   bash Mobiles/scripts/build-ios-dsyms.sh
#   bash Mobiles/scripts/build-ios-dsyms.sh --platform device
#   bash Mobiles/scripts/build-ios-dsyms.sh --platform simulator
#   bash Mobiles/scripts/build-ios-dsyms.sh --platform all
#   bash Mobiles/scripts/build-ios-dsyms.sh --platform all --output-dir /tmp/dsyms
#
# Output defaults to Mobiles/build/ios-dsyms/. Each app's folder is replaced only after that app
# builds; a failed build keeps the previous dSYMs. Full xcodebuild logs are written next to each
# derived-data folder (dsym-derived-*.log).
#
# Needs node and Mobiles/react-native/node_modules (yarn install --immutable), plus python3 and
# flutter for device builds. When Pods/ is missing or out of sync, the script runs pod install,
# which may rewrite Mobiles/react-native/ios/Podfile.lock; check git diff before committing.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOBILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RN_IOS="$MOBILES_DIR/react-native/ios"

PLATFORM="simulator"
OUTPUT_DIR="$MOBILES_DIR/build/ios-dsyms"

usage() {
  local code="${1:-0}" text
  text="$(awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0")"
  if [[ "$code" -eq 0 ]]; then echo "$text"; else echo "$text" >&2; fi
  exit "$code"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage 0 ;;
    --platform)
      PLATFORM="${2:?--platform requires simulator, device, or all}"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:?--output-dir requires a path}"
      shift 2
      ;;
    *) echo "Unknown argument: $1" >&2; usage 1 ;;
  esac
done

case "$PLATFORM" in
  simulator|device|all) ;;
  *)
    echo "Invalid --platform: $PLATFORM (use simulator, device, or all)" >&2
    exit 1
    ;;
esac

require_xcode() {
  local dev_dir
  dev_dir="$(xcode-select -p 2>/dev/null || true)"
  if [[ -z "$dev_dir" ]] || ! xcodebuild -version >/dev/null 2>&1; then
    cat >&2 <<EOF
Xcode command-line tools are not pointed at full Xcode.

  sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
  sudo xcodebuild -license accept
  sudo xcodebuild -runFirstLaunch

Then install an iOS platform if flutter doctor warns (Xcode → Settings → Components).
EOF
    exit 1
  fi
  echo "Using $(xcodebuild -version | head -1) at $dev_dir"
}

pods_out_of_sync() {
  [[ ! -f "$RN_IOS/Pods/Manifest.lock" ]] || ! cmp -s "$RN_IOS/Podfile.lock" "$RN_IOS/Pods/Manifest.lock"
}

# Fails before the first (slow) build instead of after it.
check_prerequisites() {
  local -a problems=()
  command -v lipo >/dev/null 2>&1 || problems+=("lipo not found (it ships with Xcode)")
  command -v node >/dev/null 2>&1 || problems+=("node not found (the React Native build bundles JavaScript with it)")
  if [[ ! -d "$MOBILES_DIR/react-native/node_modules/react-native" ]]; then
    problems+=("React Native dependencies missing: cd Mobiles/react-native && yarn install --immutable")
  fi
  if pods_out_of_sync && ! command -v pod >/dev/null 2>&1; then
    problems+=("pod not found and Pods/ needs installing: cd Mobiles/react-native/ios && bundle install && bundle exec pod install")
  fi
  if [[ "$PLATFORM" != simulator ]]; then
    command -v flutter >/dev/null 2>&1 || problems+=("flutter not found (needed for --platform $PLATFORM)")
    command -v python3 >/dev/null 2>&1 || problems+=("python3 not found (needed to pick the Flutter config)")
  fi
  if [[ ${#problems[@]} -gt 0 ]]; then
    echo "ERROR: missing prerequisites:" >&2
    printf '  - %s\n' "${problems[@]}" >&2
    exit 1
  fi
}

run_xcodebuild() {
  local log="$1"
  shift
  mkdir -p "$(dirname "$log")"
  echo "Building… full log: $log"
  if ! xcodebuild "$@" >"$log" 2>&1; then
    grep -E 'error:' "$log" | head -20 >&2 || true
    echo "ERROR: xcodebuild failed; full log: $log" >&2
    exit 1
  fi
  tail -3 "$log"
}

# Replaces $OUTPUT_DIR/<label> with its staged copy, so earlier dSYMs survive until a build succeeds.
publish_dsyms() {
  local label="$1"
  rm -rf "${OUTPUT_DIR:?}/$label"
  mv "$STAGING_DIR/$label" "$OUTPUT_DIR/$label"
}

collect_app_dsyms() {
  local label="$1"
  local search_root="$2"
  local stage="$STAGING_DIR/$label"
  rm -rf "$stage"
  mkdir -p "$stage"
  local found=0
  while IFS= read -r -d '' dsym; do
    found=1
    cp -R "$dsym" "$stage/"
    echo "  $dsym"
    echo "    matching app: ${dsym%.dSYM}"
  done < <(find "$search_root" -name '*.app.dSYM' -type d -print0 2>/dev/null || true)
  if [[ $found -eq 0 ]]; then
    echo "ERROR: No *.app.dSYM under $search_root" >&2
    return 1
  fi
  publish_dsyms "$label"
}

report_dsym_archs() {
  local label="$1"
  local dsym_bundle="$2"
  local dwarf_dir="$dsym_bundle/Contents/Resources/DWARF"
  local dwarf
  dwarf="$(find "$dwarf_dir" -maxdepth 1 -type f 2>/dev/null | head -1 || true)"
  if [[ -z "$dwarf" || ! -f "$dwarf" ]]; then
    echo "WARN: no DWARF binary in $dsym_bundle" >&2
    return
  fi
  echo "  $label: $(lipo -info "$dwarf" 2>&1)"
}

build_for_sdk() {
  local sdk_label="$1" # simulator | device
  local SDK DESTINATION PRODUCTS_SUFFIX NATIVE_LABEL RN_LABEL EXTRA_XCODEBUILD
  local -a FLUTTER_CMD=()

  if [[ "$sdk_label" == simulator ]]; then
    SDK=iphonesimulator
    DESTINATION='generic/platform=iOS Simulator'
    PRODUCTS_SUFFIX="Release-iphonesimulator"
    NATIVE_LABEL=native-iphonesimulator
    RN_LABEL=react-native-iphonesimulator
    EXTRA_XCODEBUILD=(ONLY_ACTIVE_ARCH=NO)
  else
    SDK=iphoneos
    DESTINATION='generic/platform=iOS'
    PRODUCTS_SUFFIX="Release-iphoneos"
    NATIVE_LABEL=native-iphoneos
    RN_LABEL=react-native-iphoneos
    EXTRA_XCODEBUILD=()
    FLUTTER_CMD=(flutter build ios --release --no-codesign)
  fi

  echo "==> Native iOS (SwiftUI) [$sdk_label]"
  local IOS_DIR="$MOBILES_DIR/ios"
  if [[ ! -f "$IOS_DIR/Config.xcconfig" ]]; then
    cp -n "$IOS_DIR/Config.xcconfig.example" "$IOS_DIR/Config.xcconfig"
  fi
  # The Xcode phase that writes BuildConfig.generated.swift runs after sources are collected, so a
  # fresh clone's first build can't see the file.
  SRCROOT="$IOS_DIR" bash "$IOS_DIR/Scripts/generate-config.sh"
  local NATIVE_DERIVED="$IOS_DIR/build/dsym-derived-$sdk_label"
  rm -rf "$NATIVE_DERIVED"
  run_xcodebuild "$NATIVE_DERIVED.log" \
    -project "$IOS_DIR/QuickPizzaIos.xcodeproj" \
    -scheme QuickPizzaIos \
    -configuration Release \
    -sdk "$SDK" \
    -destination "$DESTINATION" \
    -derivedDataPath "$NATIVE_DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
    ${EXTRA_XCODEBUILD[@]+"${EXTRA_XCODEBUILD[@]}"} \
    build
  local native_products="$NATIVE_DERIVED/Build/Products/$PRODUCTS_SUFFIX"
  echo "Native app dSYM:"
  collect_app_dsyms "$NATIVE_LABEL" "$native_products"
  local native_dsym
  native_dsym="$(find "$OUTPUT_DIR/$NATIVE_LABEL" -name '*.app.dSYM' -type d | head -1)"
  report_dsym_archs QuickPizzaIos "$native_dsym"

  echo "==> React Native iOS [$sdk_label]"
  if pods_out_of_sync; then
    echo "Running pod install (Pods/ missing or out of sync with Podfile.lock)…"
    (cd "$RN_IOS" && pod install)
  fi
  local RN_DERIVED="$RN_IOS/build/dsym-derived-$sdk_label"
  rm -rf "$RN_DERIVED"
  run_xcodebuild "$RN_DERIVED.log" \
    -workspace "$RN_IOS/QuickPizza.xcworkspace" \
    -scheme QuickPizza \
    -configuration Release \
    -sdk "$SDK" \
    -destination "$DESTINATION" \
    -derivedDataPath "$RN_DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
    ${EXTRA_XCODEBUILD[@]+"${EXTRA_XCODEBUILD[@]}"} \
    build
  echo "React Native app dSYM:"
  collect_app_dsyms "$RN_LABEL" "$RN_DERIVED/Build/Products/$PRODUCTS_SUFFIX"
  local rn_dsym
  rn_dsym="$(find "$OUTPUT_DIR/$RN_LABEL" -name '*.app.dSYM' -type d | head -1)"
  report_dsym_archs QuickPizza "$rn_dsym"

  if [[ "$sdk_label" == simulator ]]; then
    cat >&2 <<EOF
==> Flutter iOS [simulator]
Flutter does not support Release for the iOS simulator. Use --platform device or --platform all for Flutter dSYMs.
EOF
  else
    echo "==> Flutter iOS [device]"
    local FLUTTER_DIR="$MOBILES_DIR/flutter"
    local flutter_config
    if flutter_config="$(python3 "$MOBILES_DIR/telemetry/flutter-config.py")"; then
      FLUTTER_CMD+=("--dart-define-from-file=$flutter_config")
    else
      echo "WARN: building Flutter without a config file" >&2
    fi
    (cd "$FLUTTER_DIR" && flutter pub get >/dev/null)
    (cd "$FLUTTER_DIR" && "${FLUTTER_CMD[@]}")
    echo "Flutter dSYM bundles (app + frameworks):"
    local FLUTTER_OUT="$FLUTTER_DIR/build/ios/Release-iphoneos"
    local stage="$STAGING_DIR/flutter-iphoneos"
    rm -rf "$stage"
    mkdir -p "$stage"
    while IFS= read -r -d '' dsym; do
      cp -R "$dsym" "$stage/"
      echo "  $dsym"
    done < <(find "$FLUTTER_OUT" -name '*.dSYM' -type d -print0)
    if [[ ! -d "$stage/Runner.app.dSYM" ]]; then
      echo "ERROR: No Runner.app.dSYM under $FLUTTER_OUT" >&2
      return 1
    fi
    echo "    matching app: $FLUTTER_OUT/Runner.app"
    publish_dsyms flutter-iphoneos
    local dsym
    for dsym in "$OUTPUT_DIR/flutter-iphoneos"/*.dSYM; do
      report_dsym_archs "$(basename "$dsym")" "$dsym"
    done
  fi
}

ARTIFACT_SUBDIRS=(native-iphonesimulator react-native-iphonesimulator native-iphoneos react-native-iphoneos flutter-iphoneos)

require_xcode
check_prerequisites
mkdir -p "$OUTPUT_DIR"
STAGING_DIR="$(mktemp -d "$OUTPUT_DIR/.staging.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

case "$PLATFORM" in
  simulator) build_for_sdk simulator ;;
  device) build_for_sdk device ;;
  all)
    build_for_sdk simulator
    build_for_sdk device
    ;;
esac

echo ""
echo "Collected dSYM artifacts under:"
echo "  $OUTPUT_DIR"
for d in "${ARTIFACT_SUBDIRS[@]}"; do
  if [[ -d "$OUTPUT_DIR/$d" ]]; then
    find "$OUTPUT_DIR/$d" -name '*.dSYM' -type d
  fi
done | sort