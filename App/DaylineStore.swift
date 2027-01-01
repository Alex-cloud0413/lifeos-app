import Foundation
import SwiftData
import SwiftUI
import CloudKit
import CoreData
import UserNotifications

@Model final class SyncEvent {
    var logicalID: String = ""
    var payload: Data = Data()
    var schema: Int = 1
    init(event: ChangeEvent) throws {
        logicalID = event.id
        payload = try JSONEncoder().encode(event)
    }
}

@MainActor @Observable final class DaylineStore {
    static let shared = DaylineStore()
    private(set) var projection = Projection()
    private(set) var events: [ChangeEvent] = []
    private(set) var container: ModelContainer?
    var errorMessage: String?
    var sharedInboxIssue: String?
    #if os(macOS)
    var shareIndexIssue: String?
    #endif
    var syncStatus = "正在检查 iCloud…"
    var pendingImages = 0
    var lastImport: Date?
    var lastExport: Date?
    var cloudAvailable = false
    var cloudDiagnostics = ""
    var agentStatus = "未开启"
    var ready = false
    let cloudEnabled: Bool
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    @ObservationIgnored private var eventIndex = LiveEventIndex()
    @ObservationIgnored private var recent: RecentCloudSync?
    @ObservationIgnored private var recentFile: URL?
    @ObservationIgnored private var recentActive = false
    private let actorID: String
    #if os(macOS)
    private var server: AgentServer?
    #endif

    init() {
        #if DAYLINE_LOCAL
        cloudEnabled = false
        #else
        cloudEnabled = true
        #endif
        let stored = UserDefaults.standard.string(forKey: "deviceActor") ?? UUID().uuidString
        actorID = stored; UserDefaults.standard.set(stored, forKey: "deviceActor")
        do {
            var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LifeOS-Personal", isDirectory: true)
            #if DAYLINE_LOCAL
            // Isolate synthetic preview runs from any existing local preview content.
            if let path = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"], !path.isEmpty {
                directory = URL(fileURLWithPath: path, isDirectory: true)
            }
            #endif
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let storeURL = directory.appendingPathComponent(AppConfiguration.storeFilename(cloudEnabled: cloudEnabled, environment: AppConfiguration.cloudEnvironment))
            let schema = Schema([SyncEvent.self])
            let config = ModelConfiguration("Dayline", schema: schema, url: storeURL, cloudKitDatabase: cloudEnabled ? .private(AppConfiguration.cloudContainer) : .none)
            container = try ModelContainer(for: schema, configurations: [config])
            container?.mainContext.autosaveEnabled = false
            try reload()
            ready = true
            #if DAYLINE_LOCAL
            // Round-trip only explicitly supplied fixtures in a separate Preview store.
            if ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_ROUNDTRIP"] == "1",
               let path = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"], !path.isEmpty {
                let fixture = directory.appendingPathComponent("fixture.json")
                if events.isEmpty, FileManager.default.fileExists(atPath: fixture.path) {
                    _ = try importArchive(Data(contentsOf: fixture))
                }
                Task {
                    do { try await exportArchive().write(to: directory.appendingPathComponent("roundtrip.json"), options: .atomic) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
            #endif
            consumeWidgetActions()
            rolloverIfNeeded()
            refreshReminders()
            syncStatus = cloudEnabled ? "等待 iCloud 状态" : "本机预览 · 尚未连接 iCloud"
            observeCloud()
            // Cloud imports and foregrounding drive refreshes; this is only a light recovery poll.
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                Task { @MainActor in do { try self?.reload(); self?.syncPictures() } catch { self?.errorMessage = "读取任务失败：\(error.localizedDescription)" } }
            }
            #if os(macOS)
            #if DAYLINE_LOCAL
            let testAgent = !(ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"] ?? "").isEmpty && ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_AGENT"] == "1"
            #else
            let testAgent = false
            #endif
            if testAgent || UserDefaults.standard.bool(forKey: "agentEnabled") { startAgent(persist: !testAgent) }
            #endif
            Task { await refreshCloudStatus() }
        } catch {
            // A failed cloud store is never silently replaced by an empty local database.
            errorMessage = "无法打开任务库：\(error.localizedDescription)"; syncStatus = "任务库未打开"
        }
    }

