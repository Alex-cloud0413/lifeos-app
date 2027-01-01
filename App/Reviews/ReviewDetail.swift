import SwiftUI

struct ReviewEvaluation: View {
    let value: String

    var body: some View {
        Text(value)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(value == "符合" ? PaperTheme.income :
                             value == "需关注" ? PaperTheme.amber : PaperTheme.ink)
    }
}

struct ReviewDetail: View {
    let id: String
    @EnvironmentObject private var store: ReviewStore
    @State private var preference = false
    @State private var reasonable = false
    @State private var reason = ""
    @State private var proposal = false
    @State private var resubmit = false
    @State private var creatingTask = false
    @State private var correcting = false

    var body: some View {
        Group {
            if let job = store.visible.first(where: { $0.id == id }) {
                PaperList {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: job.isReport ? "doc.text" : "sparkles")
                                .foregroundStyle(PaperTheme.accent).accessibilityHidden(true)
                            Text(job.isReport ? job.period : job.label)
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let event = store.ledger.events.first(where: { $0.id == job.eventID }) {
                            LabeledContent(event.ledger == "work" ? "个人事业" : event.ledger == "life" ? "生活" : "未归类",
                                           value: event.method)
                            if !event.note.isEmpty { Text(event.note).font(.subheadline) }
                        }
                        if let result = job.answer {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(result.title).font(.title2.bold())
                                Text(result.detail).lineSpacing(5).textSelection(.enabled)
                            }.padding(.vertical, 4)
                            if !result.suggestion.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: "lightbulb.fill").foregroundStyle(PaperTheme.amber)
                                        .accessibilityHidden(true)
                                    Text(result.suggestion).font(.body.weight(.medium))
                                        .lineSpacing(4).textSelection(.enabled)
                                }.padding(.vertical, 3)
                                if job.adoptedTask != nil || DaylineStore.shared.projection.eventIDs.contains(job.suggestionRequestID) {
                                    Label("已添加到待办", systemImage: "checkmark").foregroundStyle(.secondary)
                                } else {
                                    Button("添加到待办") { creatingTask = true }
                                        .accessibilityIdentifier("review.adopt")
                                }
                            }
                        } else {
                            Text(job.error ?? (job.canRetry ? "结果待确认，请先核对服务商用量。" : job.state == .sending ? "正在分析" : "等待分析"))
                        }
                    }
                    if job.isReport, job.answer != nil {
                        Section("依据与关联") {
                            if let evidence = job.evidence, !evidence.isEmpty {
                                NavigationLink("原始记录（\(evidence.count)）") {
                                    ReviewSources(evidence: evidence)
                                }
                            }
                            ForEach(store.archive.active.filter { $0.correctsReport == id }) { correction in
                                Label(correction.text, systemImage: "arrow.uturn.backward.circle").foregroundStyle(.secondary)
                            }
                            Button("纠正关联或判断") { correcting = true }.disabled(!store.canEdit)
                                .accessibilityIdentifier("review.correct")
                        }
                    }
                    if let result = job.answer, !result.evaluations.isEmpty {
                        Section("原则执行情况") {
                            ForEach(result.evaluations.keys.sorted(), id: \.self) { rule in
                                LabeledContent(rule) {
                                    ReviewEvaluation(value: result.evaluations[rule] ?? "")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                    }
                    if let suggestion = job.answer?.proposedPrinciple, !suggestion.isEmpty, !job.proposalHandled {
                        Section("待确认的原则") {
                            Text(suggestion)
                            Button("确认并加入原则") { proposal = true }.accessibilityIdentifier("confirmProposal")
                            Button("不采纳") { store.edit(id) { $0.proposalHandled = true } }
                        }
                    }
                    if !job.isReport && job.answer?.issue == true {
                        Section("反馈") {
                            ForEach(ReviewFeedback.allCases, id: \.self) { item in
                                Button {
                                    switch item {
                                    case .accept: feedback(item, "")
                                    case .reasonable: reason = job.feedback == item ? job.reason : ""; reasonable = true
                                    case .remember: preference = true
                                    }
                                } label: {
                                    HStack {
                                        Text(item.rawValue)
                                        Spacer()
                                        if job.feedback == item {
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(PaperTheme.income)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                }.accessibilityAddTraits(job.feedback == item ? .isSelected : [])
                            }
                            if !job.reason.isEmpty { Text(job.reason).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    if job.isReport && job.answer != nil {
                        Section {
                            if !job.fingerprint.isEmpty && job.fingerprint != store.ledger.fingerprint(job.from, job.to) {
                                Label("账目已更新", systemImage: "arrow.clockwise").font(.footnote).foregroundStyle(PaperTheme.amber)
                            }
                            Button("重新生成并保留原报告") { resubmit = true }.disabled(!store.enabled)
                        }
                    } else if store.needsCurrentLedger(job) {
                        Section {
                            Label("账目有变动", systemImage: "arrow.triangle.2.circlepath")
                                .font(.footnote).foregroundStyle(PaperTheme.amber)
                            Button("按本机现有流水重新请求") { resubmit = true }.disabled(!store.enabled)
                        }
                    } else if job.canRetry {
                        Button("重新请求") { resubmit = true }.disabled(!store.enabled)
                    }
                    if !job.isReport && store.alerts.contains(where: { $0.id != job.id }) {
                        Section("其他提醒") {
                            ForEach(store.alerts.filter { $0.id != job.id }) { other in
                                NavigationLink(other.answer?.title ?? other.label) { ReviewDetail(id: other.id) }
                            }
                        }
                    }
                }
                .navigationTitle(job.displayKind).ledgerInlineTitle()
                .financeSheet(isPresented: $creatingTask) {
                    ReviewSuggestionEditor(job: job)
                }
                .financeSheet(isPresented: $correcting) {
                    ReviewCorrectionEditor(job: job)
                }
                .financeSheet(isPresented: $proposal) {
                    ReviewTextForm(title: "确认新原则", text: job.answer?.proposedPrinciple ?? "") { value in
                        store.saveRule(ReviewRule(text: value))
                        store.edit(id) { $0.proposalHandled = true }
                    }
                }
                .alert("本次合理", isPresented: $reasonable) {
                    TextField("原因（选填）", text: $reason)
                    Button("取消", role: .cancel) {}
                    Button("确认") { feedback(.reasonable, reason) }
                } message: { Text("只解释这一笔，不影响下一次提醒。") }
                .financeSheet(isPresented: $preference) {
                    ReviewTextForm(title: "记住这个偏好", text: job.feedback == .remember ? job.reason : "") { text in
                        store.saveRule(ReviewRule(text: text, preference: true))
                        feedback(.remember, text)
                    }
                }
                .alert("再次发起模型请求？", isPresented: $resubmit) {
                    Button("取消", role: .cancel) {}
                    Button("确认请求") { store.retryJob(id) }
                } message: { Text("上次请求可能已计费，再次请求可能产生额外费用。") }
            } else {
                ContentUnavailableView("原账目已更新", systemImage: "arrow.clockwise")
            }
        }.paperScreen()
    }

    private func feedback(_ action: ReviewFeedback, _ explanation: String) {
        store.edit(id) { job in
            job.feedback = action
            job.reason = explanation
            job.dismissed = true
        }
    }
}

#if DEBUG || DAYLINE_LOCAL
extension ReviewStore {
    func loadFixture() {
        var report = ReviewJob.report(.week, from: ReviewRange.week.start(at: .now), to: ReviewRange.tomorrow(.now))
        report.state = .done
        report.answer = ReviewAnswer(issue: false, title: "示例 · 课程与学习安排", detail: "本周有一笔购课支出，学习任务有四次勾选记录。记录不能说明实际学习时长。",
                                     suggestion: "周末复习课程笔记", proposedPrinciple: "先回顾学习记录，再决定是否续订课程。", evaluations: [:])
        report.evidence = [ReviewEvidence(id: "账-01", summary: "示例课程 ¥80", detail: "学习"),
                           ReviewEvidence(id: "事-01", summary: "课程学习", detail: "勾选 4 次")]
        seedFixture(report)
        guard let event = ledger.events.first else { return }
        var job = ReviewJob.entry(event)
        job.state = .done
        job.answer = ReviewAnswer(issue: true, title: "测试消费提醒", detail: "同类支出需要关注。",
                                  suggestion: "复核续费项目。", proposedPrinciple: "每月检查续费项目。", evaluations: [:])
        seedFixture(job)
    }
}
#endif

private struct ReviewSources: View {
    let evidence: [ReviewEvidence]
    @State private var query = ""

    var body: some View {
        PaperList {
            ForEach(evidence.filter { item in
                query.isEmpty || [item.id, item.summary, item.detail].contains { $0.localizedCaseInsensitiveContains(query) }
            }) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(entry.summary).fontWeight(.medium)
                    Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
                }.textSelection(.enabled)
            }
        }
        .searchable(text: $query, prompt: "编号、日期或关键词")
        .navigationTitle("复盘依据").ledgerInlineTitle().paperScreen()
    }
}

private struct ReviewSuggestionEditor: View {
    @EnvironmentObject private var reviews: ReviewStore
    @Environment(\.dismiss) private var dismiss
    let job: ReviewJob
    @State private var title: String
    @State private var date = ReviewRange.tomorrow(.now)
    @State private var notes: String
    @State private var error: String?

    init(job: ReviewJob) {
        self.job = job
        let answer = job.answer
        let suggestedTitle = String((answer?.suggestion ?? "").prefix(100))
        _title = State(initialValue: suggestedTitle)
        let source = job.isReport ? job.period : job.label
        // Keep the full suggestion in notes only if the title was truncated.
        let fullSuggestion = answer?.suggestion == suggestedTitle ? nil : answer?.suggestion
        _notes = State(initialValue: [source, answer?.title, answer?.detail, fullSuggestion]
            .compactMap { $0 }.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            PaperForm {
                TextField("标题", text: $title, axis: .vertical)
                DatePicker("日期", selection: $date, displayedComponents: .date)
                TextField("背景", text: $notes, axis: .vertical).lineLimit(3...10)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("添加到待办").ledgerInlineTitle().paperSurface()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        do {
                            let response = try DaylineStore.shared.execute(job.suggestionRequest(title: title, date: date, notes: notes))
                            reviews.edit(job.id) { $0.adoptedTask = response.records.first?.id ?? "task:" + job.suggestionRequestID }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("review.adopt.confirm")
                }
            }
        }
    }
}

private struct ReviewCorrectionEditor: View {
    @EnvironmentObject private var store: ReviewStore
    @Environment(\.dismiss) private var dismiss
    let job: ReviewJob
    @State private var text = ""
    @State private var payment = ""
    @State private var task = ""

    private var payments: [ReviewEvidence] { job.evidence?.filter { $0.id.hasPrefix("账-") } ?? [] }
    private var tasks: [ReviewEvidence] { job.evidence?.filter { $0.id.hasPrefix("事-") } ?? [] }
    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            PaperForm {
                if !payments.isEmpty && !tasks.isEmpty {
                    Section("排除一组错误关联") {
                        Picker("账目", selection: $payment) {
                            Text("未选择").tag("")
                            ForEach(payments) { item in Text(item.summary + " · " + item.id).tag(item.id) }
                        }
                        Picker("任务", selection: $task) {
                            Text("未选择").tag("")
                            ForEach(tasks) { item in Text(item.summary + " · " + item.id).tag(item.id) }
                        }
                    }
                }
                Section {
                    TextField("纠正内容", text: $text, axis: .vertical).lineLimit(3...8)
                }
            }
            .navigationTitle("纠正关联或判断").ledgerInlineTitle().paperSurface()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("记住纠正") {
                        let message = clean.isEmpty ? "排除关联 · " + payment + " 与 " + task : clean
                        store.saveRule(ReviewRule(text: message, preference: true, correctsReport: job.id,
                                                  excludedTaskID: task.isEmpty ? nil : task,
                                                  excludedPaymentID: payment.isEmpty ? nil : payment))
                        dismiss()
                    }
                    .disabled(task.isEmpty != payment.isEmpty || (task.isEmpty && clean.isEmpty) || !store.canEdit)
                }
            }
        }
    }
}
