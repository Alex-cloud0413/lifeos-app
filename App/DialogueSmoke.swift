#if DAYLINE_LOCAL
import Foundation
import SwiftData

/// Runs inside the real Preview client. A fresh, explicitly designated store
/// and command-line flag are both required. No keychain or model is contacted.
@MainActor enum DialogueSmoke {
    private static var started = false
    private static var report = [String]()

    static func run() async {
        guard !started, ProcessInfo.processInfo.arguments.contains("--dialogue-smoke"),
              let path = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"], !path.isEmpty else { return }
        started = true
        let destination = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("smoke.txt")
        do {
            try await verify()
            report.append("PASS DialogueSmoke")
        } catch {
            report.append("FAIL " + error.localizedDescription)
        }
        do { try (report.joined(separator: "\n") + "\n").write(to: destination, atomically: true, encoding: .utf8) }
        catch { print("DialogueSmoke output failed: \(error.localizedDescription)") }
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw CommandError("smoke_failure", message) }
    }

    private static func verify() async throws {
        let app = FinanceRuntime.shared
        let store = DaylineStore.shared
        guard let container = app.container, store.ready, !store.cloudEnabled, store.projection.tasks.isEmpty else {
            throw CommandError("fixture", "需要空白的离线预览库。")
        }
        let context = container.mainContext
        let reviews = app.reviews
        app.maintain()
        reviews.attach(context)
        try check(try context.fetchCount(FetchDescriptor<TxRecord>()) == 0, "预览账本已有记录。")
        try check(try context.fetchCount(FetchDescriptor<DialogueThread>()) == 0, "预览对话库已有记录。")
        try check(reviews.account == "preview" && reviews.archive.active.isEmpty && !reviews.approved,
                  "需要未授权的空白预览复盘库。")

        let first = DialogueThread(name: "会话一")
        let second = DialogueThread(name: "会话二")
        context.insert(first)
        context.insert(second)
        try context.save()
        first.name = "已重命名"
        try context.save()
        let inspector = ModelContext(container)
        let threads = try inspector.fetch(FetchDescriptor<DialogueThread>())
        try check(threads.count == 2 && threads.contains { $0.name == "已重命名" }, "多会话重命名回读不一致。")

        func transcript(_ thread: DialogueThread) throws -> [DialogueMessage] {
            let key = thread.key
            return try context.fetch(FetchDescriptor<DialogueMessage>(
                predicate: #Predicate { $0.thread == key }, sortBy: [SortDescriptor(\.sent)]))
        }
        func send(_ text: String, in thread: DialogueThread, id: String? = nil) async throws -> DialogueReply {
            let prior = try transcript(thread)
            let input = DialogueMessage(thread: thread.key, body: text, mine: true)
            context.insert(input)
            try context.save()
            let result = try await DialogueEngine.answer(text, id: id ?? input.key, history: prior,
                                                         reviews: reviews, context: context)
            if result.pending == nil {
                let answer = DialogueMessage(thread: thread.key, body: result.text)
                answer.evidence = result.sources
                answer.event = result.event
                answer.financial = result.ledger
                answer.target = result.target
                context.insert(answer)
                try context.save()
            }
            return result
        }
        func active() throws -> [TxRecord] {
            try context.fetch(FetchDescriptor<TxRecord>()).filter(\.isActiveTransaction)
        }
        let fact = "记账保留项目简称"
        _ = try await send("记住：" + fact, in: first)
        guard var preference = reviews.archive.active.first(where: { $0.text == fact && $0.preference }) else {
            throw CommandError("preference", "长期偏好未写入。")
        }
        let recalled = try await send("我的偏好有哪些？", in: second)
        try check(recalled.text.contains(fact), "新会话无法读取长期偏好。")
        let untouched = try transcript(second).count
        try DialogueArchive.discard(first, in: context)
        try check(try transcript(first).isEmpty && first.name.isEmpty && first.removed != nil, "删除会话后原文仍可读取。")
        context.insert(DialogueMessage(thread: first.key, body: "离线迟到的旧消息"))
        try context.save()
        try DialogueArchive.cleanLateArrivals(in: context)
        try check(try transcript(first).isEmpty && transcript(second).count == untouched, "迟到消息重现或误删其他会话。")
        let reloaded = ReviewStore()
        reloaded.attach(inspector)
        try check(reloaded.archive.active.contains { $0.text == fact }, "删除来源会话后长期偏好丢失。")
        preference.deleted = true
        reviews.saveRule(preference)
        let afterDeletion = try await send("我的偏好有哪些？", in: second)
        let checked = ReviewStore()
        checked.attach(inspector)
        try check(!afterDeletion.text.contains(fact) && !checked.archive.active.contains { $0.text == fact },
                  "删除偏好后仍被引用。")
        report.append("PASS A07 本地多会话、新建与改名、跨会话偏好、删除原文、迟到消息清理、单独删除偏好及重新读盘")

        let requestID = UUID().uuidString
        let lunch = try await send("记一笔午饭 35 元", in: second, id: requestID)
        try check(lunch.event == requestID && lunch.ledger && lunch.pending == nil, "明确记账失败 " + lunch.text)
        let retry = try await send("记一笔午饭 35 元", in: second, id: requestID)
        let rows = try active()
        try check(rows.count == 1 && rows.first?.amount == 35 && retry.target == lunch.target, "重试重复记账。")
        let edited = try await send("把刚才那笔改成 38 元", in: second)
        try check(try active().first?.amount == 38 && edited.event != nil, "明确修改失败 " + edited.text)
        let readback = try await send("今天生活账本实际付了多少钱？", in: second)
        try check(readback.text.contains("38.00") && !readback.sources.isEmpty, "对话查账无法核对金额 " + readback.text)
        _ = try DialogueEngine.execute(.init(command: "ledger.undo", id: edited.event))
        try check(try active().first?.amount == 35, "对话修改撤销后金额不符。")
        _ = try DialogueEngine.execute(.init(command: "ledger.undo", id: lunch.event))
        try check(try active().isEmpty, "撤销后仍有有效旧账目。")
        report.append("PASS A08 内置对话明确记账、同请求重试、指代修改、实付及证据查询、两步撤销")

        _ = try await send("记一笔午饭 21 元", in: second)
        let singleMatch = try await send("把全部午饭账目改为 45 元", in: second)
        try check(singleMatch.pending != nil, "批量指令仅匹配一笔时未预览。")
        try check(try active().map(\.amount) == [21], "未确认的批量指令变更了单笔账目。")
        _ = try await send("记一笔午饭 32 元", in: second)
        let ambiguous = try await send("把那笔午饭改成 39 元", in: second)
        let batch = try await send("把全部午饭账目改为 45 元", in: second)
        let deletion = try await send("删除账目全部午饭", in: second)
        try check(ambiguous.event == nil && ambiguous.pending == nil && ambiguous.text.contains("多笔"), "未识别歧义。")
        try check(batch.pending != nil && deletion.pending != nil, "批量修改或删除没有要求确认。")
        try check(try active().map(\.amount).sorted() == [21, 32], "取消预览后账目发生变化。")
        let share = TxRecord(amount: 100, type: .expense, categoryName: "其他", categoryIcon: "📚", note: "书籍分期",
                             installmentGroupID: UUID(), installmentIndex: 1, installmentCount: 2)
        share.setPayment(.installment)
        context.insert(share)
        try context.save()
        let payment = try await send("把书籍分期标记为已付款", in: second)
        guard let confirmed = payment.pending else { throw CommandError("payment", "付款未预览 " + payment.text) }
        try check(share.paidAt == nil, "确认前修改了付款记录。")
        let applied = try DialogueEngine.execute(confirmed)
        try check(applied.event != nil && share.paidAt != nil, "付款确认未生效。")
        report.append("PASS A08 同名多笔要求澄清，批量修改、删除、付款取消时均无变更，确认后才更新付款记录")

        let task = try await send("添加任务 今天 核对账本", in: second)
        guard let target = task.target else { throw CommandError("task", "新增任务失败 " + task.text) }
        let edit = try await send("把任务核对账本改名为核对明细", in: second)
        try check(edit.target == target && store.projection.records[target]?.title == "核对明细", "任务改名不一致。")
        let removal = try await send("删除任务核对明细", in: second)
        try check(removal.pending != nil && store.projection.records[target]?.trashed == false, "任务删除未预览。")
        let completion = try await send("完成任务核对明细", in: second)
        try check(completion.target == target && store.projection.records[target]?.completed == true, "任务勾选未生效。")
        _ = try DialogueEngine.execute(.init(command: "event.undo", id: completion.event))
        try check(store.projection.records[target]?.completed == false, "撤销勾选失败。")
        report.append("PASS A08 对话新增任务、修改、删除预览、勾选和撤回")
    }
}
#endif
