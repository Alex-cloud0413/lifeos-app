import Foundation
import CryptoKit

/// Calendar intervals and report keys always use local civil dates, never rolling windows.
enum ReviewRange: String, CaseIterable, Codable {
    case week = "本周", month = "本月", quarter = "本季度", year = "本年"

    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = 2
        value.timeZone = .current
        return value
    }

    func start(at date: Date) -> Date {
        let c = Self.calendar
        let day = c.startOfDay(for: date)
        if self == .week {
            return c.date(byAdding: .day, value: -((c.component(.weekday, from: day) + 5) % 7), to: day)!
        }
        var parts = c.dateComponents([.year, .month], from: date)
        if self == .quarter { parts.month = ((parts.month! - 1) / 3) * 3 + 1 }
        if self == .year { parts.month = 1 }
        return c.date(from: parts)!
    }

    static func day(_ date: Date) -> String {
        let d = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
    }

    static func tomorrow(_ date: Date) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))!
    }
}

func reviewDigest(_ value: String) -> String {
    let hex = Array("0123456789abcdef".utf8)
    var bytes = [UInt8]()
    bytes.reserveCapacity(64)
    for byte in SHA256.hash(data: Data(value.utf8)) {
        bytes.append(hex[Int(byte >> 4)])
        bytes.append(hex[Int(byte & 15)])
    }
    return String(decoding: bytes, as: UTF8.self)
}

struct ReviewAmounts: Codable, Equatable {
    var income = 0.0
    var outflow = 0.0
    var cost = 0.0
    var net: Double { income - outflow }
    enum CodingKeys: String, CodingKey {
        case income = "实际收入", outflow = "实际付款", cost = "期间成本"
    }
}

struct EconomicEvent: Identifiable {
    let id: String
    let date: Date
    // Cash calibration needs a stable instant. A pre-entered day can still carry
    // the time of the original entry, which is not a second payment time.
    let cashDate: Date
    let isSalary: Bool
    let regularSalary: Bool
    let submitted: Date
    let ledger: String
    let category: String
    let note: String
    let signed: Double
    let method: String
    let share: Double
    var digest: String {
        reviewDigest([id, String(Int64((date.timeIntervalSince1970 * 1000).rounded())), ledger, category,
                      note, String(signed), method, String(share)].joined(separator: "\u{1f}"))
    }
    var label: String { "\(ReviewRange.day(date)) · \(category) · \(signed.asCurrency)" }
    var representation: [String: String] {
        ["日期": ReviewRange.day(date), "归属": ledger == "work" ? "个人事业" : ledger == "life" ? "生活" : "未归类",
         "分类": category, "备注": ReviewEvidence.clean(note), "收付方式": method,
         "实际收付（收入正支出负）": String(signed), "首期或当期金额": String(share)]
    }
}

struct LedgerSnapshot {
    struct Cost {
        var date: Date
        var ledger: String
        var amount: Double
        var category: String
        var id: String
    }
    let now: Date
    var events: [EconomicEvent] = []
    var costs: [Cost] = []
    var unknown = [Date]()
    var pending = 0.0
    var earliest: Date? { [events.first?.date, costs.first?.date].compactMap { $0 }.min() }

    static func recognitionDate(_ record: TxRecord) -> Date {
        // paidAt is only set for a confirmed installment payment.
        record.paidAt ?? record.date
    }
    static func isRecognized(_ record: TxRecord, now: Date = .now) -> Bool {
        isRecognized(record, before: ReviewRange.tomorrow(now))
    }
    private static func isRecognized(_ record: TxRecord, before cutoff: Date) -> Bool {
        guard record.isActiveTransaction, recognitionDate(record) < cutoff else { return false }
        return !record.isInstallment || record.paymentMode != .installment || record.paidAt != nil
    }

