import CloudKit
import CryptoKit
import Foundation

/// Foreground access to a single small record, independent of the system mirror's
/// import/export schedule. Only the mirror is responsible for complete history.
@MainActor final class RecentCloudSync {
    static let subscriptionID = "LifeOSRecentWindow-v1"
    private static let type = "LifeOSRecent"
    private let container = CKContainer(identifier: AppConfiguration.cloudContainer)
    private var database: CKDatabase { container.privateCloudDatabase }
    private let probe: UUID?
    private let images: InlineImages?
    private let recordID: CKRecord.ID
    private let onReceive: ([ChangeEvent]) throws -> Void
    var onAccount: ((String) -> Void)?
    private var owner: String?
    private var outgoing: [ChangeEvent] = []
    private var cached: CKRecord?
    private var active = false
    private var stopped = false
    private var busy = false
    private var requested = false
    private var delayUntil = Date.distantPast
    private var quickUntil = Date.distantPast
    private var failures = 0
    private var wake: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var subscription: Task<Void, Never>?
    private(set) var diagnostic = "idle"
    var hasPendingWrites: Bool { !outgoing.isEmpty }

    init(probe: UUID? = nil, images: InlineImages? = nil, onReceive: @escaping ([ChangeEvent]) throws -> Void) {
        self.probe = probe
        self.images = images
        self.onReceive = onReceive
        recordID = CKRecord.ID(recordName: probe.map { "lifeos-check-" + $0.uuidString } ?? "lifeos-recent-v1")
    }

    func setActive(_ value: Bool) {
        guard !stopped else { return }
        active = value
        if value { prompt() }
        else if outgoing.isEmpty { wake?.cancel(); wake = nil }
    }

    /// A foreground transition, a push notification or an explicit status check.
    func prompt() {
        guard !stopped else { return }
        quickUntil = Date().addingTimeInterval(32)
        requested = true
        schedule(after: 0)
    }

    func send(_ event: ChangeEvent) {
        guard !stopped, (try? RecentWindow.validate(event)) != nil, RecentWindow.recent(event, Date()),
              let bytes = try? JSONEncoder().encode(event), bytes.count < RecentWindow.byteLimit - 32 else { return }
        outgoing.append(event)
        if outgoing.count > RecentWindow.countLimit { outgoing.removeFirst() }
        quickUntil = Date().addingTimeInterval(32)
        // Coalesce text edits and an immediately following completion into one save.
        if !busy && outgoing.count == 1 { schedule(after: 0.18) }
    }

    func stop() {
        stopped = true
        wake?.cancel()
        operation?.cancel()
        subscription?.cancel()
        outgoing.removeAll()
        cached = nil
    }

