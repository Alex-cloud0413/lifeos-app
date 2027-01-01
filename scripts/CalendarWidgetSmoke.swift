import Foundation

/// Runs against a fresh in-memory projection and disposable widget containers.
@main struct CalendarWidgetSmoke {
    static func main() throws {
        var test = CalendarWidgetSmoke()
        try test.schedule()
        try test.widget()
    }

    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }()

    private var projection = Projection()

    private func day(_ month: Int, _ day: Int, _ year: Int = 2027, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @discardableResult
    private mutating func run(_ command: String, _ fields: [String: Value] = [:], _ task: Record? = nil,
                              on date: Date? = nil) throws -> Record {
        let command = AgentRequest(command: command, id: task?.id, fields: fields)
        let result = try Commands.prepare(command, projection: projection, actor: "calendar-smoke",
                                          now: date ?? day(1, 1), calendar: calendar)
        if let event = result.event { projection.apply(event) }
        return result.response.records.first!
    }

    private mutating func change(_ task: Record, _ placement: CalendarPlacement) throws -> Record {
        try run("task.update", placement.patch(for: task, in: calendar)!, task)
    }

    private mutating func schedule() throws {
        let inbox = try run("task.add", ["title": .string("待安排")])
        let scheduled = try change(inbox, .time(day(1, 1), minute: 600))
        precondition(scheduled.due == day(1, 1, 2027, 10) && scheduled.end == day(1, 1, 2027, 11))
        let resized = try change(scheduled, .resize(day(1, 1), start: 585, end: 720))
        precondition(resized.due == day(1, 1, 2027, 9, 45) && resized.end == day(1, 1, 2027, 12))
        let bounded = try change(resized, .time(day(1, 4), minute: 1435))
        precondition(bounded.end == day(1, 4, 2027, 23, 59))
        let allDay = try change(bounded, .allDay(day(1, 5)))
        precondition(allDay.allDay && allDay.end == nil && allDay.due == day(1, 5))
        let done = try run("task.complete", [:], allDay, on: day(1, 5))
        precondition(CalendarPlacement.undated.patch(for: done, in: calendar) == nil)
        let annual = PersonalCalendarTotals(tasks: projection.tasks, year: 2027, calendar: calendar)
        precondition(annual.scheduled.count == 1 && annual.scheduled[day(1, 1)]?.count == 1)
        precondition(annual.finished.count == 1 && annual.finished[day(1, 5)]?.count == 1)
        let recurring = try run("task.add", ["title": .string("重复任务"), "remindAtDue": .flag(true),
                                              "recurrence": .string("daily"), "due": .date(day(1, 1))])
        let removed = try change(recurring, .undated)
        precondition(removed.due == nil && removed.reminder == nil && removed.recurrence == "none")
        let old = try run("task.add", ["title": .string("跨年"), "due": .date(day(12, 31, 2026))])
        let january = try run("task.complete", [:], old, on: day(1, 1))
        let cross = PersonalCalendarTotals(tasks: [january], year: 2027, calendar: calendar)
        precondition(cross.scheduled.isEmpty && cross.finished[day(1, 1)]?.count == 1)
        precondition(PersonalDayLabel(day(2, 5), in: calendar).holiday == "除夕")
        precondition(PersonalDayLabel(day(2, 6), in: calendar).holiday == "春节")
        precondition(PersonalDayLabel(day(1, 31), in: calendar).adjustment == "班")
        precondition(PersonalDayLabel(day(1, 1), in: calendar).adjustment == "休")
        print("PASS  排期、调整起止时间、午夜边界、移出排期、跨年和顺延去重、农历与休班")
    }

    private mutating func widget() throws {
        projection = Projection()
        let one = day(1, 1), two = day(1, 2)
        let list = try run("list.add", ["title": .string("工作")])
        let parent = try run("task.add", ["title": .string("父任务"), "due": .date(one), "notes": .string("never-publish")])
        let child = try run("task.add", ["title": .string("子任务"), "due": .date(two), "parentID": .string(parent.id)])
        let normal = try run("task.add", ["title": .string("清单任务"), "listID": .string(list.id)])
        let data = PersonalWidgetSnapshot(projection)

        // A Preview build cannot open a shared application group, even if one exists.
        precondition((try? PersonalWidgetFiles.shared()) == nil)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let files = try PersonalWidgetFiles.atGroup(temp, environment: "Development")
        let production = try PersonalWidgetFiles.atGroup(temp, environment: "Production")
        let saved = try files.save(data)
        let duplicate = try files.save(data)
        let snapshot = try files.snapshot()
        let encoded = try JSONEncoder().encode(snapshot)
        precondition(!String(decoding: encoded, as: UTF8.self).contains("never-publish"))
        precondition(saved && !duplicate && snapshot == data && snapshot.lists.map(\.title) == ["今天", "收集箱", "工作"])
        precondition(snapshot.visible(in: "today", at: one, pending: [], calendar: calendar).map(\.id) == [parent.id])
        precondition(snapshot.visible(in: list.id, at: two, pending: [], calendar: calendar).map(\.id) == [normal.id])
        precondition(snapshot.visible(in: "today", at: two, pending: [], calendar: calendar).count == 2)
        let completion = PersonalWidgetFiles.Completion(requestID: UUID(), taskID: parent.id, completedAt: one)
        try files.enqueue(completion)
        let pending = try files.pending()
        precondition(pending.count == 1 && pending.first?.taskID == parent.id)
        precondition(snapshot.visible(in: "today", at: two, pending: Set(pending.map(\.taskID)), calendar: calendar).isEmpty)
        let queued = try Commands.prepare(pending.first!.command, projection: projection, actor: "widget",
                                          now: pending.first!.completedAt, calendar: calendar)
        projection.apply(queued.event!)
        let replay = try Commands.prepare(completion.command, projection: projection, actor: "widget", now: two, calendar: calendar)
        precondition(replay.event == nil && projection.records[parent.id]?.completedAt == one && projection.records[child.id]?.completedAt == one)
        let productionPending = try production.pending()
        precondition(files.root != production.root && (try? production.snapshot()) == nil && productionPending.isEmpty)
        try files.acknowledge(completion)
        let leftover = try files.pending()
        precondition(leftover.isEmpty)
        print("PASS  小组件按清单显示、隐私字段、勾选队列、父子完成时间、幂等重放、三套环境隔离")
    }
}
