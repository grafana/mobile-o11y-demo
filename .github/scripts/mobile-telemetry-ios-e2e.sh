#!/usr/bin/env bash
# Single-app iOS simulator E2E for mobile_demo_telemetry (one matrix leg).
set -euo pipefail

APP="${1:?usage: mobile-telemetry-ios-e2e.sh <ios-native|flutter|react-native>}"
APP_PATH="${2:?usage: mobile-telemetry-ios-e2e.sh <app> <path-to-.app>}"

case "$APP" in
  ios-native)
    E2E_APP="ios-native"
    BUNDLE_ID="com.grafana.QuickPizzaIos"
    ;;
  flutter)
    E2E_APP="flutter"
    BUNDLE_ID="com.example.flutterMobileO11yDemo"
    ;;
  react-native)
    E2E_APP="react-native"
    BUNDLE_ID="com.grafana.quickpizza"
    ;;
  *)
    echo "Unknown app: $APP"
    exit 1
    ;;
esac

if [ ! -d "$APP_PATH" ]; then
  echo "Expected .app at $APP_PATH but it does not exist"
  exit 1
fi

echo "==> ${APP}: install and E2E"
xcrun simctl uninstall booted "$BUNDLE_ID" || true
xcrun simctl install booted "$APP_PATH"
xcrun simctl get_app_container booted "$BUNDLE_ID"
bash Mobiles/e2e/run_e2e_tests.sh --app="$E2E_APP" --platform=ios

[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" = "true" ] || echo "Skipping handled-exception diagnostics for ${APP}."
[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" != "true" ] || echo "==> ${APP}: handled-exception diagnostics E2E"
[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" != "true" ] || bash Mobiles/e2e/run_e2e_tests.sh --app="$E2E_APP" --platform=ios --flow=handled-exception
[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" != "true" ] || sleep 30

[ "${RUN_CRASH_DIAGNOSTICS:-}" = "true" ] || echo "Skipping crash diagnostics for ${APP}."
[ "${RUN_CRASH_DIAGNOSTICS:-}" != "true" ] || echo "==> ${APP}: crash diagnostics E2E"
[ "${RUN_CRASH_DIAGNOSTICS:-}" != "true" ] || bash Mobiles/e2e/run_e2e_tests.sh --app="$E2E_APP" --platform=ios --flow=diagnostics
[ "${RUN_CRASH_DIAGNOSTICS:-}" != "true" ] || sleep 30

echo "E2E completed for ${APP} (iOS)."