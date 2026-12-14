#!/usr/bin/env bash
# Fail release CI when every configured faro-cli stack upload failed.
# Env: DEV_CONFIGURED / PROD_CONFIGURED (true|false), same predicates as upload steps.
# Env: DEV_OUTCOMES / PROD_OUTCOMES — space-separated step outcomes (success|failure|skipped).
set -euo pipefail

dev_configured="${DEV_CONFIGURED:-false}"
prod_configured="${PROD_CONFIGURED:-false}"
dev_outcomes="${DEV_OUTCOMES:-}"
prod_outcomes="${PROD_OUTCOMES:-}"

stack_upload_succeeded() {
  local outcomes="$1"
  local attempted=false
  local outcome
  for outcome in $outcomes; do
    if [ "$outcome" = "skipped" ]; then
      continue
    fi
    attempted=true
    if [ "$outcome" != "success" ]; then
      return 1
    fi
  done
  if [ "$attempted" = true ]; then
    return 0
  fi
  return 1
}

dev_ok=false
prod_ok=false

if [ "$dev_configured" = "true" ] && stack_upload_succeeded "$dev_outcomes"; then
  dev_ok=true
fi
if [ "$prod_configured" = "true" ] && stack_upload_succeeded "$prod_outcomes"; then
  prod_ok=true
fi

if [ "$dev_ok" = true ] || [ "$prod_ok" = true ]; then
  echo "Source map upload: at least one stack succeeded (dev=${dev_ok}, prod=${prod_ok}). Continuing to E2E."
  exit 0
fi

if [ "$dev_configured" = "true" ] || [ "$prod_configured" = "true" ]; then
  echo "Source map upload failed for every configured stack (dev=${dev_configured}, prod=${prod_configured})."
  echo "Dev step outcomes:${dev_outcomes:- (none)}"
  echo "Prod step outcomes:${prod_outcomes:- (none)}"
  exit 1
fi

echo "No source map stacks configured for upload; skipping upload gate."
exit 0