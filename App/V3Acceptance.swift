#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import Foundation
import SwiftData
import CryptoKit
import ImageIO

/// Explicitly invoked by the paired-device acceptance run. No live task or
/// payment is created. Only a disposable thread, rule and keychain challenge.
@MainActor enum V3Acceptance {
    private static var started = false
    static func run() async {
        let args = ProcessInfo.processInfo.arguments
        func argument(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), args.indices.contains(i+1) else { return nil }
            return args[i+1]
        }
        guard !started, let id = argument("--lifeos-keychain-probe"), UUID(uuidString:id) != nil,
              let role = argument("--role"), ["mac","phone","macVerify","phoneVerify","cleanup","inspect",
                "permitMac","permitPhone","permitVerify","permitCleanup"].contains(role)
        else { return }
        started = true
        var receipt = ["role":role, "run":id]
        func emit() {
            guard let data = try? JSONSerialization.data(withJSONObject:receipt, options:.sortedKeys) else { return }
            let url = URL.documentsDirectory.appending(path:"v3-" + id + "-" + role + ".json")
            try? FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try? data.write(to:url,options:.atomic)
            FileHandle.standardOutput.write(Data("V3RESULT ".utf8) + data + Data("\n".utf8))
        }
        if role.hasPrefix("permit") {
            do {
                receipt["authorization"] = try await PairedReviewProbe.run(id:id, role:role)
                receipt["step"] = "done"
            } catch {
                receipt["step"] = "failed"
                receipt["error"] = (error as NSError).domain + "-" + String((error as NSError).code)
            }
            emit()
            return
        }
        let runtime = FinanceRuntime.shared
        let store = DaylineStore.shared
        let prefix = "v3-probe-" + id
        guard let context = runtime.container?.mainContext, store.ready else {
            receipt["error"] = "store"; emit(); return
        }
        let review = runtime.reviews
        func wait() async { try? await Task.sleep(for:.seconds(2)) }
        func readThread() throws -> DialogueThread? {
            try context.fetch(FetchDescriptor<DialogueThread>(predicate: #Predicate { $0.key == prefix })).first
        }
        func messages() throws -> [DialogueMessage] {
            try context.fetch(FetchDescriptor<DialogueMessage>(predicate: #Predicate { $0.thread == prefix }))
        }
        func state(_ step: String) { receipt["step"] = step; emit() }
        state("ready")
        if role != "phoneVerify" && role != "inspect" && !(role == "macVerify" && args.contains("--resume-after-key-check")) {
            do { receipt["key"] = try await KeychainV3Probe.run(id:id, role:role) }
            catch { receipt["key"] = error.localizedDescription }
            state("key")
        }
        do {
            let snapshot = try await store.exportArchive()
            let parsed = try JSONDecoder().decode(EventArchive.self,from:snapshot)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let canonical = EventArchive(format:parsed.format, version:parsed.version,
                                         exportedAt:Date(timeIntervalSince1970:0),
                                         events:parsed.events.sorted { $0.id < $1.id }, images:parsed.images)
            receipt["tasksAndImages"] = SHA256.hash(data:try encoder.encode(canonical)).map { String(format:"%02x",$0) }.joined()
            receipt["taskEvents"] = String(parsed.events.count)
            receipt["imageFiles"] = String(parsed.images.count)
            receipt["imagesDecoded"] = String(parsed.images.values.filter { data in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
                return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
            }.count)
            receipt["archive"] = "ok"
            #if os(macOS)
            if role == "mac" {
                let folder = URL.applicationSupportDirectory.appending(path:"LifeOS-Backups",directoryHint:.isDirectory)
                try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
                let file = folder.appending(path:"before-3-" + id + ".json")
                if !FileManager.default.fileExists(atPath:file.path) { try snapshot.write(to:file,options:.atomic) }
            }
            #endif
        } catch { receipt["archive"] = "failed" }
        state("archive")
        do {
            for _ in 0..<12 where !review.canEdit { await wait() }
            receipt["reviewIdentity"] = review.canEdit ? "ok" : "unavailable"
            if role == "mac" {
                if try readThread() == nil {
                    let item = DialogueThread(name:prefix)
                    item.key = prefix
                    context.insert(item)
                    context.insert(DialogueMessage(thread:prefix,body:"Mac",mine:true))
                    try context.save()
                }
                if review.canEdit && review.archive.rules[prefix] == nil {
                    review.saveRule(ReviewRule(id:prefix,text:prefix,preference:true))
                }
                receipt["thread"] = "created"
            } else if role == "phone" || role == "macVerify" {
                for turn in 0..<50 {
                    if turn.isMultiple(of:3) { review.refresh() }
                    if let item = try readThread(), item.removed == nil {
                        let rows = try messages()
                        if role == "phone", rows.contains(where:{ $0.body == "Mac" }) {
                            if item.name != prefix+"-phone" {
                                item.name = prefix+"-phone"; item.updated = .now
                                context.insert(DialogueMessage(thread:prefix,body:"phone"))
                                try context.save()
                            }
                            receipt["thread"] = "phone-updated"
                        } else if role == "macVerify", item.name == prefix+"-phone", rows.contains(where:{ $0.body == "phone" }) {
                            try DialogueArchive.discard(item,in:context)
                            receipt["thread"] = "mac-read-deleted"
                        }
                    }
                    if review.archive.active.contains(where:{ $0.id == prefix }) { receipt["memory"] = "present" }
                    if receipt["thread"] != nil && receipt["memory"] != nil { break }
                    if turn.isMultiple(of:5) { state("await-sync") }
                    await wait()
                }
            } else if role == "phoneVerify" || role == "cleanup" {
                for turn in 0..<42 {
                    if turn.isMultiple(of:3) { review.refresh() }
                    if let item = try readThread(), item.removed != nil || role == "cleanup" {
                        try DialogueArchive.cleanLateArrivals(in:context)
                        if try messages().isEmpty { receipt["thread"] = "deletion-seen" }
                        if var rule = review.archive.active.first(where:{ $0.id == prefix }) {
                            receipt["memory"] = "preserved-after-delete"
                            rule.deleted = true
                            review.saveRule(rule)
                        }
                        if role == "cleanup" {
                            for row in try messages() { context.delete(row) }
                            context.delete(item); try context.save()
                        }
                        break
                    }
                    if role == "cleanup" { break }
                    await wait()
                }
            } else if role == "inspect" {
                receipt["memory"] = review.archive.rules[prefix]?.deleted == true ? "removed" : "pending"
                receipt["thread"] = try readThread()?.removed == nil ? "absent" : "removed"
            }
            state("cross-device")
            #if os(macOS)
            // The signed sandbox need not be granted filesystem access to personal exports.
            // Only a caller explicitly supplying the archive on stdin can run this check.
            if args.contains("--v3-compare-stdin") {
                let url = FileManager.default.temporaryDirectory.appending(path:id + ".lifeledger")
                try FileHandle.standardInput.readDataToEndOfFile().write(to:url, options:.atomic)
                defer { try? FileManager.default.removeItem(at:url) }
                if role == "inspect", args.contains("--v3-restore-budget-order"), let container = runtime.container {
                    let data = try Data(contentsOf: url)
                    let package = try JSONDecoder().decode(FinanceArchive.self, from: data)
                    receipt["budgetRanks"] = String(try package.restoreBudgetOrder(in: container, digest: FinanceArchive.digest(data)))
                }
                for pass in 0..<40 {
                    let verification = try runtime.verifyLedger(from:url)
                    let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(verification)) as? [String:Bool] ?? [:]
                    receipt["mismatch"] = result.filter { !$0.value }.keys.sorted().joined(separator:",")
                    if verification.passed { receipt["archiveVerified"] = "true"; break }
                    if pass.isMultiple(of:3) { review.refresh(); state("verify-finance") }
                    await wait()
                }
            }
            #endif
            let readOnly = ModelContext(context.container)
            readOnly.autosaveEnabled = false
            let bundle = try FinanceArchive(readOnly)
            receipt["entries"] = String(bundle.entries.count)
            receipt["entryNotes"] = String(bundle.entries.filter { !$0.note.isEmpty }.count)
            receipt["subscriptionNotes"] = String(bundle.subscriptions.filter { !$0.note.isEmpty }.count)
            receipt["readableReports"] = String(review.visible.filter {
                $0.isReport && $0.state == .done && $0.answer?.detail.isEmpty == false
            }.count)
            receipt["reviewJobs"] = String(review.archive.jobs.count)
            receipt["enabled"] = String(review.enabled)
            #if os(iOS)
            if role == "cleanup", args.contains("--remove-verified-copy") {
                let file = URL.applicationSupportDirectory.appending(path: "LifeOS-Source-" + id + ".lifeledger")
                if FileManager.default.fileExists(atPath: file.path) {
                    let digest = FinanceArchive.digest(try Data(contentsOf: file))
                    let receipts = try readOnly.fetch(FetchDescriptor<FinanceImportReceipt>())
                    if receipts.contains(where: { $0.digest == digest }), try runtime.verifyLedger(from: file).passed {
                        try FileManager.default.removeItem(at: file)
                        receipt["temporaryCopy"] = "removed"
                    }
                }
            }
            #endif
            state("done")
        } catch {
            receipt["error"] = (error as NSError).domain + "-" + String((error as NSError).code)
            state("failed")
        }
    }
}
#endif
