#!/bin/bash
# A11 uses synthetic SwiftData stores and a temporary command-line test executable only.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/lifeos-offline.XXXXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
swiftc -whole-module-optimization -D DAYLINE_LOCAL -parse-as-library -module-name FinanceOfflineChecks \
    -target "$(uname -m)-apple-macosx14.0" Sources/DaylineCore/*.swift \
    App/Finance/{Transaction,Category,AccountModel,BudgetModel,SubscriptionModel,LedgerModel,InstallmentPlan,ExchangeRate,SubscriptionEngine,CategoryOperations,DataMaintenance,FinanceArchive,LedgerViews,Formatters}.swift \
    App/Reviews/{ReviewClient,ReviewLedger,ReviewIncome,ReviewPlan,ReviewCloud,ReviewContext}.swift \
    Tests/FinanceChecks/OfflineReplicaChecks.swift -o "$temp/check"
"$temp/check"
