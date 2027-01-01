import Foundation

/// Fixtures use only the local CloudKit adapter, fake model and transient task projection.
@main @MainActor
struct LifeReviewChecks {
    static func main() async throws {
        try ReviewChecks.main()
        #if PHONE_LEDGER_TESTS
        try await ReviewChecks.phoneLedgerPages()
        #endif
        try await ReviewClientChecks.main()
        try await ReviewCloudChecks.main()
        try await reviewWorkflow()
        try await consent()
    }

    static func reviewWorkflow() async throws {
        let now = ReviewChecks.date(2027, 11, 1, 9) // Monday, first of a month.
        let friday = ReviewChecks.date(2027, 10, 29, 9)
        let saturday = ReviewChecks.date(2027, 10, 30, 9)
        let first = ReviewChecks.row(125, on: friday, "外语网课")
        let ledger = LedgerSnapshot(records: [first], subscriptions: [], now: now)
        var actions = Projection()
        func task(_ request: AgentRequest) throws {
            let prepared = try Commands.prepare(request, projection: actions, actor: "synthetic", now: friday)
            if let event = prepared.event { actions.apply(event) }
        }
        var legacy = ReviewArchive()
        legacy.profile.enabledAt = ReviewChecks.date(2024, 6, 12)
        legacy.profile.authorizationChanged = .now
        let oldReport = ReviewJob.report(.month, from: ReviewChecks.date(2027, 8, 1), to: ReviewChecks.date(2027, 9, 1))
        var completed = oldReport
        completed.scope = nil
        completed.state = .done
        completed.answer = ReviewAnswer(issue: false, title: "八月旧报告", detail: "关联已否认", suggestion: "", evaluations: [:])
        legacy.jobs[completed.id] = completed
        let oldEntry = ReviewJob.entry(ledger.events[0])
        legacy.jobs[oldEntry.id] = oldEntry
        var state = ReviewArchive()
        state.inherit(legacy)
        let imported = state
        state.inherit(legacy)
        state.enqueue(ledger)
        precondition(imported == state && state.profile.enabledAt == nil)
        precondition(state.jobs[completed.id]?.answer == completed.answer && state.jobs.values.allSatisfy { $0.state != .queued })
        print("PASS A10: repeated archived report import, no authorization/replay of previous requests")

        state.profile.enabledAt = friday
        state.profile.approvedReceivers = "syntheticReceiver"
        state.profile.authorizationChanged = friday
        let entry = ReviewChecks.row(35, on: saturday, "午餐")
        let snapshot = LedgerSnapshot(records: [entry, first], subscriptions: [], now: now)
        state.enqueue(snapshot)
        let initialJobs = Set(state.jobs.keys)
        try task(AgentRequest(command: "task.add", requestID: "lesson", fields: [
            "title": .string("语法练习"), "notes": .string("练习资料 ![图](lifeos-image://sample) data:image/png;base64,secret"),
            "due": .date(friday)
        ]))
        try task(AgentRequest(command: "task.update", id: "task:lesson", fields: ["title": .string("语法复习")]))
        try task(AgentRequest(command: "task.complete", id: "task:lesson"))
        state.enqueue(snapshot)
        precondition(Set(state.jobs.keys) == initialJobs)
        let waiting = state.jobs.values.filter { $0.state == .queued }
        precondition(waiting.count == 3 && Set(waiting.map(\.kind)) == [.entry, .week, .month])
        let zone = LocalZone()
        let phone = ReviewCloud(database: zone)
        let mac = ReviewCloud(database: zone)
        _ = try await phone.read(create: true)
        try await phone.upload(state)
        _ = try await mac.read(create: false)
        let expired = try await mac.claim(waiting[0], receivers: nil)
        let otherReceiver = try await mac.claim(waiting[0], receivers: "different")
        precondition(expired == nil && otherReceiver == nil)
        var calls = [String: Int]()
        for job in waiting {
            for client in [phone, mac] {
                do {
                    _ = try await client.read(create: false)
                    guard var claimed = try await client.claim(job, receivers: "syntheticReceiver") else { continue }
                    calls[job.id, default: 0] += 1
                    let context = try state.reportContext(for: job, ledger: snapshot, projection: actions)
                    precondition(!context.prompt.contains("lifeos-image") && !context.prompt.contains("base64,secret"))
                    precondition(context.prompt.contains("语法复习") == job.isReport)
                    let answer = ReviewAnswer(issue: false, title: "回顾", detail: "已回顾", suggestion: "复习语法",
                                              proposedPrinciple: "每周回顾订阅", evaluations: [:])
                    let bytes = try JSONEncoder().encode(answer)
                    let envelope = try ReviewClientChecks.reply(String(decoding: bytes, as: UTF8.self))
                    claimed.answer = try ReviewTransport.answer(envelope, status: 200)
                    claimed.state = .done
                    state.jobs[job.id] = claimed
                    try await client.upload(state)
                } catch LocalZone.Conflict.changed {}
            }
        }
        precondition(calls.count == 3 && calls.values.allSatisfy { $0 == 1 })
        precondition(state.principles.isEmpty && actions.tasks.count == 1)
        print("PASS A04: one model result per entry/week/month across two synthetic clients, none for task changes")
        var job = ReviewJob.report(.custom, from: friday, to: now)
        let noActions = try state.reportContext(for: job, ledger: snapshot, projection: Projection())
        precondition(noActions.prompt.contains("本期没有可核对的任务记录") &&
                     noActions.prompt.contains("禁止计算完成率") &&
                     !noActions.prompt.contains("可查计划 0 次") &&
                     noActions.evidence.allSatisfy { !$0.id.hasPrefix("事-") })
        print("PASS: missing action data cannot be treated as inactivity or a completion rate")
        let before = try state.reportContext(for: job, ledger: snapshot, projection: actions)
        precondition(before.prompt.contains("八月旧报告") && before.prompt.contains("关联已否认"))
        let correction = ReviewRule(text: "该课程与练习无关", preference: true, correctsReport: oldReport.id)
        state.rules[correction.id] = correction
        let combined = try state.reportContext(for: job, ledger: snapshot, projection: actions)
        precondition(combined.prompt.contains(correction.text) && !combined.prompt.contains("关联已否认"))
        precondition(combined.evidence.contains { $0.summary.contains("语法复习") })
        precondition(combined.evidence.contains { $0.detail.contains("外语网课") })
        let linkedPayment = combined.evidence.first { $0.id.hasPrefix("账-") }!
        let linkedTask = combined.evidence.first { $0.id.hasPrefix("事-") }!
        let block = ReviewRule(text: "排除此项", preference: true, correctsReport: job.id,
                               excludedTaskID: linkedTask.id, excludedPaymentID: linkedPayment.id)
        state.rules[block.id] = block
        let corrected = try state.reportContext(for: job, ledger: snapshot, projection: actions)
        precondition(!corrected.evidence.contains { $0.id == linkedTask.id })
        precondition(corrected.evidence.contains { $0.id == linkedPayment.id })
        precondition(!corrected.prompt.contains("语法复习"))
        job.scope = .actions
        let action = try state.reportContext(for: job, ledger: snapshot, projection: actions)
        precondition(action.prompt.contains("语法复习") && !action.prompt.contains("外语网课"))
        job.scope = .finances
        let money = try state.reportContext(for: job, ledger: snapshot, projection: actions)
        precondition(!money.prompt.contains("语法复习") && money.prompt.contains("外语网课"))
        print("PASS A05: combined, finance, action, history, exclusion after correction and traceable evidence")
        let adopt = job.suggestionRequest(title: "回顾语法", date: now, notes: "报告原文")
        try task(adopt)
        try task(adopt)
        let saved = actions.records["task:" + adopt.requestID]
        precondition(saved?.title == "回顾语法" && saved?.notes == "报告原文")
        precondition(saved?.due == ReviewRange.calendar.startOfDay(for: now) && actions.tasks.count == 2)
        precondition(state.principles.isEmpty)
        let confirmed = ReviewRule(text: "每周回顾订阅")
        state.rules[confirmed.id] = confirmed
        precondition(state.principles == [confirmed.text])
        print("PASS A06: proposals and principles require acceptance; repeat adoption writes one stable task")
    }

