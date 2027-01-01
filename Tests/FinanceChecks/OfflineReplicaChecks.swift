import Foundation
import SwiftData

/// Synthetic transport only. Existing installments receive field updates and
/// newly created rows travel independently. Never open an app or CloudKit store.
@main @MainActor
struct OfflineReplicaChecks {
    enum Failure: Error {
        case fixture, offline, delivery, convergence, manualRows, payment, subscription, aggregates, replay
    }

    static func main() {
        do {
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent("lifeos-offline-" + UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            for accepted in ["Mac", "iPhone"] {
                try run(in: folder, accepted: accepted)
            }
            print("PASS A11: both possible payment versions tested in isolated local stores. No live CloudKit transport.")
        } catch {
            print("FAIL A11: \(error)")
            exit(1)
        }
    }

    static func store(_ url: URL) throws -> ModelContainer {
        let schema = Schema([TxRecord.self, LedgerModel.self, CategoryModel.self, AccountModel.self,
                             BudgetModel.self, SubscriptionModel.self, FinanceImportReceipt.self])
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    static func seed(_ context: ModelContext, first: Date, renewal: Date) throws -> FinanceArchive {
        let account = AccountModel(name: "A11", uid: UUID().uuidString)
        context.insert(account)
        context.insert(CategoryModel(name: "原始", icon: "", type: .expense, sortOrder: 0))
        let original = TxRecord(amount: 25, type: .expense, categoryName: "原始", categoryIcon: "",
                                note: "原始支出", date: first)
        original.account = account
        original.markForReview(newEntry: true)
        context.insert(original)
        let group = UUID()
        for index in 1...2 {
            let row = TxRecord(amount: 80, type: .expense, categoryName: "原始", categoryIcon: "",
                               date: index == 1 ? first : renewal, installmentGroupID: group,
                               installmentIndex: index, installmentCount: 2)
            row.setPayment(.installment)
            context.insert(row)
        }
        let plan = SubscriptionModel(name: "合成月订阅", cycle: .monthly, amount: 11, firstAmount: 7,
                                     startDate: first, categoryName: "原始", categoryIcon: "")
        context.insert(plan)
        try context.save()
        return try FinanceArchive(context)
    }

    static func maintain(_ context: ModelContext) throws {
        try CategoryModel.seedDefaultsIfNeeded(context)
        try DataMaintenance.deduplicate(context)
        try SubscriptionEngine.sync(context)
    }

    struct Delta {
        let manual: FinanceArchive.Entry
        let subscriptions: [FinanceArchive.Entry]
        let category: FinanceArchive.Category
        let confirmation: FinanceArchive.Entry
    }

    static func offline(_ device: ModelContainer, baseline: FinanceArchive, paid: Date, day: Date) throws -> Delta {
        let context = ModelContext(device)
        let before = try FinanceArchive(context)
        guard before.containsAll(baseline), baseline.containsAll(before) else { throw Failure.fixture }
        // Same amount, same date, same label. Distinct purchases must both survive.
        context.insert(CategoryModel(name: "新增", icon: "", type: .expense, sortOrder: 1))
        let manual = TxRecord(amount: 9.5, type: .expense, categoryName: "新增", categoryIcon: "", date: day)
        manual.markForReview(at: paid, newEntry: true)
        context.insert(manual)
        guard let first = try context.fetch(FetchDescriptor<TxRecord>()).first(where: {
            $0.isInstallment && $0.installmentIndex == 1
        }), first.paymentMode == .installment, first.paidAt == nil else { throw Failure.fixture }
        first.setPayment(.installment, paid: paid)
        first.markForReview(at: paid)
        try context.save()
        try maintain(context)
        let after = try FinanceArchive(ModelContext(device))
        let changed = FinanceArchive.remaining(after.entries, in: baseline.entries)
        let generated = changed.filter { !$0.subscriptionUID.isEmpty }
        guard changed.count == 4, generated.count == 2,
              let payment = changed.first(where: { $0.installmentGroupID != nil }),
              payment.model().paidAt == paid,
              let manual = changed.first(where: { $0.categoryName == "新增" }),
              let category = after.categories.first(where: { $0.name == "新增" })
        else { throw Failure.offline }
        return Delta(manual: manual, subscriptions: generated, category: category, confirmation: payment)
    }

    /// This is a test transport, not a CloudKit resolver. A pre-existing shared
    /// installment is one update to one row. Exercise each candidate field value.
    static func receive(_ remote: Delta, resolved: FinanceArchive.Entry, in device: ModelContainer) throws {
        let context = ModelContext(device)
        let category = CategoryModel(name: remote.category.name, icon: remote.category.icon, type: .expense,
                                     sortOrder: remote.category.sortOrder)
        category.uid = remote.category.uid
        context.insert(category)
        for row in [remote.manual] + remote.subscriptions { context.insert(row.model()) }
        let target = try context.fetch(FetchDescriptor<TxRecord>()).filter {
            $0.installmentGroupID == resolved.installmentGroupID && $0.installmentIndex == resolved.installmentIndex
        }
        guard target.count == 1 else { throw Failure.delivery }
        target[0].allocationRaw = resolved.allocationRaw
        try context.save()
        let delivered = try FinanceArchive(ModelContext(device))
        guard delivered.entries.count == 9, delivered.categories.count == 3,
              delivered.entries.filter({ !$0.subscriptionUID.isEmpty }).count == 4 else { throw Failure.delivery }
        try maintain(context)
    }

    static func check(_ device: ModelContainer, expected: FinanceArchive) throws {
        let context = ModelContext(device)
        let archive = try FinanceArchive(context)
        guard archive.containsAll(expected), expected.containsAll(archive) else { throw Failure.convergence }
        let rows = try context.fetch(FetchDescriptor<TxRecord>())
        let subscriptions = try context.fetch(FetchDescriptor<SubscriptionModel>())
        let manual = rows.filter { $0.categoryName == "新增" }
        guard Set(manual.map(\.reviewID)).count == 2, manual.count == 2 else { throw Failure.manualRows }
        let generated = rows.filter(\.isSubscription)
        guard generated.map(\.amount).sorted() == [7, 11], Set(generated.map(\.reviewID)).count == 2
        else { throw Failure.subscription }
        let snapshot = LedgerSnapshot(records: rows, subscriptions: subscriptions, now: .now)
        guard snapshot.pending == 80, snapshot.events.filter({ $0.id.hasPrefix("plan.") }).count == 1,
              snapshot.events.count == 6, snapshot.events.reduce(0, { $0 + $1.signed }) == -142
        else { throw Failure.payment }
        for metric in [StatsMetric.cost, .paid] {
            let series = StatsSeries(rows, subscriptions: subscriptions, ledger: nil, metric: metric)
            guard series.records.count == 6, series.total(series.records) == 142 else { throw Failure.aggregates }
        }
    }

    static func run(in folder: URL, accepted: String) throws {
        let cal = Calendar.current
        guard let renewal = cal.dateInterval(of: .month, for: Date.now)?.start,
              let first = cal.date(byAdding: .month, value: -1, to: renewal) else { throw Failure.fixture }
        let macURL = folder.appendingPathComponent("mac-\(accepted).store")
        let phoneURL = folder.appendingPathComponent("phone-\(accepted).store")
        let mac = try store(macURL)
        let phone = try store(phoneURL)
        let baseline = try seed(mac.mainContext, first: first, renewal: renewal)
        guard try baseline.restore(into: phone, digest: "synthetic") else { throw Failure.fixture }
        let m = try offline(mac, baseline: baseline, paid: first.addingTimeInterval(3600), day: first)
        let p = try offline(phone, baseline: baseline, paid: first.addingTimeInterval(7200), day: first)
        guard m.confirmation.allocationRaw != p.confirmation.allocationRaw,
              m.confirmation.installmentGroupID == p.confirmation.installmentGroupID,
              m.manual.model().reviewID != p.manual.model().reviewID else { throw Failure.offline }
        print("PASS A11 [\(accepted)]: each replica added a separate 9.50 purchase, generated two cycles, confirmed the same installment")
        let resolved = accepted == "Mac" ? m.confirmation : p.confirmation
        try receive(p, resolved: resolved, in: mac)
        try receive(m, resolved: resolved, in: phone)
        var expected = baseline
        expected.entries.removeAll { $0.installmentGroupID != nil && $0.installmentIndex == 1 }
        expected.entries += [m.manual, p.manual, resolved]
        expected.categories.append(m.category.uid < p.category.uid ? m.category : p.category)
        // Only the expected result selects a winner. Input to maintain contains every competing record.
        for key in [first, renewal].map(SubscriptionEngine.monthKey) {
            let copies = (m.subscriptions + p.subscriptions).filter { $0.subscriptionMonthKey == key }
            guard copies.count == 2, let earlier = copies.min(by: { $0.createdAt < $1.createdAt }) else {
                throw Failure.subscription
            }
            expected.entries.append(earlier)
        }
        for replica in [mac, phone] { try check(replica, expected: expected) }
        print("PASS A11 [\(accepted)]: both databases matched all expected rows and links. 9 -> 7 rows, 4 -> 2 subscription rows, 3 -> 2 categories")
        print("PASS A11 [\(accepted)]: original 25, both 9.50 purchases, one installment 80, subscriptions 7 + 11. Cost = paid = 142, second 80 pending")
        let late = FinanceArchive.remaining(m.subscriptions + p.subscriptions, in: expected.entries)
        guard late.count == 2 else { throw Failure.replay }
        for url in [macURL, phoneURL] {
            let reopened = try store(url)
            try check(reopened, expected: expected)
            // Replay a batch of superseded, independently created charges after
            // the first cleanup. Keep the original dates and subscription keys.
            let delayed = ModelContext(reopened)
            for stale in late { delayed.insert(stale.model()) }
            try delayed.save()
            guard try ModelContext(reopened).fetchCount(FetchDescriptor<TxRecord>()) == 9 else {
                throw Failure.replay
            }
            for _ in 1...2 {
                try maintain(ModelContext(reopened))
                try check(reopened, expected: expected)
            }
        }
        print("PASS A11 [\(accepted)]: both stores reopened, late stale charges replayed, 9 -> 7 -> 7 after two maintenance passes")
    }
}
