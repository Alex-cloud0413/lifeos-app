import Foundation

/// Values are keyed by the month in which the user records the pay, not the payroll month.
struct MonthlyIncomePlan: Codable, Equatable {
    var original: Double
    var oneOff: Double = 0
    var mixed = false
    var manual: Double?
    var skipSalary = false
    var changed: Date = .now
}

struct IncomeForecast {
    struct Month: Identifiable {
        let id: String
        let plan: MonthlyIncomePlan?
        let actualSalary: Double?
        let regularSalary: Double?
        let projected: Double?
        var expected: Double? { plan?.manual ?? projected }
    }
    let months: [String: Month]

    init(profile: ReviewProfile, ledger: LedgerSnapshot) {
        let plans = profile.incomeMonths ?? [:]
        let salaries = Dictionary(grouping: ledger.events.filter { $0.isSalary && $0.cashDate <= ledger.now }) {
            SubscriptionEngine.monthKey($0.date)
        }
        var output = [String: Month]()
        var year = ""
        var sum = 0.0
        var count = 0
        for key in Set(plans.keys).union(salaries.keys).sorted() {
            let nextYear = String(key.prefix(4))
            if year != nextYear {
                year = nextYear
                sum = 0
                count = 0
            }
            let plan = plans[key]
            let entries = salaries[key] ?? []
            func total(_ values: [EconomicEvent]) -> Double? {
                values.isEmpty ? nil : values.reduce(0.0) { $0 + ($1.signed * 100).rounded() } / 100
            }
            let actual = total(entries)
            let eligible = total(entries.filter(\.regularSalary))
            // An unsplit paycheck in a bonus/overtime month cannot establish ordinary wages.
            let canCompare = plan.map {
                !$0.skipSalary && !$0.mixed &&
                ($0.oneOff == 0 || (eligible != nil && (eligible != actual || eligible == EntryCurrency.CNY.rounded($0.original - $0.oneOff))))
            } ?? false
            let comparable = canCompare ? eligible : nil
            let adjustment = count == 0 ? 0 : (sum / Double(count)).rounded() / 100
            let projected = plan.map {
                EntryCurrency.CNY.rounded(max($0.oneOff, $0.original + adjustment))
            } ?? profile.expected
            output[key] = Month(id: key, plan: plan, actualSalary: actual, regularSalary: comparable, projected: projected)
            // Learn only *after* this month's forecast is fixed. Rebuilding from transactions
            // makes edits and deletions reversible and never compounds the same correction.
            if let plan, let comparable {
                sum += ((comparable - (plan.original - plan.oneOff)) * 100).rounded()
                count += 1
            }
        }
        months = output
    }
}

extension ReviewProfile {
    func expectedIncome(at date: Date, ledger: LedgerSnapshot) -> Double? {
        let key = SubscriptionEngine.monthKey(date)
        guard incomeMonths?[key] != nil else { return expected }
        return IncomeForecast(profile: self, ledger: ledger).months[key]?.expected
    }
}
