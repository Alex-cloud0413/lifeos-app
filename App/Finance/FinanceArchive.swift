import Foundation
import SwiftData
import CryptoKit

/// Saved atomically with imported rows, never stored in UserDefaults. A second pass
/// after an archive-merge interruption only finishes the review merge.
@Model final class FinanceImportReceipt {
    var digest = ""
    var date = Date.now
    init(digest: String) { self.digest = digest }
}

/// A logical store export, independent of old SwiftData object IDs, SQLite row
/// indices and CK zone metadata. Relationships are carried by stable source IDs.
struct FinanceArchive: Codable {
    struct Account: Codable, Hashable {
        let uid, name, icon, typeRaw: String
        let initialBalance: Double
        let sortOrder: Int
        let archived: Bool?
    }
    struct Category: Codable, Hashable {
        let uid, name, icon, typeRaw: String
        let sortOrder: Int
        let archived: Bool?
        let previousNames, parent: String?
    }
    struct Book: Codable, Hashable {
        let key, name: String
        let updatedAt: Date
    }
    struct Budget: Codable, Hashable {
        let bookID, monthKey: String?
        let categoryName: String
        let amount: Double
        let sortOrder: Int
    }
    struct Subscription: Codable, Hashable {
        let uid, name, cycleRaw: String
        let amount, firstAmount: Double
        let startDate, createdAt: Date
        let categoryName, categoryIcon, subcategoryName, note: String
        let sortOrder: Int
        let isActive: Bool
        let allocationRaw, bookID, foreignAmountRaw: String?
        let foreignFirstAmount: Double?
        let account: String?
    }
    struct Entry: Codable, Hashable {
        let amount: Double
        let typeRaw, categoryName, categoryIcon, subcategoryName, note: String
        let date, createdAt: Date
        let deletedAt: Date?
        let allocationRaw, bookID, foreignAmountRaw: String?
        let installmentGroupID: UUID?
        let installmentIndex, installmentCount: Int
        let subscriptionUID, subscriptionMonthKey: String
        let account: String?
    }

    var version = 1
    var accounts: [Account]
    var categories: [Category]
    var books: [Book]
    var budgets: [Budget]
    var subscriptions: [Subscription]
    var entries: [Entry]
    var reviews: Data?

    enum ImportError: LocalizedError {
        case invalidArchive, conflictingData, missingArchive
        var errorDescription: String? {
            switch self {
            case .invalidArchive: return "文件版本不支持或存在损坏的关联，未导入账目。"
            case .conflictingData: return "已有同一条记录的不同版本，未覆盖账目。请先核对差异。"
            case .missingArchive: return "原库存在复盘资料，需要同时提供对应的 PersonalReview 文件。"
            }
        }
    }

    init(_ context: ModelContext, reviews: Data? = nil, requireReviews: Bool = false) throws {
        self.reviews = reviews
        let transactions = try context.fetch(FetchDescriptor<TxRecord>())
        if requireReviews && reviews == nil && transactions.contains(where: \.isReviewMetadata) {
            throw ImportError.missingArchive
        }
        entries = transactions.filter { !$0.isReviewMetadata }.map {
            Entry(amount: $0.amount, typeRaw: $0.typeRaw, categoryName: $0.categoryName, categoryIcon: $0.categoryIcon,
                  subcategoryName: $0.subcategoryName, note: $0.note, date: $0.date, createdAt: $0.createdAt,
                  deletedAt: $0.deletedAt, allocationRaw: $0.allocationRaw, bookID: $0.bookID, foreignAmountRaw: $0.foreignAmountRaw,
                  installmentGroupID: $0.installmentGroupID, installmentIndex: $0.installmentIndex,
                  installmentCount: $0.installmentCount, subscriptionUID: $0.subscriptionUID,
                  subscriptionMonthKey: $0.subscriptionMonthKey, account: $0.account?.uid)
        }
        accounts = try context.fetch(FetchDescriptor<AccountModel>()).map {
            Account(uid: $0.uid, name: $0.name, icon: $0.icon, typeRaw: $0.typeRaw, initialBalance: $0.initialBalance,
                    sortOrder: $0.sortOrder, archived: $0.archived)
        }
        categories = try context.fetch(FetchDescriptor<CategoryModel>()).map {
            Category(uid: $0.uid, name: $0.name, icon: $0.icon, typeRaw: $0.typeRaw, sortOrder: $0.sortOrder,
                     archived: $0.archived, previousNames: $0.previousNames, parent: $0.parent?.uid)
        }
        books = try context.fetch(FetchDescriptor<LedgerModel>()).map {
            Book(key: $0.key, name: $0.name, updatedAt: $0.updatedAt)
        }
        budgets = try context.fetch(FetchDescriptor<BudgetModel>()).sorted(by: BudgetRules.precedes).map {
            Budget(bookID: $0.bookID, monthKey: $0.monthKey, categoryName: $0.categoryName, amount: $0.amount, sortOrder: $0.sortOrder)
        }
        subscriptions = try context.fetch(FetchDescriptor<SubscriptionModel>()).map {
            Subscription(uid: $0.uid, name: $0.name, cycleRaw: $0.cycleRaw, amount: $0.amount, firstAmount: $0.firstAmount,
                         startDate: $0.startDate, createdAt: $0.createdAt, categoryName: $0.categoryName,
                         categoryIcon: $0.categoryIcon, subcategoryName: $0.subcategoryName,
                         note: $0.note, sortOrder: $0.sortOrder, isActive: $0.isActive, allocationRaw: $0.allocationRaw,
                         bookID: $0.bookID, foreignAmountRaw: $0.foreignAmountRaw, foreignFirstAmount: $0.foreignFirstAmount,
                         account: $0.account?.uid)
        }
    }

