#!/bin/bash
# Run without arguments for the isolated A03/A10/A11 checks.
# Run with a backup directory (with default.store and optionally PersonalReview-*.json)
# and an unused .lifeledger destination for verified conversion.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/build/finance-transfer"
(
    cd "$root"
    swiftc -whole-module-optimization -D DAYLINE_LOCAL -parse-as-library -module-name MoneyNote \
        -target "$(uname -m)-apple-macosx14.0" Sources/DaylineCore/*.swift \
        App/Finance/{Transaction,Category,AccountModel,BudgetModel,SubscriptionModel,LedgerModel,InstallmentPlan,ExchangeRate,SubscriptionEngine,CategoryOperations,DataMaintenance,FinanceArchive,LedgerVerification,LedgerViews,Formatters}.swift \
        App/Reviews/{ReviewClient,ReviewLedger,ReviewIncome,ReviewPlan,ReviewCloud,ReviewContext}.swift \
        Tests/FinanceChecks/FinanceTransfer.swift -o build/finance-transfer/check
)
"$root/build/finance-transfer/check" "$@"
