import Foundation
import SwiftData

#if LEGACY_STORE
// 1.5.2 (build 27, 26c69ae) and 2.0 (a2177d1) shared six persistent models.
// The only new column in those models is BudgetModel.importOrder.
@Model final class BudgetModel {
    var bookID: String? = nil
    var monthKey: String? = nil
    var categoryName: String = ""
    var amount: Double = 0
    var sortOrder: Int = 0
    init() {}
}
#endif

@main struct StoreUpgrade {
    @MainActor static func main() throws {
        let support = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(support.lastPathComponent.hasPrefix("lifeos-store-upgrade."))
        let version = CommandLine.arguments[2]
        precondition(version == "1.5.2" || version == "2.0.0")
        let original = support.appendingPathComponent("default.store")
        #if LEGACY_STORE
        let schema = Schema([TxRecord.self, LedgerModel.self, CategoryModel.self, AccountModel.self,
                             BudgetModel.self, SubscriptionModel.self])
        let config = ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)
        let db = try ModelContainer(for: schema, configurations: [config])
        let context = db.mainContext
        let account = AccountModel(name: "模拟", uid: "fixture")
        context.insert(account)
        context.insert(LedgerModel(key: "sample", name: "模拟账本"))
        let main = CategoryModel(name: "设备", icon: "bag", type: .expense, sortOrder: 1)
        context.insert(main)
        context.insert(CategoryModel(name: "耳机", icon: "headphones", type: .expense, sortOrder: 2, parent: main))
        let tx = TxRecord(amount: 100, type: .expense, categoryName: "设备", categoryIcon: "bag",
                          installmentGroupID: UUID(), installmentIndex: 1, installmentCount: 2)
        tx.account = account
        tx.note = "fixture"
        tx.bookID = "sample"
        tx.subcategoryName = "耳机"
        if version == "1.5.2" {
            // Before payment tracking, this stored only a unit and no payment date.
            tx.allocationRaw = "按天"
        } else {
            tx.setPayment(.installment, paid: .now)
        }
        context.insert(tx)
        let budget = BudgetModel()
        budget.amount = 300
        budget.monthKey = "2026-12"
        context.insert(budget)
        let sub = SubscriptionModel(name: "示例", cycle: .monthly, amount: 12, firstAmount: 9,
                                    startDate: .now, categoryName: "订阅", categoryIcon: "", note: "测试")
        sub.account = account
        context.insert(sub)
        try context.save()
        #else
        let app = "com.gaoyiming.MoneyNote", cloud = "iCloud.com.gaoyiming.MoneyNote"
        precondition(!MoneyNoteUpgrade.active)
        precondition(MoneyNoteUpgrade.matches(bundle: app, container: cloud, environment: "Production"))
        precondition(!MoneyNoteUpgrade.matches(bundle: app, container: cloud, environment: "Development"))
        precondition(!MoneyNoteUpgrade.matches(bundle: "com.gaoyiming.LifeOS.Personal", container: cloud, environment: "Production"))
        precondition(!MoneyNoteUpgrade.matches(bundle: app, container: "iCloud.other", environment: "Production"))
        let schema = Schema([TxRecord.self, LedgerModel.self, CategoryModel.self, AccountModel.self,
                             BudgetModel.self, SubscriptionModel.self, LedgerOperation.self, DialogueThread.self,
                             DialogueMessage.self, FinanceImportReceipt.self])
        let config = MoneyNoteUpgrade.configuration(schema: schema, support: support, database: .none)
        precondition(config.url == original)
        let db = try ModelContainer(for: schema, configurations: [config])
        let context = db.mainContext
        let expenses = try context.fetch(FetchDescriptor<TxRecord>())
        let budgets = try context.fetch(FetchDescriptor<BudgetModel>())
        let subscriptions = try context.fetch(FetchDescriptor<SubscriptionModel>())
        let categories = try context.fetch(FetchDescriptor<CategoryModel>())
        let ledgers = try context.fetch(FetchDescriptor<LedgerModel>())
        precondition(expenses.count == 1 && expenses[0].amount == 100 && expenses[0].account?.uid == "fixture")
        precondition(expenses[0].note == "fixture" && expenses[0].installmentCount == 2)
        precondition(ledgers.count == 1 && ledgers[0].key == expenses[0].bookID && ledgers[0].name == "模拟账本")
        let child = categories.first { $0.name == expenses[0].subcategoryName }
        precondition(categories.count == 2 && child?.parent?.name == expenses[0].categoryName)
        if version == "1.5.2" {
            precondition(expenses[0].allocationRaw == "按天" && expenses[0].allocation == .day)
            precondition(expenses[0].paymentMode == .legacy && expenses[0].paidAt == nil)
        } else {
            precondition(expenses[0].paymentMode == .installment && expenses[0].paidAt != nil)
        }
        precondition(budgets.count == 1 && budgets[0].amount == 300 && budgets[0].monthKey == "2026-12")
        precondition(budgets[0].importOrder == nil)
        precondition(subscriptions.count == 1 && subscriptions[0].firstAmount == 9 && subscriptions[0].account?.uid == "fixture")
        let threads = try context.fetch(FetchDescriptor<DialogueThread>())
        if CommandLine.arguments.last == "upgrade" {
            precondition(threads.isEmpty)
            context.insert(DialogueThread(name: "fixture"))
            try context.save()
        } else {
            precondition(threads.count == 1 && threads[0].name == "fixture")
        }
        let account = reviewDigest("synthetic")
        if version == "1.5.2" {
            let empty = try MoneyNoteUpgrade.localHistory(account: account, support: support)
            precondition(empty == ReviewArchive())
            print("PASS: 1.5.2 \(CommandLine.arguments.last!), all six entities, no invented payment")
            return
        }
        let file = support.appendingPathComponent("PersonalReview-\(account).json")
        var old = ReviewArchive()
        old.profile.goal = "测试"
        old.profile.changed = .now
        old.profile.enabledAt = .now
        old.profile.authorizationChanged = .now
        old.profile.approvedReceivers = "old"
        var job = ReviewJob.report(.month, from: .now.addingTimeInterval(-86400), to: .now)
        job.scope = nil
        job.state = .done
        job.answer = ReviewAnswer(issue: false, title: "测试", detail: "已完成", suggestion: "", evaluations: [:])
        old.jobs[job.id] = job
        let data = try JSONEncoder().encode(old)
        try data.write(to: file)
        let restored = try MoneyNoteUpgrade.localHistory(account: account, support: support)
        precondition(restored.profile.goal == old.profile.goal && restored.profile.enabledAt == nil)
        precondition(restored.profile.approvedReceivers == nil && restored.jobs[job.id]?.answer == job.answer)
        precondition(restored.jobs[job.id]?.reportScope == .finances)
        let other = try MoneyNoteUpgrade.localHistory(account: reviewDigest("other"), support: support)
        let source = try Data(contentsOf: file)
        precondition(other == ReviewArchive() && source == data)
        print("PASS: 2.0.0 \(CommandLine.arguments.last!), all six entities and report, no authorization transferred")
        #endif
    }
}
