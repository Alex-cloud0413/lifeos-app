import Foundation
import SwiftData
import CryptoKit

/// Both input paths use the same validation, preview, commit and undo rules.
/// A confirmation is single-use, local to this running process, and binds the
/// proposed patch and all of its target versions.
@MainActor
enum LedgerCommands {
    private static var previews = [String: (signature: String, expires: Date)]()
    private static let writable: Set<String> = ["amount", "cents", "type", "note", "category", "subcategory", "ledger", "date"]
    private static let json: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static func run(_ request: AgentRequest, in context: ModelContext, didSave: () -> Void = {}) -> AgentResponse {
        do {
            return try execute(request, context: context, didSave: didSave)
        } catch let failure as CommandError {
            return AgentResponse(ok: false, message: failure.message, errorCode: failure.code)
        } catch {
            return AgentResponse(ok: false, message: "无法读写账本，请核对操作历史后重试。", errorCode: "ledger_store")
        }
    }

    private static func digest<T: Encodable>(_ value: T) throws -> String {
        SHA256.hash(data: try json.encode(value)).map { String(format: "%02x", $0) }.joined()
    }

    /// Capture all mutable transactional values, including the original raw
    /// payment and FX details. Never detach legacy account relationships.
    private struct Snapshot: Codable {
        let id: String
        let amount: Double
        let type: String
        let category: String
        let icon: String
        let subcategory: String
        let note: String
        let date: Date
        let book: String?
        let allocation: String?
        let foreign: String?
        let deleted: Date?

        init(_ tx: TxRecord) {
            id = tx.reviewID
            amount = tx.amount
            type = tx.typeRaw
            category = tx.categoryName
            icon = tx.categoryIcon
            subcategory = tx.subcategoryName
            note = tx.note
            date = tx.date
            book = tx.bookID
            allocation = tx.allocationRaw
            foreign = tx.foreignAmountRaw
            deleted = tx.deletedAt
        }

        func restore(_ tx: TxRecord) {
            tx.amount = amount
            tx.typeRaw = type
            tx.categoryName = category
            tx.categoryIcon = icon
            tx.subcategoryName = subcategory
            tx.note = note
            tx.date = date
            tx.bookID = book
            tx.allocationRaw = allocation
            tx.foreignAmountRaw = foreign
            tx.deletedAt = deleted
        }
    }

    private static func record(_ tx: TxRecord) throws -> Record {
        guard let cents = Int(exactly: (tx.amount * 100).rounded()) else {
            throw CommandError("invalid_amount", "账目金额超出可读取的范围，请核对原记录。")
        }
        var fields: [String: Value] = [
            "title": .string(tx.note.isEmpty ? tx.displayCategory : tx.note),
            "date": .date(tx.date), "amount": .string(String(format: "%.2f", tx.amount)),
            "cents": .number(cents),
            "category": .string(tx.categoryName), "subcategory": .string(tx.subcategoryName),
            "ledger": .string(tx.ledgerKey), "note": .string(tx.note),
            "type": .string(tx.type == .expense ? "expense" : "income"),
            "trashed": .flag(tx.isTrashed)
        ]
        if tx.isInstallment {
            fields["paymentMode"] = .string(tx.paymentMode.rawValue)
            fields["paidAt"] = .date(tx.paidAt ?? tx.prepaidDate)
            fields["installment"] = .number(tx.installmentIndex)
        }
        return Record(id: tx.reviewID, kind: "ledger", fields: fields, revision: try digest(Snapshot(tx)))
    }

    private static func require(_ condition: Bool, _ explanation: String = "账本参数无效，未执行操作。") throws {
        guard condition else { throw CommandError("invalid_ledger_request", explanation) }
    }