    private func schedule(after interval: TimeInterval) {
        guard !busy, !stopped else { return }
        wake?.cancel()
        let delay = max(interval, delayUntil.timeIntervalSinceNow, 0)
        wake = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(min(delay, 3600))) }
            guard !Task.isCancelled, let self, !self.stopped else { return }
            if self.delayUntil > Date() { self.schedule(after: 0); return }
            self.busy = true
            self.operation = Task { await self.exchange() }
        }
    }

    private func exchange() async {
        requested = false
        defer {
            busy = false
            operation = nil
            if requested || !outgoing.isEmpty { schedule(after: 0.15) }
            else if active {
                // Short burst for an interactive session. A quiet open window backs
                // off and relies primarily on notifications and the normal mirror.
                let remaining = quickUntil.timeIntervalSinceNow
                schedule(after: remaining > 0 ? 2.2 : (remaining > -70 ? 10 : 60))
            }
        }
        do {
            if owner == nil {
                let id = try await container.userRecordID().recordName
                try Task.checkCancellation()
                let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
                owner = key
                onAccount?(key)
            }
            let now = Date()
            outgoing.removeAll { !RecentWindow.recent($0, now) }
            if outgoing.isEmpty || cached == nil {
                do {
                    // When the cached window contains more than a few small events,
                    // first ask only for its change tag to avoid repeatedly fetching bodies.
                    if let cached, let bytes = cached["events"] as? Data, bytes.count > 8192 {
                        let results = try await database.records(for: [recordID], desiredKeys: [])
                        let metadata = try results[recordID]?.get()
                        if metadata?.recordChangeTag == cached.recordChangeTag && outgoing.isEmpty {
                            try Task.checkCancellation()
                            success()
                            return
                        }
                    }
                    let record = try await database.record(for: recordID)
                    try Task.checkCancellation()
                    try consume(record)
                } catch let e as CKError where e.code == .unknownItem {
                    cached = nil
                }
            }
            try Task.checkCancellation()
            if !outgoing.isEmpty { try await upload() }
            try Task.checkCancellation()
            success()
        } catch {
            guard !stopped else { return }
            failures = min(6, failures + 1)
            let cloud = error as? CKError
            diagnostic = "retry-\((error as NSError).code)"
            delayUntil = Date().addingTimeInterval(max(cloud?.retryAfterSeconds ?? 0, Double(1 << failures)))
            cached = nil
        }
    }

    private func success() {
        diagnostic = "ok"
        failures = 0
        if probe == nil, subscription == nil {
            subscription = Task { [weak self] in await self?.subscribe() }
        }
    }

    private func read(_ record: CKRecord) throws -> RecentWindow {
        guard record.recordType == Self.type, let bytes = record["events"] as? Data else {
            throw CommandError("recent_format", "无法读取近期同步记录。")
        }
        return try RecentWindow.decode(bytes, now: Date())
    }

    private func consume(_ record: CKRecord) throws {
        if let tag = record.recordChangeTag, cached?.recordChangeTag == tag { return }
        let incoming = try read(record)
        try onReceive(incoming.events)
        images?.receivePreviews(incoming.previews)
        cached = record
        if !incoming.events.isEmpty { quickUntil = Date().addingTimeInterval(32) }
    }

    private func upload() async throws {
        let batch = outgoing
        let ids = Set(batch.map(\.id))
        for attempt in 0...2 {
            try Task.checkCancellation()
            let remote = try cached.map(read)?.events ?? []
            let previews = images?.previewsForDelivery(batch, previous: remote) ?? [:]
            let bytes = try RecentWindow.encode(remote: remote, local: batch, now: Date(), previews: previews)
            let record = cached ?? CKRecord(recordType: Self.type, recordID: recordID)
            record["events"] = bytes as NSData
            do {
                let changes = try await database.modifyRecords(saving: [record], deleting: [],
                                                               savePolicy: .ifServerRecordUnchanged, atomically: false)
                guard let result = changes.saveResults[recordID] else { throw URLError(.badServerResponse) }
                let saved = try result.get()
                try Task.checkCancellation()
                cached = saved
                outgoing.removeAll { ids.contains($0.id) }
                return
            } catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 {
                try Task.checkCancellation()
                cached = nil
                if let server = error.serverRecord { try consume(server) }
                else {
                    let server = try await database.record(for: recordID)
                    try Task.checkCancellation()
                    try consume(server)
                }
            }
        }
    }

    private func subscribe() async {
        do {
            do {
                _ = try await database.subscription(for: Self.subscriptionID)
                return
            } catch let error as CKError where error.code == .unknownItem {}
            try Task.checkCancellation()
            let sub = CKQuerySubscription(recordType: Self.type, predicate: NSPredicate(value: true),
                                          subscriptionID: Self.subscriptionID, options: [.firesOnRecordCreation, .firesOnRecordUpdate])
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            sub.notificationInfo = info
            _ = try await database.save(sub)
        } catch {
            // Keep automatic SwiftData mirroring and foreground catch-up available.
            guard !Task.isCancelled else { return }
            let delay = max(300, (error as? CKError)?.retryAfterSeconds ?? 0)
            try? await Task.sleep(for: .seconds(delay))
            subscription = nil
        }
    }

    #if DEBUG
    func eraseProbe() async throws {
        guard let probe, recordID.recordName == "lifeos-check-" + probe.uuidString else {
            throw CommandError("invalid_probe", "只能清理本次独立诊断记录。")
        }
        do { _ = try await database.deleteRecord(withID: recordID) }
        catch let e as CKError where e.code == .unknownItem {}
    }
    #endif
}
