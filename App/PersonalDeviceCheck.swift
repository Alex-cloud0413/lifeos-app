#if DEBUG && os(iOS) && !targetEnvironment(simulator) && !DAYLINE_LOCAL
import Foundation
import CloudKit
import CryptoKit
import UIKit

/// Invoked only by a development launch with a fresh run UUID and a known Agent-created
/// fixture. All reads go through the live app store and normal image download path.
@MainActor struct PersonalDeviceCheck {
    private static var started = false
    private let run: String
    private let taskID: String
    private let hashes: [String]
    private let phase: String
    private var title: String { "LifeOS-QA-" + run }
    private var editedTitle: String { title + "-iPhone" }
    private var editID: String { run + "-iphone-title" }
    private var doneID: String { run + "-iphone-complete" }
    private var batchPeer: String? { taskID == "task:" + run + "/0" ? "task:" + run + "/1" : nil }

    static func runIfRequested(_ store: DaylineStore) async {
        let args = ProcessInfo.processInfo.arguments
        guard !started, store.cloudEnabled,
              let flag = args.firstIndex(of: "--lifeos-device-check"),
              args.count > flag + 5, let uuid = UUID(uuidString: args[flag + 1]),
              ["task:" + uuid.uuidString, "task:" + uuid.uuidString + "/0"].contains(args[flag + 2]),
              ["write", "cleanup"].contains(args[flag + 5]) else { return }
        let digests = args[(flag + 3)...(flag + 4)].map { $0.lowercased() }
        guard digests.allSatisfy({ $0.count == 64 && $0.allSatisfy(\.isHexDigit) }),
              digests[0] != digests[1] else { return }
        started = true
        let check = Self(run: uuid.uuidString, taskID: args[flag + 2], hashes: digests, phase: args[flag + 5])
        let previous = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previous }
        await check.poll(store)
        if check.phase == "write", args.contains("--observe-cleanup"),
           store.projection.eventIDs.contains(check.doneID), !Task.isCancelled {
            let cleanup = Self(run: check.run, taskID: check.taskID, hashes: check.hashes, phase: "cleanup")
            await cleanup.poll(store)
        }
    }

    private func poll(_ store: DaylineStore) async {
        let output = URL.documentsDirectory.appendingPathComponent("lifeos-\(run)-\(phase).json")
        var step = "store"
        var verified: [String] = []
        var probes = [String:String]()
        func report(_ status: String) throws {
            // Never serialize errors, arbitrary titles, record bodies or unrelated identifiers.
            let json: [String: Any] = [
                "run": run, "taskID": taskID, "phase": phase, "status": status,
                "step": step, "sha256": verified, "cloudAvailable": store.cloudAvailable,
                "diagnosticCodes": store.cloudDiagnostics.components(separatedBy: CharacterSet.decimalDigits.inverted)
                    .filter { (3...4).contains($0.count) }.prefix(6).map { String($0) },
                "imageStatus": InlineImages.shared.transferDiagnostic,
                "checks": probes,
                "checkedAt": Date().timeIntervalSince1970
            ]
            try JSONSerialization.data(withJSONObject: json, options: .sortedKeys).write(to: output, options: .atomic)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(600))
        do {
            guard store.ready else { return try report("fail") }
            if phase == "write", let uuid = UUID(uuidString: run) {
                step = "private-database"
                try report("waiting")
                probes = await PersonalCloudProbe.check(run: uuid)
            }
            while !Task.isCancelled && ContinuousClock.now < deadline {
                try report("waiting")
                try store.reload()
                // An empty phone or a task with a coincidentally matching title is insufficient.
                let created = store.events.contains { event in
                    event.id == run && event.actor.hasPrefix("agent:") && event.changes.contains {
                        $0.entity == taskID && $0.fields["title"] == .string(title) && $0.fields["createdAt"]?.date != nil
                    }
                }
                step = "agent-task"
                var batchReady = true
                if created, let batchPeer {
                    step = "batch"
                    let peer = store.projection.records[batchPeer]
                    batchReady = peer?.kind == "task" && peer?.title == title + "-peer"
                        && peer?.trashed == (phase == "cleanup") && peer?.completed == false
                        && store.events.contains { event in
                            event.id == run && event.changes.count == 2 &&
                                event.changes.contains { $0.entity == batchPeer }
                        }
                    if batchReady { probes["batch"] = phase == "cleanup" ? "trashed" : "read" }
                }
                if created, batchReady, let record = store.projection.records[taskID], record.kind == "task" {
                    if phase == "cleanup" {
                        step = "trash"
                        if record.trashed && store.projection.isHidden(record) {
                            step = "trash-observed"
                            return try report("pass")
                        }
                    } else {
                        step = "fixture"
                        guard scoped(record, in: store) else { return try report("fail") }
                        let images = InlineImages.shared.identifiers(record.notes)
                        step = "image-references"
                        if images.count == 2 {
                            guard record.notes.hasPrefix("Life · OS 双端验收 " + run + "\n") else {
                                return try report("fail")
                            }
                            // Check automatic thumbnails before original() can create a local one.
                            step = "thumbnails"
                            if images.allSatisfy({ InlineImages.shared.preview($0)?.isEmpty == false }) {
                                step = "originals"
                                try report("waiting")
                                verified = []
                                do {
                                    for id in images {
                                        let url = try await InlineImages.shared.original(id)
                                        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                                        verified.append(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
                                    }
                                } catch let error as CKError {
                                    step = "originals-ck-\(error.errorCode)"
                                    try report("waiting")
                                    try await Task.sleep(for: .seconds(max(3, error.retryAfterSeconds ?? 5)))
                                    continue
                                }
                                step = "hash-order"
                                guard verified == hashes else { return try report("fail") }
                                try Task.checkCancellation()
                                step = "revision"
                                try store.reload()
                                guard let current = store.projection.records[taskID], current == record,
                                      scoped(current, in: store), ContinuousClock.now < deadline else { return try report("fail") }
                                step = "write"
                                try writeAndReadBack(current, in: store)
                                if let due = store.projection.records[taskID]?.due {
                                    probes["due"] = DateCodec.format(due)
                                }
                                step = "completed-locally"
                                return try report("pass")
                            }
                        }
                    }
                }
                try report("waiting")
                try await Task.sleep(for: .seconds(3))
            }
            try report("fail")
        } catch {
            if let failure = error as? CommandError { step += "-" + failure.code }
            try? report("fail")
        }
    }

    private func scoped(_ record: Record, in store: DaylineStore) -> Bool {
        let edited = store.projection.eventIDs.contains(editID)
        return record.title == (edited ? editedTitle : title)
            && record.completed == store.projection.eventIDs.contains(doneID)
            && record.parentID == nil && record.recurrence == "none" && !record.isNote
            && !store.projection.isHidden(record) && Structure.descendants(of: taskID, in: store.projection).isEmpty
    }

    private func writeAndReadBack(_ record: Record, in store: DaylineStore) throws {
        var fields: [String: Value] = ["title": .string(editedTitle)]
        if ProcessInfo.processInfo.arguments.contains("--reschedule") {
            guard let due = record.due, record.allDay,
                  let target = Calendar.current.date(byAdding: .day, value: 1, to: due) else {
                throw CommandError("date", "")
            }
            if !store.projection.eventIDs.contains(editID) { fields["due"] = .date(target) }
        }
        try store.execute(AgentRequest(command: "task.update", id: taskID, requestID: editID,
                                       expectedRevision: record.revision, fields: fields))
        guard let edited = store.projection.records[taskID], scoped(edited, in: store), edited.title == editedTitle
            && edited.due == (fields["due"]?.date ?? record.due)
        else { throw CommandError("title", "") }
        let completion = AgentRequest(command: "task.complete", id: taskID, requestID: doneID, expectedRevision: edited.revision)
        // Completing a parent or a recurring series can also change other tasks.
        let prepared = try Commands.prepare(completion, projection: store.projection, actor: "device-check")
        guard prepared.event?.changes.allSatisfy({ $0.entity == taskID }) ?? edited.completed
        else { throw CommandError("scope", "") }
        try store.execute(completion)
        try store.reload()
        guard let result = store.projection.records[taskID], scoped(result, in: store),
              result.title == editedTitle, result.completed, result.completedAt != nil,
              result.notes == record.notes, result.due == edited.due
        else { throw CommandError("readback", "") }
    }
}
#endif
