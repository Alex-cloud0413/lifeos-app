#if PHONE_LEDGER_TESTS
import Foundation
import SwiftData

extension ReviewChecks {
    static func phoneLedgerPages() async throws {
        let schema = Schema([TxRecord.self, AccountModel.self, SubscriptionModel.self, BudgetModel.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false
        let today = calendar.startOfDay(for: .now)
        let previous = calendar.date(byAdding: .month, value: -1, to: today)!
        let old = row(10, on: previous)
        let expense = row(35, on: today)
        let installment = row(20, on: previous)
        installment.installmentCount = 2
        installment.installmentGroupID = UUID()
        installment.setPayment(.installment, paid: today)
        let limit = BudgetModel(amount: 100)
        limit.monthKey = SubscriptionEngine.monthKey(today)
        context.insert(limit)
        for r in [old, expense, installment] { context.insert(r) }
        try context.save()
        let pages = PhoneLedgerPages()
        try pages.refresh(context, month: today, today: today)
        precondition(pages.records.count == 2 && pages.todayExpense == 55 && pages.remaining == 45)
        expense.amount = 38
        try context.save()
        try pages.refresh(context, month: previous, today: today)
        precondition(pages.records.count == 1 && pages.records.first === old)
        precondition(pages.todayExpense == 58 && pages.remaining == 42)
        try await pages.mergeRemote(context, month: today, today: today)
        precondition(pages.records.count == 2 && pages.todayExpense == 58 && pages.remaining == 42)

        // Simulate an imported row in a second context, including a row the
        // editing context has never seen. The UI must keep its own model instances.
        let peer = ModelContext(container)
        let incoming = row(7, on: today)
        peer.insert(incoming)
        try peer.save()
        try await pages.mergeRemote(context, month: today, today: today)
        precondition(pages.todayExpense == 65 && pages.records.count == 3)
        precondition(pages.records.allSatisfy { $0.modelContext === context })

        incoming.amount = 9
        try peer.save()
        try await pages.mergeRemote(context, month: today, today: today)
        precondition(pages.todayExpense == 67)
        precondition(pages.records.contains { $0.amount == 9 })
        incoming.note = "更正备注"
        try peer.save()
        try await pages.mergeRemote(context, month: today, today: today)
        precondition(pages.records.contains { $0.note == "更正备注" })
        incoming.deletedAt = .now
        try peer.save()
        try await pages.mergeRemote(context, month: today, today: today)
        precondition(pages.todayExpense == 58 && pages.records.count == 2)

        // The requested month changes while the background reader is running.
        let switchMonth = Task { @MainActor in
            try pages.refresh(context, month: previous, today: today)
        }
        try await pages.mergeRemote(context, month: today, today: today)
        try await switchMonth.value
        precondition(pages.records.count == 1 && pages.records.first === old)
        precondition(pages.todayExpense == 58 && pages.remaining == 42)

        expense.amount = 41
        try await pages.mergeRemote(context, month: today, today: today)
        precondition(pages.todayExpense == 61 && pages.remaining == 39)
        print("PASS: phone ledger edit, cross-month payment, budget, imported row, remote amount/note/deletion, month race and pending edit")
    }
}
#endif
