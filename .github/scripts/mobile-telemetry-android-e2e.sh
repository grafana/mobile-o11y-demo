#!/usr/bin/env bash
# Single-app Android emulator E2E for mobile_demo_telemetry (one matrix leg).
set -euo pipefail

APP="${1:?usage: mobile-telemetry-android-e2e.sh <flutter|react-native|android-native>}"

case "$APP" in
  flutter)
    APK_PATH="apk/flutter/app-debug.apk"
    E2E_APP="flutter"
    PACKAGE="com.example.flutter_mobile_o11y_demo"
    ;;
  react-native)
    APK_PATH="$(ls apk/react-native/*.apk | head -1)"
    E2E_APP="react-native"
    PACKAGE="com.grafana.quickpizza.rn"
    ;;
  android-native)
    APK_PATH="apk/android-native/app-native.apk"
    E2E_APP="android-native"
    PACKAGE="com.grafana.quickpizza.android"
    ;;
  *)
    echo "Unknown app: $APP"
    exit 1
    ;;
esac

echo "==> ${APP}: install and E2E"
adb install -r "$APK_PATH"
bash Mobiles/e2e/run_e2e_tests.sh --app="$E2E_APP" --platform=android
sleep 30
adb shell am force-stop "$PACKAGE" || true

[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" = "true" ] || echo "Skipping handled-exception diagnostics for ${APP}."
[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" != "true" ] || echo "==> ${APP}: handled-exception diagnostics E2E"
[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" != "true" ] || bash Mobiles/e2e/run_e2e_tests.sh --app="$E2E_APP" --platform=android --flow=handled-exception
[ "${RUN_HANDLED_EXCEPTION_DIAGNOSTICS:-}" != "true" ] || sleep 30

[ "${RUN_CRASH_DIAGNOSTICS:-}" = "true" ] || echo "Skipping crash diagnostics for ${APP}."
[ "${RUN_CRASH_DIAGNOSTICS:-}" != "true" ] || echo "==> ${APP}: crash diagnostics E2E"
[ "${RUN_CRASH_DIAGNOSTICS:-}" != "true" ] || bash Mobiles/e2e/run_e2e_tests.sh --app="$E2E_APP" --platform=android --flow=diagnostics
[ "${RUN_CRASH_DIAGNOSTICS:-}" != "true" ] || sleep 30

echo "E2E completed for ${APP} (Android)."