    static func consent() async throws {
        let mock = "credential-mock-1234567890"
        let main = try ReviewCredential(ReviewEndpoint(.openAI), key: mock)
        let config = ReviewConfiguration(daily: main, monthly: nil)
        let digest = config.consentDigest(account: "test")
        var original = ReviewArchive()
        original.profile.approvedReceivers = digest
        original.profile.enabledAt = .now
        original.profile.authorizationChanged = .now
        let zone = LocalZone()
        let mac = ReviewCloud(database: zone)
        let phone = ReviewCloud(database: zone)
        _ = try await mac.read(create: true)
        try await mac.upload(original)
        var second = try await phone.read(create: false)
        precondition(second.profile.approvedReceivers == digest && digest != nil)
        let other = try ReviewCredential(ReviewEndpoint(.deepSeek), key: mock)
        let changed = ReviewConfiguration(daily: other, monthly: nil)
        precondition(changed.consentDigest(account: "test") != digest && config.consentDigest(account: "another") != digest)
        let data = try JSONEncoder().encode(second)
        precondition(!String(decoding: data, as: UTF8.self).contains(mock))
        original.profile.approvedReceivers = nil
        original.profile.enabledAt = nil
        original.profile.authorizationChanged = .now
        try await mac.upload(original)
        second.merge(try await phone.read(create: false))
        precondition(second.profile.approvedReceivers == nil && second.profile.enabledAt == nil)
        print("PASS A09 (simulated): shared authorization, receiver/account isolation, revocation, credential-free backup; actual iCloud Keychain requires signed paired devices")
    }
}
