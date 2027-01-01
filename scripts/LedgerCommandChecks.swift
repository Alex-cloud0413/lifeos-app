import Foundation
import SwiftData

/// Uses a fresh on-disk store to exercise reopen/retry and edit conflicts.
/// No production containers, user defaults, credentials or network calls.
@main
@MainActor
struct LedgerCommandChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Ledger-QA-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let schema = Schema([TxRecord.self, CategoryModel.self, SubscriptionModel.self, AccountModel.self,
                             LedgerModel.self, LedgerOperation.self])
        let config = ModelConfiguration("LedgerQA", schema: schema, url: root.appendingPathComponent("fixture.store"),
                                        cloudKitDatabase: .none)
        func openFixture() throws -> ModelContainer {
            let store = try ModelContainer(for: schema, configurations: [config])
            store.mainContext.autosaveEnabled = false
            return store
        }
        let add = AgentRequest(command: "ledger.add", requestID: "AI-lunch", fields: [
            "note": .string("午饭"), "amount": .string("35.00"), "category": .string("餐饮")
        ])
        var id = ""
        do {
            let fixture = try openFixture()
            let context = fixture.mainContext
            try CategoryModel.seedDefaultsIfNeeded(context)
            let response = LedgerCommands.run(add, in: context)
            precondition(response.ok && response.records.count == 1, response.message)
            id = response.records[0].id
            let saved = try context.fetch(FetchDescriptor<TxRecord>())
            precondition(saved.count == 1 && saved[0].amount == 35 && saved[0].reviewEditedAt != nil)
        }
        let fixture = try openFixture()
        let context = fixture.mainContext
        var saves = 0
        @discardableResult
        func run(_ q: AgentRequest, _ error: String? = nil) -> AgentResponse {
            let result = LedgerCommands.run(q, in: context) { saves += 1 }
            precondition(result.errorCode == error && result.ok == (error == nil),
                         "unexpected \(q.command), \(String(describing: result.errorCode)) / \(result.message)")
            return result
        }
        func get(_ id: String) -> Record {
            run(AgentRequest(command: "ledger.get", id: id)).records[0]
        }
        func confirmed(_ q: AgentRequest) -> AgentRequest {
            let preview = run(q, "confirmation_required")
            precondition(!preview.records.isEmpty && preview.eventID != nil)
            var copy = q
            copy.fields["confirmation"] = .string(preview.eventID!)
            return copy
        }
        precondition(run(add).records.first?.id == id && saves == 0)
        var conflict = add
        conflict.fields["amount"] = .string("41")
        run(conflict, "request_conflict")
        precondition(run(AgentRequest(command: "ledger.list")).records.count == 1)
        _ = confirmed(AgentRequest(command: "ledger.update", fields: [
            "ids": .strings([id]), "amount": .string("51")
        ]))
        precondition(get(id)["amount"].string == "35.00" && saves == 0)
        print("PASS A08 批量指令仅命中一笔也需确认，预览时不变更金额")
        print("PASS A08 持久化重开后相同请求不重记，拒绝 ID 冲突，保留逐笔复盘标记")

        var edit = AgentRequest(command: "ledger.update", id: id, expectedRevision: get(id).revision,
                                fields: ["cents": .number(3800)])
        let edited = run(edit)
        precondition(get(id)["amount"].string == "38.00")
        edit.requestID = "staleEdit"
        run(edit, "revision_conflict")
        run(AgentRequest(command: "ledger.undo", id: add.requestID), "revision_conflict")
        run(AgentRequest(command: "ledger.undo", id: edited.eventID))
        precondition(get(id)["amount"].string == "35.00")
        run(AgentRequest(command: "ledger.undo", id: add.requestID))
        precondition(run(AgentRequest(command: "ledger.list")).records.isEmpty)
        print("PASS A08 明确指令直接记账、修改和回读，可逐步撤销，冲突时保护后续修改")

        var other = add
        other.requestID = "CLI-lunch"
        let first = run(other).records[0]
        other.requestID = "CLI-dinner"
        other.fields["note"] = .string("晚饭")
        other.fields["ledger"] = .string("business")
        let second = run(other).records[0]
        let result = run(AgentRequest(command: "ledger.list", fields: ["ledger": .string("life")]))
        precondition(result.records.map(\.id) == [first.id])
        run(AgentRequest(command: "ledger.update", fields: ["note": .string("不明确")]), "invalid_ledger_request")
        let preview = confirmed(AgentRequest(command: "ledger.update", fields: [
            "ids": .strings([first.id, second.id]), "category": .string("购物")
        ]))
        precondition(get(first.id)["category"].string == "餐饮")
        run(preview)
        precondition(get(first.id)["category"].string == "购物" && get(second.id)["category"].string == "购物")
        run(confirmed(AgentRequest(command: "ledger.undo", id: preview.requestID)))
        precondition(get(first.id)["category"].string == "餐饮" && get(second.id)["category"].string == "餐饮")
        let deletion = AgentRequest(command: "ledger.delete", id: second.id)
        let stale = confirmed(deletion)
        precondition(!get(second.id).trashed)
        run(AgentRequest(command: "ledger.update", id: second.id, fields: ["note": .string("已修改")]))
        run(stale, "confirmation_required")
        precondition(!get(second.id).trashed)
        run(confirmed(deletion))
        run(AgentRequest(command: "ledger.get", id: second.id), "not_found")
        run(AgentRequest(command: "ledger.undo", id: deletion.requestID))
        precondition(get(second.id)["note"].string == "已修改")
        print("PASS A08 两个账本查询、批量预览与撤销、删除取消、过期预览拒绝、删除后恢复")

        let row = TxRecord(amount: 10, type: .expense, categoryName: "其他", categoryIcon: "💸",
                           installmentGroupID: UUID(), installmentIndex: 1, installmentCount: 2)
        row.setPayment(.installment)
        context.insert(row)
        try context.save()
        let pay = confirmed(AgentRequest(command: "ledger.pay", id: row.reviewID, fields: ["paid": .flag(true)]))
        precondition(row.paidAt == nil)
        run(pay)
        let actual = row.paidAt
        precondition(actual != nil)
        run(pay)
        precondition(row.paidAt == actual)
        run(confirmed(AgentRequest(command: "ledger.undo", id: pay.requestID)))
        precondition(row.paidAt == nil)
        let bad = confirmed(AgentRequest(command: "ledger.update", fields: [
            "ids": .strings([first.id, row.reviewID]), "amount": .string("36.33")
        ]))
        run(bad, "linked_entry")
        precondition(get(first.id)["amount"].string == "35.00")
        run(AgentRequest(command: "ledger.add", fields: ["amount": .string("0.001")]), "invalid_amount")
        let history = run(AgentRequest(command: "ledger.history"))
        precondition(history.records.count == saves + 1)
        print("PASS A08 付款标记预览、确认、重试、撤销，失败批次整体回滚，操作历史一致")
        row.amount = Double.greatestFiniteMagnitude
        run(AgentRequest(command: "ledger.list"), "invalid_amount")
        context.rollback()
        print("PASS A08 异常旧账金额无法转换为整数分时返回错误")
    }
}
