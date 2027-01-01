import Foundation

enum InstallmentPlan {
    enum DeletionScope: CaseIterable {
        case single, following, all
    }

    static func records(for record: TxRecord, among records: [TxRecord]) -> [TxRecord] {
        guard let groupID = record.installmentGroupID else { return [record] }
        return records.filter { $0.installmentGroupID == groupID }.sorted {
            if $0.installmentIndex != $1.installmentIndex { return $0.installmentIndex < $1.installmentIndex }
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.createdAt < $1.createdAt
        }
    }

    static func deletionTargets(for record: TxRecord, scope: DeletionScope,
                                among records: [TxRecord]) -> [TxRecord] {
        if scope == .single { return record.isTrashed ? [] : [record] }
        return self.records(for: record, among: records).filter {
            !$0.isTrashed && (scope == .all || $0.installmentIndex >= record.installmentIndex)
        }
    }

    /// Whole cents guarantee positive installments and an exact total, including tiny amounts.
    static func amounts(total: Double, periods: Int) -> [Double] {
        guard total.isFinite, total > 0, total < 1_000_000_000, (2...60).contains(periods) else { return [] }
        return shares(total: total, count: periods)
    }

    /// Round regular payments in whole currency units; put the remainder in the last payment.
    /// For very small payments, round down to keep every CNY installment positive.
    static func shares(total: Double, count: Int) -> [Double] {
        guard count > 0, total.isFinite, total > 0, total < 1_000_000_000 else { return [] }
        let cents = Int((total * 100).rounded())
        guard cents >= count else { return [] }
        let nearest = Int((Double(cents) / Double(count)).rounded())
        let regular = nearest * (count - 1) < cents ? nearest : cents / count
        return Array(repeating: Double(regular) / 100, count: count - 1)
            + [Double(cents - regular * (count - 1)) / 100]
    }
}

nonisolated enum AllocationUnit: String, CaseIterable, Codable {
    case month = "按月"
    case day = "按天"

    var averageLabel: String { self == .day ? "每天平摊约" : "每月平摊约" }

    func count(start: Date, months: Int, calendar: Calendar = .current) -> Int {
        guard self == .day else { return months }
        let first = calendar.startOfDay(for: start)
        guard let end = calendar.date(byAdding: .month, value: months, to: first) else { return 0 }
        return calendar.dateComponents([.day], from: first, to: end).day ?? 0
    }

    func date(at index: Int, start: Date, calendar: Calendar = .current) -> Date? {
        calendar.date(byAdding: self == .day ? .day : .month, value: index, to: start)
    }

    static func share(total: Double, count: Int, index: Int, scale: Double = 100) -> Double {
        guard count > 0, index >= 0, index < count, total.isFinite,
              total >= 0, total < 1_000_000_000 else { return 0 }
        let units = Int((total * scale).rounded())
        return Double(units / count + (index < units % count ? 1 : 0)) / scale
    }
}

extension InstallmentPlan {
    /// Reconstruct an old total only after a user confirms an intact group.
    /// A missing, duplicate or trashed share must not be treated as a smaller payment.
    static func verifiableLegacyTotal(_ records: [TxRecord]) -> Double? {
        guard let first = records.first, let id = first.installmentGroupID,
              records.count == first.installmentCount,
              records.allSatisfy({ $0.installmentGroupID == id && $0.isInstallment &&
                  $0.installmentCount == first.installmentCount && $0.paymentMode == .legacy &&
                  !$0.isTrashed && $0.type == first.type && $0.amount > 0 }),
              Set(records.map(\.installmentIndex)) == Set(1...records.count) else { return nil }
        let total = records.reduce(0) { $0 + $1.amount }
        return total.isFinite && total < 1_000_000_000 ? EntryCurrency.CNY.rounded(total) : nil
    }

    @discardableResult
    static func verify(_ records: [TxRecord], as mode: PaymentMode, now: Date = .now) -> Bool {
        guard mode != .legacy, let total = verifiableLegacyTotal(records),
              let first = records.first(where: { $0.installmentIndex == 1 }) else { return false }
        for entry in records {
            entry.setPayment(mode, paid: mode == .prepaid ? first.date : nil, total: total)
        }
        if mode == .prepaid { first.markForReview(at: now) }
        return true
    }
}
