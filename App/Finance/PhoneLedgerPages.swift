#if os(iOS) || PHONE_LEDGER_TESTS
import SwiftData
import SwiftUI

/// A registered SwiftData object can still have its previous values after
/// another context saves. Matching the identifier alone would miss edits.
private struct LedgerRowVersion: Equatable, Sendable {
    let id: PersistentIdentifier
    let amount: Double
    let type, category, icon, subcategory, note: String
    let date, created: Date
    let deleted: Date?
    let allocation, book, foreign: String?
    let group: UUID?
    let index, count: Int
    let subscription, period: String

    init(_ row: TxRecord) {
        id = row.persistentModelID
        amount = row.amount
        type = row.typeRaw
        category = row.categoryName
        icon = row.categoryIcon
        subcategory = row.subcategoryName
        note = row.note
        date = row.date
        created = row.createdAt
        deleted = row.deletedAt
        allocation = row.allocationRaw
        book = row.bookID
        foreign = row.foreignAmountRaw
        group = row.installmentGroupID
        index = row.installmentIndex
        count = row.installmentCount
        subscription = row.subscriptionUID
        period = row.subscriptionMonthKey
    }
}

private func ledgerRows(_ context: ModelContext, month: Date, today: Date) throws -> [TxRecord] {
    try context.fetch(FetchDescriptor(predicate: LedgerAnalytics.pageRecords(month: month, today: today),
                                     sortBy: [SortDescriptor(\TxRecord.date, order: .reverse)]))
}

/// Only value types cross executors. Keep all editable models in the UI context.
private actor LedgerPageReader {
    func versions(_ container: ModelContainer, month: Date, today: Date) throws -> [LedgerRowVersion] {
        try Task.checkCancellation()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return try ledgerRows(context, month: month, today: today).map(LedgerRowVersion.init)
    }
}

/// Both retained pages use the same result. A save, date change or a newer
/// import takes precedence over an older background read.
@MainActor @Observable
final class PhoneLedgerPages {
    @ObservationIgnored private let reader = LedgerPageReader()
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var versions: [LedgerRowVersion] = []
    @ObservationIgnored private var loadedDay: Date?
    @ObservationIgnored private var loadedMonth: Date?
    private(set) var transactions: [TxRecord] = []
    private(set) var subscriptions: [SubscriptionModel] = []
    private(set) var budgets: [BudgetModel] = []
    private(set) var records: [TxRecord] = []
    private(set) var expenses: [TxRecord] = []
    private(set) var income = 0.0
    private(set) var todayExpense = 0.0
    private(set) var remaining: Double?

    func mergeRemote(_ context: ModelContext, month: Date, today: Date) async throws {
        revision &+= 1
        let token = revision
        let incoming = try await reader.versions(context.container, month: month, today: today)
        guard token == revision, !Task.isCancelled else { return }
        // Older-month browsing also shows today's total and current budget.
        // Only reuse the rows when they cover both screens.
        let reuse = !context.hasChanges && today == loadedDay && month == loadedMonth
            && Calendar.current.isDate(month, equalTo: today, toGranularity: .month)
            && incoming == versions
        try update(context, month: month, today: today, reuse: reuse)
    }

    func refresh(_ context: ModelContext, month: Date, today: Date) throws {
        revision &+= 1
        try update(context, month: month, today: today, reuse: false)
    }

    private func update(_ context: ModelContext, month: Date, today: Date, reuse: Bool) throws {
        let calendar = Calendar.current
        let current = calendar.isDate(month, equalTo: today, toGranularity: .month)
        let rows = reuse ? transactions : try ledgerRows(context, month: month, today: today)
        let subs = try context.fetch(FetchDescriptor<SubscriptionModel>())
        let limits = try context.fetch(FetchDescriptor<BudgetModel>())
        let timeline = reuse ? records : LedgerAnalytics.timeline(rows, month: month)
        let thisMonth = current ? timeline : try LedgerAnalytics.timeline(ledgerRows(context, month: today, today: today), month: today)
        let charges = reuse ? expenses : thisMonth.filter {
            $0.isDetailExpense && calendar.isDate(LedgerSnapshot.recognitionDate($0), inSameDayAs: today)
        }
        let receipts = LedgerSnapshot(records: rows.filter { $0.type == .income }, subscriptions: subs)
        let interval = calendar.dateInterval(of: .month, for: month) ?? DateInterval()
        let limit = BudgetRules.effective(limits, month: today).first { $0.isTotal && $0.amount > 0 }

        if !reuse {
            versions = rows.map(LedgerRowVersion.init)
            loadedDay = today
            loadedMonth = month
            transactions = rows
            records = timeline
            expenses = charges
            todayExpense = LedgerAnalytics.detailExpenseTotal(charges)
        }
        subscriptions = subs
        budgets = limits
        income = receipts.amounts(from: interval.start, to: interval.end, ledger: nil).income
        remaining = limit.map { $0.amount - LedgerAnalytics.detailExpenseTotal(thisMonth) }
    }
}
#endif
