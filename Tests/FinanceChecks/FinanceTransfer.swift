import Foundation
import SwiftData

/// This command never opens the original database. All SQLite side effects occur
/// in a new private temporary directory. No source values are printed.
@main
struct FinanceTransfer {
    static let oldSchema = Schema([TxRecord.self, LedgerModel.self, CategoryModel.self, AccountModel.self,
                                    BudgetModel.self, SubscriptionModel.self])
    static let newSchema = Schema([TxRecord.self, LedgerModel.self, CategoryModel.self, AccountModel.self,
                                    BudgetModel.self, SubscriptionModel.self, FinanceImportReceipt.self])
    enum Issue: String, Error {
        case usage, destinationExists, sourceMissing, invalidReviews, conversion, partialWrite, mismatchedRows,
             duplicateRestore, paymentMismatch, incompleteReviews, interruptFailed, subscriptionCount, identityMismatch,
             monthQuery, categorySync
    }

    @MainActor static func main() {
        do { try run() }
        catch {
            let summary = (error as? Issue)?.rawValue ?? "\((error as NSError).domain) (\((error as NSError).code))"
            print("FAIL: \(summary)")
            exit(1)
        }
    }

    @MainActor static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 0 || args.count == 2 else { throw Issue.usage }
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("lifeos-finance-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("default.store")
        let destination = base.appendingPathComponent("target.store")
        let input = args.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let output = args.last.map { URL(fileURLWithPath: $0) }
        var reviews: Data?
        if let input, let output {
            guard output.pathExtension == "lifeledger" else { throw Issue.usage }
            if fm.fileExists(atPath: output.path) { throw Issue.destinationExists }
            for suffix in ["", "-shm", "-wal"] {
                let from = input.appendingPathComponent("default.store" + suffix)
                if fm.fileExists(atPath: from.path) {
                    try fm.copyItem(at: from, to: base.appendingPathComponent("default.store" + suffix))
                }
            }
            guard fm.fileExists(atPath: source.path) else { throw Issue.sourceMissing }
            let files = try fm.contentsOfDirectory(at: input, includingPropertiesForKeys: nil).filter {
                ($0.lastPathComponent.hasPrefix("PersonalReview-") || $0.lastPathComponent == "Archive.json") &&
                $0.pathExtension == "json"
            }
            guard files.count <= 1 else { throw Issue.invalidReviews }
            if let first = files.first { reviews = try Data(contentsOf: first) }
        }
        let original = try store(oldSchema, at: source)
        if input == nil { reviews = try fixture(in: original.mainContext) }
        #if os(macOS)
        if input == nil {
            let isolated = try store(newSchema, at: base.appendingPathComponent("mac-page.store"))
            try checkMacLedger(isolated.mainContext)
        }
        #endif
        let before = try FinanceArchive(original.mainContext, reviews: reviews, requireReviews: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(before)
        let package = try JSONDecoder().decode(FinanceArchive.self, from: bytes)
        guard package.containsAll(before), before.containsAll(package), before.reviews == package.reviews else {
            throw Issue.conversion
        }
        if let reviews = package.reviews {
            let legacy = try JSONDecoder().decode(ReviewArchive.self, from: reviews)
            var merged = ReviewArchive()
            merged.inherit(legacy)
            merged.inherit(legacy)
            guard merged.rules == legacy.rules, merged.jobs.count == legacy.jobs.count, merged.profile.enabledAt == nil,
                  merged.profile.incomeMonths == legacy.profile.incomeMonths, merged.profile.goal == legacy.profile.goal,
                  merged.profile.calibration == legacy.profile.calibration,
                  legacy.jobs.values.allSatisfy({ merged.jobs[$0.id]?.answer == $0.answer && merged.jobs[$0.id]?.feedback == $0.feedback })
            else { throw Issue.incompleteReviews }
            print("PASS A10: review archive, rules, profile, historical reports and feedback retained without authorizing analysis")
        }
        let digest = FinanceArchive.digest(bytes)
        let target = try store(newSchema, at: destination)
        do {
            _ = try package.restore(into: target, digest: digest, simulateInterruption: true)
            throw Issue.interruptFailed
        } catch is CancellationError {}
        guard try target.mainContext.fetchCount(FetchDescriptor<TxRecord>()) == 0,
              try target.mainContext.fetchCount(FetchDescriptor<FinanceImportReceipt>()) == 0 else { throw Issue.partialWrite }
        guard try package.restore(into: target, digest: digest),
              try !package.restore(into: target, digest: digest) else { throw Issue.duplicateRestore }
        try validate(original: original, target: target, before: before)
        let reopened = try store(newSchema, at: destination)
        guard try !package.restore(into: reopened, digest: digest) else { throw Issue.duplicateRestore }
        try validate(original: original, target: reopened, before: before)
        let ordered = try reopened.mainContext.fetch(FetchDescriptor<BudgetModel>())
        for key in package.selectedBudgets.keys {
            let rows = ordered.filter { [$0.ledgerKey, $0.monthKey ?? "", $0.categoryName] == key }
            let expected = package.selectedBudgets[key]?.amount
            guard rows.min(by: BudgetRules.precedes)?.amount == expected,
                  rows.reversed().min(by: BudgetRules.precedes)?.amount == expected else { throw Issue.mismatchedRows }
        }
        if input == nil {
            for row in ordered { row.importOrder = nil }
            try reopened.mainContext.save()
            let restored = try package.restoreBudgetOrder(in: reopened, digest: digest)
            guard restored == 3, try package.restoreBudgetOrder(in: reopened, digest: digest) == 0,
                  try FinanceArchive(ModelContext(reopened)).selectedBudgets == package.selectedBudgets else {
                throw Issue.mismatchedRows
            }
        }
        print("PASS A10: displayed budgets stable in both arrival orders, all original amounts preserved")
        print("PASS A10: all scalar fields, ownership, budget multiplicities, parent/account links, monthly costs and payments after reopening")
        let newEntry = TxRecord(amount: 1, type: .expense, categoryName: "验收", categoryIcon: "")
        newEntry.markForReview(newEntry: true)
        reopened.mainContext.insert(newEntry)
        try reopened.mainContext.save()
        guard try !package.restore(into: reopened, digest: digest),
              try reopened.mainContext.fetchCount(FetchDescriptor<TxRecord>()) == before.entries.count + 1 else { throw Issue.duplicateRestore }
        try SubscriptionEngine.sync(reopened.mainContext)
        let first = try FinanceArchive(reopened.mainContext)
        try SubscriptionEngine.sync(reopened.mainContext)
        let second = try FinanceArchive(reopened.mainContext)
        guard first.containsAll(second), second.containsAll(first) else { throw Issue.subscriptionCount }
        print("PASS A11: interrupted transaction rolled back, same package retried, subsequent writes kept, subscription sync idempotent")
        if let output {
            let warm = try store(newSchema, at: base.appendingPathComponent("warm.store"))
            try CategoryModel.seedDefaultsIfNeeded(warm.mainContext)
            try package.restore(into: warm, digest: digest)
            try DataMaintenance.deduplicate(warm.mainContext)
            try SubscriptionEngine.sync(warm.mainContext)
            let mergedSource = try FinanceArchive(ModelContext(warm))
            var priorReviews = ReviewArchive()
            if let data = before.reviews { priorReviews.inherit(try JSONDecoder().decode(ReviewArchive.self, from: data)) }
            let warmReport = try LedgerVerification(source: before, current: mergedSource, reviews: priorReviews)
            if warmReport.passed {
                print("PASS A10: initial category defaults merged without changing imported rows or links")
            } else {
                // Preserve the verified raw export, but never count a post-maintenance mismatch as success.
                print("CHECK A10: additional differences after maintenance, review before using the migrated database")
                print(String(decoding: try encoder.encode(warmReport), as: UTF8.self))
            }
            try bytes.write(to: output, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
            guard try Data(contentsOf: output) == bytes else { throw Issue.conversion }
            print("PASS: exported local archive verified. File contains private records.")
        }
    }

    static func store(_ schema: Schema, at url: URL) throws -> ModelContainer {
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    @MainActor static func validate(original: ModelContainer, target: ModelContainer, before: FinanceArchive) throws {
        let ctx = ModelContext(target)
        let after = try FinanceArchive(ctx)
        guard after.containsAll(before), before.containsAll(after) else { throw Issue.mismatchedRows }
        var reviews = ReviewArchive()
        if let data = before.reviews { reviews.inherit(try JSONDecoder().decode(ReviewArchive.self, from: data)) }
        let result = try LedgerVerification(source: before, current: after, reviews: reviews)
        guard result.passed else { throw Issue.identityMismatch }
        let first = try totals(original.mainContext)
        let second = try totals(ctx)
        guard first == second else { throw Issue.paymentMismatch }
    }

    @MainActor static func totals(_ context: ModelContext) throws -> [String: Int] {
        let entries = try context.fetch(FetchDescriptor<TxRecord>())
        let subscriptions = try context.fetch(FetchDescriptor<SubscriptionModel>())
        var result: [String: Int] = [:]
        for scope in LedgerScope.allCases {
            for metric in StatsMetric.allCases {
                let series = StatsSeries(entries, subscriptions: subscriptions, ledger: scope.key, metric: metric)
                for row in series.records {
                    let key = scope.rawValue + "/" + metric.rawValue + "/" + SubscriptionEngine.monthKey(series.date(row))
                    result[key, default: 0] += Int((series.amount(row) * 100).rounded())
                }
            }
        }
        return result
    }

    #if os(macOS)
    @MainActor static func checkMacLedger(_ context: ModelContext) throws {
        func day(_ month: Int, _ day: Int = 1) -> Date {
            Calendar.current.date(from: DateComponents(year: 2024, month: month, day: day))!
        }
        func expense(_ date: Date) -> TxRecord {
            let row = TxRecord(amount: 10, type: .expense, categoryName: "交通", categoryIcon: "old",
                               subcategoryName: "地铁", date: date)
            context.insert(row)
            return row
        }
        let group = UUID()
        let first = expense(day(1)), last = expense(day(3))
        for (index, row) in [first, last].enumerated() {
            row.installmentGroupID = group
            row.installmentCount = 2
            row.installmentIndex = index + 1
            row.setPayment(.installment, paid: index == 0 ? day(2, 7) : nil)
        }
        let regular = expense(day(2)), today = expense(day(4, 5))
        _ = expense(day(1, 31))
        _ = expense(day(3))
        _ = expense(day(4, 6))
        try context.save()
        let predicate = LedgerAnalytics.pageRecords(month: day(2, 15), today: day(4, 5))
        let page = try context.fetch(FetchDescriptor<TxRecord>(predicate: predicate))
        let timeline = LedgerAnalytics.timeline(page, month: day(2))
        guard Set(page) == [first, last, regular, today], Set(timeline) == [first, regular],
              LedgerAnalytics.detailExpenseTotal(timeline) == 20,
              InstallmentPlan.deletionTargets(for: first, scope: .all, among: page) == [first, last]
        else { throw Issue.monthQuery }
        print("PASS Mac ledger: selected month, today's rows, delayed payment and whole-group deletion targets without unrelated history")

        let parent = CategoryModel(name: "交通", icon: "train", type: .expense, sortOrder: 0)
        let child = CategoryModel(name: "地铁", icon: "", type: .expense, sortOrder: 0, parent: parent)
        let budget = BudgetModel(categoryName: "交通", amount: 100)
        let sub = SubscriptionModel(name: "月票", cycle: .monthly, amount: 10, firstAmount: 10,
                                    startDate: day(1), categoryName: "交通", categoryIcon: "old", subcategoryName: "地铁")
        context.insert(parent)
        context.insert(child)
        context.insert(budget)
        context.insert(sub)
        try context.save()
        try CategoryOperations.reconcile(in: context)
        guard !context.hasChanges, today.categoryIcon == "old", sub.categoryIcon == "old" else { throw Issue.categorySync }
        try CategoryOperations.update(parent, name: "交通", icon: "tram", in: context)
        guard today.categoryIcon == "tram", sub.categoryIcon == "tram" else { throw Issue.categorySync }
        try CategoryOperations.update(child, name: "轨道交通", icon: "", in: context)
        guard today.subcategoryName == child.name, sub.subcategoryName == child.name else { throw Issue.categorySync }
        try CategoryOperations.update(parent, name: "出行", icon: "tram", in: context)
        let late = expense(day(1, 5))
        try CategoryOperations.reconcile(in: context)
        guard late.categoryName == parent.name, late.subcategoryName == child.name,
              sub.categoryName == parent.name, budget.categoryName == parent.name else { throw Issue.categorySync }
        print("PASS Mac categories: no unrequested writes, icon-only edits, child aliases and delayed parent renames")
    }
    #endif

    @MainActor static func fixture(in context: ModelContext) throws -> Data {
        let c = Calendar.current
        let month = c.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let next = c.date(byAdding: .month, value: 1, to: month)!
        let account = AccountModel(name: "模拟", uid: "fixture")
        context.insert(account)
        let id = UUID()
        var rows: [TxRecord] = []
        for n in 0..<12 {
            let day = c.date(byAdding: .month, value: n, to: month)!
            let row = TxRecord(amount: 100, type: .expense, categoryName: "设备", categoryIcon: "bag",
                               date: day, installmentGroupID: id, installmentIndex: n + 1, installmentCount: 12)
            row.account = account
            row.setPayment(.prepaid, paid: month, total: 1200)
            rows.append(row)
            context.insert(row)
        }
        let cost = StatsSeries(rows, subscriptions: [], ledger: nil, metric: .cost)
        let paid = StatsSeries(rows, subscriptions: [], ledger: nil, metric: .paid)
        guard cost.total(cost.inMonth(month)) == 100, cost.total(cost.inMonth(next)) == 100,
              paid.total(paid.inMonth(month)) == 1200, paid.total(paid.inMonth(next)) == 0 else { throw Issue.paymentMismatch }
        let pending = TxRecord(amount: 150, type: .expense, categoryName: "设备", categoryIcon: "", date: month,
                               installmentGroupID: UUID(), installmentIndex: 1, installmentCount: 2)
        let legacy = TxRecord(amount: 75, type: .expense, categoryName: "设备", categoryIcon: "", date: month,
                              installmentGroupID: UUID(), installmentIndex: 1, installmentCount: 2)
        context.insert(pending)
        context.insert(legacy)
        pending.setPayment(.installment)
        guard !pending.isDetailExpense, legacy.isDetailExpense,
              StatsSeries([pending, legacy], subscriptions: [], ledger: nil, metric: .paid).records.isEmpty else { throw Issue.paymentMismatch }
        pending.setPayment(.installment, paid: next)
        let confirmed = StatsSeries([pending, legacy], subscriptions: [], ledger: nil, metric: .paid)
        guard confirmed.total(confirmed.inMonth(next)) == 150,
              confirmed.total(confirmed.inMonth(month)) == 0 else { throw Issue.paymentMismatch }
        print("PASS A03: Jan cost 100 paid 1200, Feb cost 100 paid 0. Confirmed installment counted once, legacy payment not invented")
        let subscription = SubscriptionModel(name: "示例", cycle: .monthly, amount: 12, firstAmount: 9,
                                             startDate: Date.now, categoryName: "订阅", categoryIcon: "", note: "测试")
        subscription.account = account
        context.insert(subscription)
        for amount in [100.0, 125.0, 100.0] {
            let budget = BudgetModel(amount: amount)
            budget.monthKey = SubscriptionEngine.monthKey(month)
            context.insert(budget)
        }
        let parent = CategoryModel(name: "外层", icon: "", type: .expense, sortOrder: 0)
        let child = CategoryModel(name: "内层", icon: "", type: .expense, sortOrder: 0, parent: parent)
        context.insert(parent)
        context.insert(child)
        try context.save()
        var archive = ReviewArchive()
        archive.profile.goal = "测试"
        archive.profile.changed = .now
        let rule = ReviewRule(text: "示例")
        archive.rules[rule.id] = rule
        return try JSONEncoder().encode(archive)
    }
}