    /// Compare multisets, not sets. Two equal imported budgets or equal-value
    /// purchases are separate rows and must still be present after a retry.
    static func remaining<Row: Hashable>(_ source: [Row], in existing: [Row]) -> [Row] {
        var counts = Dictionary(existing.map { ($0, 1) }, uniquingKeysWith: +)
        return source.filter {
            guard let count = counts[$0], count > 0 else { return true }
            counts[$0] = count - 1
            return false
        }
    }

    func containsAll(_ source: Self) -> Bool {
        Self.remaining(source.entries, in: entries).isEmpty &&
        Self.remaining(source.categories, in: categories).isEmpty &&
        Self.remaining(source.books, in: books).isEmpty &&
        Self.remaining(source.accounts, in: accounts).isEmpty &&
        Self.remaining(source.subscriptions, in: subscriptions).isEmpty &&
        Self.remaining(source.budgets, in: budgets).isEmpty
    }

    private func validate() throws {
        func validIDs(_ values: [String]) -> Bool {
            !values.contains("") && Set(values).count == values.count
        }
        let accountIDs = Set(accounts.map(\.uid))
        let topIDs = Set(categories.filter { $0.parent == nil }.map(\.uid))
        guard version == 1, validIDs(accounts.map(\.uid)), validIDs(categories.map(\.uid)),
              validIDs(subscriptions.map(\.uid)), Set(categories.compactMap(\.parent)).isSubset(of: topIDs),
              Set(entries.compactMap(\.account)).isSubset(of: accountIDs),
              Set(subscriptions.compactMap(\.account)).isSubset(of: accountIDs),
              entries.allSatisfy({ TransactionType(rawValue: $0.typeRaw) != nil && $0.amount.isFinite }),
              subscriptions.allSatisfy({ BillingCycle(rawValue: $0.cycleRaw) != nil }) else {
            throw ImportError.invalidArchive
        }
    }

    // The archive position decides which of two identical-scope limits was
    // displayed by the previous app. Keep both amounts and all business fields.
    var selectedBudgets: [[String]: Budget] {
        Dictionary(grouping: budgets, by: { $0.scope }).compactMapValues { group in
            group.min { $0.sortOrder < $1.sortOrder }
        }
    }

    // Upgrade an existing import only if every row is still an exact match.
    // This is metadata only. Never replace subsequent user edits on retry.
    @discardableResult
    func restoreBudgetOrder(in container: ModelContainer, digest: String) throws -> Int {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard try context.fetch(FetchDescriptor<FinanceImportReceipt>()).contains(where: { $0.digest == digest })
        else { throw ImportError.invalidArchive }
        let prior = try Self(context)
        guard budgets.count == prior.budgets.count, Self.remaining(budgets, in: prior.budgets).isEmpty
        else { throw ImportError.invalidArchive }
        let rows = try context.fetch(FetchDescriptor<BudgetModel>())
        let grouped = Dictionary(grouping: budgets, by: { $0.scope })
        var changes = 0
        for row in rows where row.importOrder == nil {
            let item = Budget(bookID: row.bookID, monthKey: row.monthKey, categoryName: row.categoryName,
                              amount: row.amount, sortOrder: row.sortOrder)
            guard (grouped[item.scope]?.count ?? 0) > 1, let rank = budgets.firstIndex(of: item) else { continue }
            row.importOrder = rank
            changes += 1
        }
        if changes > 0 { try context.save() }
        return changes
    }

