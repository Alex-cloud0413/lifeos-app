#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import CloudKit
import CryptoKit
import Foundation
import ImageIO
#if os(iOS)
import UIKit
#endif

/// A private CloudKit round trip with a cold image cache. The cable carries only
/// receipts. Never insert synthetic events into a user's SwiftData store.
@MainActor final class PersonalImageLatencyProbe {
    private static var started = false
    private let run: UUID
    private let images: InlineImages
    private let deadline = ContinuousClock.now.advanced(by: .seconds(170))
    private var ledger = LiveEventIndex()
    private var interruptions = 0
    private var errorCode: Int?
    private var uploads = [String: Double]()
    private var localIDs = Set<String>()
    private var remoteIDs = Set<String>()
    private var received = [String: Double]()
    private var downloads = [String: (Double, Double, [String])]()
    private var samples = [[String: Any]]()
    private var phase = "prepare"
    private var erased = false
    private let rounds = 3
    #if os(iOS)
    private let role = "phone", peer = "mac"
    #else
    private let role = "mac", peer = "phone"
    #endif
    private enum Failure: Error { case invalid, timeout, mismatch }
    private init(run: UUID) {
        self.run = run
        images = InlineImages(probe: run)
    }
    private lazy var sync = RecentCloudSync(probe: run, images: images) { [weak self] events in
        guard let self else { return }
        do { try self.receive(events) }
        catch { self.errorCode = (error as NSError).code; throw error }
    }

