import XCTest
@testable import DaylineCore

final class PersonalRulesTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func date(_ input: String) -> Date { ExplicitDate.parseDate(input, calendar: calendar)! }

    @discardableResult
    private func run(_ command: String, _ id: String? = nil, _ fields: [String: Value] = [:], at time: String,
                     actor: String = "Mac", in events: inout [ChangeEvent]) throws -> [Record] {
        let result = try Commands.prepare(AgentRequest(command: command, id: id, fields: fields),
                                          projection: Projection(events: events), actor: actor,
                                          now: date(time), calendar: calendar)
        if let event = result.event { events.append(event) }
        return result.response.records
    }

    func testSingleLevelRejectsAddingAndMovingNestedTasks() throws {
        var events: [ChangeEvent] = []
        let parent = try run("task.add", nil, ["title": .string("父")], at: "2027-01-01", in: &events)[0]
        let child = try run("task.add", nil, ["title": .string("子"), "parentID": .string(parent.id)], at: "2027-01-01", in: &events)[0]
        let other = try run("task.add", nil, ["title": .string("其他")], at: "2027-01-01", in: &events)[0]
        XCTAssertThrowsError(try run("task.add", nil, ["title": .string("孙"), "parentID": .string(child.id)], at: "2027-01-01", in: &events))
        XCTAssertThrowsError(try run("task.update", parent.id, ["parentID": .string(other.id)], at: "2027-01-01", in: &events))
        try run("task.update", child.id, ["parentID": .null], at: "2027-01-01", in: &events)
        try run("task.update", parent.id, ["parentID": .string(other.id)], at: "2027-01-01", in: &events)
    }

    func testCompletionCascadesEvenIfChildIsDueTomorrowOrUndated() throws {
        var events: [ChangeEvent] = []
        let parent = try run("task.add", nil, ["title": .string("旅行")], at: "2027-01-01", in: &events)[0]
        for due in ["2027-01-01", "2027-01-02", nil] {
            try run("task.add", nil, ["title": .string("事项"), "due": .date(due.map(date)), "parentID": .string(parent.id)], at: "2027-01-01", in: &events)
        }
        let initial = Projection(events: events)
        let today = initial.query(TaskFilter(view: "today"), now: date("2027-01-01"), calendar: calendar)
        let rows = TaskOutline(matching: today, records: initial.records, sort: "manual", includeAncestors: false).rows()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.depth, 0)
        try run("task.complete", parent.id, at: "2027-01-01 10:00", in: &events)
        let after = Projection(events: events)
        XCTAssertEqual(after.query(TaskFilter(view: "completed")).count, 4)
        XCTAssertTrue(after.tasks.allSatisfy { $0.completedAt == date("2027-01-01 10:00") })
        XCTAssertTrue(after.query(TaskFilter(view: "today"), now: date("2027-01-02"), calendar: calendar).isEmpty)
    }

    func testOverdueBecomesAllDayPreservingOriginalDateForHeatmaps() throws {
        var events: [ChangeEvent] = []
        let task = try run("task.add", nil, ["title": .string("阅读"), "due": .date(date("2027-01-01 15:00")),
                                            "end": .date(date("2027-01-01 17:00")), "allDay": .flag(false),
                                            "remindAtDue": .flag(true)], at: "2027-01-01", in: &events)[0]
        XCTAssertEqual(task.reminder, task.due)
        for day in ["2027-01-02", "2027-01-03", "2027-01-04", "2027-01-05"] {
            try run("task.rollover", at: day, in: &events)
            let n = events.count
            try run("task.rollover", at: day, in: &events)
            XCTAssertEqual(events.count, n)
        }
        let done = try run("task.complete", task.id, at: "2027-01-05 10:00", in: &events)[0]
        XCTAssertEqual(done.originalDue, date("2027-01-01 15:00"))
        XCTAssertEqual(done.due, date("2027-01-05"))
        XCTAssertEqual(done.completedAt, date("2027-01-05 10:00"))
        XCTAssertTrue(done.allDay)
        XCTAssertNil(done.end)
        XCTAssertNil(done.reminder)
        XCTAssertEqual(Projection(events: events).tasks.count, 1)
    }

    func testOnlyExpiredRemindersClearedAndCrossDayDurationRejected() throws {
        var events: [ChangeEvent] = []
        let fields: [String: Value] = ["title": .string("差旅"), "due": .date(date("2027-01-01 23:00"))]
        XCTAssertThrowsError(try run("task.add", nil, fields.merging(["end": .date(date("2027-01-02 01:00"))]) { $1 }, at: "2027-01-01", in: &events))
        let future = date("2027-01-03")
        let id = try run("task.add", nil, fields.merging(["reminder": .date(future)]) { $1 }, at: "2027-01-01", in: &events)[0].id
        try run("task.rollover", at: "2027-01-02", in: &events)
        XCTAssertEqual(Projection(events: events).records[id]?.reminder, future)
        try run("task.rollover", at: "2027-01-04", in: &events)
        XCTAssertNil(Projection(events: events).records[id]?.reminder)
    }

    func testCompletionIntervalWaitsForActualCompletion() throws {
        var events: [ChangeEvent] = []
        let initial = try run("task.add", nil, ["title": .string("理发"), "due": .date(date("2027-01-01")),
                                               "recurrence": .string("afterCompletion"), "repeatInterval": .number(30)],
                              at: "2027-01-01", in: &events)[0]
        try run("task.rollover", at: "2027-01-05", in: &events)
        let pending = Projection(events: events).query(TaskFilter())
        XCTAssertEqual(pending.map(\.id), [initial.id])
        XCTAssertEqual(pending[0].due, date("2027-01-05"))
        let result = try run("task.complete", initial.id, at: "2027-01-05 14:00", in: &events)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.last?.due, date("2027-02-04"))
        XCTAssertEqual(result.last?.originalDue, date("2027-02-04"))
    }

    func testFixedRepeatSkipsOldCopiesAndLateOfflineCompletionWins() throws {
        var mac: [ChangeEvent] = []
        let item = try run("task.add", nil, ["title": .string("学习"), "due": .date(date("2027-01-01")),
                                            "recurrence": .string("daily")], at: "2027-01-01", in: &mac)[0]
        var phone = mac
        try run("task.complete", item.id, at: "2027-01-01 20:00", actor: "Phone", in: &phone)
        try run("task.rollover", at: "2027-01-02", in: &mac)
        let before = Projection(events: mac)
        XCTAssertEqual(before.tasks.count, 1)
        XCTAssertTrue(before.trashRecords.isEmpty)
        XCTAssertTrue(before.query(TaskFilter(view: "completed")).isEmpty)
        let today = try XCTUnwrap(before.tasks.first)
        try run("task.update", today.id, ["title": .string("今天的学习")], at: "2027-01-02 09:00", in: &mac)
        var merged = EventIndex()
        try merged.merge(mac)
        try merged.merge(phone)
        try merged.merge(phone)
        let result = merged.projection
        XCTAssertEqual(result.records, Projection(events: phone + mac).records)
        XCTAssertEqual(result.query(TaskFilter(view: "completed")).map(\.completedAt), [date("2027-01-01 20:00")])
        XCTAssertEqual(result.query(TaskFilter()).map(\.title), ["今天的学习"])
        try run("task.rollover", at: "2027-01-10", in: &mac)
        XCTAssertEqual(Projection(events: mac).tasks.map(\.due), [date("2027-01-10")])
    }

    func testRecurringScopeAndFiniteSeries() throws {
        var events: [ChangeEvent] = []
        let task = try run("task.add", nil, ["title": .string("练习"), "due": .date(date("2027-01-01 09:00")),
                                            "recurrence": .string("custom"), "repeatInterval": .number(3),
                                            "repeatCount": .number(3)], at: "2027-01-01", in: &events)[0]
        try run("task.update", task.id, ["title": .string("本次专项"), "due": .date(date("2027-01-02 10:00")),
                                        "repeatScope": .string("this")], at: "2027-01-01", in: &events)
        let second = try run("task.complete", task.id, at: "2027-01-02", in: &events)[1]
        XCTAssertEqual(second.due, date("2027-01-04 09:00"))
        XCTAssertEqual(second.title, "练习")
        try run("task.update", second.id, ["title": .string("新的练习"), "repeatScope": .string("future")], at: "2027-01-03", in: &events)
        let third = try run("task.complete", second.id, at: "2027-01-04", in: &events)[1]
        XCTAssertEqual(third.title, "新的练习")
        XCTAssertEqual(try run("task.complete", third.id, at: "2027-01-07", in: &events).count, 1)
        XCTAssertEqual(Projection(events: events).records[task.id]?.title, "本次专项")
    }

    func testWeekendAndRepeatEndDate() throws {
        var events: [ChangeEvent] = []
        let rule: [String: Value] = ["title": .string("周末跑步"), "due": .date(date("2027-01-02")),
                                    "recurrence": .string("weekends"), "repeatUntil": .date(date("2027-01-03"))]
        let saturday = try run("task.add", nil, rule, at: "2027-01-01", in: &events)[0]
        let sunday = try run("task.complete", saturday.id, at: "2027-01-02", in: &events)[1]
        XCTAssertEqual(sunday.due, date("2027-01-03"))
        XCTAssertEqual(Recurrence.next(after: sunday.due!, rule: "weekends", calendar: calendar), date("2027-01-09"))
        try run("task.rollover", at: "2027-01-04", in: &events)
        XCTAssertTrue(Projection(events: events).query(TaskFilter()).isEmpty)
    }

    func testSearchChecklistAndKeepBothConflictingBodies() throws {
        var mac: [ChangeEvent] = []
        let item = try run("task.add", nil, ["title": .string("买菜"), "notes": .string("原文"),
                                            "checklist": .strings(["牛奶", "面包"]), "checkedItems": .strings(["0"])], at: "2027-01-01", in: &mac)[0]
        var phone = mac
        try run("task.update", item.id, ["notes": .string("Mac 版本"), "richNotes": .string("rtf1")], at: "2027-01-01", in: &mac)
        try run("task.update", item.id, ["notes": .string("手机版本"), "richNotes": .string("rtf2")], at: "2027-01-01", actor: "Phone", in: &phone)
        let p = Projection(events: phone + mac)
        XCTAssertEqual(p.query(TaskFilter(search: "牛奶")).count, 1)
        let current = try XCTUnwrap(p.records[item.id])
        XCTAssertEqual(current.notes, "手机版本")
        XCTAssertEqual(current.bodyConflicts.map(\.notes), ["Mac 版本"])
        XCTAssertEqual(current.bodyConflicts.first?.richNotes, "rtf1")
        var merged = mac + phone
        try run("task.update", item.id, ["notes": .string("第三次编辑")], at: "2027-01-02", in: &merged)
        XCTAssertEqual(Projection(events: merged).records[item.id]?.bodyConflicts.count, 1)
    }

    func testTrashExpiresAfterThirtyDays() throws {
        var events: [ChangeEvent] = []
        let task = try run("task.add", nil, ["title": .string("回收")], at: "2027-01-01", in: &events)[0]
        try run("task.trash", task.id, at: "2027-01-02", in: &events)
        XCTAssertEqual(try run("trash.list", at: "2027-01-31", in: &events).count, 1)
        XCTAssertTrue(try run("trash.list", at: "2027-02-01", in: &events).isEmpty)
        XCTAssertThrowsError(try run("task.restore", task.id, at: "2027-02-01", in: &events))
    }

    func testCombinedListReorderLeavesIndividualListsAlone() throws {
        var events: [ChangeEvent] = []
        let list = try run("list.add", nil, ["title": .string("个人")], at: "2027-01-01", in: &events)[0]
        let a = try run("task.add", nil, ["title": .string("A"), "rank": .number(0)], at: "2027-01-01", in: &events)[0]
        let b = try run("task.add", nil, ["title": .string("B"), "listID": .string(list.id), "rank": .number(42)], at: "2027-01-01", in: &events)[0]
        try run("task.move", b.id, ["viewID": .string("view:today"), "targetID": .string(a.id),
                                   "placement": .string("before"), "orderedIDs": .strings([a.id, b.id])], at: "2027-01-01", in: &events)
        let tasks = Projection(events: events).tasks
        XCTAssertEqual(TaskOrdering.sorted(tasks, by: "manual", viewID: "view:today").map(\.id), [b.id, a.id])
        XCTAssertEqual(TaskOrdering.sorted(tasks, by: "manual", viewID: "view:all").map(\.id), [a.id, b.id])
        XCTAssertEqual(TaskOrdering.sorted(tasks, by: "manual").map(\.id), [a.id, b.id])
    }
    func testBatchReschedulePreservesIntervalsAndUndatedBecomesAllDayInOneEvent() throws {
        var events: [ChangeEvent] = []
        let morning = try run("task.add", nil, ["title": .string("演练"), "due": .date(date("2027-01-01 09:00")),
                                                "end": .date(date("2027-01-01 10:30")), "allDay": .flag(false),
                                                "remindAtDue": .flag(true)], at: "2027-01-01", in: &events)[0]
        let afternoon = try run("task.add", nil, ["title": .string("复盘"), "allDay": .flag(false),
                                                  "due": .date(date("2027-01-02 17:00"))], at: "2027-01-01", in: &events)[0]
        let anytime = try run("task.add", nil, ["title": .string("散步")], at: "2027-01-01", in: &events)[0]
        let count = events.count
        let batch = try run("task.reschedule", nil, ["ids": .strings([morning.id, afternoon.id, anytime.id]),
                                                     "day": .date(date("2027-01-05 12:00"))], at: "2027-01-01", in: &events)
        XCTAssertEqual(events.count, count + 1)
        XCTAssertEqual(batch.map(\.due), [date("2027-01-05 09:00"), date("2027-01-05 17:00"), date("2027-01-05")])
        XCTAssertEqual(batch[0].originalDue, morning.due)
        XCTAssertEqual(batch[0].end, date("2027-01-05 10:30"))
        XCTAssertEqual(batch[0].reminder, batch[0].due)
        XCTAssertNil(batch[1].end)
        XCTAssertTrue(batch[2].allDay)
        XCTAssertEqual(batch[2].originalDue, batch[2].due)
        let undo = try History.undo(events.last!.id, events: events, requestID: "reschedule-undo", actor: "Mac")
        XCTAssertEqual(Projection(events: events + [undo]).records[morning.id]?.due, morning.due)
    }

    func testEditorReadBeforeCloudImportPreservesBodyWithInlineImage() throws {
        var events: [ChangeEvent] = []
        let record = try run("task.add", nil, ["title": .string("截图")], at: "2027-01-01", in: &events)[0]
        let remoteText = "![图片](lifeos-image://ABCD)"
        try run("task.update", record.id, ["notes": .string(remoteText)], at: "2027-01-01 11:00", actor: "Phone", in: &events)
        try run("task.update", record.id, ["notes": .string("本机内容"), "expectedBodyHead": .string(record.bodyRevision)],
                at: "2027-01-01 11:01", in: &events)
        let result = try XCTUnwrap(Projection(events: events).records[record.id])
        XCTAssertEqual(result.notes, "本机内容")
        XCTAssertEqual(result.bodyConflicts.map(\.notes), [remoteText])
        let copy = try run("task.duplicate", record.id, at: "2027-01-01", in: &events)[0]
        XCTAssertEqual(copy.notes, result.notes)
        XCTAssertTrue(copy.bodyConflicts.isEmpty)
    }

    func testIndependentOfflineEditsAndDelayedEventDeliveryReplayTheSameOnBothDevices() throws {
        var mac: [ChangeEvent] = []
        let record = try run("task.add", nil, ["title": .string("计划"), "notes": .string("第一版")], at: "2027-01-01", in: &mac)[0]
        var phone = mac
        try run("task.update", record.id, ["notes": .string("Mac 编辑")], at: "2027-01-01 12:00", in: &mac)
        try run("task.update", record.id, ["notes": .string("Mac 补充")], at: "2027-01-01 12:02", in: &mac)
        try run("task.update", record.id, ["due": .date(date("2027-01-03"))], at: "2027-01-01 12:01", actor: "Phone", in: &phone)
        try run("task.update", record.id, ["notes": .string("手机编辑")], at: "2027-01-01 12:10", actor: "Phone", in: &phone)
        var left = EventIndex(), right = EventIndex()
        try left.merge(mac)
        try right.merge(phone)
        for event in phone.reversed() { try left.merge([event]) }
        for event in mac.reversed() { try right.merge([event]) }
        let merged = try XCTUnwrap(left.projection.records[record.id])
        XCTAssertEqual(left.projection.records, right.projection.records)
        XCTAssertEqual(merged.due, date("2027-01-03"))
        XCTAssertEqual(Set(merged.bodyConflicts.map(\.notes) + [merged.notes]), ["Mac 补充", "手机编辑"])
        XCTAssertFalse(try left.merge(mac + phone))
    }

    func testOldCompletionArrivingAfterTodaysFinishedTaskNeverReopensIt() throws {
        var desktop: [ChangeEvent] = []
        let task = try run("task.add", nil, ["title": .string("背单词"), "recurrence": .string("daily"),
                                            "due": .date(date("2027-01-01"))], at: "2027-01-01", in: &desktop)[0]
        var phone = desktop
        try run("task.rollover", at: "2027-01-02", in: &desktop)
        let current = try XCTUnwrap(Projection(events: desktop).tasks.first)
        try run("task.complete", current.id, at: "2027-01-02 09:00", in: &desktop)
        // The late phone has a higher clock from unrelated operations.
        for _ in 0..<3 { try run("task.add", nil, ["title": .string("其他任务")], at: "2027-01-01", actor: "Phone", in: &phone) }
        try run("task.complete", task.id, at: "2027-01-01 22:00", actor: "Phone", in: &phone)
        let combined = Projection(events: desktop + phone)
        XCTAssertEqual(combined.records, Projection(events: phone + desktop).records)
        XCTAssertEqual(combined.query(TaskFilter(view: "completed")).map(\.completedAt), [date("2027-01-01 22:00"), date("2027-01-02 09:00")])
        XCTAssertEqual(combined.query(TaskFilter(search: "背单词")).map(\.due), [date("2027-01-03")])
    }

    func testArchivedOfflineEventsMergeInEveryDeliveryOrder() throws {
        var mac: [ChangeEvent] = []
        let first = try run("task.add", nil, ["title": .string("晨练"), "recurrence": .string("daily"),
                                             "due": .date(date("2027-01-01"))], at: "2027-01-01", in: &mac)[0]
        var phone = mac
        try run("task.complete", first.id, at: "2027-01-01 07:45", actor: "Phone", in: &phone)
        try run("task.rollover", at: "2027-01-02", in: &mac)
        let second = try XCTUnwrap(Projection(events: mac).tasks.first)
        try run("task.update", second.id, ["notes": .string("改至操场")], at: "2027-01-02 07:00", in: &mac)
        let data = try JSONEncoder().encode(mac + phone.dropFirst())
        let archived = try JSONDecoder().decode([ChangeEvent].self, from: data)
        let expected = Projection(events: archived)
        XCTAssertEqual(expected.tasks.count, 2)
        XCTAssertEqual(expected.records[first.id]?.completedAt, date("2027-01-01 07:45"))
        XCTAssertEqual(expected.query(TaskFilter()).map(\.notes), ["改至操场"])
        var deliveries = 0
        func deliver(_ pending: [ChangeEvent], into index: EventIndex) throws {
            if pending.isEmpty {
                XCTAssertEqual(index.projection.records, expected.records)
                XCTAssertEqual(index.projection.fieldRevisions, expected.fieldRevisions)
                deliveries += 1
                return
            }
            for offset in pending.indices {
                var rest = pending
                let item = rest.remove(at: offset)
                var next = index
                try next.merge([item, item])
                try deliver(rest, into: next)
            }
        }
        try deliver(archived, into: EventIndex())
        XCTAssertEqual(deliveries, 24)
    }

    func testDelayedWidgetCompletionMatchesOriginalDayOnlyAndCannotUndoDeletion() throws {
        var history: [ChangeEvent] = []
        let task = try run("task.add", nil, ["title": .string("早读"), "due": .date(date("2027-01-01")),
                                            "recurrence": .string("daily")], at: "2027-01-01", in: &history)[0]
        let recorded = date("2027-01-01 10:00")
        let action = PersonalWidgetFiles.Completion(requestID: UUID(), taskID: task.id, completedAt: recorded)
        try run("task.rollover", at: "2027-01-02", in: &history)
        let skipped = Projection(events: history)
        let replay = try Commands.prepare(action.command, projection: skipped, actor: "Phone", now: action.completedAt, calendar: calendar)
        let merged = Projection(events: history + [try XCTUnwrap(replay.event)])
        XCTAssertEqual(merged.query(TaskFilter(view: "completed")).map(\.completedAt), [recorded])
        XCTAssertEqual(merged.query(TaskFilter()).map(\.due), [date("2027-01-02")])
        XCTAssertThrowsError(try Commands.prepare(action.command, projection: skipped, actor: "Phone",
                                                   now: date("2027-01-02"), calendar: calendar))
        try run("task.trash", task.id, at: "2027-01-02", in: &history)
        XCTAssertThrowsError(try Commands.prepare(action.command, projection: Projection(events: history),
                                                   actor: "Phone", now: action.completedAt, calendar: calendar))
    }
}
