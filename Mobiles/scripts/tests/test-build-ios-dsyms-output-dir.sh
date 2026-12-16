#!/usr/bin/env bash
# check() evals its condition after the run, so conditions are single-quoted on purpose.
# shellcheck disable=SC2016,SC2034
# Runs build-ios-dsyms.sh with --output-dir pointing at a folder that already holds
# unrelated user files, and checks whether those files survive. Also covers keeping the last good
# dSYMs when a build fails, the log path shown before a build, and usage output.
#
# Xcode is stubbed (fake xcode-select / xcodebuild on PATH) so no real build runs, and the
# script is copied into a throwaway Mobiles/ tree so nothing in the repo is touched.
set -uo pipefail

REPO_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/build-ios-dsyms.sh"
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

mkdir -p "$SANDBOX/Mobiles/scripts" "$SANDBOX/Mobiles/ios" "$SANDBOX/Mobiles/react-native/ios/Pods" \
  "$SANDBOX/Mobiles/react-native/node_modules/react-native" "$SANDBOX/bin"
cp "$REPO_SCRIPT" "$SANDBOX/Mobiles/scripts/"
touch "$SANDBOX/Mobiles/ios/Config.xcconfig"
mkdir -p "$SANDBOX/Mobiles/ios/Scripts"
printf '#!/bin/bash\nexit 0\n' > "$SANDBOX/Mobiles/ios/Scripts/generate-config.sh"
echo "PODFILE CHECKSUM: x" | tee "$SANDBOX/Mobiles/react-native/ios/Podfile.lock" >"$SANDBOX/Mobiles/react-native/ios/Pods/Manifest.lock"

cat >"$SANDBOX/bin/xcode-select" <<'EOF'
#!/usr/bin/env bash
echo /Applications/Xcode.app/Contents/Developer
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$SANDBOX/bin/node"
# XCODEBUILD_MODE=fail refuses to build; XCODEBUILD_MODE=ok fakes a Release build with a dSYM.
# XCODEBUILD_MODE=fail-rn builds the native app and fails the React Native one.
# SEEN_AT_START, when set, receives a copy of the run's output as it was when the first build began.
cat >"$SANDBOX/bin/xcodebuild" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "-version" ]] && { echo "Xcode 16.0 (stub)"; exit 0; }
if [[ -n "${SEEN_AT_START:-}" && ! -f "$SEEN_AT_START" ]]; then cp "$RUN_LOG" "$SEEN_AT_START"; fi
if [[ "${XCODEBUILD_MODE:-fail}" == fail-rn && " $* " == *" -workspace "* ]]; then
  echo "AppDelegate.swift:1:1: error: rn boom"
  exit 65
fi
if [[ "${XCODEBUILD_MODE:-fail}" == fail ]]; then
  echo "ConfigService.swift:21:9: error: cannot find 'BuildConfig' in scope"
  for i in $(seq 1 20); do echo "PruneExplicitPrecompiledModules filler $i"; done
  echo "** BUILD FAILED **" >&2
  exit 65
fi
while [[ $# -gt 0 ]]; do
  case "$1" in
    -derivedDataPath) derived="$2"; shift 2 ;;
    -scheme) scheme="$2"; shift 2 ;;
    *) shift ;;
  esac
done
dwarf="$derived/Build/Products/Release-iphonesimulator/$scheme.app.dSYM/Contents/Resources/DWARF"
mkdir -p "$dwarf"
cp /usr/bin/true "$dwarf/$scheme"
echo "** BUILD SUCCEEDED ** (stub)"
EOF
chmod +x "$SANDBOX/bin/"*

failures=0
check() { if eval "$2"; then echo "  PASS: $1"; else echo "  FAIL: $1"; failures=$((failures + 1)); fi; }

seed_user_dir() {
  rm -rf "$USER_DIR"
  mkdir -p "$USER_DIR/project" "$USER_DIR/Other.app.dSYM"
  echo "important notes" >"$USER_DIR/notes.txt"
  echo "source" >"$USER_DIR/project/main.swift"
}

# A user's folder with work in it, mistakenly passed as --output-dir.
USER_DIR="$SANDBOX/Desktop"

echo "Scenario 1: build fails right away"
seed_user_dir
XCODEBUILD_MODE=fail PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
  --output-dir "$USER_DIR" >"$SANDBOX/run1.log" 2>&1
check "user files survive a failed run" '[[ -f "$USER_DIR/notes.txt" && -f "$USER_DIR/project/main.swift" && -d "$USER_DIR/Other.app.dSYM" ]]'

echo "Scenario 2: successful simulator build, run twice, with a stale artifact from an earlier run"
seed_user_dir
mkdir -p "$USER_DIR/native-iphonesimulator/Stale.app.dSYM"
for run in 1 2; do
  XCODEBUILD_MODE=ok PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
    --output-dir "$USER_DIR" >"$SANDBOX/run2-$run.log" 2>&1
  code=$?
  check "run $run exits 0" '[[ $code -eq 0 ]]'
done
check "user files survive successful runs" '[[ -f "$USER_DIR/notes.txt" && -f "$USER_DIR/project/main.swift" && -d "$USER_DIR/Other.app.dSYM" ]]'
check "stale artifact from earlier run is removed" '[[ ! -d "$USER_DIR/native-iphonesimulator/Stale.app.dSYM" ]]'
check "new native and RN dSYMs are collected" '[[ -d "$USER_DIR/native-iphonesimulator/QuickPizzaIos.app.dSYM" && -d "$USER_DIR/react-native-iphonesimulator/QuickPizza.app.dSYM" ]]'
check "summary does not list the user's unrelated dSYM" '! grep -q "Other.app.dSYM" "$SANDBOX/run2-2.log"'
check "summary lists the collected dSYMs" 'grep -q "native-iphonesimulator/QuickPizzaIos.app.dSYM" "$SANDBOX/run2-2.log"'

