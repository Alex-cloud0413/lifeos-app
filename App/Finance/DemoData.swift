#if DEBUG
import Foundation
import SwiftData

/// Opt-in, in-memory fixtures only. Never opens or modifies the user's persistent store.
@MainActor
enum DemoData {
    static func populate(_ context: ModelContext, transactionCount: Int = 10) {
        try? CategoryModel.seedDefaultsIfNeeded(context)
        var samples: [(Double, TransactionType, String, String, String, String, Int)] = [
            (36, .expense, "餐饮", "早餐", "巷口的早餐", "life", 0),
            (128, .expense, "餐饮", "聚餐", "和朋友吃饭", "life", 1),
            (24, .expense, "交通", "地铁", "通勤", "life", 1),
            (58, .expense, "餐饮", "外卖", "午餐", "life", 2),
            (96, .expense, "购物", "日用品", "补一些生活用品", "life", 2),
            (48, .expense, "餐饮", "", "周末咖啡", "life", 3),
            (12000, .income, "工资", "", "九月工资", "life", 4),
            (299, .expense, "学习", "书籍", "专业书籍", "work", 1),
            (168, .expense, "其他", "工具", "创作工具", "work", 2),
            (2600, .income, "兼职", "", "项目收入", "work", 3)
        ]
        // A full month-start dashboard for screenshot regression, only in the in-memory demo.
        let forScreenshots = ProcessInfo.processInfo.arguments.contains("--visual-sample")
        let today = Calendar.current.startOfDay(for: .now)
        if forScreenshots {
            samples = [
                (28.50, .expense, "餐饮", "早餐", "早餐和咖啡", "life", 0),
                (18, .expense, "交通", "打车", "下班打车", "life", 0),
                (12600, .income, "工资", "", "本月工资", "life", 0),
                (148.90, .expense, "购物", "日用品", "超市采购", "life", 0),
                (268, .expense, "学习", "书籍", "专业书籍", "life", 0),
                (96, .expense, "通讯", "", "手机套餐", "life", 0),
                (860, .expense, "居住", "", "工作室租金", "work", 0),
                (450, .income, "兼职", "", "设计收入", "work", 0)
            ]
        }
        for (order, item) in samples.enumerated() {
            let (amount, type, category, subcategory, note, ledger, days) = item
            let tx = TxRecord(amount: amount, type: type, categoryName: category, categoryIcon: "",
                              subcategoryName: subcategory, note: note,
                              date: Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .now)
            if forScreenshots { tx.date = today.addingTimeInterval(Double(60 - order)) }
            tx.ledgerKey = ledger
            context.insert(tx)
        }
        // Opt-in volume fixture for tab/render regression checks. The caller
        // only reaches this code with an isolated, in-memory preview store.
        for index in samples.count..<max(samples.count, transactionCount) {
            let sample = samples[index % samples.count]
            let tx = TxRecord(amount: Double(index % 997 + 1) / 10,
                              type: sample.1, categoryName: sample.2, categoryIcon: "",
                              subcategoryName: sample.3, note: "性能验证记录 \(index)",
                              date: Calendar.current.date(byAdding: .day, value: -(index % 168 + 1), to: .now) ?? .now)
            tx.ledgerKey = sample.5
            context.insert(tx)
        }
        let budget = BudgetModel(amount: 3000, ledgerKey: "life")
        budget.monthKey = SubscriptionEngine.monthKey(.now)
        context.insert(budget)
        try? context.save()
    }
}
#endif
