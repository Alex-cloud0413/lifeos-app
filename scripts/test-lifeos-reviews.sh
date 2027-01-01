#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="$(mktemp -d "${TMPDIR:-/tmp}/lifeos-reviews.XXXXXX")"
trap 'rm -f "$build/check"; rmdir "$build"' EXIT
swiftc -D DEBUG -D DAYLINE_LOCAL -D PHONE_LEDGER_TESTS -parse-as-library -module-name ReviewTests -target "$(uname -m)-apple-macosx14.0" \
    Sources/DaylineCore/*.swift \
    App/Finance/{Transaction,AccountModel,LedgerModel,InstallmentPlan,SubscriptionModel,SubscriptionEngine,ExchangeRate,Formatters,BudgetModel,LedgerViews,PhoneLedgerPages}.swift \
    App/Reviews/{ReviewClient,ReviewLedger,ReviewIncome,ReviewPlan,ReviewCloud,ReviewContext}.swift \
    Tests/ReviewChecks/*.swift -o "$build/check"
for zone in Asia/Shanghai America/Los_Angeles; do
    TZ="$zone" "$build/check" --preview-data
done