echo "Scenario 3: a failed build shows the compiler error and the log path"
XCODEBUILD_MODE=fail PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
  --output-dir "$SANDBOX/out3" >"$SANDBOX/run3.log" 2>&1
code=$?
check "failed run exits non-zero" '[[ $code -ne 0 ]]'
check "failed run prints the error: line" 'grep -q "error: cannot find .BuildConfig. in scope" "$SANDBOX/run3.log"'
check "failed run prints the full log path" 'grep -q "full log: .*dsym-derived-simulator.log" "$SANDBOX/run3.log"'
check "full log keeps every line" '[[ $(grep -c filler "$SANDBOX/Mobiles/ios/build/dsym-derived-simulator.log") -eq 20 ]]'

echo "Scenario 4: a failed device run keeps earlier simulator and device dSYMs"
mkdir -p "$USER_DIR/native-iphoneos/Old.app.dSYM"
XCODEBUILD_MODE=fail PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
  --platform device --output-dir "$USER_DIR" >"$SANDBOX/run4.log" 2>&1
check "simulator dSYMs survive a device run" '[[ -d "$USER_DIR/native-iphonesimulator/QuickPizzaIos.app.dSYM" && -d "$USER_DIR/react-native-iphonesimulator/QuickPizza.app.dSYM" ]]'
check "previous device dSYMs survive a failed device build" '[[ -d "$USER_DIR/native-iphoneos/Old.app.dSYM" ]]'
check "no staging folder is left behind" '[[ -z "$(find "$USER_DIR" -maxdepth 1 -name ".staging*")" ]]'

echo "Scenario 5: a failed rebuild keeps the last good dSYMs; a partial failure updates only what built"
rm -rf "$SANDBOX/out5"
XCODEBUILD_MODE=ok PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
  --output-dir "$SANDBOX/out5" >"$SANDBOX/run5a.log" 2>&1
touch "$SANDBOX/out5/native-iphonesimulator/QuickPizzaIos.app.dSYM/from-first-run" \
  "$SANDBOX/out5/react-native-iphonesimulator/QuickPizza.app.dSYM/from-first-run"
XCODEBUILD_MODE=fail PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
  --output-dir "$SANDBOX/out5" >"$SANDBOX/run5b.log" 2>&1
code=$?
check "failed rebuild exits non-zero" '[[ $code -ne 0 ]]'
check "native dSYM from the last good run is kept" '[[ -f "$SANDBOX/out5/native-iphonesimulator/QuickPizzaIos.app.dSYM/from-first-run" ]]'
check "RN dSYM from the last good run is kept" '[[ -f "$SANDBOX/out5/react-native-iphonesimulator/QuickPizza.app.dSYM/from-first-run" ]]'
XCODEBUILD_MODE=fail-rn PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" \
  --output-dir "$SANDBOX/out5" >"$SANDBOX/run5c.log" 2>&1
code=$?
check "RN failure exits non-zero" '[[ $code -ne 0 ]]'
check "native dSYM is replaced by the new build" '[[ -d "$SANDBOX/out5/native-iphonesimulator/QuickPizzaIos.app.dSYM" && ! -f "$SANDBOX/out5/native-iphonesimulator/QuickPizzaIos.app.dSYM/from-first-run" ]]'
check "RN dSYM from the last good run is kept" '[[ -f "$SANDBOX/out5/react-native-iphonesimulator/QuickPizza.app.dSYM/from-first-run" ]]'

echo "Scenario 6: the log path is on screen before the build starts"
rm -f "$SANDBOX/seen.txt"
# The stub reads run6.log while it is being written, to see what was printed so far.
# shellcheck disable=SC2094
RUN_LOG="$SANDBOX/run6.log" SEEN_AT_START="$SANDBOX/seen.txt" XCODEBUILD_MODE=ok PATH="$SANDBOX/bin:$PATH" \
  bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" --output-dir "$SANDBOX/out6" >"$SANDBOX/run6.log" 2>&1
check "output at build start includes the log path" 'grep -q "full log: .*dsym-derived-simulator.log" "$SANDBOX/seen.txt"'

echo "Scenario 7: usage"
PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" --bogus >"$SANDBOX/run7.out" 2>"$SANDBOX/run7.err"
code=$?
check "unknown option exits 1" '[[ $code -eq 1 ]]'
check "unknown option prints nothing on stdout" '[[ ! -s "$SANDBOX/run7.out" ]]'
check "unknown option prints usage on stderr" 'grep -q "Usage" "$SANDBOX/run7.err"'
PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" --help >"$SANDBOX/run7h.out" 2>&1
code=$?
check "--help exits 0" '[[ $code -eq 0 ]]'
check "--help shows the whole header" 'grep -q "Usage" "$SANDBOX/run7h.out" && grep -q "check git diff before committing" "$SANDBOX/run7h.out"'
check "--help stops at the header" '! grep -q "set -euo" "$SANDBOX/run7h.out"'
sed -i '' '3a\
# An extra header line.
' "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh"
PATH="$SANDBOX/bin:$PATH" bash "$SANDBOX/Mobiles/scripts/build-ios-dsyms.sh" --help >"$SANDBOX/run7e.out" 2>&1
check "--help still shows the last header line after the header grows" 'grep -q "check git diff before committing" "$SANDBOX/run7e.out"'

echo ""
if [[ $failures -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "$failures check(s) failed"
exit 1
