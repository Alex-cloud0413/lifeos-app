import Foundation

/// The winner is in Record.notes. Keep the alternate text and formatting together.
public struct BodyVersion: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let notes: String
    public let richNotes: String?
}

extension Record {
    public var originalDue: Date? { self["originalDue"].date ?? due }
    public var completedAt: Date? { self["completedAt"].date }
    public var remindAtDue: Bool { self["remindAtDue"].flag == true }
    public var reminder: Date? { remindAtDue ? due : self["reminder"].date }
    public var repeatInterval: Int { self["repeatInterval"].number ?? (recurrence == "afterCompletion" ? 30 : 1) }
    public var repeatUntil: Date? { self["repeatUntil"].date }
    public var repeatCount: Int? { self["repeatCount"].number }
    public var checklist: [String] { self["checklist"].strings ?? [] }
    public var checkedItems: [String] { self["checkedItems"].strings ?? [] }
    public var bodyConflicts: [BodyVersion] {
        (self["bodyConflicts"].strings ?? []).compactMap {
            try? JSONDecoder().decode(BodyVersion.self, from: Data($0.utf8))
        }
    }
    public var trashedAt: Date? { self["trashedAt"].date }

    /// Never erase a missed occurrence with a terminal tombstone. A delayed
    /// completion event from an offline device makes its history visible again.
    var skipped: Bool { self["skipped"].flag == true && !completed }
    var bodyRevision: String { self["bodyHead"].string ?? "" }
    mutating func retainConflictingBody(for patch: [String: Value]) {
        guard let base = patch["bodyBase"]?.string, base != bodyRevision,
              notes != patch["notes"]?.string || self["richNotes"] != (patch["richNotes"] ?? .null)
        else { return }
        let version = BodyVersion(id: bodyRevision, notes: notes, richNotes: self["richNotes"].string)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(version) {
            var previous = self["bodyConflicts"].strings ?? []
            previous.append(String(decoding: data, as: UTF8.self))
            fields["bodyConflicts"] = .strings(previous)
        }
    }
}

extension Projection {
    public func trashExpired(_ task: Record, now: Date, calendar: Calendar = .current) -> Bool {
        let path = [task] + TaskOutline.ancestors(of: task, records: records)
        return path.contains { item in
            guard item.trashed, let deletedAt = item.trashedAt,
                  let expiry = calendar.date(byAdding: .day, value: 30, to: deletedAt) else { return false }
            return now >= expiry
        }
    }

    public func trashRecords(at now: Date, calendar: Calendar = .current) -> [Record] {
        records.values.filter { record in
            !isPurged(record) && !record.skipped
            && (record.trashed || (record.kind == "task" && TaskOutline.ancestors(of: record, records: records).contains(where: \.trashed)))
            && !trashExpired(record, now: now, calendar: calendar)
        }.sorted { $0.id < $1.id }
    }
}
