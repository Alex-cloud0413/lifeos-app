import Foundation
import SwiftData

/// Exercises review logic against synthetic rows only. No external account, sync or API calls.
@MainActor
struct ReviewChecks {
    static let calendar = ReviewRange.calendar

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    static func row(_ amount: Double, on day: Date, _ note: String = "样本",
                    ledger: String = "life", category: String = "餐饮",
                    type: TransactionType = .expense) -> TxRecord {
        let record = TxRecord(amount: amount, type: type, categoryName: category,
                              categoryIcon: "", note: note, date: day)
        record.createdAt = day
        record.ledgerKey = ledger
        record.markForReview(at: day, newEntry: true)
        return record
    }

    static func main() throws {
        print("Review tests · \(calendar.timeZone.identifier)")
        calendarAndReports()
        payments()
        try subscriptions()
        balances()
        try incomeForecasts()
        try eventsAndArchive()
        try prompts()
    }

    static func calendarAndReports() {
        let tuesday = date(2027, 10, 5, 12)
        precondition(ReviewRange.week.start(at: tuesday) == date(2027, 10, 4))
        precondition(ReviewRange.month.start(at: tuesday) == date(2027, 10, 1))
        precondition(ReviewRange.quarter.start(at: tuesday) == date(2027, 10, 1))
        precondition(ReviewRange.year.start(at: tuesday) == date(2027, 1, 1))
        precondition(ReviewRange.week.start(at: date(2027, 1, 1)) == date(2026, 12, 28))
        precondition(ReviewRange.quarter.start(at: date(2028, 2, 29)) == date(2028, 1, 1))
        precondition(ReviewRange.tomorrow(date(2027, 3, 14)) == date(2027, 3, 15))
        precondition(ReviewRange.tomorrow(date(2027, 11, 7)) == date(2027, 11, 8))

        let monday = date(2027, 11, 1)
        let earliest = date(2027, 10, 22)
        var archive = ReviewArchive()
        let missing = archive.missing(since: earliest, now: monday)
        precondition(missing.count == 3 && missing.allSatisfy { $0.to <= monday })
        precondition(missing.filter { $0.to == monday }.count == 2)
        precondition(missing.first { $0.kind == .month }?.period == "2027-10-01 至 2027-10-31")
        precondition(missing.contains { $0.kind == .week && $0.period == "2027-10-25 至 2027-10-31" })
        precondition(archive.missing(since: date(2026, 1, 1), now: monday).filter { $0.kind == .month }.count == 22)
        precondition(archive.missing(since: monday, now: monday).isEmpty)
        let ledger = LedgerSnapshot(records: [row(23, on: earliest)], subscriptions: [], now: monday)
        archive.profile.enabledAt = monday
        archive.enqueue(ledger)
        precondition(archive.jobs.isEmpty) // A user who skipped backfill incurs no historical requests.
        archive.profile.scheduleFrom = earliest
        var first = missing[0]
        first.batch = "backfill"
        first.state = .done
        archive.jobs[first.id] = first
        archive.enqueue(ledger)
        archive.enqueue(ledger)
        precondition(archive.jobs.count == 3 && archive.jobs.values.allSatisfy(\.isReport))
        precondition(archive.jobs[first.id] == first)
        precondition(archive.missing(since: earliest, now: monday).isEmpty)
        precondition(!ReviewKind.entry.deep && !ReviewKind.week.deep && ReviewKind.month.deep && ReviewKind.custom.deep)
        let a = ReviewJob.report(.custom, from: earliest, to: monday)
        let b = ReviewJob.report(.custom, from: earliest, to: monday)
        precondition(a.id != b.id && a.period == "2027-10-22 至 2027-10-31")
        print("PASS: civil periods, leap day, DST, Monday on the first, skip and resume backfill")
    }

