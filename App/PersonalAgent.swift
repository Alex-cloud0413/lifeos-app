#if os(macOS)
import AppKit
import Foundation

/// Local bounded transfers use the same authenticated socket as task commands.
/// No path supplied by a client is ever opened by the app.
@MainActor private final class AgentTransfers {
    static let shared = AgentTransfers()
    private var previews: [String: (request: Data, revisions: [String: String], expires: Date)] = [:]

    /// Private socket clients must preview destructive or bulk task mutations.
    /// In-app edits and the existing add-many workflow don't pass this gate.
    func preview(_ input: AgentRequest, projection: Projection, token: String?) throws -> AgentResponse? {
        if projection.eventIDs.contains(input.requestID) { return nil }
        let plan = try Commands.prepare(input, projection: projection, actor: "preview")
        guard let event = plan.event else { return plan.response }
        var request = input
        request.requestID = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(request)
        var ids = Set(event.changes.map(\.entity))
        if input.command == "task.trash" || input.fields["action"]?.string == "trash" {
            for id in Array(ids) {
                ids.formUnion(Structure.descendants(of: id, in: projection).map(\.id))
            }
        }
        let rows = ids.sorted().compactMap { projection.records[$0] }
        let revisions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.revision) })
        previews = previews.filter { $0.value.expires > Date() }
        if let token, let previous = previews.removeValue(forKey: token),
           previous.request == data, previous.revisions == revisions { return nil }
        if previews.count >= 128 { previews.removeAll() }
        let next = UUID().uuidString
        previews[next] = (data, revisions, Date().addingTimeInterval(300))
        let brief = rows.map { row in
            Record(id: row.id, kind: row.kind, fields: ["title": .string(String(row.title.prefix(128))),
                   "due": .date(row.due), "completed": .flag(row.completed)], revision: row.revision)
        }
        return AgentResponse(ok: false, message: "此操作将影响 \(rows.count) 项任务，请预览后确认。",
                             records: brief, eventID: next, errorCode: "confirmation_required")
    }

    var uploads: [String: (data: Data, expires: Date)] = [:]
    func append(_ request: AgentRequest) throws -> AgentResponse {
        uploads = uploads.filter { $0.value.expires > Date() }
        guard let key = request.id, UUID(uuidString: key) != nil,
              let bytes = request.fields["data"]?.string.flatMap({ Data(base64Encoded: $0) }),
              !bytes.isEmpty, bytes.count <= 450_000,
              let offset = request.fields["offset"]?.number,
              offset == (uploads[key]?.data.count ?? 0), offset + bytes.count <= 64 * 1024 * 1024,
              uploads.count < 3 || uploads[key] != nil else {
            throw CommandError("image_chunk", "图片片段无效、已过期或单张图片超过 64 MB。")
        }
        uploads[key, default: (Data(), Date())].data.append(bytes)
        uploads[key]?.expires = Date().addingTimeInterval(90)
        return AgentResponse(message: "已接收片段。")
    }
}

extension DaylineStore {
    func acceptAgent(_ request: AgentRequest) async throws -> AgentResponse {
        guard request.version == 1 else { throw CommandError("version", "不支持的协议。") }
        #if DEBUG && !DAYLINE_LOCAL
        if request.command == "latency.receipt", let run = UUID(uuidString: request.requestID) {
            let file = URL.documentsDirectory.appendingPathComponent("lifeos-\(run.uuidString)-latency.json")
            guard let data = try? Data(contentsOf: file),
                  let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  report["run"] as? String == run.uuidString, report["role"] as? String == "mac" else {
                return AgentResponse(message: "")
            }
            return AgentResponse(message: String(decoding: data, as: UTF8.self))
        }
        if request.command == "share.check" {
            return try MacImageInbox.shared.check(self)
        }
        if request.command == "cloud.check", let run = UUID(uuidString: request.requestID) {
            let info = await PersonalCloudProbe.check(run: run)
            return AgentResponse(message: String(decoding: try JSONEncoder().encode(info), as: UTF8.self))
        }
        #endif
        if request.command.hasPrefix("ledger.") { return LedgerCommands.run(request) }
        let transfer = AgentTransfers.shared
        if request.command == "image.chunk" { return try transfer.append(request) }
        let allowed: Set<String> = ["status", "history.list", "event.undo", "list.list", "list.add", "list.update", "trash.list",
            "task.add", "task.update", "task.get", "task.list", "task.complete", "task.reopen", "task.trash", "task.restore",
            "task.duplicate", "task.createBatch", "task.batch", "task.move", "task.reorder", "task.reschedule", "image.append", "image.read", "view.update"]
        let removed: Set<String> = ["tags", "priority", "progress", "directionID", "section", "sections", "folder", "itemType", "listType", "group", "status"]
        if request.command == "task.createBatch" {
            for item in request.fields["items"]?.strings ?? [] {
                let fields = try JSONDecoder().decode([String:Value].self, from: Data(item.utf8))
                if !removed.isDisjoint(with: fields.keys) { throw CommandError("unsupported", "批量任务包含个人版已移除的字段。") }
            }
        }
        guard allowed.contains(request.command), removed.isDisjoint(with: request.fields.keys) else {
            throw CommandError("unsupported", "此命令或字段不在个人版范围内。")
        }
        if ["task.trash", "task.batch", "task.reschedule"].contains(request.command) {
            var change = request
            let token = change.fields.removeValue(forKey: "confirmation")?.string
            try reload()
            if let preview = try transfer.preview(change, projection: projection, token: token) { return preview }
            return try execute(change, fromAgent: true)
        }
        if request.command == "image.append" || request.command == "image.read" {
            try reload()
            guard let id = request.id, let item = projection.records[id], item.kind == "task", !projection.isHidden(item) else {
                throw CommandError("not_found", "找不到图片所属任务。")
            }
            if request.command == "image.read" {
                if let revision = request.expectedRevision, revision != item.revision {
                    throw CommandError("revision_conflict", "图片所在任务已变化，请重新读取。")
                }
                let images = InlineImages.shared.identifiers(item.notes)
                guard let index = request.fields["index"]?.number, images.indices.contains(index),
                      let offset = request.fields["offset"]?.number, offset >= 0 else { throw CommandError("image_index", "图片序号无效。") }
                let url = try await InlineImages.shared.original(images[index])
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                try file.seek(toOffset: UInt64(offset))
                var response = AgentResponse(message: (try file.read(upToCount: 450_000) ?? Data()).base64EncodedString())
                response.sourceRevision = item.revision
                return response
            }
            guard let key = request.fields["transfer"]?.string,
                  let upload = transfer.uploads.removeValue(forKey: key), upload.expires > Date() else {
                throw CommandError("image_transfer", "请重新传输原图。")
            }
            if projection.eventIDs.contains(request.requestID) { return AgentResponse(records: [item], eventID: request.requestID) }
            if let revision = request.expectedRevision, revision != item.revision {
                throw CommandError("revision_conflict", "正文已更新，请重新读取。")
            }
            let text = NSMutableAttributedString(attributedString: RichDocument.read(item["richNotes"].string ?? "", plain: item.notes))
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            _ = try RichDocument.insert([upload.data], into: text, at: NSRange(location: text.length, length: 0))
            let (plain, rich) = RichDocument.serialized(text)
            return try execute(AgentRequest(command: "task.update", id: id, requestID: request.requestID, expectedRevision: item.revision,
                fields: ["notes": .string(plain), "richNotes": .string(rich)]), fromAgent: true)
        }
        return try execute(request, fromAgent: true)
    }
}
#endif
