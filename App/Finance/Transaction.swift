//
//  Transaction.swift
//  MoneyNote
//
//  一笔账的数据结构（账单流水）。
//  类型名用 TxRecord，避免和 SwiftUI 自带的 Transaction 撞名。
//

import Foundation
import SwiftData

/// 收支类型：支出 / 收入
enum TransactionType: String, Codable, CaseIterable {
    case expense = "支出"
    case income = "收入"
}

/// 一笔账单流水。@Model 表示它会被 SwiftData 自动存到本地数据库。
@Model
final class TxRecord {
    /// Soft deletion preserves all relationships and supports recovery across restarts.
    var deletedAt: Date? = nil
    var isTrashed: Bool { deletedAt != nil }
    /// Nil preserves existing and late-arriving CloudKit records in the life ledger.
    var bookID: String? = nil
    var ledgerKey: String {
        get { bookID ?? LedgerChoice.legacyKey }
        set { bookID = newValue }
    }

    /// 金额，永远存正数（用 type 区分收/支）
    var amount: Double = 0
    /// 收支类型，底层存字符串（"支出"/"收入"），更稳妥
    var typeRaw: String = "支出"
    /// 大类名称，例如「餐饮」
    var categoryName: String = ""
    /// 大类图标（emoji），例如 "🍜"
    var categoryIcon: String = ""
    /// 子类名称，可为空字符串（表示没选子类）
    var subcategoryName: String = ""
    /// 备注
    var note: String = ""
    /// 账单发生的日期（用户可改）
    var date: Date = Date.now
    /// 这条记录创建的时间（用于同一天内排序）
    var createdAt: Date = Date.now

    /// Legacy migration field. New versions neither display nor write account data.
    var account: AccountModel?

    var allocationRaw: String? = nil
    var foreignAmountRaw: String? = nil
    var allocation: AllocationUnit {
        get { AllocationDetails(raw: allocationRaw).unit }
        set { updateAllocation { $0.unit = newValue } }
    }
    var foreignAmount: ForeignAmount? {
        get { ForeignAmount(payload: foreignAmountRaw) }
        set { foreignAmountRaw = newValue?.payload }
    }

    // —— 分期相关 ——
    /// 同一组分期共用一个 ID；非分期为 nil
    var installmentGroupID: UUID? = nil
    /// 这是第几期（从 1 开始）
    var installmentIndex: Int = 1
    /// 总共几期（1 表示不是分期）
    var installmentCount: Int = 1

    // —— 订阅相关（由 SubscriptionEngine 自动生成的平摊流水）——
    /// 来源订阅的 uid；空字符串表示不是订阅生成的普通流水
    var subscriptionUID: String = ""
    /// 这笔订阅流水属于哪个月，形如 "2026-06"，用于「订阅×月份」去重
    var subscriptionMonthKey: String = ""

    init(amount: Double,
         type: TransactionType,
         categoryName: String,
         categoryIcon: String,
         subcategoryName: String = "",
         note: String = "",
         date: Date = .now,
         installmentGroupID: UUID? = nil,
         installmentIndex: Int = 1,
         installmentCount: Int = 1) {
        self.amount = amount
        self.typeRaw = type.rawValue
        self.categoryName = categoryName
        self.categoryIcon = categoryIcon
        self.subcategoryName = subcategoryName
        self.note = note
        self.date = date
        self.createdAt = .now
        self.installmentGroupID = installmentGroupID
        self.installmentIndex = installmentIndex
        self.installmentCount = installmentCount
    }

    /// 方便用枚举读写 type
    var type: TransactionType {
        get { TransactionType(rawValue: typeRaw) ?? .expense }
        set { typeRaw = newValue.rawValue }
    }

    /// 带符号的金额：支出为负、收入为正，方便算结余
    var signedAmount: Double {
        type == .expense ? -amount : amount
    }

    /// 无备注时的账目标题，优先使用更具体的子类名称。
    var displayCategory: String {
        subcategoryName.isEmpty ? categoryName : subcategoryName
    }

    /// 是不是分期里的一笔
    var isInstallment: Bool { installmentCount > 1 }

    /// 是不是订阅自动生成的平摊流水
    var isSubscription: Bool { !subscriptionUID.isEmpty }
}

extension TxRecord {
    var isActiveTransaction: Bool { !isTrashed && !isReviewMetadata }

