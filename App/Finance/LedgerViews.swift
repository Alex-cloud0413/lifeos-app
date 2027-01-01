import Foundation
import SwiftData

/// A filter for analytics, never a default for the next transaction.
enum LedgerScope: String, CaseIterable {
    case all = "全部"
    case life = "生活"
    case work = "个人事业"

    var key: String? {
        switch self {
        case .all: nil
        case .life: LedgerChoice.legacyKey
        case .work: "work"
        }
    }
}

extension LedgerAnalytics {
    // Include all installments even outside the selected period. Payment dates,
    // prepaid receipts and whole-group edits can span multiple months.
    static func pageRecords(month: Date, today: Date) -> Predicate<TxRecord> {
        let calendar = Calendar.current
        guard let range = calendar.dateInterval(of: .month, for: month),
              let day = calendar.dateInterval(of: .day, for: today) else { return #Predicate { _ in true } }
        let start = range.start, end = range.end, dayStart = day.start, dayEnd = day.end
        return #Predicate<TxRecord> { item in
            (item.date >= start && item.date < end) ||
            (item.date >= dayStart && item.date < dayEnd) ||
            item.installmentCount > 1 || item.installmentGroupID != nil
        }
    }
}

extension LedgerAnalytics {
    /// Details show each ordinary payment or allocation at its row amount. Include the
    /// full selected month's shares, even those after today. Never add the prepaid lump sum.
    static func detailExpenseTotal(_ rows: [TxRecord]) -> Double {
        let cents = rows.lazy.filter(\.isDetailExpense).reduce(0.0) { $0 + ($1.amount * 100).rounded() }
        return cents / 100
    }

    static func timeline(_ records: [TxRecord], month: Date) -> [TxRecord] {
        guard let period = Calendar.current.dateInterval(of: .month, for: month) else { return [] }
        return records.filter {
            $0.isActiveTransaction && (period.start..<period.end).contains(LedgerSnapshot.recognitionDate($0))
        }
    }
}

extension TxRecord {
    /// Unconfirmed installments remain visible as pending in the timeline.
    var isDetailExpense: Bool {
        guard isActiveTransaction && type == .expense else { return false }
        guard isInstallment else { return true }
        let details = AllocationDetails(raw: allocationRaw)
        return details.mode != .installment || details.paid != nil
    }

    var paymentLabel: String {
        switch (type, paymentMode) {
        case (.income, .installment): "分期收款"
        case (.income, .prepaid): "已收款平摊"
        default: paymentMode.rawValue
        }
    }

    func paymentState(at now: Date) -> String {
        if isInstallment, paymentMode == .installment, paidAt == nil { return type == .expense ? "待付" : "待收" }
        return LedgerSnapshot.isRecognized(self, now: now) ? "已记入" : "计划"
    }
}


enum StatsMetric: String, CaseIterable {
    case cost = "成本"
    case paid = "实际支出"
    case received = "收入"
}

/// Reuse the same amounts in the chart, rankings and every drill-down.
/// A payment of 6,000 split across twelve months contributes 6,000 to paid
/// in the first month and 500 to each month's cost.
struct StatsSeries {
    private let metric: StatsMetric
    let records: [TxRecord]
    private let payments: [PersistentIdentifier: EconomicEvent]

    init(_ source: [TxRecord], subscriptions: [SubscriptionModel], ledger: String?, metric: StatsMetric) {
        self.metric = metric
        // Cost follows the full details timeline. Only cash flows stop at today.
        if metric == .cost {
            records = source.filter { $0.isDetailExpense && (ledger == nil || ledger == $0.ledgerKey) }
            payments = [:]
            return
        }
        let type: TransactionType = metric == .received ? .income : .expense
        let candidates = source.filter { $0.isActiveTransaction && (ledger == nil || ledger == $0.ledgerKey) && $0.type == type }
        let now = Date.now
        let events = LedgerSnapshot(records: candidates.filter { $0.isInstallment || $0.isSubscription },
                                    subscriptions: subscriptions, now: now).events
        var byID = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var cash = [PersistentIdentifier: EconomicEvent]()
        self.records = candidates.filter { record in
            guard LedgerSnapshot.isRecognized(record, now: now) else { return false }
            guard record.isInstallment || record.isSubscription else { return true }
            guard let event = byID.removeValue(forKey: record.reviewID) else { return false }
            cash[record.persistentModelID] = event
            return true
        }
        payments = cash
    }

    func date(_ record: TxRecord) -> Date {
        payments[record.persistentModelID]?.date ?? LedgerSnapshot.recognitionDate(record)
    }

    func amount(_ record: TxRecord) -> Double {
        if metric == .cost { return EntryCurrency.CNY.rounded(record.amount) }
        return payments[record.persistentModelID].map { abs($0.signed) } ?? record.amount
    }

    func inMonth(_ month: Date, parent: String? = nil) -> [TxRecord] {
        guard let period = Calendar.current.dateInterval(of: .month, for: month) else { return [] }
        return records.filter {
            (parent == nil || $0.categoryName == parent) && (period.start..<period.end).contains(date($0))
        }
    }

    func total(_ records: [TxRecord]) -> Double {
        if metric == .cost { return LedgerAnalytics.detailExpenseTotal(records) }
        return records.reduce(0) { $0 + amount($1) }
    }
}
