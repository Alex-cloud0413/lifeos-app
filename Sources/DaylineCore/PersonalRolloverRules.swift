import Foundation

/// Calendar repeats advance from their planned date. Completion-based repeats keep
/// the current occurrence overdue until an actual completion establishes a new anchor.
public enum PersonalRollover {
    private static let metadata: Set<String> = [
        "originalDue", "completedAt", "repeatAnchor", "seriesID", "seriesSeed", "occurrence",
        "childTemplateID", "successorID", "skipped", "trashedAt", "bodyHead", "bodyBase",
        "bodyConflicts", "overrideKeys", "reviewSlots", "reviewGapEnd", "reviewTracking"
    ]

    static func stripMetadata(_ fields: inout [String: Value]) {
        fields = fields.filter { key, _ in
            !metadata.contains(key) && !key.hasPrefix("future:") && !key.hasPrefix("rank:view:")
        }
    }

    /// Keep an undoable field-level template for edits that apply only to this
    /// occurrence. Unrelated changes still flow into the next occurrence.
    static func prepareEdit(_ fields: inout [String: Value], task: Record, currentOnly: Bool, revision: String) {
        fields = fields.filter { task[$0.key] != $0.value }
        if fields["notes"] != nil || fields["richNotes"] != nil {
            if fields["notes"] == nil { fields["notes"] = task["notes"] }
            if fields["richNotes"] == nil { fields["richNotes"] = .null }
        }
        let previous = Set(task["overrideKeys"].strings ?? [])
        if !previous.isEmpty || (currentOnly && task.recurrence != "none") {
            var overrides = previous
            for key in Array(fields.keys) {
                if currentOnly {
                    if overrides.insert(key).inserted { fields["future:" + key] = task[key] }
                } else if overrides.remove(key) != nil { fields["future:" + key] = .null }
            }
            if previous != overrides { fields["overrideKeys"] = .strings(overrides.sorted()) }
        }
        if fields["notes"] != nil {
            fields["bodyHead"] = .string(revision)
            fields["bodyBase"] = .string(task.bodyRevision)
        }
        if let due = fields["due"]?.date {
            if task["originalDue"].date == nil { fields["originalDue"] = .date(task.due ?? due) }
            if !currentOnly && (task.recurrence != "none" || fields["recurrence"]?.string != nil) {
                fields["repeatAnchor"] = .date(due)
            }
        }
    }

    private static func seriesTemplate(_ task: Record) -> Record {
        var copy = task
        for key in task["overrideKeys"].strings ?? [] { copy.fields[key] = task["future:" + key] }
        return copy
    }

    private struct Slot {
        let due: Date
        let index: Int
        let anchor: Date
        let series: String
        let id: String
    }

    /// For long gaps skip intervening occurrences instead of inserting a backlog.
    /// Advancing by civil days preserves local clock times across DST transitions.
    private static func nextSlot(_ template: Record, completed: Bool, now: Date, calendar: Calendar,
                                 missed: inout [Date]) -> Slot? {
        guard let due = template.due, template.recurrence != "none" else { return nil }
        let useCompletion = template.recurrence == "afterCompletion"
        guard !useCompletion || completed else { return nil }
        let anchor = template["repeatAnchor"].date ?? due
        let series = template["seriesID"].string ?? template.id
        let today = calendar.startOfDay(for: now)
        var index = template["occurrence"].number ?? 1
        var candidate = useCompletion ? (template.allDay ? today : now) : due
        repeat {
            guard index < (template.repeatCount ?? Int.max),
                  let next = Recurrence.next(after: candidate, rule: template.recurrence, calendar: calendar,
                                             anchor: anchor, interval: template.repeatInterval),
                  next > candidate else { return nil }
            candidate = next
            if let end = template.repeatUntil, calendar.startOfDay(for: next) > calendar.startOfDay(for: end) { return nil }
            index += 1
            if !completed && candidate < today { missed.append(candidate) }
        } while !completed && candidate < today
        let key = useCompletion ? "completion-\(index)" : DateCodec.format(candidate)
        return Slot(due: candidate, index: index, anchor: anchor, series: series, id: series + "@" + key)
    }

