#!/bin/bash
# Exercise the old and new SwiftData models in separate processes with no iCloud.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/lifeos-store-upgrade.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
base=(swiftc -whole-module-optimization -D DAYLINE_LOCAL -parse-as-library -target "$(uname -m)-apple-macosx14.0"
    App/Finance/{Transaction,Category,AccountModel,SubscriptionModel,LedgerModel,InstallmentPlan,ExchangeRate,SubscriptionEngine,Formatters}.swift
    Tests/FinanceChecks/StoreUpgrade.swift)
"${base[@]}" -module-name MoneyNote -D LEGACY_STORE -o "$temp/legacy"
"${base[@]}" -module-name Dayline Sources/DaylineCore/*.swift \
    App/Finance/{MoneyNoteUpgrade,BudgetModel,CategoryOperations,DataMaintenance,FinanceArchive,LedgerVerification,LedgerViews}.swift \
    App/Reviews/{ReviewClient,ReviewLedger,ReviewIncome,ReviewPlan,ReviewCloud,ReviewContext}.swift \
    App/Conversation/DialogueModels.swift App/LedgerOperation.swift -o "$temp/current"
for version in 1.5.2 2.0.0; do
    support="$temp/lifeos-store-upgrade.$version"
    mkdir "$support"
    "$temp/legacy" "$support" "$version"
    "$temp/current" "$support" "$version" upgrade
    "$temp/current" "$support" "$version" reopen
done