    static func payments() {
        let start = date(2027, 1, 1)
        let end = date(2028, 1, 1)
        let group = UUID()
        let records = (0..<365).map { index -> TxRecord in
            let amount = AllocationUnit.share(total: 6000, count: 365, index: index)
            let day = calendar.date(byAdding: .day, value: index, to: start)!
            let r = TxRecord(amount: amount, type: .expense, categoryName: "设备", categoryIcon: "",
                             date: day, installmentGroupID: group, installmentIndex: index + 1, installmentCount: 365)
            r.createdAt = start
            r.allocation = .day
            r.setPayment(.prepaid, paid: start, total: 6000)
            return r
        }
        let snapshot = LedgerSnapshot(records: records.reversed() + [records[0]], subscriptions: [], now: end)
        precondition(snapshot.events.count == 1 && snapshot.costs.count == 365)
        precondition(snapshot.amounts(from: start, to: end, ledger: "life") == ReviewAmounts(outflow: 6000, cost: 6000))
        precondition(snapshot.amounts(from: date(2027, 1, 2), to: end, ledger: nil).outflow == 0)
        var archive = ReviewArchive()
        archive.profile.enabledAt = start
        archive.profile.scheduleFrom = end
        archive.enqueue(snapshot)
        archive.enqueue(snapshot)
        precondition(archive.jobs.count == 1)
        let partial = LedgerSnapshot(records: records, subscriptions: [], now: date(2027, 1, 3))
        precondition(partial.costs.count == 3 && partial.events.count == 1)
        precondition(partial.events[0].digest == snapshot.events[0].digest)

        let plan = UUID()
        let monthly = (1...12).map { index -> TxRecord in
            let r = TxRecord(amount: 500, type: .expense, categoryName: "设备", categoryIcon: "",
                             date: date(2027, index, 1), installmentGroupID: plan,
                             installmentIndex: index, installmentCount: 12)
            r.createdAt = start
            return r
        }
        let legacy = LedgerSnapshot(records: monthly, subscriptions: [], now: end)
        precondition(legacy.unknown.count == 12 && legacy.events.isEmpty && legacy.costs.count == 12)
        precondition(!InstallmentPlan.verify(Array(monthly.dropFirst()), as: .prepaid, now: start))
        precondition(InstallmentPlan.verify(monthly, as: .prepaid, now: start))
        let prepaid = LedgerSnapshot(records: monthly, subscriptions: [], now: end)
        precondition(prepaid.amounts(from: start, to: date(2027, 2, 1), ledger: nil) == ReviewAmounts(outflow: 6000, cost: 500))
        monthly.forEach { $0.setPayment(.installment) }
        monthly[0].setPayment(.installment, paid: date(2027, 2, 4))
        monthly[1].setPayment(.installment, paid: date(2027, 2, 5))
        let paid = LedgerSnapshot(records: monthly, subscriptions: [], now: date(2027, 3, 1))
        precondition(paid.events.count == 2 && paid.pending == 5000)
        precondition(paid.amounts(from: start, to: date(2027, 2, 1), ledger: nil) == ReviewAmounts())
        precondition(paid.amounts(from: date(2027, 2, 1), to: end, ledger: nil) == ReviewAmounts(outflow: 1000, cost: 1000))
        print("PASS: 365 shares, one payment and one analysis, legacy verification, actual installments")
    }

