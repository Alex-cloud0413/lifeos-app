#if (os(macOS) || targetEnvironment(simulator)) && DAYLINE_LOCAL
import Foundation
import SwiftData

/// Seed the same preview store that the app queries, before the first window appears.
/// Use --mac-switch-fixture with a fresh LIFEOS_PREVIEW_DATA_DIR for each timing run.
@MainActor enum MacSwitchFixture {
    private enum FixtureError: Error { case invalidMonth }

    static func populateIfRequested(_ context: ModelContext) throws {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--mac-switch-fixture") || process.arguments.contains("--phone-design-fixture"),
              let path = process.environment["LIFEOS_PREVIEW_DATA_DIR"], !path.isEmpty,
              try context.fetchCount(FetchDescriptor<TxRecord>()) == 0 else { return }

        let calendar = Calendar.current
        let now = Date.now
        let categories = ["餐饮", "交通", "购物", "学习", "居住", "通讯", "其他"]
        let perMonth = 200
        for offset in 0..<12 {
            guard let anchor = calendar.date(byAdding: .month, value: -offset, to: now),
                  let month = calendar.dateInterval(of: .month, for: anchor) else {
                throw FixtureError.invalidMonth
            }
            // Keep every row visible even when testing on the first day of a month.
            let elapsed = min(now, month.end).timeIntervalSince(month.start)
            for index in 0..<perMonth {
                let date = month.start.addingTimeInterval(elapsed * (Double(index) + 0.5) / Double(perMonth))
                let income = index.isMultiple(of: 50)
                let category = income ? "工资" : categories[index % categories.count]
                let row = TxRecord(amount: income ? 3000 : Double(100 + (index * 37) % 4500) / 100,
                                   type: income ? .income : .expense, categoryName: category,
                                   categoryIcon: "", note: "示例 · \(category) \(index + 1)", date: date)
                row.createdAt = date
                row.ledgerKey = index % 10 == 9 ? "work" : "life"
                context.insert(row)
            }
            let budget = BudgetModel(amount: 5000, ledgerKey: "life")
            budget.monthKey = SubscriptionEngine.monthKey(month.start)
            context.insert(budget)
        }
        try context.save()
        print("MacSwitchFixture: \(try context.fetchCount(FetchDescriptor<TxRecord>())) rows")
    }
}
#endif
