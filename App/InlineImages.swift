import CloudKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// A task can arrive before its immutable image record. Only that race merits
/// a short retry window. Other failures stay on the periodic recovery path.
struct InlinePreviewRetry {
    private(set) var earliest = Date.distantPast
    private var attempts = 0

    mutating func failed(_ error: Error, fetchingPreview: Bool, foreground: Bool, now: Date) -> Int? {
        let cloud = error as? CKError
        let missing = cloud?.code == .unknownItem || (error as? CommandError)?.code == "missing_preview"
        guard fetchingPreview, foreground, missing, cloud?.retryAfterSeconds == nil, attempts < 4 else {
            earliest = now.addingTimeInterval(max(10, cloud?.retryAfterSeconds ?? 30))
            return nil
        }
        let seconds = 1 << attempts
        attempts += 1
        earliest = now.addingTimeInterval(TimeInterval(seconds))
        return seconds
    }
}

/// The body only holds stable image references. SwiftData events never contain
/// bitmap data. Each immutable CloudKit record can be fetched without its asset.
@MainActor final class InlineImages {
    static let shared = InlineImages()
    static let previewReady = Notification.Name("LifeOS.inlinePreviewReady")
    static let markerPattern = try! NSRegularExpression(pattern: #"!\[图片\]\(lifeos-image://([0-9A-Fa-f-]{36})\)"#)
    private let directory: URL
    private let files = FileManager.default
    private var retry: [String: InlinePreviewRetry] = [:]
    private var failures: [String: String] = [:]
    var transferDiagnostic: String {
        Set(failures.values).sorted().joined(separator: "、")
    }
    private var pending: Set<String> = []
    private var uploading = Set<String>()
    private var previewing = Set<String>()
    private var originals: [String: Task<URL, Error>] = [:]
    // A small provisional preview never masks a missing high resolution thumbnail on disk.
    private let provisional: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 80
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()
    private var database: CKDatabase {
        CKContainer(identifier: AppConfiguration.cloudContainer).privateCloudDatabase
    }

    private var recordPrefix = "image-"
    private func recordID(_ id: String) -> CKRecord.ID {
        CKRecord.ID(recordName: recordPrefix + id)
    }

    #if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
    // Exercise the shipping transport with isolated test records and an empty disk cache.
    init(probe run: UUID) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("image-check-" + run.uuidString)
        recordPrefix = "image-check-" + run.uuidString + "-"
    }
    var didUpload: ((String) -> Void)?
    func removeProbe(_ run: UUID, ids: Set<String>) async throws {
        guard recordPrefix == "image-check-" + run.uuidString + "-",
              directory.lastPathComponent == "image-check-" + run.uuidString,
              ids.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else {
            throw CommandError("invalid_probe", "测速目录不符。")
        }
        if !ids.isEmpty {
            let keys = ids.map(recordID)
            let result = try await database.modifyRecords(saving: [], deleting: keys, atomically: false)
            for key in keys {
                guard let deletion = result.deleteResults[key] else { throw URLError(.badServerResponse) }
                do { try deletion.get() } catch let e as CKError where e.code == .unknownItem {}
            }
        }
        if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
    }
    func peerDidErase(_ ids: Set<String>) async throws -> Bool {
        guard recordPrefix.hasPrefix("image-check-"), !ids.isEmpty else { return false }
        let keys = ids.map(recordID)
        let result = try await database.records(for: keys, desiredKeys: [])
        return keys.allSatisfy { key in
            guard case .failure(let error) = result[key] else { return false }
            return (error as? CKError)?.code == .unknownItem
        }
    }
    #endif