    /// SwiftData can mirror a private review-zone CD_TxRecord into the local store.
    /// Only exclude its empty row with a recognized payload. Never edit or delete it.
    var isReviewMetadata: Bool {
        guard amount == 0, categoryName.isEmpty, categoryIcon.isEmpty, subcategoryName.isEmpty,
              !isSubscription, !isInstallment, installmentGroupID == nil,
              let data = Data(base64Encoded: note),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let profile = fields["profile"] as? [String: Any] ?? fields
        if profile["goal"] is String, profile["changed"] is NSNumber,
           profile["authorizationChanged"] is NSNumber, profile["balanceChanged"] is NSNumber { return true }
        guard let id = fields["id"] as? String, !id.isEmpty, fields["changed"] is NSNumber else { return false }
        if fields["text"] is String, fields["preference"] is Bool, fields["deleted"] is Bool { return true }
        return fields["kind"] is String && fields["state"] is Int && fields["fingerprint"] is String
            && fields["from"] is NSNumber && fields["to"] is NSNumber && fields["proposalHandled"] is Bool
    }
}

nonisolated enum PaymentMode: String, Codable, CaseIterable {
    case legacy = "待核对"
    case prepaid = "已付款平摊"
    case installment = "分期付款"
}

/// Keep the existing SwiftData/CloudKit field and its original nil / 按天 representation
/// until a user explicitly supplies payment details. A read never migrates a record.
nonisolated struct AllocationDetails: Codable, Equatable {
    struct Ownership: Codable, Equatable {
        var through: Date
        var ledger: String
    }

    var unit: AllocationUnit = .month
    var mode: PaymentMode?
    var paid: Date?
    var total: Double?
    var edited: Date?
    var entryID: String?
    var owners: [Ownership]?

    init(raw: String?) {
        guard let raw else { return }
        if let legacy = AllocationUnit(rawValue: raw) { unit = legacy; return }
        if let decoded = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)) {
            self = decoded
        }
    }

    var encoded: String? {
        if mode == nil && paid == nil && total == nil && edited == nil && entryID == nil && owners == nil {
            return unit == .day ? unit.rawValue : nil
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

extension TxRecord {
    private func updateAllocation(_ edit: (inout AllocationDetails) -> Void) {
        var details = AllocationDetails(raw: allocationRaw)
        let before = details
        edit(&details)
        if details != before { allocationRaw = details.encoded }
    }

    var paymentMode: PaymentMode { AllocationDetails(raw: allocationRaw).mode ?? .legacy }

    var paidAt: Date? {
        guard isInstallment else { return nil }
        let details = AllocationDetails(raw: allocationRaw)
        return details.mode == .installment ? details.paid : nil
    }

    /// Only the first share carries the full payment. Subsequent shares are costs only.
    var prepaidTotal: Double? {
        guard installmentIndex == 1, paymentMode == .prepaid else { return nil }
        return AllocationDetails(raw: allocationRaw).total
    }
    var prepaidDate: Date? {
        guard installmentIndex == 1, paymentMode == .prepaid else { return nil }
        return AllocationDetails(raw: allocationRaw).paid
    }
    var subscriptionPayment: Double? {
        guard isSubscription else { return nil }
        return AllocationDetails(raw: allocationRaw).total
    }
    var subscriptionPaymentDate: Date? {
        guard isSubscription else { return nil }
        return AllocationDetails(raw: allocationRaw).paid
    }
    var reviewEditedAt: Date? { AllocationDetails(raw: allocationRaw).edited }
    var reviewID: String {
        if isSubscription { return "sub.\(subscriptionUID).\(subscriptionMonthKey)" }
        if let group = installmentGroupID { return "plan.\(group.uuidString).\(installmentIndex)" }
        return "entry." + (AllocationDetails(raw: allocationRaw).entryID ?? legacyReviewKey)
    }

    private var legacyReviewKey: String {
        let originalDate = Int64((date.timeIntervalSince1970 * 1000).rounded())
        return "\(createdAt.timeIntervalSinceReferenceDate.bitPattern).\(originalDate)"
    }

    func markForReview(at time: Date = .now, newEntry: Bool = false) {
        updateAllocation {
            if installmentGroupID == nil && !isSubscription && $0.entryID == nil {
                $0.entryID = newEntry ? UUID().uuidString : legacyReviewKey
            }
            $0.edited = time
        }
    }

    func setPayment(_ mode: PaymentMode, paid: Date? = nil, total: Double? = nil) {
        guard isInstallment else { return }
        updateAllocation {
            $0.mode = mode
            $0.paid = mode == .installment || (mode == .prepaid && installmentIndex == 1) ? paid : nil
            $0.total = mode == .prepaid && installmentIndex == 1 ? total : nil
        }
    }

    func setSubscriptionPayment(total: Double?, paid: Date?) {
        guard isSubscription else { return }
        updateAllocation {
            $0.total = total
            $0.paid = total != nil ? paid : nil
        }
    }
}
