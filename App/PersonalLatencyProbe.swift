#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import Foundation
#if os(iOS)
import UIKit
#endif

/// Foreground transport benchmark. Never opens the user's store or issues an Agent
/// request to the running app. Both sides use the ordinary bridge and event reducer.
@MainActor final class PersonalLatencyProbe {
    private static var started = false
    private let run: UUID
    private var ledger = LiveEventIndex()
    private var index: EventIndex { ledger.visible }
    private var interruptions = 0
    private var receipts: [String: Date] = [:]
    private var invalid = false
    private var samples: [[String: Double]] = []
    private let deadline = ContinuousClock.now.advanced(by: .seconds(180))
    private let rounds = 3
    private var phase = "start"
    private var erased = false
    #if os(iOS)
    private let role = "phone"
    #else
    private let role = "mac"
    #endif

    private init(run: UUID) { self.run = run }

    static func runIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard !started, let flag = args.firstIndex(of: "--lifeos-latency-check"), args.indices.contains(flag + 1),
              let uuid = UUID(uuidString: args[flag + 1]), args[flag + 1].uppercased() == uuid.uuidString else { return }
        started = true
        #if os(iOS)
        let idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = idle }
        #endif
        let check = Self(run: uuid)
        #if os(iOS)
        let observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                              object: nil, queue: .main) { [weak check] _ in
            Task { @MainActor in check?.interruptions += 1; check?.sync.setActive(false) }
        }
        let active = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { [weak check] _ in
            Task { @MainActor in check?.sync.setActive(true) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            NotificationCenter.default.removeObserver(active)
        }
        #endif
        await check.measure()
    }

    private enum Failure: String, Error { case scope, mismatch, timeout, cleanup }

    private lazy var sync = RecentCloudSync(probe: run) { [weak self] events in
        guard let self else { return }
        do { try self.receive(events) }
        catch { self.invalid = true; throw error }
    }

    private func receive(_ events: [ChangeEvent]) throws {
        let now = Date()
        for event in events {
            guard (1...rounds*3).contains(event.clock), event.changes.count == 1 else { throw Failure.scope }
            let id = "\(run.uuidString)-\((event.clock - 1) / 3 + 1)"
            let step = (event.clock - 1) % 3
            let origin = step == 0 ? "mac" : "phone"
            guard event.id == id + ["", "-edit", "-done"][step],
                  event.actor == origin, event.changes[0].entity == "task:" + id, event.changes[0].kind == "task",
                  origin != role || index.event(event.id) != nil else { throw Failure.scope }
        }
        try ledger.accept(events)
        for event in events where event.actor != role && receipts[event.id] == nil {
            receipts[event.id] = now
        }
    }

    private func report(_ status: String) throws {
        let url = URL.documentsDirectory.appendingPathComponent("lifeos-\(run.uuidString)-latency.json")
        let codes = sync.diagnostic.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .filter { (1...4).contains($0.count) }.prefix(4).map { String($0) }
        let data: [String: Any] = [
            "run": run.uuidString, "role": role, "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "status": status, "phase": phase, "samples": samples, "events": index.events.count,
            "checkedAt": Date().timeIntervalSince1970, "erased": erased, "codes": codes,
            "interruptions": interruptions
        ]
        try JSONSerialization.data(withJSONObject: data, options: .sortedKeys).write(to: url, options: .atomic)
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        try report("waiting")
        var refresh = ContinuousClock.now.advanced(by: .seconds(3))
        while !ready() {
            guard !invalid else { throw Failure.scope }
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            if ContinuousClock.now >= refresh {
                try report("waiting")
                refresh = ContinuousClock.now.advanced(by: .seconds(3))
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !invalid else { throw Failure.scope }
    }

    private func submit(_ request: AgentRequest) throws {
        guard let event = try Commands.prepare(request, projection: index.projection, actor: role).event,
              try ledger.commit([event]) else { throw Failure.mismatch }
        sync.send(event)
    }

    private func exchange(_ n: Int) async throws {
        let id = "\(run.uuidString)-\(n)", task = "task:" + id
        let edit = id + "-edit", done = id + "-done"
        let title = "同步校验 \(n)", notes = "中文正文 · 第 \(n) 轮", edited = title + " · iPhone"
        #if os(macOS)
        try submit(AgentRequest(command: "task.add", requestID: id,
                                fields: ["title": .string(title), "notes": .string(notes)]))
        phase = "wait-phone-\(n)"
        try await waitUntil { receipts[edit] != nil && receipts[done] != nil }
        guard let editTime = receipts[edit], let doneTime = receipts[done] else { throw Failure.mismatch }
        let arrived = max(editTime, doneTime)
        #else
        phase = "wait-mac-\(n)"
        try await waitUntil { receipts[id] != nil }
        guard let arrived = receipts[id], let fresh = index.projection.records[task],
              fresh.title == title, fresh.notes == notes, fresh.revision == id, !fresh.completed else {
            throw Failure.mismatch
        }
        try submit(AgentRequest(command: "task.update", id: task, requestID: edit,
                                expectedRevision: id, fields: ["title": .string(edited)]))
        try submit(AgentRequest(command: "task.complete", id: task, requestID: done,
                                expectedRevision: edit))
        #endif
        guard let initial = index.event(id), let rename = index.event(edit), let completion = index.event(done),
              let record = index.projection.records[task], record.title == edited, record.notes == notes,
              record.completed, !record.trashed, record.revision == done, record.completedAt != nil,
              record["completedAt"] == .date(completion.createdAt),
              index.events.count == 3*n, index.projection.records.count == n else { throw Failure.mismatch }
        samples.append(["created": initial.createdAt.timeIntervalSince1970, "edited": rename.createdAt.timeIntervalSince1970,
                        "completed": completion.createdAt.timeIntervalSince1970, "received": arrived.timeIntervalSince1970])
    }

    private func measure() async {
        var success = false
        sync.setActive(true)
        do {
            for n in 1...rounds { try await exchange(n) }
            #if os(iOS)
            phase = "flush"
            try await waitUntil { !sync.hasPendingWrites }
            #endif
            phase = "verified"
            success = true
        } catch {
            phase += "-" + ((error as? Failure)?.rawValue ?? "interrupted")
        }
        sync.stop()
        #if os(macOS)
        do { try await sync.eraseProbe(); erased = true }
        catch { phase += "-cleanup"; success = false }
        #endif
        try? report(success ? "pass" : "fail")
    }
}
#endif