    private init() {
        let base = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DAYLINE_LOCAL
        if let path = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"], !path.isEmpty {
            directory = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Images")
        } else { directory = base.appendingPathComponent("LifeOS/PreviewImages") }
        #else
        directory = base.appendingPathComponent("LifeOS/Images-" + AppConfiguration.cloudEnvironment)
        #endif
    }

    func identifiers(_ notes: String) -> [String] {
        guard notes.contains("lifeos-image://") else { return [] }
        return Self.markerPattern.matches(in: notes, range: NSRange(location: 0, length: notes.utf16.count)).compactMap {
            UUID(uuidString: (notes as NSString).substring(with: $0.range(at: 1)))?.uuidString
        }
    }

    /// Never commit a new, unresolvable image token. Archives include every
    /// past body, so deleting the offending text later would not repair them.
    /// Existing references remain usable offline before either asset arrives.
    func validateReferences(in event: ChangeEvent, history: [ChangeEvent]) throws {
        var unknown = Set<String>()
        for change in event.changes {
            guard let notes = change.fields["notes"]?.string else { continue }
            unknown.formUnion(identifiers(notes).filter {
                !files.fileExists(atPath: directory.appendingPathComponent($0).path)
            })
        }
        guard !unknown.isEmpty else { return }
        for prior in history.reversed() {
            for change in prior.changes {
                guard let notes = change.fields["notes"]?.string else { continue }
                unknown.subtract(identifiers(notes))
                if unknown.isEmpty { return }
            }
        }
        throw CommandError("unknown_image", "正文含有未知图片引用，请重新插入原图，或移除无效的图片标记。")
    }

    func importImage(_ data: Data) throws -> String {
        try store(data, id: UUID().uuidString)
    }

    @discardableResult private func store(_ data: Data, id: String) throws -> String {
        guard UUID(uuidString: id)?.uuidString == id else { throw CommandError("invalid_image", "图片标识无效。") }
        let url = directory.appendingPathComponent(id)
        if files.fileExists(atPath: url.path) {
            guard try Data(contentsOf: url, options: .mappedIfSafe) == data else {
                throw CommandError("duplicate_image", "同一图片标识对应不同内容，已停止导入。")
            }
        } else {
            let preview = try Self.thumbnail(data)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try preview.write(to: url.appendingPathExtension("thumb"), options: .atomic)
            #if !DAYLINE_LOCAL
            try Data().write(to: url.appendingPathExtension("pending"), options: .atomic)
            #endif
            try data.write(to: url, options: .atomic)
        }
        let marker = "![图片](lifeos-image://\(id))"
        sync(marker)
        return marker
    }

    private static func thumbnail(_ data: Data, pixels: Int = 480, quality: Double = 0.82) throws -> Data {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        let thumb = NSMutableData()
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(src), UTType(type as String)?.conforms(to: .image) == true,
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let sink = CGImageDestinationCreateWithData(thumb, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CommandError("invalid_image", "请选取可读取的图片。")
        }
        CGImageDestinationAddImage(sink, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(sink) else { throw CommandError("preview_failed", "无法生成图片预览。") }
        return thumb as Data
    }

    func preview(_ id: String) -> Data? {
        guard let key = UUID(uuidString: id)?.uuidString else { return nil }
        return (try? Data(contentsOf: directory.appendingPathComponent(key + ".thumb")))
            ?? (provisional.object(forKey: key as NSString) as Data?)
    }

    /// Only references introduced by this edit need to ride with the task. Full-size
    /// originals remain CKAssets and are not fetched on a metered connection just to show a list.
    func previewsForDelivery(_ events: [ChangeEvent], previous: [ChangeEvent]) -> [String: Data] {
        func ids(_ e: ChangeEvent) -> [String] {
            e.changes.flatMap { identifiers($0.fields["notes"]?.string ?? "") }
        }
        let candidates = events.reversed().flatMap(ids)
        guard !candidates.isEmpty else { return [:] }
        let old = Set(previous.flatMap(ids))
        var result = [String: Data]()
        for id in candidates where !old.contains(id) && result[id] == nil {
            guard let data = preview(id) else { continue }
            if data.count <= RecentWindow.previewByteLimit {
                result[id] = data
            } else {
                // Fine textures can exceed the byte budget even at small pixel dimensions.
                for pixels in [224, 168, 112] {
                    if let small = try? Self.thumbnail(data, pixels: pixels, quality: 0.62),
                       small.count <= RecentWindow.previewByteLimit {
                        result[id] = small
                        break
                    }
                }
            }
            if result.count == RecentWindow.previewCountLimit { break }
        }
        return result
    }

    func receivePreviews(_ previews: [String: Data]) {
        for (id, data) in previews {
            guard UUID(uuidString: id)?.uuidString == id, preview(id) == nil, data.count <= RecentWindow.previewByteLimit,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(src) as String? == UTType.jpeg.identifier,
                  let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let width = meta[kCGImagePropertyPixelWidth] as? Int, (1...480).contains(width),
                  let height = meta[kCGImagePropertyPixelHeight] as? Int, (1...480).contains(height),
                  CGImageSourceCreateImageAtIndex(src, 0, nil) != nil else { continue }
            provisional.setObject(data as NSData, forKey: id as NSString, cost: data.count)
            NotificationCenter.default.post(name: Self.previewReady, object: id)
        }
    }

    /// Called on receiving a new body and on the periodic foreground retry.
    /// A missing thumbnail is not grounds to remove a marker or fetch the original.
    // The current body may no longer contain an offline image, but older events
    // still need its asset for undo, 30-day recovery and complete archives.
    func retryArchivedUploads(events: [ChangeEvent]) -> Int {
        #if !DAYLINE_LOCAL
        let urls = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let staged = Set(urls.filter { $0.pathExtension == "pending" }.map { $0.deletingPathExtension().lastPathComponent })
        guard !staged.isEmpty else { return 0 }
        let referenced = Set(events.flatMap { event in
            event.changes.flatMap { change in identifiers(change.fields["notes"]?.string ?? "") }
        })
        let retryIDs = staged.intersection(referenced)
        for id in retryIDs { sync("![图片](lifeos-image://\(id))") }
        return retryIDs.count
        #else
        return 0
        #endif
    }

    func sync(_ notes: String) {
        #if !DAYLINE_LOCAL
        guard notes.contains("lifeos-image://") else { return }
        for id in identifiers(notes) where !uploading.contains(id) && !previewing.contains(id)
            && (retry[id]?.earliest ?? .distantPast) <= Date() {
            if files.fileExists(atPath: directory.appendingPathComponent(id + ".pending").path)
                || !files.fileExists(atPath: directory.appendingPathComponent(id + ".thumb").path) {
                pending.insert(id)
            }
        }
        drain()
        #endif
    }

    /// Bound both directions independently so large outgoing photos cannot stall incoming previews.
    private func drain() {
        guard !pending.isEmpty else { return }
        for id in pending {
            if uploading.count == 2 && previewing.count == 2 { break }
            let sending = files.fileExists(atPath: directory.appendingPathComponent(id + ".pending").path)
            guard sending ? uploading.count < 2 : previewing.count < 2 else { continue }
            pending.remove(id)
            if sending { uploading.insert(id) } else { previewing.insert(id) }
            Task { [self] in
                defer {
                    uploading.remove(id)
                    previewing.remove(id)
                    drain()
                }
                do {
                    try await synchronize(id, uploading: sending)
                    retry.removeValue(forKey: id)
                    failures.removeValue(forKey: id)
                } catch {
                    if !sending && files.fileExists(atPath: directory.appendingPathComponent(id + ".thumb").path) { return }
                    var state = retry[id] ?? InlinePreviewRetry()
                    let delay = state.failed(error, fetchingPreview: !sending, foreground: foreground, now: Date())
                    retry[id] = state
                    if let delay {
                        let deadline = state.earliest
                        Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                            guard let self, self.foreground, self.retry[id]?.earliest == deadline else { return }
                            self.sync("![图片](lifeos-image://\(id))")
                        }
                    }
                    let ns = error as NSError
                    failures[id] = "\(ns.domain) \(ns.code)"
                }
            }
        }
    }

    private var foreground: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #elseif os(macOS)
        !NSApplication.shared.isHidden && NSApplication.shared.windows.contains(where: \.isVisible)
        #else
        false
        #endif
    }

    private var transferConfiguration: CKOperation.Configuration? {
        guard foreground else { return nil }
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        return configuration
    }

    private func synchronize(_ id: String, uploading: Bool) async throws {
        let rid = recordID(id)
        let original = directory.appendingPathComponent(id)
        let marker = original.appendingPathExtension("pending")
        if uploading {
            let entry = CKRecord(recordType: "LifeOSImage", recordID: rid)
            entry["preview"] = try Data(contentsOf: original.appendingPathExtension("thumb")) as NSData
            entry["original"] = CKAsset(fileURL: original)
            do { _ = try await database.configuredWith(configuration: transferConfiguration) { try await $0.save(entry) } }
            catch let error as CKError where error.code == .serverRecordChanged {
                // CloudKit may already have accepted an earlier upload before we
                // received its reply. IDs are immutable across archive restores.
                guard error.serverRecord?["preview"] as? Data == preview(id) else { throw error }
            }
            try files.removeItem(at: marker)
            #if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
            didUpload?(id)
            #endif
        } else {
            let results = try await database.configuredWith(configuration: transferConfiguration) {
                try await $0.records(for: [rid], desiredKeys: ["preview"])
            }
            guard let data = try results[rid]?.get()["preview"] as? Data, !data.isEmpty else {
                throw CommandError("missing_preview", "正在等待图片预览同步。")
            }
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: original.appendingPathExtension("thumb"), options: .atomic)
            provisional.removeObject(forKey: id as NSString)
            NotificationCenter.default.post(name: Self.previewReady, object: id)
        }
    }

    func original(_ id: String) async throws -> URL {
        guard let key = UUID(uuidString: id)?.uuidString else { throw CommandError("invalid_image", "图片标识无效。") }
        let file = directory.appendingPathComponent(key)
        if files.fileExists(atPath: file.path) { return file }
        #if DAYLINE_LOCAL
        throw CommandError("missing_image", "本机尚无这张图片的原图。")
        #else
        if let current = originals[key] { return try await current.value }
        let work = Task { try await self.fetchOriginal(key, file: file) }
        originals[key] = work
        defer { originals[key] = nil }
        return try await work.value
        #endif
    }

    private func fetchOriginal(_ key: String, file: URL) async throws -> URL {
        // A user may tap a provisional thumbnail while the sender is still uploading.
        // Only retry a missing recent asset. Propagate network errors and server backoff.
        let early = provisional.object(forKey: key as NSString) != nil
        let delays = [500, 800, 1200, 1800, 2600, 3600, 4800, 6000]
        var attempt = 0
        let rid = recordID(key)
        let entry: CKRecord
        while true {
            do {
                entry = try await database.configuredWith(configuration: transferConfiguration) {
                    try await $0.record(for: rid)
                }
                break
            }
            catch let error as CKError where error.code == .unknownItem && (error.retryAfterSeconds ?? 0) <= 0
                && early && attempt < delays.count && foreground {
                // A full thumbnail arriving means the immutable asset is now published.
                let delay = delays[attempt]
                for _ in 0..<(delay / 100) {
                    try await Task.sleep(for: .milliseconds(100))
                    if provisional.object(forKey: key as NSString) == nil { break }
                }
                attempt += 1
            }
        }
        guard let source = (entry["original"] as? CKAsset)?.fileURL else {
            throw CommandError("missing_image", "另一台设备尚未同步这张原图。")
        }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let thumb = try Self.thumbnail(data)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try thumb.write(to: file.appendingPathExtension("thumb"), options: .atomic)
        retry.removeValue(forKey: key)
        failures.removeValue(forKey: key)
        NotificationCenter.default.post(name: Self.previewReady, object: key)
        provisional.removeObject(forKey: key as NSString)
        return file
    }

    func downloadAll(_ notes: [String]) async throws {
        var ids = Set(notes.flatMap(identifiers))
        while let first = ids.popFirst() {
            async let a = original(first)
            if let second = ids.popFirst() { _ = try await original(second) }
            _ = try await a
        }
    }

    func archive(_ notes: [String]) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for id in Set(notes.flatMap(identifiers)) {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(id), options: .mappedIfSafe) else {
                throw CommandError("missing_image", "原图尚未下载。请联网下载所有原图后再备份。")
            }
            result[id] = data
        }
        return result
    }

    func restore(_ data: [String: Data]) throws {
        for (id, bytes) in data { try store(bytes, id: id) }
    }

    // The extension transfers only UUID-named files in the App Group. Reusing
    // each UUID makes an interrupted import idempotent.
    private func shareIDs(_ notes: String) throws -> [String] {
        guard notes.hasPrefix("images:") else { return [] }
        let parts = notes.dropFirst("images:".count).components(separatedBy: ",")
        guard !parts.isEmpty, parts.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else {
            throw CommandError("invalid_share", "分享图片标识无效。")
        }
        return parts
    }
    func ingestShare(_ notes: String) throws -> String {
        let ids = try shareIDs(notes)
        if ids.isEmpty { return notes }
        let inbox = try SharedInbox.directory()
        return try ids.map { id in
            let data = try Data(contentsOf: inbox.appendingPathComponent(id + ".image"), options: .mappedIfSafe)
            return try store(data, id: id)
        }.joined(separator: "\n")
    }
    func clearShare(_ notes: String) {
        guard let ids = try? shareIDs(notes), !ids.isEmpty, let inbox = try? SharedInbox.directory() else { return }
        for id in ids { try? files.removeItem(at: inbox.appendingPathComponent(id + ".image")) }
    }
}