    private static func execute(_ request: AgentRequest, context: ModelContext,
                                didSave: () -> Void) throws -> AgentResponse {
        let op = request.command
        var patch = request.fields
        let proof = patch.removeValue(forKey: "confirmation")?.string
        try require(request.version == 1 && (1...200).contains(request.requestID.utf8.count))
        let allFields = Set(patch.keys)
        switch op {
        case "ledger.list", "ledger.get", "ledger.history":
            try require(proof == nil)
            return try query(request, context: context)
        case "ledger.add":
            try require(request.id == nil && request.expectedRevision == nil && allFields.isSubset(of: writable))
            try require(patch["amount"] != nil || patch["cents"] != nil, "请提供记账金额。")
        case "ledger.update":
            try require(!allFields.isDisjoint(with: writable) && allFields.isSubset(of: writable.union(["ids"])))
        case "ledger.delete":
            try require(allFields.isSubset(of: ["ids"]))
        case "ledger.pay":
            try require(allFields.isSubset(of: ["ids", "paid", "date"]))
            try require(patch["paid"]?.flag != nil, "请明确指定已付款或未付款。")
        case "ledger.undo":
            try require(request.id != nil && patch.isEmpty)
        default: throw CommandError("unsupported", "未知的账本指令。")
        }
        var normalized = request
        normalized.fields = patch
        let fingerprint = try digest(normalized)
        let all = try context.fetch(FetchDescriptor<TxRecord>()).filter { !$0.isReviewMetadata }
        let map = Dictionary(grouping: all, by: \.reviewID)
        func lookup(_ id: String, includingTrash: Bool = false) throws -> TxRecord {
            guard let group = map[id], !group.isEmpty else { throw CommandError("not_found", "未找到账目。") }
            guard group.count == 1 else { throw CommandError("ambiguous_ledger_entry", "存在多笔同标识账目，请先核对。") }
            guard includingTrash || !group[0].isTrashed else { throw CommandError("in_trash", "账目已在最近删除中。") }
            return group[0]
        }
        func operation(_ id: String) throws -> LedgerOperation? {
            let descriptor = FetchDescriptor<LedgerOperation>(predicate: #Predicate { $0.identifier == id })
            let hits = try context.fetch(descriptor)
            guard hits.count <= 1 else { throw CommandError("request_conflict", "操作历史出现冲突，请先核对。") }
            return hits.first
        }
        if let previous = try operation(request.requestID) {
            guard previous.fingerprint == fingerprint else {
                throw CommandError("request_conflict", "这个操作 ID 已用于其他指令。")
            }
            let rows = previous.targets.compactMap { try? lookup($0, includingTrash: true) }
            return AgentResponse(message: "此前已保存，没有重复执行。", records: try rows.map(record), eventID: previous.identifier)
        }
        // This handler is synchronous on MainActor. Do not incidentally commit
        // or roll back an unrelated editor's uncommitted changes.
        guard !context.hasChanges else { throw CommandError("ledger_busy", "请等待当前账目保存后重试。") }
        var targets: [TxRecord]
        var originalOperation: LedgerOperation?
        var undoRows: [Snapshot] = []
        if op == "ledger.undo" {
            guard let previous = try operation(request.id ?? ""), previous.command != op, previous.undoneBy == nil else {
                throw CommandError("cannot_undo", "未找到可撤销的操作，或该操作已经撤销。")
            }
            targets = try previous.targets.map { try lookup($0, includingTrash: true) }
            let revisions = try targets.map { try digest(Snapshot($0)) }
            guard revisions == previous.revisions else {
                throw CommandError("revision_conflict", "账目已有后续变化，未覆盖新内容。")
            }
            undoRows = try JSONDecoder().decode([Snapshot].self, from: previous.snapshot)
            try require(previous.command == "ledger.add" || undoRows.map(\.id) == previous.targets)
            originalOperation = previous
        } else if op == "ledger.add" {
            targets = []
        } else {
            let ids = patch.removeValue(forKey: "ids")
            try require((ids == nil) != (request.id == nil), "每次请指定单个 ID 或一组 ID。")
            let keys = request.id.map { [$0] } ?? ids?.strings ?? []
            try require((1...100).contains(keys.count) && Set(keys).count == keys.count)
            targets = try keys.map { try lookup($0) }
        }
        let before = targets.map(Snapshot.init)
        if let revision = request.expectedRevision {
            guard before.count == 1, try digest(before[0]) == revision else {
                throw CommandError("revision_conflict", "账目已变化，请重新读取。")
            }
        }
        if op == "ledger.pay" {
            try require(targets.allSatisfy { $0.isInstallment && $0.paymentMode == .installment && !$0.isSubscription },
                        "只能修改已确定为分期付款的期次。")
            if let value = patch["date"] {
                try require(patch["paid"] == .flag(true) && value.date.map { $0 <= Date() } == true, "实付日期无效。")
            }
        }
        // A batch remains a batch even if its filter matched just one record.
        if op == "ledger.delete" || op == "ledger.pay" || allFields.contains("ids") ||
            targets.count > 1 || originalOperation?.command == "ledger.pay" {
            // A repeated CLI invocation may get a new transport request ID.
            // The target versions and submitted values must remain identical.
            normalized.requestID = ""
            let signature = try digest([digest(normalized), digest(before)])
            previews = previews.filter { $0.value.expires > Date() }
            guard let proof, previews.removeValue(forKey: proof)?.signature == signature else {
                let token = UUID().uuidString
                if previews.count >= 128 { previews.removeAll() }
                previews[token] = (signature, Date().addingTimeInterval(300))
                let action: String
                switch op {
                case "ledger.delete": action = "移到最近删除"
                case "ledger.pay": action = patch["paid"] == .flag(true) ? "标为已付款" : "取消付款标记"
                case "ledger.undo": action = "撤销变更"
                default: action = "批量修改"
                }
                return AgentResponse(ok: false, message: "将对 \(targets.count) 笔账目执行「\(action)」，请核对后确认。",
                                     records: try targets.map(record), eventID: token, errorCode: "confirmation_required")
            }
        }

        do {
            let now = Date()
            switch op {
            case "ledger.add":
                let tx = TxRecord(amount: 0, type: .expense, categoryName: "其他", categoryIcon: "💸")
                try apply(patch, to: tx, in: context, new: true)
                tx.markForReview(at: now, newEntry: true)
                var details = AllocationDetails(raw: tx.allocationRaw)
                details.entryID = "agent." + (try digest(request.requestID))
                tx.allocationRaw = details.encoded
                guard map[tx.reviewID] == nil else { throw CommandError("request_conflict", "流水已存在，请等待操作历史同步。") }
                context.insert(tx)
                targets = [tx]
            case "ledger.update":
                for tx in targets {
                    tx.markForReview(at: now)
                    try apply(patch, to: tx, in: context, new: false)
                }
            case "ledger.delete":
                for tx in targets { tx.deletedAt = now }
            case "ledger.pay":
                for tx in targets {
                    tx.markForReview(at: now)
                    tx.setPayment(.installment, paid: patch["paid"] == .flag(true) ? patch["date"]?.date ?? now : nil)
                }
            case "ledger.undo":
                if originalOperation?.command == "ledger.add" {
                    for tx in targets { tx.deletedAt = now }
                } else {
                    for (snapshot, tx) in zip(undoRows, targets) { snapshot.restore(tx) }
                }
                originalOperation?.undoneBy = request.requestID
            default: throw CommandError("unsupported", "未知的账本指令。")
            }
            let after = try targets.map(record)
            let saved = LedgerOperation(identifier: request.requestID, command: op, fingerprint: fingerprint,
                                        targets: after.map(\.id), snapshot: try json.encode(before), revisions: after.map(\.revision))
            context.insert(saved)
            try context.save()
            didSave()
            return AgentResponse(message: op == "ledger.undo" ? "已撤销。" : "已保存 \(after.count) 笔账目。",
                                 records: after, eventID: request.requestID)
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func apply(_ patch: [String: Value], to tx: TxRecord, in context: ModelContext, new: Bool) throws {
        let moneyFields = ["amount", "cents", "type", "date"]
        if (tx.isSubscription || tx.isInstallment || tx.foreignAmountRaw != nil) && moneyFields.contains(where: { patch[$0] != nil }) {
            throw CommandError("linked_entry", "订阅、分期或外币的金额、类型和日期需在原记录中核对编辑。")
        }
        try require(patch["amount"] == nil || patch["cents"] == nil)
        if let raw = patch["amount"] {
            let amount = raw.string ?? raw.number.map { String($0) } ?? ""
            guard amount.range(of: #"^[0-9]{1,9}(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
                  let value = Double(amount), value.isFinite, value > 0 else {
                throw CommandError("invalid_amount", "人民币金额须大于零、小于十亿元且最多两位小数。")
            }
            tx.amount = value
        }
        if let raw = patch["cents"] {
            guard let cents = raw.number, (1..<100_000_000_000).contains(cents) else {
                throw CommandError("invalid_amount", "请提供有效的整数分金额。")
            }
            tx.amount = Double(cents) / 100
        }
        for key in ["type", "note", "category", "subcategory", "ledger"] {
            if let value = patch[key] { try require(value.string.map { $0.utf8.count <= 4096 } == true) }
        }
        if let date = patch["date"] {
            guard let value = date.date else { throw CommandError("invalid_date", "记账日期无效。") }
            tx.date = value
        }
        if let note = patch["note"]?.string { tx.note = note }
        if let ledger = patch["ledger"]?.string {
            try require(["life", "business", "work"].contains(ledger), "请指定生活或个人事业。")
            tx.ledgerKey = ledger == "business" ? "work" : ledger
        }
        let previousType = tx.type
        if let type = patch["type"]?.string {
            try require(["expense", "income", "支出", "收入"].contains(type))
            tx.type = ["income", "收入"].contains(type) ? .income : .expense
        }
        if new || patch["category"] != nil || patch["subcategory"] != nil || previousType != tx.type {
            let name = patch["category"]?.string ?? (previousType != tx.type ? "其他" : tx.categoryName)
            let available = try context.fetch(FetchDescriptor<CategoryModel>()).filter {
                $0.isTopLevel && !$0.isArchived && $0.type == tx.type
            }
            if let parent = available.first(where: { $0.matches(name) }) {
                let child = patch["subcategory"]?.string ?? (tx.categoryName == parent.name ? tx.subcategoryName : "")
                let sub = parent.sortedChildren.first(where: { !$0.isArchived && $0.matches(child) })
                try require(child.isEmpty || sub != nil, "子分类不存在，请核对。")
                tx.categoryName = parent.name
                tx.categoryIcon = parent.icon
                tx.subcategoryName = sub?.name ?? ""
            } else if name == "其他" && (patch["subcategory"]?.string ?? "").isEmpty {
                tx.categoryName = name
                tx.categoryIcon = tx.type == .expense ? "💸" : "🪙"
                tx.subcategoryName = ""
            } else {
                throw CommandError("unknown_category", "账本中没有这个分类，请核对分类名称。")
            }
        }
    }

    private static func query(_ request: AgentRequest, context: ModelContext) throws -> AgentResponse {
        let fields = request.fields
        let limit = fields["limit"]?.number ?? 50
        let offset = fields["offset"]?.number ?? 0
        try require((1...300).contains(limit) && offset >= 0)
        if request.command == "ledger.history" {
            try require(Set(fields.keys).isSubset(of: ["offset", "limit"]))
            let rows = try context.fetch(FetchDescriptor<LedgerOperation>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
            let page = rows.filter { request.id == nil || $0.targets.contains(request.id ?? "") }.dropFirst(offset).prefix(limit)
            return AgentResponse(records: page.map { item in
                Record(id: item.identifier, kind: "ledgerOperation", fields: [
                    "command": .string(item.command), "title": .string(item.command), "ids": .strings(item.targets),
                    "date": .date(item.createdAt), "undone": .flag(item.undoneBy != nil)
                ], revision: item.fingerprint)
            })
        }
        try require(Set(fields.keys).isSubset(of: ["search", "ledger", "from", "until", "limit", "offset", "type"]))
        try require(request.command != "ledger.get" || request.id != nil)
        let from = fields["from"]?.date ?? .distantPast
        let until = fields["until"]?.date ?? .distantFuture
        try require(from < until && ["from", "until"].allSatisfy { fields[$0] == nil || fields[$0]?.date != nil })
        let search = fields["search"]?.string ?? ""
        let ledger = fields["ledger"]?.string
        let type = fields["type"]?.string
        let all = try context.fetch(FetchDescriptor<TxRecord>(sortBy: [SortDescriptor(\.date, order: .reverse),
                                                                     SortDescriptor(\.createdAt, order: .reverse)]))
        let rows = all.filter { tx in
            guard tx.isActiveTransaction, tx.date >= from, tx.date < until,
                  request.id == nil || request.id == tx.reviewID,
                  ledger == nil || tx.ledgerKey == (ledger == "business" ? "work" : ledger),
                  type == nil || type == (tx.type == .expense ? "expense" : "income") else { return false }
            return search.isEmpty || [tx.note, tx.categoryName, tx.subcategoryName].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        if request.command == "ledger.get", rows.count != 1 {
            throw CommandError("not_found", "未找到唯一的有效账目。")
        }
        let page = rows.dropFirst(offset).prefix(limit)
        return AgentResponse(message: "匹配 \(rows.count) 笔，返回 \(page.count) 笔。", records: try page.map(record))
    }
}