    func reload() throws {
        guard let context = container?.mainContext else { return }
        var descriptor = FetchDescriptor<SyncEvent>()
        descriptor.propertiesToFetch = [\.logicalID, \.schema]
        let rows = try context.fetch(descriptor)
        var incoming: [ChangeEvent] = []
        var present: Set<String> = []
        for row in rows {
            guard row.schema == 1 else { throw CommandError("schema", "资料来自较新版本，请先升级 App。") }
            present.insert(row.logicalID)
            guard eventIndex.committed.event(row.logicalID) == nil else { continue }
            let event = try JSONDecoder().decode(ChangeEvent.self, from: row.payload)
            guard event.schema == 1, event.id == row.logicalID else { throw CommandError("corrupt_event", "发现无法校验的操作记录，已停止更新显示。") }
            incoming.append(event)
        }
        let pending = eventIndex.pending.count
        if !eventIndex.committed.projection.eventIDs.isSubset(of: present) {
            // Honour an authoritative store replacement without retaining ghost records.
            try eventIndex.commit(present.compactMap { eventIndex.committed.event($0) } + incoming, replacing: true)
        } else if try !eventIndex.commit(incoming) { return }
        if pending != eventIndex.pending.count { cachePending() }
        publishProjection()
    }
    private func publishProjection() {
        events = eventIndex.visible.events; projection = eventIndex.visible.projection
        refreshReminders()
        syncPictures()
        publishWidgetSnapshot()
    }

