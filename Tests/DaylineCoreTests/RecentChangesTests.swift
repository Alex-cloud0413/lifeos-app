import XCTest
@testable import DaylineCore

final class RecentChangesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 820000001)
    private func event(_ n: Int, title: String? = nil) -> ChangeEvent {
        var patch: [String: Value] = ["title": .string(title ?? "任务 \(n)")]
        if n == 1 { patch["createdAt"] = .date(now) }
        return ChangeEvent(id: "id-\(n)", actor: "author", clock: n, createdAt: now,
                           changes: [Change(entity: "task:one", fields: patch)])
    }

    func testOverlayDoesNotEchoOrDisappearOnReload() throws {
        var index = LiveEventIndex()
        XCTAssertTrue(try index.accept([event(2)]))
        XCTAssertNil(index.visible.projection.records["task:one"])
        try index.accept([event(1)])
        XCTAssertTrue(index.committed.events.isEmpty)
        XCTAssertEqual(index.visible.projection.records["task:one"]?.title, "任务 2")
        XCTAssertFalse(try index.accept([event(2), event(1)]))
        XCTAssertFalse(try index.commit([]))
        try index.commit([event(3)])
        try index.commit([event(1)])
        XCTAssertEqual(index.pending.count, 1)
        try index.commit([event(2)])
        XCTAssertTrue(index.pending.isEmpty)
        XCTAssertEqual(index.visible.events, [event(1), event(2), event(3)])
        XCTAssertEqual(index.visible.projection.records["task:one"]?.title, "任务 3")
    }

    func testDiskWinsAndResetClearsPending() throws {
        var index = LiveEventIndex()
        try index.accept([event(1)])
        XCTAssertThrowsError(try index.accept([event(2), event(1, title: "冲突")]))
        XCTAssertEqual(index.pending.count, 1)
        try index.commit([event(1, title: "磁盘")])
        XCTAssertEqual(index.visible.projection.records["task:one"]?.title, "磁盘")
        try index.accept([event(2)])
        try index.commit([], replacing: true)
        XCTAssertTrue(index.visible.events.isEmpty)
        XCTAssertTrue(index.pending.isEmpty)
    }

    func testListCreationAndOfflineCacheRestoration() throws {
        let list = ChangeEvent(id: "list1", actor: "author", clock: 1, createdAt: now,
            changes: [Change(entity: "list:list1", kind: "list", fields: ["title": .string("日程")])])
        var live = LiveEventIndex()
        try live.accept([list, event(1), event(2)])
        let gap = try JSONEncoder().encode(Array(live.pending.values))
        var restarted = LiveEventIndex()
        try restarted.commit([event(1)])
        try restarted.accept(JSONDecoder().decode([ChangeEvent].self, from: gap))
        XCTAssertEqual(restarted.visible.projection.lists.first?.title, "日程")
        XCTAssertEqual(restarted.visible.projection.tasks.first?.title, "任务 2")
        XCTAssertEqual(restarted.pending.count, 2)
        try restarted.commit([list, event(2)])
        XCTAssertEqual(restarted.visible.events, live.visible.events)
        XCTAssertTrue(restarted.pending.isEmpty)
    }

    func testWindowBoundsAndConflict() throws {
        let history = (1...100).map { event($0) }
        let large = event(101, title: String(repeating: "a", count: RecentWindow.byteLimit))
        let data = try RecentWindow.encode(remote: history, local: [event(100), large, event(102)], now: now)
        let batch = try RecentWindow.read(data, now: now)
        XCTAssertEqual(batch.count, RecentWindow.countLimit)
        XCTAssertEqual(batch.last?.id, "id-102")
        XCTAssertEqual(Set(batch.map(\.id)).count, batch.count)
        XCTAssertTrue(try RecentWindow.read(data, now: now.addingTimeInterval(601)).isEmpty)
        XCTAssertThrowsError(try RecentWindow.encode(remote: [event(1)], local: [event(1, title: "冲突")], now: now))
        XCTAssertThrowsError(try RecentWindow.read(Data(count: RecentWindow.byteLimit + 1), now: now))
    }

    private func picture(_ n: Int, _ ids: [String]) -> ChangeEvent {
        var edit = event(n)
        edit.changes[0].fields["notes"] = .string("正文📷\n" + ids.map { "![图片](lifeos-image://\($0))" }.joined(separator: "\n"))
        return edit
    }

    func testPictureWindowCompatibilityAndExpiration() throws {
        struct Legacy: Codable { let events: [ChangeEvent] }
        let key = UUID().uuidString, preview = Data([1, 2, 3])
        let changes = [picture(1, [key])]
        let old = try JSONEncoder().encode(Legacy(events: changes))
        let plain = try RecentWindow.encode(remote: [], local: changes, now: now)
        XCTAssertEqual(old.count, plain.count)
        XCTAssertTrue(try RecentWindow.decode(old, now: now).previews.isEmpty)
        let shared = try RecentWindow.encode(remote: [], local: changes, now: now, previews: [key: preview])
        XCTAssertEqual(try RecentWindow.read(shared, now: now), changes)
        XCTAssertEqual(try JSONDecoder().decode(Legacy.self, from: shared).events, changes)
        XCTAssertEqual(try RecentWindow.decode(shared, now: now).previews, [key: preview])
        let expired = try RecentWindow.decode(shared, now: now.addingTimeInterval(601))
        XCTAssertTrue(expired.events.isEmpty && expired.previews.isEmpty)
    }

    func testPreviewReferencesAndSizeCheckedInBothDirections() throws {
        let valid = UUID().uuidString, large = UUID().uuidString, empty = UUID().uuidString
        let lower = "abcdefab-0000-0000-0000-000000000001", malformed = String(repeating: "A", count: 36)
        let titleOnly = UUID().uuidString, rawLink = UUID().uuidString, stale = UUID().uuidString
        var current = picture(1, [lower, malformed, valid, empty, large])
        current.changes[0].fields["title"] = .string("![图片](lifeos-image://\(titleOnly))")
        current.changes.append(Change(entity: "task:two", fields: ["notes": .string("lifeos-image://\(rawLink)")]))
        var old = picture(2, [stale])
        old.createdAt = now.addingTimeInterval(-601)
        let blob = Data(repeating: 3, count: 24 * 1024)
        let candidates = [valid: blob, empty: Data(), large: blob + Data([9]), malformed: Data([1]),
                          lower: Data([2]), titleOnly: Data([3]), rawLink: Data([4]), stale: Data([5])]
        let encoded = try RecentWindow.encode(remote: [old], local: [current], now: now, previews: candidates)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(payload["previews"] as? [String: String], [valid: blob.base64EncodedString()])

        struct Raw: Encodable { let events: [ChangeEvent]; let previews: [String: Data] }
        let unfiltered = try JSONEncoder().encode(Raw(events: [old, current], previews: candidates))
        let recovered = try RecentWindow.decode(unfiltered, now: now)
        XCTAssertEqual(recovered.events, [current])
        XCTAssertEqual(recovered.previews, [valid: blob])
    }

    func testMalformedPreviewsNeverInvalidateEvents() throws {
        let key = UUID().uuidString
        let changes = [picture(1, [key])]
        let plain = try RecentWindow.encode(remote: [], local: changes, now: now)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        XCTAssertNil(payload["previews"])
        for malformed: Any in [NSNull(), true, [key: "bad%base64"], [key: 3], [1, 2]] {
            payload["previews"] = malformed
            let decoded = try RecentWindow.decode(JSONSerialization.data(withJSONObject: payload), now: now)
            XCTAssertEqual(decoded.events, changes)
            XCTAssertTrue(decoded.previews.isEmpty)
        }
    }

    func testPreviewsRespectCountAndNeverDisplaceEvents() throws {
        let keys = (1...6).map { _ in UUID().uuidString }
        let candidates = Dictionary(uniqueKeysWithValues: keys.map { ($0, Data(repeating: 0, count: 24 * 1024)) })
        let edits = keys.enumerated().map { picture($0.offset + 1, [$0.element]) }
        let data = try RecentWindow.encode(remote: [], local: edits, now: now, previews: candidates)
        let window = try RecentWindow.decode(data, now: now)
        XCTAssertEqual(Set(window.previews.keys), Set(keys.suffix(4)))
        XCTAssertEqual(window.events, edits)
        let big = event(7, title: String(repeating: "a", count: 178 * 1024))
        let full = try RecentWindow.encode(remote: edits, local: [big], now: now, previews: candidates)
        XCTAssertLessThanOrEqual(full.count, 192 * 1024)
        let restored = try RecentWindow.decode(full, now: now)
        XCTAssertTrue(restored.previews.isEmpty)
        XCTAssertEqual(restored.events, edits + [big])
    }
}
