import Foundation

/// Comparison by original plan date is separate from completions by actual date.
/// The latter includes undated work and tasks carried over from a previous period.
public struct ActionHistory: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let listID: String
        public let notes: String
        public let originalDue: Date?
        public let due: Date?
        public let completedAt: Date?
        public let completed: Bool
        public let skipped: Bool
    }

    public let entries: [Entry]
    public let hasCompleteCoverage: Bool
    public let plannedCount: Int
    public let checkedCount: Int
    public var uncheckedCount: Int { plannedCount - checkedCount }
    public let completedCount: Int
    public var completionRate: Double? {
        guard hasCompleteCoverage, plannedCount > 0 else { return nil }
        return Double(checkedCount) / Double(plannedCount)
    }
}

extension Projection {
    /// Half-open range [start, end). Never derive an unobserved schedule by
    /// applying today's repeat rule to a past interval.
    public func actionHistory(from start: Date, until end: Date) -> ActionHistory {
        func includes(_ date: Date?) -> Bool {
            guard let date else { return false }
            return start <= date && date < end
        }
        var byID: [String: ActionHistory.Entry] = [:]
        var covered = start < end
        for item in records.values where item.kind == "task" && !item.isNote && !item.title.isEmpty {
            guard !item.trashed, !isPurged(item),
                  !TaskOutline.ancestors(of: item, records: records).contains(where: { $0.trashed }) else { continue }
            let plan = item.originalDue
            let slots = item["reviewSlots"].strings ?? []
            if let day = plan, day < end {
                // Older clients could jump across several days without storing
                // the intervening slots. Report facts only for affected intervals.
                let legacySkip = item["skipped"].flag == true && item["reviewSlots"].strings == nil
                let boundary = item["reviewGapEnd"].date
                    ?? (legacySkip ? item["successorID"].string.flatMap { records[$0]?.originalDue } ?? .distantFuture : nil)
                if let boundary, boundary > start { covered = false }
                if includes(day) && item.completed && item.completedAt == nil { covered = false }
            }
            let actual = item.completed ? item.completedAt : nil
            guard !slots.isEmpty || includes(plan) || includes(actual) else { continue }
            let plain = item.notes.replacingOccurrences(of: #"(!\[[^\]]*\]\()?lifeos-image://[^\s)]+\)?"#,
                                                        with: "", options: [.regularExpression, .caseInsensitive])
            if includes(plan) || includes(actual) {
                byID[item.id] = .init(id: item.id, title: item.title, listID: item.listID, notes: plain,
                                      originalDue: plan, due: item.due, completedAt: actual,
                                      completed: item.completed, skipped: item.skipped)
            }
            let series = item["seriesID"].string ?? item.id
            for stamp in slots {
                guard let date = DateCodec.parse(stamp), includes(date) else { continue }
                let id = series + "@" + stamp
                // A real occurrence (including a late offline completion or
                // tombstone) always wins over a compressed elapsed slot.
                guard records[id] == nil, byID[id] == nil else { continue }
                byID[id] = .init(id: id, title: item["future:title"].string ?? item.title,
                                 listID: item["future:listID"].string ?? item.listID, notes: "",
                                 originalDue: date, due: date, completedAt: nil, completed: false, skipped: true)
            }
        }
        let entries = byID.values.sorted {
            let a = $0.originalDue ?? $0.completedAt ?? .distantFuture
            let b = $1.originalDue ?? $1.completedAt ?? .distantFuture
            return a == b ? $0.id < $1.id : a < b
        }
        let planned = entries.filter { includes($0.originalDue) }
        return ActionHistory(entries: entries, hasCompleteCoverage: covered, plannedCount: planned.count,
                             checkedCount: planned.filter(\.completed).count,
                             completedCount: entries.filter { includes($0.completedAt) }.count)
    }
}