    private func recentSync() -> RecentCloudSync? {
        guard ready, cloudEnabled else { return nil }
        if let recent { return recent }
        let bridge = RecentCloudSync(images: .shared) { [weak self] events in
            guard let self else { return }
            try self.reload()
            if try self.eventIndex.accept(events) {
                self.cachePending()
                self.publishProjection()
                self.consumeWidgetActions()
                self.rolloverIfNeeded()
            }
        }
        bridge.onAccount = { [weak self] key in
            guard let self, let url = self.container?.configurations.first?.url else { return }
            let file = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + "." + key + ".pending")
            self.recentFile = file
            guard let data = try? Data(contentsOf: file),
                  let restored = try? JSONDecoder().decode([ChangeEvent].self, from: data) else { return }
            if (try? self.eventIndex.accept(restored)) == true {
                self.publishProjection()
                self.consumeWidgetActions()
            }
            self.cachePending()
        }
        recent = bridge
        return bridge
    }

    /// Cache only the gap between a fast arrival and its SwiftData import. A different
    /// account or environment can never load the previous account's pending events.
    private func cachePending() {
        guard let recentFile else { return }
        if eventIndex.pending.isEmpty { try? FileManager.default.removeItem(at: recentFile); return }
        do {
            let data = try JSONEncoder().encode(Array(eventIndex.pending.values))
            try data.write(to: recentFile, options: .atomic)
            var url = recentFile
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            // Still wait for the system mirror. Do not interrupt unrelated editing.
            cloudDiagnostics = "近期更新暂未缓存，正在等待系统同步"
        }
    }

    func foregroundSync(_ active: Bool) {
        recentActive = active
        recentSync()?.setActive(active)
    }

    func requestCloudChanges() {
        recentSync()?.prompt()
    }
    private func syncPictures() {
        guard cloudEnabled else { return }
        pendingImages = InlineImages.shared.retryArchivedUploads(events: events)
        for item in projection.records.values where item.kind == "task" && !projection.isHidden(item) {
            InlineImages.shared.sync(item.notes)
        }
    }

    @discardableResult func execute(_ request: AgentRequest, fromAgent: Bool = false, at now: Date = Date()) throws -> AgentResponse {
        let actor = fromAgent ? "agent:" + actorID : actorID
        guard request.version == 1 else { throw CommandError("unsupported_version", "不支持的协议版本。") }
        guard !request.requestID.isEmpty, request.requestID.utf8.count <= 200 else { throw CommandError("invalid_request", "requestID 不能为空或超过 200 字节。") }
        guard ready, let context = container?.mainContext else { throw CommandError("store_unavailable", "任务库不可用，未执行修改。") }
        try reload()
        if request.command == "status" {
            syncPictures()
            let imageStatus = InlineImages.shared.transferDiagnostic
            let diagnostics = [syncStatus, cloudDiagnostics,
                pendingImages == 0 ? "" : "待上传原图 \(pendingImages) 张",
                imageStatus.isEmpty ? "" : "图片传输重试中 \(imageStatus)",
                "任务 \(projection.query(TaskFilter(includeCompleted: true)).count) 条", "本地 Agent \(agentStatus)"]
            return AgentResponse(message: diagnostics.filter { !$0.isEmpty }.joined(separator: "，") + "。CLI 写入成功表示本机已保存。")
        }
        if request.command == "history.list" {
            let offset = request.fields["offset"]?.number ?? 0, limit = request.fields["limit"]?.number ?? 50
            guard offset >= 0, (1...100).contains(limit) else { throw CommandError("invalid_page", "offset 应为非负整数，limit 范围为 1–100。") }
            let all = projection.visibleHistory(events).filter { request.id == nil || $0.changes.contains { $0.entity == request.id } }.sorted { $0.clock == $1.clock ? $0.id > $1.id : $0.clock > $1.clock }
            let page = all.dropFirst(offset).prefix(limit).map { event -> ChangeEvent in
                var preview = event
                preview.changes = event.changes.map { change in
                    var c = change
                    c.fields = c.fields.mapValues { value in
                        if case .string(let text) = value, text.utf8.count > 1000 { return .string(String(text.prefix(250)) + "…") }; return value
                    }
                    for key in ["richNotes", "snapshot"] where c.fields[key] != nil { c.fields[key] = .string("已保存；完整内容见 App 备份") }
                    return c
                }
                return preview
            }
            return AgentResponse(message: String(decoding: try JSONEncoder().encode(page), as: UTF8.self))
        }
        let prepared: PreparedCommand
        if request.command == "event.undo" {
            if projection.eventIDs.contains(request.requestID) { return AgentResponse(message: "撤回已执行。", eventID: request.requestID) }
            let event = try History.undo(request.id ?? "", events: events, requestID: request.requestID, actor: actor)
            prepared = PreparedCommand(event: event, response: AgentResponse(message: "已撤回；原始历史仍保留。", eventID: event.id))
        } else { prepared = try Commands.prepare(request, projection: projection, actor: actor, now: now) }
        if let event = prepared.event {
            try InlineImages.shared.validateReferences(in: event, history: events)
            do { context.insert(try SyncEvent(event: event)); try context.save() }
            catch { context.rollback(); throw error }
            // Save durably first, then publish this one event; no second fetch/decode/replay.
            try eventIndex.commit([event])
            publishProjection()
            recentSync()?.send(event)
        }
        return prepared.response
    }

    @discardableResult func perform(_ command: String, id: String? = nil, fields: [String: Value] = [:], revision: String? = nil) -> AgentResponse? {
        do { return try execute(AgentRequest(command: command, id: id, expectedRevision: revision, fields: fields)) }
        catch { errorMessage = error.localizedDescription; return nil }
    }

    func addQuick(_ input: String, listID: String = "inbox", parentID: String? = nil, due defaultDue: Date? = nil) -> String? {
        var fields: [String: Value] = ["title": .string(input), "listID": .string(listID), "allDay": .flag(true)]
        if let due = defaultDue { fields["due"] = .date(due) }
        if projection.records[listID]?["listType"].string == "note" { fields["itemType"] = .string("note"); fields["due"] = .null }
        if let parentID { fields["parentID"] = .string(parentID) }
        return perform("task.add", fields: fields)?.records.first?.id
    }

    func consumeSharedInbox() {
        #if !DAYLINE_LOCAL
        // A foreground check is passive. Don't interrupt editing with an alert
        // whenever the app gains focus. Leave failed captures in place for retry.
        var issue: String?
        do {
            for url in try FileManager.default.contentsOfDirectory(at: SharedInbox.directory(), includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                do {
                    let capture = try JSONDecoder().decode(SharedCapture.self, from: Data(contentsOf: url))
                    let requestID = "share-" + capture.id
                    if !projection.eventIDs.contains(requestID) {
                        guard capture.notes.hasPrefix("images:") else { continue }
                        try consumeImageShare(capture)
                    }
                    InlineImages.shared.clearShare(capture.notes)
                    try FileManager.default.removeItem(at: url)
                } catch {
                    issue = "有分享的图片尚未导入，原文件已保留。"
                }
            }
        } catch {
            issue = "暂时无法访问图片分享文件夹。"
        }
        sharedInboxIssue = issue
        #endif
    }
    func batch(_ ids: [String], action: String = "update", fields: [String: Value] = [:]) {
        var patch = fields; patch["ids"] = .strings(ids); patch["action"] = .string(action)
        perform("task.batch", fields: patch)
    }
    func update(_ id: String, _ fields: [String: Value]) { perform("task.update", id: id, fields: fields) }
    func toggle(_ task: Record) { perform(task.completed ? "task.reopen" : "task.complete", id: task.id) }
    func reschedule(_ task: Record, to date: Date) {
        var fields: [String: Value] = ["due": .date(date)]
        if let old = task.due {
            if let end = task.end { fields["end"] = .date(date.addingTimeInterval(end.timeIntervalSince(old))) }
        }
        update(task.id, fields)
    }

    func exportArchive() async throws -> Data {
        try reload()
        let snapshot = events
        let notes = EventArchive.bodies(snapshot)
        try await InlineImages.shared.downloadAll(notes)
        let images = try InlineImages.shared.archive(notes)
        let archive = EventArchive(format: "lifeos-personal", version: 2, exportedAt: Date(), events: snapshot, images: images)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(archive)
    }
    func importArchive(_ data: Data) throws -> Int {
        let archive = try JSONDecoder().decode(EventArchive.self, from: data)
        guard archive.format == "lifeos-personal", archive.version == 2, archive.events.allSatisfy({ $0.schema == 1 && $0.clock > 0 && !$0.id.isEmpty }) else { throw CommandError("invalid_archive", "备份格式或版本无效。") }
        guard let context = container?.mainContext else { throw CommandError("store_unavailable", "任务库不可用。") }
        try reload()
        let known = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var unique: [String: ChangeEvent] = [:]
        for event in archive.events {
            if let existing = known[event.id] ?? unique[event.id], existing != event { throw CommandError("event_collision", "备份内出现同 ID、不同内容的操作，未导入。") }
            unique[event.id] = event
        }
        let incoming = unique.values.filter { known[$0.id] == nil }
        let referenced = Set(EventArchive.bodies(archive.events).flatMap { InlineImages.shared.identifiers($0) })
        guard referenced == Set(archive.images.keys) else { throw CommandError("images", "备份中的图片与正文引用不匹配。") }
        try InlineImages.shared.restore(archive.images)
        do { for event in incoming { context.insert(try SyncEvent(event: event)) }; try context.save() }
        catch { context.rollback(); throw error }
        try reload(); return incoming.count
    }

    func refreshCloudStatus() async {
        guard cloudEnabled else { return }
        cloudDiagnostics = ""
        do {
            let status = try await CKContainer(identifier: AppConfiguration.cloudContainer).accountStatus()
            cloudAvailable = status == .available
            switch status {
            case .available:
                if lastImport == nil && lastExport == nil { syncStatus = "iCloud 已登录 · 正在检查连接" }
                do {
                    let zones = try await CKContainer(identifier: AppConfiguration.cloudContainer).privateCloudDatabase.allRecordZones()
                    cloudDiagnostics = "私有数据库可访问，\(zones.count) 个数据区"
                    if syncStatus == "iCloud 已登录 · 正在检查连接" { syncStatus = "iCloud 已连接" }
                } catch {
                    cloudAvailable = false
                    cloudDiagnostics = Self.cloudErrorDescription(error)
                    syncStatus = CloudSyncMessage.failure(error)
                }
            case .noAccount: syncStatus = "尚未登录 iCloud · 修改暂存本机"
            case .restricted: syncStatus = "iCloud 访问受限 · 修改暂存本机"
            case .temporarilyUnavailable: syncStatus = "iCloud 暂不可用 · 修改暂存本机"
            default: syncStatus = "无法确认 iCloud 状态 · 修改暂存本机"
            }
        } catch {
            cloudAvailable = false
            cloudDiagnostics = Self.cloudErrorDescription(error)
            syncStatus = CloudSyncMessage.failure(error)
        }
    }
    private func observeCloud() {
        guard cloudEnabled else { return }
        observers.append(NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.recent?.stop()
                self.recent = nil
                self.recentFile = nil
                if !self.eventIndex.pending.isEmpty {
                    self.eventIndex.clearPending()
                    self.publishProjection()
                }
                if self.recentActive { self.foregroundSync(true) }
                self.lastImport = nil; self.lastExport = nil
                self.cloudDiagnostics = ""
                await self.refreshCloudStatus()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event else { return }
            Task { @MainActor in
                guard let self else { return }
                if let error = event.error {
                    self.cloudAvailable = false
                    self.cloudDiagnostics = Self.cloudErrorDescription(error)
                    self.syncStatus = CloudSyncMessage.failure(error)
                    return
                }
                if event.endDate == nil { self.syncStatus = "正在同步 iCloud…"; return }
                if event.succeeded {
                    self.cloudAvailable = true
                    self.cloudDiagnostics = ""
                    if event.type == .import { self.lastImport = event.endDate }
                    if event.type == .export { self.lastExport = event.endDate }
                    self.syncStatus = event.type == .setup ? "iCloud 已连接 · 等待同步" : "iCloud 最近一次同步成功"
                    if event.type == .import {
                        do { try self.reload(); self.consumeWidgetActions(); self.rolloverIfNeeded() } catch { self.errorMessage = error.localizedDescription }
                    }
                }
            }
        })
    }

    private static func cloudErrorDescription(_ error: Error, depth: Int = 0) -> String {
        guard depth < 5 else { return error.localizedDescription }
        let ns = error as NSError
        var details: [String] = []
        if let status = ns.userInfo["CKHTTPStatus"] { details.append("HTTP \(status)") }
        for key in ["CKErrorDescription", NSDebugDescriptionErrorKey] {
            if let description = ns.userInfo[key] as? String { details.append(description) }
        }
        for key in [CKPartialErrorsByItemIDKey, "CKPartialErrors"] {
            if let partial = ns.userInfo[key] as? NSDictionary {
                details.append(contentsOf: partial.allValues.compactMap { $0 as? Error }.map { cloudErrorDescription($0, depth: depth + 1) })
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { details.append(cloudErrorDescription(underlying, depth: depth + 1)) }
        if !details.isEmpty { return Array(Set(details)).sorted().joined(separator: "；") }
        if let ck = error as? CKError {
            if let partial = ck.partialErrorsByItemID, !partial.isEmpty {
                return Array(Set(partial.values.map { cloudErrorDescription($0, depth: depth + 1) })).sorted().joined(separator: "；")
            }
            return "\(ck.localizedDescription) [CloudKit \(ck.errorCode)]"
        }
        return error.localizedDescription
    }

    #if os(macOS)
    func startAgent(persist: Bool = true) {
        guard server == nil, ready else { return }
        do {
            let agent = AgentServer()
            try agent.start { [weak self] request in
                guard let self else { return AgentResponse(ok: false, message: "App 已关闭。", errorCode: "app_closed") }
                do { return try await self.acceptAgent(request) }
                catch { return AgentResponse(ok: false, message: error.localizedDescription, errorCode: (error as? CommandError)?.code ?? "storage_error") }
            }
            server = agent; agentStatus = "已连接，仅当前 Mac 用户可访问"
            if persist { UserDefaults.standard.set(true, forKey: "agentEnabled") }
        } catch { errorMessage = error.localizedDescription; agentStatus = "连接失败" }
    }
    func stopAgent() { server?.stop(); server = nil; agentStatus = "未开启"; UserDefaults.standard.set(false, forKey: "agentEnabled") }
    #endif
}

struct EventArchive: Codable {
    var format: String
    var version: Int
    var exportedAt: Date
    var events: [ChangeEvent]
    var images: [String:Data]
    static func bodies(_ events: [ChangeEvent]) -> [String] {
        events.flatMap { $0.changes.compactMap { $0.fields["notes"]?.string } }
    }
}
