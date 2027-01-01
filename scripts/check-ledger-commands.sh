#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/lifeos-ledger-check.XXXXXX")
trap 'rm -f "$work/ledger-check"; rmdir "$work"' EXIT
xcrun swiftc -swift-version 5 -j 2 -whole-module-optimization -parse-as-library \
  Sources/DaylineCore/*.swift \
  App/Finance/{AccountModel,Category,ExchangeRate,InstallmentPlan,LedgerModel,SubscriptionModel,Transaction}.swift \
  App/{LedgerCommands,LedgerOperation}.swift scripts/LedgerCommandChecks.swift -o "$work/ledger-check"
"$work/ledger-check"