    static func digest(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    @discardableResult
    func restore(into container: ModelContainer, digest: String, simulateInterruption: Bool = false) throws -> Bool {
        try validate()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        if try context.fetch(FetchDescriptor<FinanceImportReceipt>()).contains(where: { $0.digest == digest }) { return false }
        let prior = try Self(context)
        let newAccounts = Self.remaining(accounts, in: prior.accounts)
        let newCategories = Self.remaining(categories, in: prior.categories)
        let newEntries = Self.remaining(entries, in: prior.entries)
        let newSubscriptions = Self.remaining(subscriptions, in: prior.subscriptions)

        // A second archive must never silently replace edits or double a charge.
        guard Set(newAccounts.map(\.uid)).isDisjoint(with: prior.accounts.map(\.uid)),
              Set(newCategories.map(\.uid)).isDisjoint(with: prior.categories.map(\.uid)),
              Set(newSubscriptions.map(\.uid)).isDisjoint(with: prior.subscriptions.map(\.uid)) else {
            throw ImportError.conflictingData
        }
        func transactionID(_ value: Entry) -> String {
            if !value.subscriptionUID.isEmpty { return "s/\(value.subscriptionUID)/\(value.subscriptionMonthKey)" }
            if let id = value.installmentGroupID { return "i/\(id)/\(value.installmentIndex)" }
            let metadata = AllocationDetails(raw: value.allocationRaw)
            return "e/" + (metadata.entryID ?? String(value.createdAt.timeIntervalSinceReferenceDate.bitPattern))
        }
        guard Set(newEntries.map(transactionID)).isDisjoint(with: prior.entries.map(transactionID)) else {
            throw ImportError.conflictingData
        }

        var accountIndex = Dictionary(try context.fetch(FetchDescriptor<AccountModel>()).map { ($0.uid, $0) },
                                      uniquingKeysWith: { first, _ in first })
        for r in newAccounts {
            let value = AccountModel(name: r.name, icon: r.icon, typeRaw: r.typeRaw, initialBalance: r.initialBalance,
                                     sortOrder: r.sortOrder, uid: r.uid)
            value.archived = r.archived
            context.insert(value)
            accountIndex[r.uid] = value
        }
        var categoryIndex = Dictionary(try context.fetch(FetchDescriptor<CategoryModel>()).map { ($0.uid, $0) },
                                       uniquingKeysWith: { first, _ in first })
        for r in newCategories {
            let value = CategoryModel(name: r.name, icon: r.icon, type: .expense, sortOrder: r.sortOrder)
            value.uid = r.uid
            value.typeRaw = r.typeRaw
            value.previousNames = r.previousNames
            value.archived = r.archived
            context.insert(value)
            categoryIndex[r.uid] = value
        }
        for r in newCategories {
            if let parent = r.parent { categoryIndex[r.uid]?.parent = categoryIndex[parent] }
        }
        for r in Self.remaining(books, in: prior.books) {
            let value = LedgerModel(key: r.key, name: r.name)
            value.updatedAt = r.updatedAt
            context.insert(value)
        }
        let budgetGroups = Dictionary(grouping: budgets, by: { $0.scope })
        for r in Self.remaining(budgets, in: prior.budgets) {
            let value = BudgetModel(categoryName: r.categoryName, amount: r.amount, sortOrder: r.sortOrder)
            value.bookID = r.bookID
            value.monthKey = r.monthKey
            if (budgetGroups[r.scope]?.count ?? 0) > 1 { value.importOrder = budgets.firstIndex(of: r) }
            context.insert(value)
        }
        for r in newSubscriptions {
            let value = r.model()
            value.account = r.account.flatMap { accountIndex[$0] }
            context.insert(value)
        }
        for r in newEntries {
            let value = r.model()
            value.account = r.account.flatMap { accountIndex[$0] }
            context.insert(value)
        }
        context.insert(FinanceImportReceipt(digest: digest))
        guard !simulateInterruption else {
            context.rollback()
            throw CancellationError()
        }
        try context.save()
        return true
    }
}

private extension FinanceArchive.Budget {
    var scope: [String] { [bookID ?? LedgerChoice.legacyKey, monthKey ?? "", categoryName] }
}

extension FinanceArchive.Subscription {
    func model() -> SubscriptionModel {
        let r = self
        let value = SubscriptionModel(name: r.name, cycle: .monthly, amount: r.amount, firstAmount: r.firstAmount,
                                      startDate: r.startDate, categoryName: r.categoryName, categoryIcon: r.categoryIcon,
                                      subcategoryName: r.subcategoryName, note: r.note, sortOrder: r.sortOrder)
        value.uid = r.uid
        value.cycleRaw = r.cycleRaw
        value.isActive = r.isActive
        value.bookID = r.bookID
        value.foreignAmountRaw = r.foreignAmountRaw
        value.foreignFirstAmount = r.foreignFirstAmount
        value.allocationRaw = r.allocationRaw
        value.createdAt = r.createdAt
        return value
    }
}

extension FinanceArchive.Entry {
    func model() -> TxRecord {
        let r = self
        let value = TxRecord(amount: r.amount, type: .expense, categoryName: r.categoryName, categoryIcon: r.categoryIcon,
                             subcategoryName: r.subcategoryName, note: r.note, date: r.date,
                             installmentGroupID: r.installmentGroupID, installmentIndex: r.installmentIndex,
                             installmentCount: r.installmentCount)
        value.typeRaw = r.typeRaw
        value.deletedAt = r.deletedAt
        value.bookID = r.bookID
        value.createdAt = r.createdAt
        value.allocationRaw = r.allocationRaw
        value.foreignAmountRaw = r.foreignAmountRaw
        value.subscriptionUID = r.subscriptionUID
        value.subscriptionMonthKey = r.subscriptionMonthKey
        return value
    }
}
