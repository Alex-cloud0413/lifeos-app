import Foundation
import SwiftData

/// Compare a fresh database read against the export. No identifiers, amounts,
/// categories, notes, or personal data leave the process via the report.
struct LedgerVerification: Codable {
    let passed: Bool
    let transactions: Bool
    let accountLinks: Bool
    let categoriesAndHierarchy: Bool
    let ledgers: Bool
    let budgets: Bool
    let selectedBudgets: Bool
    let subscriptions: Bool
    let monthlyCostAndCash: Bool
    let reviewProfile: Bool
    let principlesAndPreferences: Bool
    let reportsAndFeedback: Bool

    init(source: FinanceArchive, current: FinanceArchive, reviews: ReviewArchive) throws {
        func matches<T: Hashable>(_ a: [T], _ b: [T]) -> Bool {
            a.count == b.count && FinanceArchive.remaining(a, in: b).isEmpty
        }
        transactions = matches(source.entries, current.entries)
        accountLinks = matches(source.accounts, current.accounts)
        // First-launch defaults not present in the source are independent from
        // imported rows. Their presence must never mask a missing source ID.
        categoriesAndHierarchy = matches(source.categories, current.categories.filter { !$0.uid.hasPrefix("seed:") })
        ledgers = matches(source.books, current.books)
        budgets = matches(source.budgets, current.budgets)
        selectedBudgets = source.selectedBudgets == current.selectedBudgets
        subscriptions = matches(source.subscriptions, current.subscriptions)
        monthlyCostAndCash = Self.months(source) == Self.months(current)

        var expected = ReviewArchive()
        if let raw = source.reviews {
            expected.inherit(try JSONDecoder().decode(ReviewArchive.self, from: raw))
        }
        reviewProfile = expected.profile.goal == reviews.profile.goal &&
            expected.profile.expected == reviews.profile.expected &&
            expected.profile.calibration == reviews.profile.calibration &&
            expected.profile.calibratedAt == reviews.profile.calibratedAt &&
            expected.profile.incomeMonths == reviews.profile.incomeMonths
        principlesAndPreferences = expected.rules.allSatisfy { reviews.rules[$0.key] == $0.value }
        reportsAndFeedback = expected.jobs.allSatisfy { reviews.jobs[$0.key] == $0.value }
        passed = transactions && accountLinks && categoriesAndHierarchy && ledgers &&
            budgets && selectedBudgets && subscriptions && monthlyCostAndCash && reviewProfile &&
            principlesAndPreferences && reportsAndFeedback
    }

    private static func months(_ bundle: FinanceArchive) -> [String: Int] {
        let records = bundle.entries.map { $0.model() }
        let rules = bundle.subscriptions.map { $0.model() }
        var buckets = [String: Int]()
        for metric in StatsMetric.allCases {
            let series = StatsSeries(records, subscriptions: rules, ledger: nil, metric: metric)
            for row in series.records {
                let category = row.ledgerKey + "/" + metric.rawValue + "/" + SubscriptionEngine.monthKey(series.date(row))
                buckets[category, default: 0] += Int((series.amount(row) * 100).rounded())
            }
        }
        return buckets
    }
}
