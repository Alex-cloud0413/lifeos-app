import XCTest
@testable import DaylineCore

final class ActionHistoryTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }
    private func date(_ day: Int) -> Date {
        calendar.date(from: .init(year: 2027, month: 1, day: day))!
    }
    private func run(_ command: String, day: Int, fields: [String: Value] = [:], actor: String = "Mac",
                     in events: inout [ChangeEvent]) throws {
        let projection = Projection(events: events)
        let id = command == "task.add" ? nil : projection.query(TaskFilter()).first?.id
        let result = try Commands.prepare(AgentRequest(command: command, id: id, fields: fields),
                                          projection: projection, actor: actor, now: date(day), calendar: calendar)
        if let event = result.event { events.append(event) }
    }

    private func daily(count: Int? = nil) throws -> [ChangeEvent] {
        var events: [ChangeEvent] = []
        var fields: [String: Value] = ["title": .string("学习"), "recurrence": .string("daily"),
                                        "notes": .string("练习![图片](lifeos-image://ABCD)"),
                                        "due": .date(date(1))]
        if let count { fields["repeatCount"] = .number(count) }
        try run("task.add", day: 1, fields: fields, in: &events)
        return events
    }

    func testA02SevenPlansFourChecksAndLateOfflineCompletionWithoutBacklog() throws {
        var mac = try daily()
        for day in 1...4 { try run("task.complete", day: day, in: &mac) }
        var phone = mac
        try run("task.rollover", day: 8, in: &mac)
        let p = Projection(events: mac)
        let before = p.actionHistory(from: date(1), until: date(8))
        XCTAssertEqual(before.plannedCount, 7)
        XCTAssertEqual(before.checkedCount, 4)
        XCTAssertEqual(before.uncheckedCount, 3)
        XCTAssertEqual(before.entries.filter(\.skipped).count, 3)
        XCTAssertEqual(before.completionRate, 4.0 / 7.0)
        XCTAssertEqual(before.entries.first?.notes, "练习")
        XCTAssertEqual(p.query(TaskFilter()).map(\.due), [date(8)])

        // Phone completed the sixth occurrence offline while Mac skipped
        // straight from day five to day eight without intermediate launches.
        try run("task.rollover", day: 6, actor: "Phone", in: &phone)
        try run("task.complete", day: 6, actor: "Phone", in: &phone)
        let archive = try JSONEncoder().encode(mac + phone + phone)
        var merged = try JSONDecoder().decode([ChangeEvent].self, from: archive)
        try run("task.rollover", day: 8, in: &merged)
        let current = Projection(events: merged)
        let after = current.actionHistory(from: date(1), until: date(8))
        XCTAssertEqual(after.entries.compactMap(\.originalDue), (1...7).map(date))
        XCTAssertEqual(after.checkedCount, 5)
        XCTAssertEqual(after.uncheckedCount, 2)
        XCTAssertEqual(after.completedCount, 5)
        XCTAssertEqual(after.completionRate, 5.0 / 7.0)
        XCTAssertEqual(current.query(TaskFilter()).map(\.due), [date(8)])
        XCTAssertEqual(after, Projection(events: merged.reversed()).actionHistory(from: date(1), until: date(8)))
    }

    func testA02FiniteSeriesAndLegacyGap() throws {
        var events = try daily(count: 4)
        try run("task.rollover", day: 12, in: &events)
        let all = Projection(events: events)
        XCTAssertTrue(all.tasks.isEmpty)
        XCTAssertEqual(all.actionHistory(from: date(1), until: date(13)).plannedCount, 4)
        var old = try daily()
        old[0].changes[0].fields["reviewTracking"] = nil
        try run("task.rollover", day: 8, in: &old)
        let partial = Projection(events: old).actionHistory(from: date(1), until: date(8))
        XCTAssertEqual(partial.plannedCount, 1)
        XCTAssertNil(partial.completionRate)
        XCTAssertFalse(partial.hasCompleteCoverage)
        try run("task.rollover", day: 11, in: &old)
        let tracked = Projection(events: old).actionHistory(from: date(8), until: date(11))
        XCTAssertTrue(tracked.hasCompleteCoverage)
        XCTAssertEqual(tracked.uncheckedCount, 3)
    }

    func testA02CarriedTaskCountsOnceAndCompletionsUseTheirActualDay() throws {
        var events: [ChangeEvent] = []
        try run("task.add", day: 1, fields: ["title": .string("普通"), "due": .date(date(1))], in: &events)
        for day in 2...5 { try run("task.rollover", day: day, in: &events) }
        try run("task.complete", day: 5, in: &events)
        let p = Projection(events: events)
        XCTAssertEqual(p.actionHistory(from: date(1), until: date(8)).plannedCount, 1)
        XCTAssertEqual(p.actionHistory(from: date(1), until: date(5)).completedCount, 0)
        let late = p.actionHistory(from: date(5), until: date(6))
        XCTAssertEqual(late.completedCount, 1)
        XCTAssertEqual(late.plannedCount, 0)
        XCTAssertNil(late.completionRate)
    }

    func testUnequalOfflineSkipWindowsMergeAndOldEndDoesNotPoisonFutureRates() throws {
        var mac = try daily()
        var phone = mac
        try run("task.rollover", day: 8, in: &mac)
        try run("task.rollover", day: 3, actor: "Phone", in: &phone)
        let partial = Projection(events: mac + phone)
        XCTAssertEqual(partial.actionHistory(from: date(1), until: date(8)).uncheckedCount, 7)
        XCTAssertEqual(partial.actionHistory(from: date(4), until: date(7)).plannedCount, 3)

        var legacy = try daily(count: 4)
        try run("task.rollover", day: 5, in: &legacy)
        legacy[1].changes[0].fields["reviewSlots"] = nil
        let upgraded = Projection(events: legacy)
        XCTAssertFalse(upgraded.actionHistory(from: date(2), until: date(5)).hasCompleteCoverage)
        XCTAssertTrue(upgraded.actionHistory(from: date(5), until: date(9)).hasCompleteCoverage)
    }
}