    init(records: [TxRecord], subscriptions: [SubscriptionModel], now: Date = .now) {
        self.now = now
        let subs = Dictionary(subscriptions.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let cutoff = ReviewRange.tomorrow(now)
        let calendar = ReviewRange.calendar
        var seen = Set<String>()
        for record in records where record.isActiveTransaction {
            guard Self.isRecognized(record, before: cutoff) else {
                if record.type == .expense && record.isInstallment && record.paymentMode == .installment && record.paidAt == nil {
                    pending += record.amount
                }
                continue
            }
            let id = record.reviewID
            guard (!record.isInstallment && !record.isSubscription) || seen.insert(id).inserted else { continue }
            let ledger = record.ledgerKey
            var date = Self.recognitionDate(record)
            let category = record.displayCategory
            if record.type == .expense {
                costs.append(Cost(date: date, ledger: ledger, amount: record.amount, category: category, id: id))
            }
            var value = record.signedAmount
            var method = record.type == .income ? "到账" : "直接付款"
            var submitted = record.reviewEditedAt ?? record.createdAt
            if record.isSubscription {
                if let total = record.subscriptionPayment, let payment = record.subscriptionPaymentDate {
                    value = -total
                    date = payment
                } else if let sub = subs[record.subscriptionUID],
                          let payment = SubscriptionEngine.payment(for: record, subscription: sub) {
                    value = -payment.amount
                    date = payment.date
                } else {
                    if subs[record.subscriptionUID] == nil { unknown.append(date) }
                    continue
                }
                // Generated allocation dates never count as newly entered payments.
                submitted = max(calendar.startOfDay(for: date), record.reviewEditedAt ?? .distantPast)
                method = "订阅续费"
            } else if record.isInstallment {
                switch record.paymentMode {
                case .legacy:
                    unknown.append(date)
                    continue
                case .prepaid:
                    guard record.installmentIndex == 1, let total = record.prepaidTotal,
                          let payment = record.prepaidDate else { continue }
                    date = payment
                    value = record.type == .income ? total : -total
                    method = (record.type == .income ? "已收款平摊" : "已付款平摊") + " · \(record.allocation.rawValue)\(record.installmentCount)期"
                case .installment:
                    submitted = max(submitted, date)
                    method = (record.type == .income ? "分期到账" : "分期付款") + " · 第\(record.installmentIndex)期"
                }
            }
            guard date < cutoff, value != 0 else { continue }
            // The editor selects a day. A same-day entry saved after calibration uses its actual entry time.
            if !record.isSubscription && calendar.isDate(record.createdAt, inSameDayAs: date)
                && record.paymentMode != .installment {
                date = record.createdAt
            } else if record.isSubscription {
                date = calendar.startOfDay(for: date)
                if let sub = subs[record.subscriptionUID], calendar.isDate(sub.createdAt, inSameDayAs: date) {
                    date = sub.createdAt
                    submitted = max(submitted, date)
                }
            }
            let day = calendar.startOfDay(for: date)
            let scheduled = record.createdAt < day && !record.isSubscription &&
                !(record.isInstallment && record.paymentMode == .installment)
            let salary = record.type == .income && ledger == LedgerChoice.legacyKey &&
                !record.isInstallment && ["工资", "薪资", "薪水"].contains(record.categoryName)
            let regular = salary &&
                !["奖金", "年终", "一次性", "加班", "补发", "报销", "提成", "补贴"].contains {
                    record.subcategoryName.contains($0) || record.note.contains($0)
                }
            events.append(EconomicEvent(id: id, date: date, cashDate: scheduled ? day : date,
                                        isSalary: salary, regularSalary: regular, submitted: max(submitted, day),
                                        ledger: ledger, category: category, note: record.note, signed: value,
                                        method: method, share: record.amount))
        }
        costs.sort { ($0.date, $0.id) < ($1.date, $1.id) }
        events.sort { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    func amounts(from: Date, to: Date, ledger: String?) -> ReviewAmounts {
        var value = ReviewAmounts()
        for e in events where e.date >= from && e.date < to && (ledger == nil || e.ledger == ledger) {
            if e.signed > 0 { value.income += e.signed } else { value.outflow -= e.signed }
        }
        for c in costs where c.date >= from && c.date < to && (ledger == nil || c.ledger == ledger) {
            value.cost += c.amount
        }
        value.income = (value.income * 100).rounded() / 100
        value.outflow = (value.outflow * 100).rounded() / 100
        value.cost = (value.cost * 100).rounded() / 100
        return value
    }

    func fingerprint(_ from: Date, _ to: Date) -> String {
        let payments = events.lazy.filter { $0.date >= from && $0.date < to }.map(\.digest)
        let rows = costs.lazy.filter { $0.date >= from && $0.date < to }.map {
            "\($0.id)|\(ReviewRange.day($0.date))|\($0.ledger)|\($0.amount)|\($0.category)"
        }
        return reviewDigest(payments.joined(separator: ",") + rows.joined(separator: ","))
    }
}