    private static func freshFields(_ task: Record, from old: Date, to new: Date,
                                    now: Date, calendar: Calendar) -> [String: Value] {
        var fields = task.fields
        stripMetadata(&fields)
        fields["completed"] = .flag(false)
        fields["checkedItems"] = .strings([])
        fields["progress"] = .number(0)
        fields["createdAt"] = .date(now)
        fields["status"] = .string("todo")
        fields["seriesSeed"] = .flag(true)
        if task.recurrence != "none" { fields["reviewTracking"] = .date(calendar.startOfDay(for: now)) }

        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: old),
                                            to: calendar.startOfDay(for: new)).day ?? 0
        func shifted(_ date: Date) -> Date? { calendar.date(byAdding: .day, value: days, to: date) }
        if let start = task.due, let replacement = start == old ? new : shifted(start) {
            fields["due"] = .date(replacement)
            fields["originalDue"] = .date(replacement)
            if let end = task.end {
                let proposed = replacement.addingTimeInterval(end.timeIntervalSince(start))
                fields["end"] = calendar.isDate(replacement, inSameDayAs: proposed) ? .date(proposed) : .null
            }
        }
        if let reminder = task["reminder"].date {
            fields["reminder"] = task.remindAtDue ? .null : .date(shifted(reminder))
        }
        return fields
    }

    @discardableResult private static func advance(_ task: Record, in p: Projection, completed: Bool,
                                                  now: Date, calendar: Calendar, changes: inout [Change],
                                                  nextParent: String? = nil) -> String? {
        let template = seriesTemplate(task)
        guard let old = template.due else { return nil }
        var missed: [Date] = []
        let successor = nextSlot(template, completed: completed, now: now, calendar: calendar, missed: &missed)
        if !completed {
            // Store the exact elapsed slots while advancing. A 2.x series may have
            // crossed untracked days before this upgrade. Do not reconstruct them.
            let trackedFrom = task["reviewTracking"].date ?? calendar.startOfDay(for: now)
            let captured = missed.filter { $0 >= trackedFrom }
            var fields: [String: Value] = ["skipped": .flag(true), "reviewSlots": .strings(captured.map(DateCodec.format))]
            if captured.count != missed.count { fields["reviewGapEnd"] = .date(trackedFrom) }
            changes.append(Change(entity: task.id, fields: fields))
        }
        guard let slot = successor else { return nil }
        if p.records[slot.id] == nil {
            var fields = freshFields(template, from: old, to: slot.due, now: now, calendar: calendar)
            fields["seriesID"] = .string(slot.series)
            fields["occurrence"] = .number(slot.index)
            fields["repeatAnchor"] = .date(slot.anchor)
            if let nextParent { fields["parentID"] = .string(nextParent) }
            changes.append(Change(entity: slot.id, fields: fields))

            // A child with its own recurrence advances separately. Non-repeating
            // steps are reset for every occurrence of the parent.
            if task.parentID == nil {
                for child in p.children(of: task.id) where seriesTemplate(child).recurrence == "none" {
                    let key = child["childTemplateID"].string ?? child.id
                    var copy = freshFields(child, from: old, to: slot.due, now: now, calendar: calendar)
                    copy["childTemplateID"] = .string(key)
                    copy["parentID"] = .string(slot.id)
                    changes.append(Change(entity: slot.id + "/" + key, fields: copy))
                }
            }
        } else if let existing = p.records[slot.id], completed && existing.trashed && !existing.completed && !existing.purged {
            changes.append(Change(entity: slot.id, fields: ["trashed": .flag(false), "trashedAt": .null]))
        }
        changes.append(Change(entity: task.id, fields: ["successorID": .string(slot.id)]))
        return slot.id
    }

    static func complete(_ task: Record, in p: Projection, now: Date, calendar: Calendar) -> [Change] {
        var changes: [Change] = []
        var successor: String?
        let children = Structure.descendants(of: task.id, in: p).filter { !p.isHidden($0) }
        for item in [task] + children where !item.completed && !item.isNote {
            changes.append(Change(entity: item.id, fields: ["completed": .flag(true), "completedAt": .date(now)]))
            let next = advance(item, in: p, completed: true, now: now, calendar: calendar,
                               changes: &changes, nextParent: item.id == task.id ? nil : successor)
            if item.id == task.id { successor = next }
        }
        return changes
    }

    public static func changes(in p: Projection, now: Date = Date(), calendar: Calendar = .current) -> [Change] {
        let today = calendar.startOfDay(for: now)
        var changes: [Change] = []
        var advancedParents = [String: String]()
        let tasks = p.tasks.filter { !$0.completed && !$0.isNote && !p.isHidden($0) }
        for task in tasks.filter({ $0.parentID == nil }) + tasks.filter({ $0.parentID != nil }) {
            let template = seriesTemplate(task)
            let newParent = task.parentID.flatMap { advancedParents[$0] }
            if let newParent, template.recurrence != "none" {
                changes.append(Change(entity: task.id, fields: ["parentID": .string(newParent)]))
            }
            guard let due = task.due, due < today else { continue }
            if template.recurrence != "none" && template.recurrence != "afterCompletion" {
                advancedParents[task.id] = advance(task, in: p, completed: false, now: now, calendar: calendar,
                                                    changes: &changes, nextParent: newParent)
            } else {
                var fields: [String: Value] = ["due": .date(today), "end": .null, "allDay": .flag(true)]
                if task["originalDue"].date == nil { fields["originalDue"] = .date(due) }
                if let reminder = task.reminder, reminder < now {
                    fields["reminder"] = .null
                    fields["remindAtDue"] = .flag(false)
                }
                changes.append(Change(entity: task.id, fields: fields))
            }
        }
        return changes
    }
}