    static func runIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard !started, let i = args.firstIndex(of: "--lifeos-image-latency-check"),
              args.indices.contains(i + 1), let id = UUID(uuidString: args[i + 1]) else { return }
        started = true
        let probe = Self(run: id)
        #if os(iOS)
        let app = UIApplication.shared
        let idle = app.isIdleTimerDisabled
        app.isIdleTimerDisabled = true
        let background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                 object: nil, queue: .main) { [weak probe] _ in
            Task { @MainActor in probe?.interruptions += 1; probe?.sync.setActive(false) }
        }
        let active = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { [weak probe] _ in
            Task { @MainActor in probe?.sync.setActive(true) }
        }
        defer {
            app.isIdleTimerDisabled = idle
            NotificationCenter.default.removeObserver(background)
            NotificationCenter.default.removeObserver(active)
        }
        #endif
        await probe.measure()
    }

    private func report(_ status: String) throws {
        let data: [String: Any] = [
            "run": run.uuidString, "role": role, "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "status": status, "phase": phase, "samples": samples, "events": ledger.visible.events.count,
            "checkedAt": Date().timeIntervalSince1970, "erased": erased, "interruptions": interruptions,
            "codes": [errorCode].compactMap { $0 }, "uploadedCount": uploads.count,
            "downloadedCount": downloads.count, "transfer": images.transferDiagnostic,
            "receivedCount": received.count, "channel": sync.diagnostic
        ]
        let url = URL.documentsDirectory.appendingPathComponent("lifeos-\(run.uuidString)-latency.json")
        try JSONSerialization.data(withJSONObject: data, options: .sortedKeys).write(to: url, options: .atomic)
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        var next = ContinuousClock.now
        while !ready() {
            guard errorCode == nil else { throw Failure.invalid }
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            if ContinuousClock.now >= next {
                try report("waiting")
                next = ContinuousClock.now.advanced(by: .seconds(1))
            }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func key(_ actor: String, _ round: Int) -> String {
        "\(run.uuidString)-\(actor)-\(round)"
    }

    private func receive(_ events: [ChangeEvent]) throws {
        for event in events {
            guard [peer, role].contains(event.actor),
                  (1...rounds).contains(where: { key(event.actor, $0) == event.id }),
                  event.changes.count == 1, event.changes.first?.entity == "task:" + event.id,
                  event.actor != role || ledger.visible.event(event.id) != nil else { throw Failure.invalid }
        }
        try ledger.accept(events)
        for event in events where event.actor == peer && received[event.id] == nil {
            guard let task = ledger.visible.projection.records["task:" + event.id],
                  task.title == event.id, task.revision == event.id else { throw Failure.mismatch }
            let ids = images.identifiers(task.notes)
            guard Set(ids).count == 2, ids.count == 2, localIDs.isDisjoint(with: ids),
                  remoteIDs.isDisjoint(with: ids) else { throw Failure.invalid }
            remoteIDs.formUnion(ids)
            received[event.id] = Date().timeIntervalSince1970
            images.sync(task.notes)
            // Measure as soon as the pair arrives, even if our own upload is still in flight.
            Task { [weak self] in
                guard let self else { return }
                do { try await self.verify(event.id, notes: task.notes, ids: ids) }
                catch { self.errorCode = (error as NSError).code }
            }
        }
    }

    private func verify(_ key: String, notes: String, ids: [String]) async throws {
        // Match DaylineStore's 15 second recovery timer if a short retry was exhausted.
        var recovery = ContinuousClock.now.advanced(by: .seconds(15))
        try await waitUntil {
            if ContinuousClock.now >= recovery {
                images.sync(notes)
                recovery = ContinuousClock.now.advanced(by: .seconds(15))
            }
            return ids.allSatisfy { images.preview($0) != nil }
        }
        for id in ids {
            guard let preview = images.preview(id),
                  let source = CGImageSourceCreateWithData(preview as CFData, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw Failure.invalid }
        }
        let previews = Date().timeIntervalSince1970
        // Exercise the same read path as opening the originals, then verify disk bytes in order.
        try await images.downloadAll([notes])
        let files = try images.archive([notes])
        let hashes = try ids.map { id -> String in
            guard let data = files[id] else { throw Failure.mismatch }
            return Self.hash(data)
        }
        downloads[key] = (previews, Date().timeIntervalSince1970, hashes)
    }

    private func exchange(_ round: Int) async throws {
        let id = key(role, round), other = key(peer, round)
        let pair = try await Task.detached {
            try [0, 1].map { try PersonalImageFixtures.make(id: UUID(), index: $0) }
        }.value
        let hashes = pair.map(Self.hash)
        phase = "send-\(round)"
        let sent = Date().timeIntervalSince1970
        let notes = try pair.map { try images.importImage($0) }.joined(separator: "\n")
        let ids = images.identifiers(notes)
        localIDs.formUnion(ids)
        let request = AgentRequest(command: "task.add", requestID: id,
                                   fields: ["title": .string(id), "notes": .string(notes)])
        guard let event = try Commands.prepare(request, projection: ledger.visible.projection, actor: role).event,
              try ledger.commit([event]) else { throw Failure.invalid }
        sync.send(event)
        phase = "receive-\(round)"
        try await waitUntil { downloads[other] != nil && ids.allSatisfy { uploads[$0] != nil } && !sync.hasPendingWrites }
        guard let arrival = received[other], let read = downloads[other],
              let end = ids.compactMap({ uploads[$0] }).max() else { throw Failure.mismatch }
        samples.append(["sent": sent, "sizes": pair.map(\.count), "hashes": hashes, "uploaded": end,
                        "received": arrival, "previews": read.0, "originals": read.1, "verified": read.2])
    }

    private func measure() async {
        images.didUpload = { [weak self] id in self?.uploads[id] = Date().timeIntervalSince1970 }
        var success = false
        do {
            try report("waiting")
            sync.setActive(true)
            #if os(iOS)
            // The receipt collector launches the Mac as soon as it sees this phone's initial receipt.
            try await Task.sleep(for: .milliseconds(1500))
            #endif
            for n in 1...rounds { try await exchange(n) }
            guard ledger.visible.events.count == 2 * rounds, localIDs.count == 6, remoteIDs.count == 6 else {
                throw Failure.mismatch
            }
            success = true
        } catch { errorCode = errorCode ?? (error as NSError).code }
        sync.stop()
        do {
            phase = success ? "cleanup" : phase + "-failed"
            try report("waiting")
            // Each end removes the assets it actually read. On failure also remove any assets it sent.
            try await images.removeProbe(run, ids: success ? remoteIDs : remoteIDs.union(localIDs))
            #if os(macOS)
            if success {
                while try await !images.peerDidErase(localIDs) {
                    guard ContinuousClock.now < deadline else { throw Failure.timeout }
                    try await Task.sleep(for: .seconds(1))
                }
            }
            try await sync.eraseProbe()
            #endif
            erased = true
        } catch { errorCode = (error as NSError).code; success = false }
        if success { phase = "verified" }
        try? report(success ? "pass" : "fail")
    }
}
#endif
