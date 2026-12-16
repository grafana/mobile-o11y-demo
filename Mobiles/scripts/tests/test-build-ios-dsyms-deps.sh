#!/usr/bin/env bash
# check() evals its condition after the run, so conditions are single-quoted on purpose.
# shellcheck disable=SC2016
# Dependency handling in build-ios-dsyms.sh:
#   A. Xcode's "[CP] Check Pods Manifest.lock" phase fails when Pods/ is stale, which is why the
#      script must run `pod install` first.
#   B. The script runs `pod install` only when Pods/Manifest.lock != Podfile.lock.
#   C. The script fails when the Flutter build yields no Runner.app.dSYM.
#   D. Missing prerequisites stop the script before the first xcodebuild.
#
# Part A runs Xcode's real check-phase script (extracted from project.pbxproj) against temporary
# folders. Parts B-D run a sandboxed copy of the script with stubbed xcodebuild / pod / node /
# flutter and PATH limited to the stubs plus /usr/bin:/bin, so nothing in the repo is touched.
set -uo pipefail

MOBILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RN_IOS="$MOBILES_DIR/react-native/ios"
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

failures=0
check() { if eval "$2"; then echo "  PASS: $1"; else echo "  FAIL: $1"; failures=$((failures + 1)); fi; }

echo "Part A: Xcode's real [CP] Check Pods Manifest.lock phase"
perl -ne 'if (/shellScript = "(diff \\"\$\{PODS_PODFILE_DIR_PATH\}.*)";$/) { $s = $1; $s =~ s/\\n/\n/g; $s =~ s/\\"/"/g; print $s; exit }' \
  "$RN_IOS/QuickPizza.xcodeproj/project.pbxproj" >"$SANDBOX/check-pods.sh"
check "check phase found in project.pbxproj" 'grep -q "Manifest.lock" "$SANDBOX/check-pods.sh"'
run_check_phase() {
  PODS_PODFILE_DIR_PATH="$1" PODS_ROOT="$1/Pods" SCRIPT_OUTPUT_FILE_0="$SANDBOX/check.out" \
    bash "$SANDBOX/check-pods.sh" >"$SANDBOX/check.log" 2>&1
}
mkdir -p "$SANDBOX/phase/Pods"
echo "PODFILE CHECKSUM: new" >"$SANDBOX/phase/Podfile.lock"
echo "PODFILE CHECKSUM: old" >"$SANDBOX/phase/Pods/Manifest.lock"
run_check_phase "$SANDBOX/phase"
code=$?
check "stale Pods/ fails the phase (non-zero, got $code)" '[[ $code -ne 0 ]] && grep -q "not in sync" "$SANDBOX/check.log"'
cp "$SANDBOX/phase/Podfile.lock" "$SANDBOX/phase/Pods/Manifest.lock"
run_check_phase "$SANDBOX/phase"
code=$?
check "in-sync Pods/ passes the phase (exit 0, got $code)" '[[ $code -eq 0 ]]'

# Sandboxed Mobiles/ tree with stubs.
mkdir -p "$SANDBOX/Mobiles/scripts" "$SANDBOX/Mobiles/ios/Scripts" "$SANDBOX/Mobiles/react-native/ios/Pods" \
  "$SANDBOX/Mobiles/react-native/node_modules/react-native" "$SANDBOX/Mobiles/flutter" "$SANDBOX/bin"
cp "${SCRIPT_UNDER_TEST:-$MOBILES_DIR/scripts/build-ios-dsyms.sh}" "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh"
touch "$SANDBOX/Mobiles/ios/Config.xcconfig"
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
echo "xcodebuild $*" >>"$STUB_LOG"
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
printf '#!/usr/bin/env bash\nexit 0\n' >"$SANDBOX/bin/node"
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

# HIDE names stubs to leave off PATH, to simulate a missing tool.
run_script() {
  : >"$STUB_LOG"
  rm -rf "$SANDBOX/path"
  mkdir -p "$SANDBOX/path"
  local stub
  for stub in "$SANDBOX/bin/"*; do
    [[ " ${HIDE:-} " == *" $(basename "$stub") "* ]] || ln -s "$stub" "$SANDBOX/path/"
  done
  PATH="$SANDBOX/path:/usr/bin:/bin" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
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

echo ""
echo "Part B2: Pods/ is in sync -> pod install is not needed"
run_script --platform simulator
code=$?
check "pod install is skipped" '! grep -q "^pod install" "$STUB_LOG"'
check "build succeeds (exit 0, got $code)" '[[ $code -eq 0 ]]'

echo ""
echo "Part C: Flutter build succeeds but leaves no dSYM at all"
FLUTTER_DSYMS="" run_script --platform device
code=$?
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'
check "failure names the missing Runner.app.dSYM" 'grep -q "No Runner.app.dSYM" "$SANDBOX/run.log"'

echo ""
echo "Part C2: Flutter leaves only Flutter.framework.dSYM (engine copy), no Runner.app.dSYM"
FLUTTER_DSYMS="Flutter.framework.dSYM" run_script --platform device
code=$?
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'
check "failure names the missing Runner.app.dSYM" 'grep -q "No Runner.app.dSYM" "$SANDBOX/run.log"'

echo ""
echo "Part C3: Flutter leaves Runner.app.dSYM, App.framework.dSYM, Flutter.framework.dSYM"
FLUTTER_DSYMS="Runner.app.dSYM App.framework.dSYM Flutter.framework.dSYM" run_script --platform device
code=$?
check "script succeeds (exit 0, got $code)" '[[ $code -eq 0 ]]'
check "all three Flutter dSYMs collected" '[[ $(find "$SANDBOX/out/flutter-iphoneos" -maxdepth 1 -name "*.dSYM" | wc -l) -eq 3 ]]'

echo ""
echo "Part D: React Native node_modules missing (fresh clone without yarn install)"
mv "$SANDBOX/Mobiles/react-native/node_modules" "$SANDBOX/node_modules.away"
run_script --platform simulator
code=$?
mv "$SANDBOX/node_modules.away" "$SANDBOX/Mobiles/react-native/node_modules"
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'
check "message gives the install command" 'grep -q "yarn install --immutable" "$SANDBOX/run.log"'
check "no xcodebuild ran" '! grep -q "^xcodebuild" "$STUB_LOG"'

echo ""
echo "Part D2: --platform device without flutter on PATH"
HIDE=flutter run_script --platform device
code=$?
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'
check "message names flutter" 'grep -q "flutter not found" "$SANDBOX/run.log"'
check "no xcodebuild ran" '! grep -q "^xcodebuild" "$STUB_LOG"'

echo ""
echo "Part D3: node missing, and Pods/ stale without pod on PATH"
echo "PODFILE CHECKSUM: old" >"$SB_RN/Pods/Manifest.lock"
HIDE="node pod" run_script --platform simulator
code=$?
check "script fails (non-zero, got $code)" '[[ $code -ne 0 ]]'
check "message names node" 'grep -q "node not found" "$SANDBOX/run.log"'
check "message names pod" 'grep -q "pod not found" "$SANDBOX/run.log"'
check "no xcodebuild ran" '! grep -q "^xcodebuild" "$STUB_LOG"'

echo ""
echo "Part D4: simulator run does not need flutter, and in-sync Pods/ does not need pod"
cp "$SB_RN/Podfile.lock" "$SB_RN/Pods/Manifest.lock"
HIDE="flutter pod" run_script --platform simulator
code=$?
check "script succeeds (exit 0, got $code)" '[[ $code -eq 0 ]]'

echo ""
if [[ $failures -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "$failures check(s) failed"
exit 1
