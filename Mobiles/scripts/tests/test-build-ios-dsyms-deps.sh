#!/usr/bin/env bash
# check() evals its condition after the run, so conditions are single-quoted on purpose.
# shellcheck disable=SC2016
# Covers two review comments on build-ios-dsyms.sh:
#   1. Stale Pods/: the script must run `pod install` when Pods/Manifest.lock != Podfile.lock,
#      otherwise Xcode's "[CP] Check Pods Manifest.lock" phase fails the React Native build.
#   2. Flutter: the script must fail when the Flutter build yields no Runner.app.dSYM.
#
# Part A runs Xcode's real check-phase script (extracted from project.pbxproj) against the real
# checkout. Parts B and C run a sandboxed copy of the script with stubbed xcodebuild / pod /
# flutter, so nothing in the repo is built or modified.
set -uo pipefail

MOBILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RN_IOS="$MOBILES_DIR/react-native/ios"
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

failures=0
check() { if eval "$2"; then echo "  PASS: $1"; else echo "  FAIL: $1"; failures=$((failures + 1)); fi; }

echo "Part A: Xcode's real [CP] Check Pods Manifest.lock phase on this checkout"
perl -ne 'if (/shellScript = "(diff \\"\$\{PODS_PODFILE_DIR_PATH\}.*)";$/) { $s = $1; $s =~ s/\\n/\n/g; $s =~ s/\\"/"/g; print $s; exit }' \
  "$RN_IOS/QuickPizza.xcodeproj/project.pbxproj" >"$SANDBOX/check-pods.sh"
if [[ -d "$RN_IOS/Pods" ]]; then
  PODS_PODFILE_DIR_PATH="$RN_IOS" PODS_ROOT="$RN_IOS/Pods" SCRIPT_OUTPUT_FILE_0="$SANDBOX/check.out" \
    bash "$SANDBOX/check-pods.sh" 2>&1 | sed 's/^/    xcode> /'
  echo "    (Pods/ exists, so the script under test would skip pod install)"
else
  echo "    Pods/ not present in this checkout; skipping"
fi

# Sandboxed Mobiles/ tree with stubs.
mkdir -p "$SANDBOX/Mobiles/scripts" "$SANDBOX/Mobiles/ios" "$SANDBOX/Mobiles/react-native/ios/Pods" \
  "$SANDBOX/Mobiles/flutter" "$SANDBOX/bin"
cp "${SCRIPT_UNDER_TEST:-$MOBILES_DIR/scripts/build-ios-dsyms.sh}" "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh"
touch "$SANDBOX/Mobiles/ios/Config.xcconfig"
mkdir -p "$SANDBOX/Mobiles/ios/Scripts"
printf '#!/bin/bash\nexit 0\n' > "$SANDBOX/Mobiles/ios/Scripts/generate-config.sh"
SB_RN="$SANDBOX/Mobiles/react-native/ios"
export STUB_LOG="$SANDBOX/stub.log"

cat >"$SANDBOX/bin/xcode-select" <<'EOF'
#!/usr/bin/env bash
echo /Applications/Xcode.app/Contents/Developer
EOF
# Fakes a Release build with a dSYM; for the RN workspace it first runs the same Podfile.lock
# vs Pods/Manifest.lock comparison that Xcode's check phase does.
cat >"$SANDBOX/bin/xcodebuild" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "-version" ]] && { echo "Xcode 16.0 (stub)"; exit 0; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    -derivedDataPath) derived="$2"; shift 2 ;;
    -scheme) scheme="$2"; shift 2 ;;
    -sdk) sdk="$2"; shift 2 ;;
    -workspace) workspace="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ -n "${workspace:-}" ]]; then
  rn="$(dirname "$workspace")"
  if ! diff "$rn/Podfile.lock" "$rn/Pods/Manifest.lock" >/dev/null; then
    echo "error: The sandbox is not in sync with the Podfile.lock. Run 'pod install' or update your CocoaPods installation."
    echo "** BUILD FAILED ** (stub)"
    exit 65
  fi
fi
dwarf="$derived/Build/Products/Release-$sdk/$scheme.app.dSYM/Contents/Resources/DWARF"
mkdir -p "$dwarf"
cp /usr/bin/true "$dwarf/$scheme"
echo "** BUILD SUCCEEDED ** (stub)"
EOF
cat >"$SANDBOX/bin/pod" <<'EOF'
#!/usr/bin/env bash
echo "pod $*" >>"$STUB_LOG"
[[ "${1:-}" == install ]] && cp Podfile.lock Pods/Manifest.lock
EOF
# FLUTTER_DSYMS lists which dSYM bundles the fake `flutter build ios` leaves behind.
cat >"$SANDBOX/bin/flutter" <<'EOF'
#!/usr/bin/env bash
echo "flutter $*" >>"$STUB_LOG"
[[ "${1:-}" == build ]] || exit 0
out=build/ios/Release-iphoneos
rm -rf "$out"; mkdir -p "$out"
for d in ${FLUTTER_DSYMS:-}; do
  name="${d%.dSYM}"; name="${name%.*}"
  mkdir -p "$out/$d/Contents/Resources/DWARF"
  cp /usr/bin/true "$out/$d/Contents/Resources/DWARF/$name"
done
EOF
chmod +x "$SANDBOX/bin/"*

run_script() {
  : >"$STUB_LOG"
  PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
    --output-dir "$SANDBOX/out" "$@" >"$SANDBOX/run.log" 2>&1
}

echo ""
echo "Part B: Pods/ exists but is stale (Manifest.lock from an older Podfile.lock)"
echo "PODFILE CHECKSUM: new" >"$SB_RN/Podfile.lock"
echo "PODFILE CHECKSUM: old" >"$SB_RN/Pods/Manifest.lock"
run_script --platform simulator
code=$?
check "pod install is run" 'grep -q "^pod install" "$STUB_LOG"'
check "React Native build succeeds (exit 0, got $code)" '[[ $code -eq 0 ]]'
grep -E "not in sync|BUILD FAILED" "$SANDBOX/run.log" | sed 's/^/    log> /'

echo ""
echo "Part B2: Pods/ is in sync -> pod install is not needed"
cp "$SB_RN/Podfile.lock" "$SB_RN/Pods/Manifest.lock"
run_script --platform simulator
code=$?
check "pod install is skipped" '! grep -q "^pod install" "$STUB_LOG"'
check "build succeeds (exit 0, got $code)" '[[ $code -eq 0 ]]'

echo ""
echo "Part C: Flutter build succeeds but leaves no dSYM at all"
FLUTTER_DSYMS="" run_script --platform device
code=$?
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'

echo ""
echo "Part C2: Flutter leaves only Flutter.framework.dSYM (engine copy), no Runner.app.dSYM"
FLUTTER_DSYMS="Flutter.framework.dSYM" run_script --platform device
code=$?
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'

echo ""
echo "Part C3: Flutter leaves Runner.app.dSYM, App.framework.dSYM, Flutter.framework.dSYM"
FLUTTER_DSYMS="Runner.app.dSYM App.framework.dSYM Flutter.framework.dSYM" run_script --platform device
code=$?
check "script succeeds (exit 0, got $code)" '[[ $code -eq 0 ]]'
check "all three Flutter dSYMs collected" '[[ $(find "$SANDBOX/out/flutter-iphoneos" -maxdepth 1 -name "*.dSYM" | wc -l) -eq 3 ]]'

echo ""
if [[ $failures -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "$failures check(s) failed"
exit 1
