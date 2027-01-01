import Foundation

/// A bounded, replaceable hint. The full event history still travels through SwiftData.
struct RecentWindow: Codable {
    static let byteLimit = 192 * 1024
    static let countLimit = 48
    static let previewByteLimit = 24 * 1024
    static let previewCountLimit = 4
    private(set) var events: [ChangeEvent] = []
    private(set) var previews: [String: Data] = [:]

    private enum CodingKeys: CodingKey { case events, previews }
    private init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        events = try values.decode([ChangeEvent].self, forKey: .events)
        // A missing or malformed optional image map never invalidates task edits.
        previews = (try? values.decode([String: Data].self, forKey: .previews)) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(events, forKey: .events)
        if !previews.isEmpty { try values.encode(previews, forKey: .previews) }
    }

    static func read(_ data: Data, now: Date) throws -> [ChangeEvent] {
        try decode(data, now: now).events
    }

    static func decode(_ data: Data, now: Date) throws -> RecentWindow {
        guard data.count <= byteLimit else { throw invalid }
        var window = try JSONDecoder().decode(Self.self, from: data)
        guard window.events.count <= countLimit else { throw invalid }
        window.events = try window.events.filter { event in
            try validate(event)
            return recent(event, now)
        }
        window.previews = window.referencedPreviews(window.previews)
        return window
    }

    private static let marker = try! NSRegularExpression(pattern: #"!\[图片\]\(lifeos-image://([0-9A-F-]{36})\)"#)

    private func referencedPreviews(_ candidates: [String: Data]) -> [String: Data] {
        guard !candidates.isEmpty else { return [:] }
        var selected = [String: Data]()
        for event in events.reversed() {
            for change in event.changes {
                guard let notes = change.fields["notes"]?.string, notes.contains("lifeos-image://") else { continue }
                for match in Self.marker.matches(in: notes, range: NSRange(notes.startIndex..., in: notes)) {
                    let key = (notes as NSString).substring(with: match.range(at: 1))
                    guard let bytes = candidates[key], !bytes.isEmpty, bytes.count <= Self.previewByteLimit,
                          UUID(uuidString: key)?.uuidString == key else { continue }
                    selected[key] = bytes
                    if selected.count == Self.previewCountLimit { return selected }
                }
            }
        }
        return selected
    }

    static func validate(_ event: ChangeEvent) throws {
        guard event.schema == 1, event.clock > 0, event.clock < Int.max - 1,
              !event.id.isEmpty, !event.actor.isEmpty, !event.changes.isEmpty,
              event.changes.allSatisfy({ !$0.entity.isEmpty && !$0.kind.isEmpty }) else { throw invalid }
    }

    static func recent(_ e: ChangeEvent, _ now: Date) -> Bool {
        (-600...120).contains(e.createdAt.timeIntervalSince(now))
    }

    static func encode(remote: [ChangeEvent], local: [ChangeEvent], now: Date, previews: [String: Data] = [:]) throws -> Data {
        var seen = [String: ChangeEvent]()
        var window = Self()
        let encoder = JSONEncoder()
        var size = 32
        // Preserve the newest updates even when a large attachment description won't fit.
        for e in (local.reversed() + remote.reversed()) where recent(e, now) {
            try validate(e)
            if let previous = seen[e.id] {
                guard previous == e else { throw invalid }
                continue
            }
            let bytes = try encoder.encode(e).count + 1
            guard size + bytes <= byteLimit else { continue }
            size += bytes
            window.events.append(e)
            seen[e.id] = e
            if seen.count == countLimit { break }
        }
        window.events.reverse()
        // Budget against the final JSON, including base64 expansion and escaping.
        // If necessary discard only the optional previews, never an event.
        window.previews = window.referencedPreviews(previews)
        if !window.previews.isEmpty {
            if let combined = try? encoder.encode(window), combined.count <= byteLimit { return combined }
            window.previews.removeAll()
        }
        return try encoder.encode(window)
    }

    private static var invalid: CommandError { CommandError("recent_invalid", "近期同步记录无效。") }
}

/// Keep early arrivals separate. They must never be inserted into the local mirrored store:
/// doing that would export them under a second CloudKit object ID.
struct LiveEventIndex {
    private(set) var committed = EventIndex()
    private(set) var pending: [String: ChangeEvent] = [:]
    private var overlay: EventIndex?
    var visible: EventIndex { overlay ?? committed }

    @discardableResult mutating func accept(_ events: [ChangeEvent]) throws -> Bool {
        var next = pending
        for e in events {
            try RecentWindow.validate(e)
            if let disk = committed.event(e.id) {
                guard disk == e else { throw CommandError("event_collision", "同一操作 ID 的内容不一致。") }
                continue
            }
            if let old = next[e.id], old != e {
                throw CommandError("event_collision", "近期记录中存在重复的操作 ID。")
            }
            next[e.id] = e
        }
        guard next.count != pending.count else { return false }
        // Back pressure while the system mirror is offline. Never evict a visible event.
        guard next.count <= 512 else { throw CommandError("recent_full", "等待系统同步。") }
        pending = next
        try project()
        return true
    }

    @discardableResult mutating func commit(_ events: [ChangeEvent], replacing: Bool = false) throws -> Bool {
        if replacing {
            var replacement = EventIndex()
            try replacement.merge(events)
            committed = replacement
            clearPending()
            return true
        }
        guard try committed.merge(events) else { return false }
        // Even on a collision the immutable disk history is authoritative.
        for e in events { pending.removeValue(forKey: e.id) }
        try project()
        return true
    }

    mutating func clearPending() {
        overlay = nil
        pending.removeAll()
    }

    private mutating func project() throws {
        guard !pending.isEmpty else { overlay = nil; return }
        var index = committed
        // A patch can precede its creation in a bounded window. Do not materialize a
        // partial task or list until a creation event supplies its base fields.
        var known = Set<String>()
        var accepted: [ChangeEvent] = []
        for e in pending.values.sorted(by: Projection.precedes) {
            let bases = Set(e.changes.filter {
                $0.fields["createdAt"]?.date != nil || $0.kind == "view" ||
                    ($0.entity == "list:" + e.id && $0.kind == "list" && $0.fields["title"]?.string != nil)
            }.map(\.entity))
            guard e.changes.allSatisfy({ change in
                known.contains(change.entity) || bases.contains(change.entity) ||
                    committed.projection.records[change.entity] != nil
            }) else { continue }
            known.formUnion(bases)
            accepted.append(e)
        }
        try index.merge(accepted)
        overlay = index
    }
}
