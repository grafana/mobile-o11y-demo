#!/usr/bin/env bash
# Runs only require_xcode() from build-ios-dsyms.sh against real Xcode installs selected via
# DEVELOPER_DIR (Apple's per-process override of xcode-select). Versioned bundle names are
# simulated with symlinks to the real /Applications/Xcode.app, so the real xcode-select and
# xcodebuild see e.g. .../Xcode_16.4.app/Contents/Developer. Nothing is built.
set -uo pipefail

REPO_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/build-ios-dsyms.sh"
REAL_XCODE="$(xcode-select -p)"
REAL_XCODE="${REAL_XCODE%/Contents/Developer}"
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

sed -n '/^require_xcode() {/,/^}/p' "$REPO_SCRIPT" >"$SANDBOX/require_xcode.sh"

failures=0
run_case() {
  local expect="$1" dev_dir="$2" out code
  out="$(DEVELOPER_DIR="$dev_dir" bash -c "set -euo pipefail; source '$SANDBOX/require_xcode.sh'; require_xcode" 2>&1)"
  code=$?
  local got=accept
  [[ $code -ne 0 ]] && got=reject
  local status=PASS
  if [[ "$got" != "$expect" ]]; then status=FAIL; failures=$((failures + 1)); fi
  printf '  %s: expected %-6s got %-6s %s\n' "$status" "$expect" "$got" "$dev_dir"
  [[ "$got" == accept ]] && printf '        %s\n' "$(grep '^Using' <<<"$out")"
}

for name in "Xcode_16.4.app" "Xcode-beta.app" "Xcode 16.app"; do
  ln -s "$REAL_XCODE" "$SANDBOX/$name"
done

echo "Real Xcode is at: $REAL_XCODE"
run_case accept "$REAL_XCODE/Contents/Developer"
run_case accept "$SANDBOX/Xcode_16.4.app/Contents/Developer"
run_case accept "$SANDBOX/Xcode-beta.app/Contents/Developer"
run_case accept "$SANDBOX/Xcode 16.app/Contents/Developer"
if [[ -d /Library/Developer/CommandLineTools ]]; then
  run_case reject /Library/Developer/CommandLineTools
fi

echo ""
if [[ $failures -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "$failures case(s) failed"
exit 1
