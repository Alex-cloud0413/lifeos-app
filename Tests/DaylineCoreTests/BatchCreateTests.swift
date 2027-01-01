import XCTest
@testable import DaylineCore

final class BatchCreateTests: XCTestCase {
    private func prepare(_ items: [String], in p: Projection = Projection()) throws -> PreparedCommand {
        let request = AgentRequest(command: "task.createBatch", requestID: "batch", fields: ["items": .strings(items)])
        return try Commands.prepare(request, projection: p, actor: "agent:Mac")
    }

    func testBatchCreatesOneUndoableEventAndRetriesWithoutDuplicateRecords() throws {
        let rows = [#"{"title":"周一","notes":"完成第一课"}"#,
                    #"{"title":"听录音","parentID":"task:batch/0"}"#,
                    #"{"title":"周二","checklist":["复习","测验"]}"#]
        let first = try prepare(rows)
        let event = try XCTUnwrap(first.event)
        XCTAssertEqual(event.id, "batch")
        XCTAssertEqual(event.changes.count, 3)
        XCTAssertEqual(first.response.records.map(\.title), ["周一", "听录音", "周二"])
        let p = Projection(events: [event])
        XCTAssertEqual(p.query(TaskFilter()).count, 3)
        XCTAssertEqual(p.children(of: "task:batch/0").map(\.title), ["听录音"])
        let retry = try prepare(rows, in: p)
        XCTAssertNil(retry.event)
        XCTAssertEqual(retry.response.records, first.response.records)
        let removal = try History.undo("batch", events: [event], requestID: "undo", actor: "Mac")
        XCTAssertTrue(Projection(events: [event, removal]).query(TaskFilter()).isEmpty)
        let conflictingID = AgentRequest(command: "task.add", requestID: "batch/1", fields: ["title": .string("重复 ID")])
        XCTAssertThrowsError(try Commands.prepare(conflictingID, projection: p, actor: "agent:Mac"))
    }

    func testOneInvalidItemRejectsWholeBatchBeforeStorage() throws {
        let item = #"{"title":"一次有效的添加"}"#
        for rows in [[], [item, "{}"], [item, "invalid"], [item, #"{"title":"日期","due":"明天"}"#],
                     Array(repeating: item, count: 301), [String(repeating: "x", count: 800_001)]] {
            XCTAssertThrowsError(try prepare(rows))
        }
    }
}
