import SwiftUI
import SwiftData
import CloudKit
import Combine
import UserNotifications
#if os(iOS)
import BackgroundTasks
import UIKit
#else
import AppKit
#endif

#if os(iOS)
// Fetch and materialize the history on a serial executor. Only immutable
// snapshot values cross back to the UI, never SwiftData model instances.
private actor LedgerHistoryReader {
    func read(_ container: ModelContainer) throws -> LedgerSnapshot {
        try Task.checkCancellation()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let records = try context.fetch(FetchDescriptor<TxRecord>())
        try Task.checkCancellation()
        return try LedgerSnapshot(records: records, subscriptions: context.fetch(FetchDescriptor<SubscriptionModel>()))
    }
}
#endif

@MainActor
final class ReviewStore: ObservableObject {
    static let refreshID = (Bundle.main.bundleIdentifier ?? "com.example.LifeOS.Personal") + ".review"
    @Published private(set) var archive = ReviewArchive()
    @Published private(set) var ledger = LedgerSnapshot(records: [], subscriptions: [])
    @Published private(set) var visible: [ReviewJob] = []
    @Published private(set) var status: String?
    @Published private(set) var account: String?
    @Published private(set) var busy = false
    @Published var notify = UserDefaults.standard.bool(forKey: "review.notify")
    @Published var setupAfterEnable = false
    private var cloud: ReviewCloud?
    private var context: ModelContext?
    private var pendingRefresh = false
    private var debounce: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var retryDelay = 8
    private var lastAttempt: Date = .distantPast
    #if os(iOS)
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    #endif
    private var importing = false
    private var localCorrupt = false
    private var checkedMoneyNoteHistory = false
    private var legacyReadIssue = false
    private var ledgerReady = false
    private var session = UUID()
    private var preview: Bool {
        #if DAYLINE_LOCAL
        return true
        #elseif DEBUG
        return ProcessInfo.processInfo.arguments.contains("--preview-data")
        #else
        return false
        #endif
    }
    var enabled: Bool { archive.profile.enabledAt != nil }
    var expectedIncome: Double? { archive.profile.expectedIncome(at: ledger.now, ledger: ledger) }
    var alerts: [ReviewJob] { visible.filter { !$0.isReport && $0.answer?.issue == true && !$0.dismissed } }
    var missing: [ReviewJob] {
        guard let first = ledger.earliest else { return [] }
        return archive.missing(since: first, now: ledger.now)
    }
    private var permitsAnalysis: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--lifeos-keychain-probe") || args.contains("--import-money-note") ||
           args.contains("--verify-money-note") { return false }
        #endif
        return !preview && !importing && !localCorrupt
    }
    private var authorizedConfig: ReviewConfiguration? {
        guard permitsAnalysis, let account, enabled,
              let config = try? ReviewClient.configuration(),
              let approved = archive.profile.approvedReceivers, approved == config.consentDigest(account: account) else { return nil }
        return config
    }
    var approved: Bool { authorizedConfig != nil }

    /// Chat uses the same destination and consent as reports; verify remote revocation before sending.
    func chat(prompt: String, system: String) async throws -> String {
        guard !preview else { throw ReviewClientError.preview }
        guard let account, authorizedConfig != nil else { throw ReviewClientError.consent }
        let check = ReviewCloud()
        guard try await check.identity() == account else { throw ReviewClientError.consent }
        let remote = try await check.read(create: false)
        guard self.account == account else { throw ReviewClientError.consent }
        archive.merge(remote)
        rebuild()
        guard persist(), let config = authorizedConfig, remote.profile.enabledAt != nil,
              remote.profile.approvedReceivers == archive.profile.approvedReceivers else { throw ReviewClientError.consent }
        let answer = try await ReviewTransport.chat(config.daily, prompt: prompt, system: system)
        guard self.account == account, approved else { throw ReviewClientError.consent }
        return answer
    }

    private var previewArchive: URL? {
        guard preview, let path = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"],
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("PersonalReview-Preview.json")
    }
    private var pendingImport: URL {
        URL.applicationSupportDirectory.appending(path: "LifeOS-Review-Import-" + AppConfiguration.cloudEnvironment + ".json")
    }
    func setImporting(_ flag: Bool) {
        importing = flag
        if !flag { refresh() }
    }

    func mergeLegacy(_ imported: ReviewArchive) throws {
        guard !localCorrupt else { throw CocoaError(.fileReadCorruptFile) }
        if !preview && account == nil {
            var pending = try readPending()
            pending.inherit(imported)
            try FileManager.default.createDirectory(at: pendingImport.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(pending).write(to: pendingImport, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let original = archive
        archive.inherit(imported)
        if account != nil && !persist() {
            archive = original
            throw CocoaError(.fileWriteUnknown)
        }
        rebuild()
    }

    private func readPending() throws -> ReviewArchive {
        guard FileManager.default.fileExists(atPath: pendingImport.path) else { return ReviewArchive() }
        return try JSONDecoder().decode(ReviewArchive.self, from: Data(contentsOf: pendingImport))
    }

    var canEdit: Bool { account != nil && !localCorrupt }
    private var url: URL? {
        account.map { URL.applicationSupportDirectory.appending(path: "PersonalReview-\(AppConfiguration.cloudEnvironment)-\($0).json") }
    }

    func attach(_ context: ModelContext) {
        self.context = context
        if preview {
            if account == nil, let saved = previewArchive, FileManager.default.fileExists(atPath: saved.path) {
                do { archive = try JSONDecoder().decode(ReviewArchive.self, from: Data(contentsOf: saved)) }
                catch { localCorrupt = true; status = "预览复盘文件无法读取，已停用修改。" }
            }
            account = "preview"
            readLedger()
            #if DEBUG || DAYLINE_LOCAL
            if ProcessInfo.processInfo.arguments.contains("--review-fixture"), archive.jobs.isEmpty {
                loadFixture()
            }
            #endif
            return
        }
        if cloud == nil { cloud = ReviewCloud() }
        refresh()
    }

    func accountChanged() {
        session = UUID()
        endBackgroundTime()
        worker?.cancel()
        retry?.cancel()
        worker = nil
        account = nil
        archive = ReviewArchive()
        visible = []
        localCorrupt = false
        checkedMoneyNoteHistory = false
        legacyReadIssue = false
        busy = false
        if let context { cloud = nil; attach(context) }
    }

    #if os(iOS)
    private let history = LedgerHistoryReader()
    #endif

    private func readLedger() {
        guard let context else { return }
        applyLedger(Result {
            try LedgerSnapshot(records: context.fetch(FetchDescriptor<TxRecord>()),
                               subscriptions: context.fetch(FetchDescriptor<SubscriptionModel>()))
        })
    }

    private func applyLedger(_ result: Result<LedgerSnapshot, Error>) {
        switch result {
        case .success(let snapshot):
            ledger = snapshot
            ledgerReady = true
            if enabled && permitsAnalysis {
                let count = archive.jobs.count
                archive.enqueue(ledger)
                if count != archive.jobs.count { persist() }
            }
            rebuild()
        case .failure:
            ledgerReady = false
            status = "暂时无法读取流水，稍后会重试。"
            retryLater()
        }
    }

    private func rebuild() {
        visible = archive.jobs.isEmpty ? [] : archive.relevant(ledger)
    }

    @discardableResult
    private func persist() -> Bool {
        if preview && previewArchive == nil { return true }
        guard let url = preview ? previewArchive : self.url, !localCorrupt else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(archive).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            status = "复盘未能写入本机，请检查剩余空间。"
            return false
        }
    }

    func refresh() {
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
            #if os(iOS)
            if let context, !context.hasChanges {
                let token = session
                let result: Result<LedgerSnapshot, Error>
                do { result = .success(try await history.read(context.container)) }
                catch { result = .failure(error) }
                // A save, an account switch or a new refresh supersedes this read.
                guard !Task.isCancelled else { return }
                debounce = nil
                guard token == session, self.context === context else { return }
                if context.hasChanges { readLedger() } else { applyLedger(result) }
                if !preview { start() }
                return
            }
            #endif
            debounce = nil
            readLedger()
            if !preview { start() }
        }
    }

    func syncIfNeeded() {
        guard Date.now.timeIntervalSince(lastAttempt) > 5 else { return }
        // Saves, remote changes, activation and day changes refresh the snapshot.
        // Visiting the page alone only needs a cloud check.
        guard debounce == nil else { return }
        if ledgerReady && Calendar.current.isDateInToday(ledger.now) {
            start()
            return
        }
        refresh()
    }

    private func changed() {
        rebuild()
        guard persist() else { return }
        start()
    }

    func updateProfile(_ profile: ReviewProfile) {
        guard canEdit else { return }
        var value = archive.profile
        if value.expected != profile.expected || value.goal != profile.goal {
            value.expected = profile.expected
            value.goal = profile.goal
            value.changed = .now
        }
        if value.calibratedAt != profile.calibratedAt || value.calibration != profile.calibration {
            value.calibratedAt = profile.calibratedAt
            value.calibration = profile.calibration
            value.balanceChanged = .now
        }
        archive.profile = value
        changed()
    }

    func enable() {
        guard canEdit, let account, let digest = try? ReviewClient.configuration()?.consentDigest(account: account) else { return }
        let date = archive.profile.enabledAt ?? Date.now
        if archive.profile.enabledAt == nil {
            archive.profile.enabledAt = date
            archive.profile.authorizationChanged = .now
        }
        if archive.profile.scheduleFrom == nil {
            archive.profile.scheduleFrom = date
            setupAfterEnable = !missing.isEmpty
        }
        archive.profile.approvedReceivers = digest
        archive.profile.authorizationChanged = .now
        changed()
        schedule()
    }

    func disable() {
        archive.profile.enabledAt = nil
        archive.profile.authorizationChanged = .now
        archive.profile.approvedReceivers = nil
        archive.profile.scheduleFrom = nil
        for (id, var job) in archive.jobs where job.state == .queued && job.sourceOnly != true {
            job.state = .uncertain
            job.changed = .now
            job.error = "关闭授权时已暂停，重新授权后可手动发起。"
            archive.jobs[id] = job
        }
        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
        #endif
        changed()
    }

    func saveRule(_ input: ReviewRule) {
        var rule = input
        rule.text = rule.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEdit, !rule.text.isEmpty else { return }
        if !rule.deleted && archive.rules[rule.id] == nil,
           archive.active.contains(where: { $0.preference == rule.preference && $0.text == rule.text && $0.correctsReport == rule.correctsReport && $0.excludedPaymentID == rule.excludedPaymentID && $0.excludedTaskID == rule.excludedTaskID }) { return }
        if rule.deleted {
            rule.text = ""
            rule.correctsReport = nil
            rule.excludedPaymentID = nil
            rule.excludedTaskID = nil
        }
        rule.changed = .now
        archive.rules[rule.id] = rule
        changed()
    }

    func saveIncomeMonth(_ key: String, plan: MonthlyIncomePlan) {
        guard canEdit else { return }
        var updated = plan
        updated.changed = .now
        if archive.profile.incomeMonths == nil { archive.profile.incomeMonths = [:] }
        archive.profile.incomeMonths?[key] = updated
        changed()
    }

    func edit(_ id: String, _ action: (inout ReviewJob) -> Void) {
        guard var job = archive.jobs[id] else { return }
        action(&job)
        job.changed = .now
        archive.jobs[id] = job
        changed()
    }

    func custom(from: Date, through: Date, scope: ReportScope = .combined) {
        let start = ReviewRange.calendar.startOfDay(for: from)
        let end = ReviewRange.tomorrow(min(through, .now))
        guard enabled, start < end else { return }
        var report = ReviewJob.report(.custom, from: start, to: end)
        report.scope = scope
        report.fingerprint = ledger.fingerprint(start, end)
        archive.jobs[report.id] = report
        changed()
    }

    func backfill() {
        guard enabled else { return }
        let batch = UUID().uuidString
        for var item in missing {
            item.batch = batch
            item.fingerprint = ledger.fingerprint(item.from, item.to)
            archive.jobs[item.id] = item
        }
        setupAfterEnable = false
        changed()
    }

    func needsCurrentLedger(_ job: ReviewJob) -> Bool {
        job.isReport && job.state == .queued && job.fingerprint != ledger.fingerprint(job.from, job.to)
    }

    func retryJob(_ id: String) {
        guard enabled, let item = archive.jobs[id], item.canRetry || needsCurrentLedger(item) || (item.isReport && item.state == .done) else { return }
        if item.isReport && item.state == .done {
            var new = ReviewJob.report(.custom, from: item.from, to: item.to)
            new.kind = item.kind
            new.scope = item.reportScope
            new.fingerprint = ledger.fingerprint(item.from, item.to)
            archive.jobs[new.id] = new
            changed()
        } else {
            edit(id) { job in
                if job.isReport { job.fingerprint = ledger.fingerprint(job.from, job.to) }
                job.state = .queued
                job.error = nil
                job.requestID = nil
                job.attempt += 1
            }
        }
    }

    func setNotifications(_ flag: Bool) async {
        notify = flag && !preview
        if notify {
            notify = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
            if !notify { status = "请在系统设置中允许 Life · OS 发送通知。" }
        }
        UserDefaults.standard.set(notify, forKey: "review.notify")
    }

    private func notifyResult(_ job: ReviewJob) {
        guard notify, job.isReport || job.answer?.issue == true else { return }
        #if os(iOS)
        guard UIApplication.shared.applicationState != .active else { return }
        #else
        guard !NSApp.isActive else { return }
        #endif
        if let batch = job.batch,
           archive.jobs.values.contains(where: { $0.batch == batch && $0.state != .done }) { return }
        let content = UNMutableNotificationContent()
        content.title = "Life · OS"
        content.body = job.batch != nil ? "历史复盘已补齐" : job.isReport ? "复盘已生成" : "有一条新提醒"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: job.batch ?? job.id, content: content, trigger: nil)) { _ in }
    }

    private func start() {
        guard !importing, !preview, !localCorrupt, ledgerReady, let cloud else { return }
        pendingRefresh = true
        if worker != nil { return }
        busy = true
        let original = session
        worker = Task {
            defer {
                if session == original {
                    worker = nil
                    busy = false
                    endBackgroundTime()
                }
            }
            while pendingRefresh && !Task.isCancelled {
                pendingRefresh = false
                do {
                    lastAttempt = .now
                    let name = try await cloud.identity()
                    guard session == original else { return }
                    if account != nil && account != name { accountChanged(); return }
                    if account == nil {
                        account = name
                        if let url, FileManager.default.fileExists(atPath: url.path) {
                            do { archive = try JSONDecoder().decode(ReviewArchive.self, from: Data(contentsOf: url)) }
                            catch {
                                localCorrupt = true
                                status = "本机复盘文件无法读取，已保留原文件并暂停分析。"
                                return
                            }
                        }
                        if MoneyNoteUpgrade.active {
                            do {
                                archive.merge(try MoneyNoteUpgrade.localHistory(account: name, support: .applicationSupportDirectory))
                            } catch {
                                // Leave the source untouched. A clean copy can still be available in iCloud.
                                legacyReadIssue = true
                            }
                        }
                    }
                    if FileManager.default.fileExists(atPath: pendingImport.path) {
                        archive.inherit(try readPending())
                        guard persist() else { return }
                        try FileManager.default.removeItem(at: pendingImport)
                    }
                    rebuild()
                    if MoneyNoteUpgrade.active && !checkedMoneyNoteHistory {
                        let old = try await ReviewCloud.moneyNoteHistory(account: name)
                        guard session == original, account == name, !Task.isCancelled else { return }
                        archive.merge(old.archive)
                        legacyReadIssue = legacyReadIssue || old.unreadable
                        rebuild()
                        if archive != ReviewArchive(), !persist() { return }
                        checkedMoneyNoteHistory = true
                    }
                    let remote = try await cloud.read(create: archive != ReviewArchive())
                    guard session == original else { return }
                    archive.merge(remote)
                    if enabled && permitsAnalysis { archive.enqueue(ledger) }
                    rebuild()
                    if archive != ReviewArchive() {
                        guard persist() else { return }
                        try await cloud.upload(archive)
                    }
                    guard session == original else { return }
                    status = legacyReadIssue ? "部分旧版复盘无法读取，已保留原始记录。" : nil
                    retryDelay = 8
                    retry?.cancel()
                    if enabled && approved && ledgerReady { try await runNext(cloud, session: original) }
                } catch {
                    guard session == original else { return }
                    status = account == nil ? "等待连接个人 iCloud，记账不受影响。" : "等待 iCloud 同步，稍后自动继续。"
                    if let error = error as? CKError, error.code == .serverRecordChanged { pendingRefresh = true }
                    else { retryLater(); return }
                }
            }
        }
    }

    private func retryLater() {
        retry?.cancel()
        let delay = retryDelay
        retryDelay = min(300, delay * 2)
        retry = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    private func runNext(_ cloud: ReviewCloud, session original: UUID) async throws {
        let ordered = visible.filter { $0.state == .queued && $0.sourceOnly != true }.sorted {
            if $0.isReport != $1.isReport { return !$0.isReport }
            if ($0.batch == nil) != ($1.batch == nil) { return $0.batch == nil }
            return $0.to > $1.to
        }
        guard !ordered.isEmpty, !importing else { return }
        let daily = ReviewClient.hasKey(deep: false)
        let deep = ReviewClient.hasKey(deep: true)
        guard let job = ordered.first(where: { item in
            guard item.kind.deep ? deep : daily else { return false }
            return !item.isReport || item.fingerprint == ledger.fingerprint(item.from, item.to)
        }) else {
            status = "正在等候完整的账目或可用的模型配置。"
            return
        }
        let principles = Set(archive.principles)
        let rulesAtPreparation = archive.rules
        let consentAtPreparation = archive.profile.approvedReceivers
        var budgets: [String: Double] = [:]
        if job.isReport && job.reportScope != .actions, let context {
            let saved = try context.fetch(FetchDescriptor<BudgetModel>())
            var month = ReviewRange.month.start(at: job.from)
            while month < job.to {
                budgets[SubscriptionEngine.monthKey(month)] = BudgetRules.effective(saved, month: month).first(where: \.isTotal)?.amount
                guard let next = ReviewRange.calendar.date(byAdding: .month, value: 1, to: month) else { break }
                month = next
            }
        }
        let report = try archive.reportContext(for: job, ledger: ledger, projection: DaylineStore.shared.projection, budgets: budgets)
        guard var sending = try await cloud.claim(job, receivers: consentAtPreparation), session == original else { return }
        guard let config = authorizedConfig, ledgerReady, archive.rules == rulesAtPreparation,
              archive.profile.approvedReceivers == consentAtPreparation,
              visible.contains(where: { $0.id == job.id }), !Task.isCancelled else {
            sending.state = .queued
            sending.attempt += 1
            sending.changed = .now
            archive.jobs[job.id] = sending
            changed()
            try await cloud.upload(archive)
            return
        }
        archive.jobs[job.id] = sending
        rebuild()
        guard persist() else {
            sending.state = .queued
            sending.attempt += 1
            sending.changed = .now
            archive.jobs[job.id] = sending
            try await cloud.upload(archive)
            return
        }
        extendBackgroundTime()
        var pause = false
        do {
            var result = try await ReviewTransport.run(config.credential(deep: job.kind.deep), prompt: report.prompt, deep: job.kind.deep)
            if job.isReport { sending.evidence = report.evidence }
            result.evaluations = result.evaluations.filter { principles.contains($0.key) }
            for principle in principles where result.evaluations[principle] == nil {
                result.evaluations[principle] = "依据不足"
            }
            sending.answer = result
            sending.state = .done
        } catch {
            let reason = error as? ReviewClientError ?? .unknown
            if reason == .offline || reason == .connection || reason == .missingKey {
                sending.state = .queued
                sending.attempt += 1
                pause = true
            } else {
                sending.state = reason.uncertain ? .uncertain : .failed
                pause = true
            }
            sending.error = reason.localizedDescription
        }
        guard session == original, archive.jobs[job.id]?.requestID == sending.requestID else { return }
        sending.changed = .now
        archive.jobs[job.id] = sending
        rebuild()
        guard persist() else { return }
        if sending.state == .done && visible.contains(where: { $0.id == job.id }) { notifyResult(sending) }
        try await cloud.upload(archive)
        if pause { status = sending.error; if sending.state == .queued { retryLater() } }
        else { pendingRefresh = true }
    }

    func schedule() {
        #if os(iOS)
        guard !preview, enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        let pending = visible.contains { $0.state == .queued }
        request.earliestBeginDate = pending ? .now.addingTimeInterval(900) : ReviewRange.tomorrow(.now)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    func backgroundRefresh(_ context: ModelContext) async {
        guard !preview else { return }
        if self.context == nil { self.context = context; cloud = ReviewCloud() }
        debounce?.cancel()
        debounce = nil
        try? SubscriptionEngine.sync(context)
        readLedger()
        start()
        schedule()
        let operation = worker
        await withTaskCancellationHandler {
            await operation?.value
        } onCancel: {
            operation?.cancel()
        }
        schedule()
    }

    func extendBackgroundTime() {
        #if os(iOS)
        guard worker != nil, enabled, backgroundID == .invalid else { return }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "完成复盘") { [weak self] in
            self?.worker?.cancel()
            self?.endBackgroundTime()
        }
        #endif
    }
    private func endBackgroundTime() {
        #if os(iOS)
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
        #endif
    }

    #if DEBUG || DAYLINE_LOCAL
    func seedFixture(_ job: ReviewJob) {
        guard preview else { return }
        archive.jobs[job.id] = job
        rebuild()
    }
    #endif
}
