import Foundation
import SwiftData

/// Numerics come from the same ledger snapshot as reports, never from an LLM.
/// Select by subject and date before constructing any model input.
struct DialogueContext {
    var references: [String] = []
    var prompt: [String] = []
    var localAnswer: String?
    var isExactQuery = false

    @MainActor init(question: String, reviews: ReviewStore, context: ModelContext, now: Date = Date()) throws {
        let cal = ReviewRange.calendar
        let today = cal.startOfDay(for: now)
        let month = ReviewRange.month.start(at:today)
        let week = ReviewRange.week.start(at:today)
        var start = month, end = ReviewRange.tomorrow(today)
        func has(_ words: [String]) -> Bool { words.contains(where: question.contains) }
        if has(["上月","上个月"]) { start = cal.date(byAdding: .month, value:-1, to:month)!; end = month }
        else if has(["最近三个月","近三个月","过去三个月","最近3个月","近3个月"]) { start = cal.date(byAdding:.month, value:-3, to:today)! }
        else if has(["今年","本年"]) { start = ReviewRange.year.start(at:now) }
        else if has(["上周","上个星期"]) { start = cal.date(byAdding:.day, value:-7,to:week)!; end = week }
        else if has(["这周","本周"]) { start = week }
        else if has(["今天","今日"]) { start = today }
        else if has(["昨天"]) { start = cal.date(byAdding:.day,value:-1,to:today)!; end = today }
        let dateSpan = ReviewRange.day(start) + " 至 " + ReviewRange.day(end.addingTimeInterval(-1))
        let money = has(["账","支出","消费","花费","花了","钱","付款","实付","实际付","财务","预算","订阅","开销","收入"])
        let action = has(["任务","安排","计划","延期","时间","行动","完成","勾选","待办","学习"])
        let both = has(["关联","综合","复盘","对比","匹配","原则"]) || (money && action)
        var facts = [String]()
        if money || both {
            let transactions = try context.fetch(FetchDescriptor<TxRecord>())
            let subscriptions = try context.fetch(FetchDescriptor<SubscriptionModel>())
            let book = question.contains("生活") ? "life" : question.contains("事业") ? "work" : nil
            let scope = book == "life" ? "生活账本" : book == "work" ? "个人事业" : "全部账目"
            let snapshot = LedgerSnapshot(records: transactions, subscriptions:subscriptions, now:now)
            let amount = snapshot.amounts(from:start, to:end, ledger:book)
            let amounts = String(format:"实际支出 ¥%.2f，分摊后成本 ¥%.2f，实际收入 ¥%.2f",amount.outflow,amount.cost,amount.income)
            facts.append("\(dateSpan) · \(scope)\n\(amounts)")
            if snapshot.unknown.contains(where: { $0 >= start && $0 < end }) {
                facts.append("有旧分期缺少付款依据，实付总额仅计已知部分。")
            }
            let relevant = snapshot.events.filter { $0.date >= start && $0.date < end && (book == nil || book == $0.ledger) }
            for e in relevant.reversed() {
                references.append("\(ReviewRange.day(e.date)) · \(e.method) · \(e.category) \(e.note) · \(String(format:"%+.2f",e.signed))")
            }
            let paid = Set(relevant.map(\.id))
            for cost in snapshot.costs where cost.date >= start && cost.date < end &&
                (book == nil || book == cost.ledger) && !paid.contains(cost.id) {
                references.append("\(ReviewRange.day(cost.date)) · 成本 · \(cost.category) · \(String(format:"%.2f",cost.amount))")
            }
            if has(["预算"]) {
                let budgets = try context.fetch(FetchDescriptor<BudgetModel>())
                let period = ReviewRange.month.start(at:start)
                let next = cal.date(byAdding:.month,value:1,to:period)!
                let monthKey = SubscriptionEngine.monthKey(period)
                let limits = budgets.filter { $0.monthKey == monthKey && $0.isTotal && $0.ledgerKey == "life" }
                let costs = LedgerAnalytics.detailExpenseTotal(LedgerAnalytics.timeline(transactions,month:period))
                if end > next {
                    facts.append("请指定单个月份核对预算。")
                } else if Set(limits.map(\.amount)).count > 1 {
                    facts.append("当月有多条不同的总预算，需核对原始记录。")
                } else if let limit = limits.first?.amount, limit > 0 {
                    facts.append(String(format:"整月总预算 ¥%.2f，已用 ¥%.2f，剩余 ¥%.2f（含生活和个人事业）",limit,costs,limit-costs))
                } else { facts.append("当月未设总预算。") }
            }
            if !both && has(["实际付了多少","实际花了多少","剩余预算","还剩多少预算","总共花了多少"]) &&
                !has(["餐饮","外卖","订阅","哪一","分类"]) { isExactQuery = true }
        }
        if action || both {
            let projection = DaylineStore.shared.projection
            let report = projection.actionHistory(from:start, until:end)
            let coverage = report.hasCompleteCoverage ? "" : "。部分计划历史缺失"
            facts.append("\(dateSpan) · 行动\n原计划 \(report.plannedCount) 次，已勾选 \(report.checkedCount) 次，未勾选 \(report.uncheckedCount) 次。期间完成 \(report.completedCount) 次\(coverage)")
            for item in report.entries.reversed() {
                let state = item.completed ? "已勾选" : "未勾选"
                let list = projection.records[item.listID]?.title ?? "收集箱"
                var line = "\(item.originalDue.map(ReviewRange.day) ?? "无原计划日") · \(list) · \(item.title) · \(state)"
                if let d = item.completedAt { line += " · 完成于 " + ReviewRange.day(d) }
                references.append(line)
            }
            if has(["待办","一直","还没","逾期"]) {
                let open = projection.tasks.filter { !$0.completed && !projection.isHidden($0) }
                let names = open.prefix(30).map { $0.title }.joined(separator:"、")
                facts.append("当前待办 \(open.count) 项" + (names.isEmpty ? "" : "，包括" + names))
            }
        }
        if has(["偏好","记住","原则"]) {
            facts.append("个人原则和偏好\n" + reviews.archive.active.map(\.text).joined(separator:"\n"))
        }
        if !facts.isEmpty { localAnswer = facts.joined(separator:"\n\n") }
        prompt = facts
        let lines = references.prefix(80).map { String($0.prefix(160)) }
        if !lines.isEmpty { prompt.append("原始记录节选 \(lines.count)/\(references.count)"); prompt += lines }
        prompt += reviews.archive.active.prefix(35).map { ($0.preference ? "偏好 " : "原则 ") + String($0.text.prefix(220)) }
        if both || has(["趋势","上次","历史","连续"]) {
            let corrected = Set(reviews.archive.active.compactMap(\.correctsReport))
            for job in reviews.visible.filter({ $0.isReport && $0.answer != nil && !corrected.contains($0.id) }).prefix(6) {
                if let answer = job.answer { prompt.append(job.period + " " + String(answer.detail.prefix(500))) }
            }
        }
    }
}