    static func subscriptions() throws {
        let schema = Schema([TxRecord.self, AccountModel.self, SubscriptionModel.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext
        let start = date(2027, 1, 31)
        let next = date(2028, 1, 31)
        let sub = SubscriptionModel(name: "合成订阅", cycle: .yearly, amount: 780, firstAmount: 600,
                                    startDate: start, categoryName: "工具", categoryIcon: "")
        sub.createdAt = start
        sub.allocation = .day
        sub.changeOwnership(to: "work", on: date(2027, 9, 1))
        context.insert(sub)
        try SubscriptionEngine.sync(context, upTo: next)
        try SubscriptionEngine.sync(context, upTo: next)
        let rows = try context.fetch(FetchDescriptor<TxRecord>())
        let snap = LedgerSnapshot(records: rows, subscriptions: [sub], now: next)
        precondition(snap.events.map(\.signed) == [-600, -780])
        precondition(snap.events.map(\.ledger) == ["life", "work"])
        precondition(snap.amounts(from: start, to: next, ledger: "life") == ReviewAmounts(outflow: 600, cost: 600))
        var archive = ReviewArchive()
        archive.profile.enabledAt = date(2027, 9, 1)
        archive.profile.scheduleFrom = next
        archive.enqueue(snap)
        precondition(archive.jobs.count == 1 && archive.jobs.values.first?.eventID == snap.events.last?.id)
        print("PASS: isolated SwiftData subscription sync, one charge per cycle, ownership at next renewal")
    }

    static func balances() {
        let now = date(2027, 10, 5, 21)
        let life = row(3000, on: date(2027, 10, 1))
        let work = row(2000, on: date(2027, 10, 2), ledger: "work")
        let salary = row(6000, on: date(2027, 10, 3), type: .income)
        let future = row(20000, on: date(2027, 10, 6))
        let ledger = LedgerSnapshot(records: [life, work, salary, future], subscriptions: [], now: now)
        let start = ReviewRange.month.start(at: now)
        let end = ReviewRange.tomorrow(now)
        precondition(ledger.amounts(from: start, to: end, ledger: nil) == ReviewAmounts(income: 6000, outflow: 5000, cost: 5000))
        precondition(ledger.amounts(from: start, to: end, ledger: "life").cost == 3000)
        precondition(ledger.amounts(from: start, to: end, ledger: "work").cost == 2000)
        precondition(ReviewProfile().cash(in: ledger) == nil)
        let profile = ReviewProfile(expected: 8000, calibration: 10000, calibratedAt: date(2027, 10, 5, 10))
        let old = row(125, on: date(2027, 10, 4))
        old.createdAt = date(2027, 10, 5, 15)
        old.markForReview(at: old.createdAt)
        let expense = row(500, on: date(2027, 10, 5), ledger: "work")
        expense.createdAt = date(2027, 10, 5, 14)
        func cash() -> Double? {
            profile.cash(in: LedgerSnapshot(records: [life, work, salary, old, expense, future], subscriptions: [], now: now))
        }
        precondition(cash() == 9500)
        expense.deletedAt = now
        precondition(cash() == 10000)
        expense.deletedAt = nil
        expense.amount = 380
        precondition(cash() == 9620)
        let scheduledIncome = row(720, on: date(2027, 10, 5, 20), type: .income)
        let scheduledExpense = row(45.23, on: date(2027, 10, 5, 23))
        for item in [scheduledIncome, scheduledExpense] { item.createdAt = date(2027, 9, 30) }
        let scheduled = [scheduledIncome, scheduledExpense]
        let before = LedgerSnapshot(records: scheduled, subscriptions: [], now: date(2027, 10, 5, 11))
        precondition(profile.cash(in: before) == 10000)
        let evening = LedgerSnapshot(records: scheduled, subscriptions: [], now: date(2027, 10, 5, 23))
        precondition(profile.cash(in: evening) == 10000)
        precondition(evening.amounts(from: start, to: end, ledger: nil).income == 720)
        let next = row(75, on: date(2027, 10, 6, 21))
        next.createdAt = date(2027, 10, 1)
        let reopened = LedgerSnapshot(records: scheduled + [next, expense], subscriptions: [], now: date(2027, 10, 6, 11))
        precondition(profile.cash(in: reopened) == 9545)
        print("PASS: life and business, future exclusions, manual calibration, historical corrections and deletion")
    }

    static func incomeForecasts() throws {
        let now = date(2027, 5, 3)
        var profile = ReviewProfile()
        profile.incomeMonths = [
            "2027-01": MonthlyIncomePlan(original: 11800, mixed: true),
            "2027-02": MonthlyIncomePlan(original: 10000),
            "2027-03": MonthlyIncomePlan(original: 9800),
            "2027-04": MonthlyIncomePlan(original: 59700, oneOff: 50000),
            "2027-05": MonthlyIncomePlan(original: 9400),
            "2027-06": MonthlyIncomePlan(original: 9200, manual: 9500),
            "2028-01": MonthlyIncomePlan(original: 10000)
        ]
        let january = row(12700, on: date(2027, 1, 1), category: "工资", type: .income)
        let wage = row(10100, on: date(2027, 2, 1), category: "工资", type: .income)
        let overtime = row(400, on: date(2027, 2, 2), "加班费", category: "工资", type: .income)
        let later = row(9750, on: date(2027, 3, 1), category: "工资", type: .income)
        let combined = row(59855, on: date(2027, 4, 1), category: "工资", type: .income)
        let outside = row(5000, on: date(2027, 2, 1), ledger: "work", category: "工资", type: .income)
        let part = row(3500, on: date(2027, 2, 1), category: "兼职", type: .income)
        let records = [january, wage, overtime, later, combined, outside, part]
        func snapshot() -> LedgerSnapshot { LedgerSnapshot(records: records, subscriptions: [], now: now) }
        func forecast() -> [String: IncomeForecast.Month] { IncomeForecast(profile: profile, ledger: snapshot()).months }
        let first = forecast()
        precondition(first["2027-02"]?.expected == 10000 && first["2027-02"]?.actualSalary == 10500)
        precondition(first["2027-03"]?.expected == 9900 && first["2027-04"]?.expected == 59725)
        precondition(first["2027-05"]?.expected == 9425 && first["2027-06"]?.expected == 9500)
        precondition(first["2028-01"]?.expected == 10000 && first["2027-04"]?.regularSalary == nil)
        let bonus = row(50000, on: date(2027, 4, 1), "年终奖", category: "工资", type: .income)
        let ordinary = row(9800, on: date(2027, 4, 1), category: "工资", type: .income)
        let split = LedgerSnapshot(records: [bonus, ordinary], subscriptions: [], now: now)
        precondition(profile.expectedIncome(at: now, ledger: split) == 9500)
        let report = ReviewJob.report(.month, from: date(2027, 3, 1), to: date(2027, 4, 1))
        let prompt = try ReviewArchive(profile: profile).prompt(for: report, ledger: snapshot())
        precondition(prompt.contains("\"2027-03\":9900") && !prompt.contains("59725"))
        wage.deletedAt = now
        precondition(forecast()["2027-05"]?.expected == 9350)
        wage.deletedAt = nil
        wage.amount = 9950
        precondition(forecast()["2027-03"]?.expected == 9750)
        profile.incomeMonths?["2027-02"]?.skipSalary = true
        precondition(forecast()["2027-03"]?.expected == 9800)
        var offline = ReviewProfile()
        offline.incomeMonths = ["2027-07": MonthlyIncomePlan(original: 8000)]
        offline.merge(profile)
        precondition(offline.incomeMonths?.count == 8 && offline.incomeMonths?["2027-03"]?.original == 9800)
        let saved = try JSONEncoder().encode(offline)
        let decoded = try JSONDecoder().decode(ReviewProfile.self, from: saved)
        precondition(decoded == offline)
        print("PASS: monthly income, ordinary salary only, bonuses, corrections, original forecast, per-month sync and year reset")
    }

    static func eventsAndArchive() throws {
        let day = date(2027, 10, 5)
        let now = date(2027, 10, 5, 22)
        let coffees = (0..<3).map { _ in row(28, on: day, "咖啡") }
        let initial = LedgerSnapshot(records: coffees, subscriptions: [], now: now)
        var a = ReviewArchive()
        a.profile.enabledAt = day
        a.profile.changed = now
        let rule = ReviewRule(text: "留意咖啡支出", changed: day)
        a.rules[rule.id] = rule
        a.enqueue(initial)
        precondition(a.jobs.count == 3)
        var b = a
        let key = ReviewJob.entry(initial.events[0]).id
        let result = ReviewAnswer(issue: true, title: "咖啡", detail: "频率偏高", suggestion: "明天少买一杯",
                                  proposedPrinciple: "每天一杯", evaluations: [rule.text: "需关注"])
        for id in Array(a.jobs.keys) {
            a.jobs[id]?.state = .done
            a.jobs[id]?.answer = result
            a.jobs[id]?.changed = now
        }
        a.jobs[key]?.dismissed = true
        a.jobs[key]?.feedback = .reasonable
        a.enqueue(initial)
        b.merge(a)
        a.merge(b)
        precondition(a == b && a.jobs.count == 3 && a.jobs.values.allSatisfy { $0.answer?.issue == true })
        precondition(a.principles == [rule.text] && a.jobs[key]?.dismissed == true)
        b.jobs[key]?.attempt = 2
        b.jobs[key]?.state = .sending
        b.jobs[key]?.changed = now.addingTimeInterval(3)
        a.merge(b)
        precondition(a.jobs[key]?.state == .done)
        b.merge(a)
        precondition(b.jobs[key]?.state == .done)
        a.profile.enabledAt = nil
        a.profile.authorizationChanged = now
        b.profile.balanceChanged = now.addingTimeInterval(30)
        b.profile.calibration = 6000
        b.profile.calibratedAt = b.profile.balanceChanged
        b.merge(a)
        a.merge(b)
        precondition(a.profile.enabledAt == nil && b.profile.enabledAt == nil && a.profile.calibration == 6000)
        a.profile.enabledAt = day
        b.rules[rule.id]?.deleted = true
        b.rules[rule.id]?.changed = now
        a.merge(b)
        precondition(a.active.isEmpty)
        let encoded = try JSONEncoder().encode(a)
        let restored = try JSONDecoder().decode(ReviewArchive.self, from: encoded)
        precondition(restored == a)

        let digest = initial.fingerprint(day, ReviewRange.tomorrow(day))
        coffees[0].amount = 30
        coffees[0].markForReview(at: now)
        let changed = LedgerSnapshot(records: coffees, subscriptions: [], now: now)
        a.enqueue(changed)
        precondition(a.jobs.count == 4 && a.relevant(changed).count == 3)
        precondition(changed.fingerprint(day, ReviewRange.tomorrow(day)) != digest)
        coffees[0].deletedAt = now
        precondition(a.relevant(LedgerSnapshot(records: coffees, subscriptions: [], now: now)).count == 2)
        coffees[0].deletedAt = nil
        a.enqueue(LedgerSnapshot(records: coffees, subscriptions: [], now: now))
        precondition(a.jobs.count == 4)
        print("PASS: independent repeated risks, stable job IDs, stale versions, archive merge, rule tombstones and roundtrip")
    }

    static func prompts() throws {
        let start = date(2027, 10, 1)
        let now = date(2027, 10, 5, 18)
        let current = row(70, on: now, "当笔消费")
        let previous = row(8, on: date(2027, 10, 2), "相关历史")
        let business = row(400, on: date(2027, 10, 2), "另一归属备注", ledger: "work")
        let records = [current, previous, business, row(52, on: start, "其他类别备注", category: "娱乐"),
                       row(900, on: date(2026, 10, 1), "上年备注"), row(8, on: date(2027, 10, 6), "未来备注")]
        let snapshot = LedgerSnapshot(records: records, subscriptions: [], now: now)
        var archive = ReviewArchive()
        archive.profile = ReviewProfile(expected: 18_000, goal: "长期目标", calibration: 98765, calibratedAt: now, enabledAt: start)
        let explicit = ReviewRule(text: "减少外卖")
        let pref = ReviewRule(text: "常用工具不闲置", preference: true)
        let deleted = ReviewRule(text: "已移除内容", deleted: true)
        for rule in [explicit, pref, deleted] { archive.rules[rule.id] = rule }
        archive.enqueue(snapshot)
        let job = archive.jobs.values.first { $0.eventID == current.reviewID }!
        let other = archive.jobs.values.first { $0.eventID == previous.reviewID }!
        archive.jobs[other.id]?.feedback = .reasonable
        archive.jobs[other.id]?.reason = "本次旅行例外"
        let prompt = try archive.prompt(for: job, ledger: snapshot)
        for s in ["当笔消费", "相关历史", explicit.text, pref.text, "长期目标", "本周", "本月", "本季度", "本年"] {
            precondition(prompt.contains(s))
        }
        for s in ["另一归属备注", "其他类别备注", "上年备注", "未来备注", "已移除内容", "本次旅行例外", current.reviewID] {
            precondition(!prompt.contains(s))
        }
        let custom = ReviewJob.report(.custom, from: start, to: date(2027, 10, 3))
        let report = try archive.prompt(for: custom, ledger: snapshot)
        precondition(report.contains("本次旅行例外") && report.contains("相关历史") && report.contains("另一归属备注"))
        precondition(!report.contains("当笔消费") && !report.contains("当前可动用现金") && !report.contains("98765"))
        archive.jobs[other.id]?.feedback = .remember
        let withoutDeletedPreference = try archive.prompt(for: custom, ledger: snapshot)
        precondition(!withoutDeletedPreference.contains("本次旅行例外"))
        print("PASS: transaction scope, confirmed feedback, history range, no unrelated notes or current balance in backfill")
    }
}
