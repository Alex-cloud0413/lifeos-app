import SwiftUI

struct ReviewCard: View {
    @EnvironmentObject private var store: ReviewStore
    @State private var opened: ReviewJob?
    var body: some View {
        VStack(spacing: 0) {
            if let job = store.alerts.first {
                HStack(alignment: .top, spacing: 4) {
                    Button { opened = job } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles")
                                .font(.title2.weight(.medium))
                                .foregroundStyle(PaperTheme.amber)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(job.answer?.title ?? "有一条新提醒")
                                    .font(.headline).lineLimit(2)
                                Text(store.alerts.count > 1 ? "查看 \(store.alerts.count) 条提醒" : job.label)
                                    .foregroundStyle(PaperTheme.muted).font(.caption).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("reviewAlert")
                    Button { store.edit(job.id) { $0.dismissed = true } } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold)).foregroundStyle(PaperTheme.muted)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("关闭复盘提醒")
                }
                .buttonStyle(.plain).padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 12)
                .background(PaperTheme.tone(PaperTheme.yellow), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .financeSheet(item: $opened) { job in
            NavigationStack {
                ReviewDetail(id: job.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("完成") { opened = nil } }
                    }
            }
        }
    }
}

private enum ReviewDestination: Hashable {
    case report(String)
    case archive(String, ReviewArchiveList.Scope)
    case rules
}

struct ReviewView<Chat: View>: View {
    private let chat: () -> Chat
    @State private var showChat = false
    @State private var about = false
    private let path: Binding<NavigationPath>?
    @State private var localPath = NavigationPath()
    init(path: Binding<NavigationPath>? = nil, @ViewBuilder chat: @escaping () -> Chat) {
        self.path = path
        self.chat = chat
    }
    init() where Chat == EmptyView { self.init { EmptyView() } }

    @EnvironmentObject private var store: ReviewStore
    @State private var showCash = false
    @State private var showCustom = false

    private var reports: [ReviewJob] { store.visible.filter { $0.isReport && $0.state == .done } }
    private var waiting: [ReviewJob] { store.visible.filter { $0.state != .done && $0.sourceOnly != true } }
    private var insights: [ReviewJob] { store.visible.filter(\.isReviewInsight) }

    var body: some View {
        NavigationStack(path: path ?? $localPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    #if os(iOS)
                    controls
                    #endif
                    recentReport
                    VStack(alignment: .leading, spacing: 0) {
                        if !waiting.isEmpty { analysisQueue }
                        if !reports.isEmpty {
                            archiveRow("全部报告", icon: "clock.arrow.circlepath", scope: .reports, count: reports.count)
                        }
                        if !insights.isEmpty { discoveries }
                        rules
                        Divider()
                        DisclosureGroup {
                            overview.padding(.bottom, 12)
                        } label: {
                            rowTitle("财务概览", icon: "chart.bar")
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 36)
                .readableWidth(760)
            }
            #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                MacModuleHeader(title: "复盘") { controls }
            }
            #else
            .navigationTitle("复盘").ledgerInlineTitle()
            #endif
            .paperScreen()
            .refreshable { store.refresh() }
            .navigationDestination(for: ReviewDestination.self) { destination in
                switch destination {
                case .report(let id): ReviewDetail(id: id)
                case .archive(let title, let scope): ReviewArchiveList(title: title, scope: scope)
                case .rules: ReviewRuleList()
                }
            }
            .onChange(of: store.account) { old, _ in
                if old != nil { showCash = false; showCustom = false; about = false; showChat = false }
            }
            .financeSheet(isPresented: $about) { NavigationStack { ReviewSettings() }.id(store.account) }
            .sheet(isPresented: $showChat) {
                #if os(macOS)
                chat().frame(minWidth: 760, minHeight: 560)
                #else
                chat()
                #endif
            }
            .financeSheet(isPresented: $showCash) { NavigationStack { ReviewCashForm() } }
            .financeSheet(isPresented: $showCustom) { NavigationStack { ReviewPeriodForm() } }
        }
    }

    private var controls: some View {
        AdaptiveRow {
            Button { showChat = true } label: {
                Label("AI 对话", systemImage: "bubble.left.and.bubble.right")
                    .fontWeight(.medium).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("life.chat")
            #if os(iOS)
            AdaptiveSpacer()
            #endif
            Button { about = true } label: {
                Label("关于我", systemImage: "person.crop.circle")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("reviewSettings")
        }
        .buttonStyle(.plain)
    }

    private var recentReport: some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                Text("综合复盘").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                AdaptiveSpacer()
                Button { showCustom = true } label: {
                    Label("自定义复盘", systemImage: "calendar.badge.plus").foregroundStyle(PaperTheme.accent)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("review.custom")
            }
            .buttonStyle(.plain).font(.subheadline.weight(.medium)).tint(PaperTheme.accent)
            if let job = reports.first(where: { $0.reportScope == .combined }), let answer = job.answer {
                NavigationLink(value: ReviewDestination.report(job.id)) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(job.period).font(.subheadline).foregroundStyle(PaperTheme.muted)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(answer.title).font(.title3.weight(.semibold))
                        Text(answer.detail).lineSpacing(3).lineLimit(4)
                    }
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("review.latest")
            }
            if let status = store.status {
                Label(status, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(PaperTheme.muted)
            }
        }
    }

    private func rowTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .labelStyle(LedgerLabelStyle(color: PaperTheme.muted))
            .frame(minHeight: 52, alignment: .leading)
    }

    private func archiveRow(_ title: String, icon: String, scope: ReviewArchiveList.Scope, count: Int) -> some View {
        VStack(spacing: 0) {
            Divider()
            NavigationLink(value: ReviewDestination.archive(title, scope)) {
                HStack {
                    rowTitle(title, icon: icon)
                    Spacer()
                    Text("\(count)").monospacedDigit().foregroundStyle(PaperTheme.muted)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
        }
    }

    private var analysisQueue: some View {
        let errors = waiting.filter(\.canRetry).count
        return VStack(spacing: 0) {
            Divider()
            NavigationLink(value: ReviewDestination.archive("分析任务", .tasks)) {
                AdaptiveRow {
                    rowTitle("分析任务", icon: "clock")
                    AdaptiveSpacer()
                    if store.busy { ProgressView().controlSize(.small) }
                    Text(errors == 0 ? "\(waiting.count) 条未完成" : "\(errors) 条需处理")
                        .font(.subheadline).foregroundStyle(errors == 0 ? PaperTheme.accent : PaperTheme.amber)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
        }
    }

    private var overview: some View {
        let ledger = store.ledger
        let start = ReviewRange.month.start(at: ledger.now)
        let end = ReviewRange.tomorrow(ledger.now)
        let total = ledger.amounts(from: start, to: end, ledger: nil)
        let life = ledger.amounts(from: start, to: end, ledger: "life")
        let work = ledger.amounts(from: start, to: end, ledger: "work")
        let cash = store.archive.profile.cash(in: ledger)
        return VStack(alignment: .leading, spacing: 14) {
            Button { showCash = true } label: {
                VStack(alignment: .leading, spacing: 5) {
                    AdaptiveRow {
                        Text("当前可动用现金").font(.subheadline).foregroundStyle(PaperTheme.muted)
                        AdaptiveSpacer()
                        Label(cash == nil ? "填写" : "校准", systemImage: "pencil")
                            .font(.subheadline.weight(.medium)).foregroundStyle(PaperTheme.accent)
                    }
                    Text(cash?.asCurrency ?? "—").font(.system(.largeTitle, design: .rounded, weight: .semibold))
                        .monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                        .foregroundStyle(cash == nil ? PaperTheme.muted : PaperTheme.ink)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!store.canEdit).accessibilityIdentifier("calibrateCash")
            Divider()
            AdaptiveRow {
                metric("本月实际收入", total.income, mark: PaperTheme.green)
                metric("本月实际支出", total.outflow, mark: PaperTheme.red)
            }
            AdaptiveRow {
                metric("生活成本", life.cost, mark: PaperTheme.yellow)
                metric("事业净收支", work.net, mark: PaperTheme.blue)
            }
            Divider()
            DisclosureGroup("个人事业") {
                AdaptiveRow {
                    metric("实际收入", work.income, mark: PaperTheme.green)
                    metric("实际支出", work.outflow, mark: PaperTheme.red)
                }.padding(.vertical, 8)
            }.font(.subheadline).frame(minHeight: 44)
            if ledger.pending > 0 {
                LabeledContent("分期待付", value: ledger.pending.asCurrency)
                    .font(.subheadline).foregroundStyle(PaperTheme.amber)
            }
            if let expected = store.expectedIncome {
                let cal = ReviewRange.calendar
                let days = Double(cal.range(of: .day, in: .month, for: ledger.now)?.count ?? 30)
                let elapsed = Double(cal.component(.day, from: ledger.now))
                let forecast = max(expected, total.income) - total.outflow * days / elapsed
                DisclosureGroup {
                    LabeledContent("本月预期收入", value: expected.asCurrency)
                    LabeledContent("日均实付", value: (total.outflow / elapsed).asCurrency)
                } label: { LabeledContent("预计月底结余", value: forecast.asCurrency) }
                .font(.subheadline).frame(minHeight: 44)
            }
            if ledger.unknown.contains(where: { $0 >= start }) {
                Label("分摊待核对 · 未计入实付", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(PaperTheme.amber)
            }
        }
    }

    private func metric(_ heading: String, _ value: Double, mark: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(mark).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(heading).font(.footnote).foregroundStyle(PaperTheme.muted)
            }
            Text(value.asCurrency)
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var rules: some View {
        let principles = store.archive.active.filter { !$0.preference }
        let evaluated = principles.filter { rule in
            store.visible.contains { !$0.isReport && $0.answer?.evaluations[rule.text] != nil }
        }
        Divider()
        if evaluated.isEmpty {
            NavigationLink(value: ReviewDestination.rules) {
                HStack {
                    rowTitle("原则与偏好", icon: "checkmark.seal")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
        } else {
            DisclosureGroup {
                ForEach(evaluated) { rule in
                    let entries = store.visible.filter { !$0.isReport && $0.answer?.evaluations[rule.text] != nil }
                    let issues = entries.filter { $0.answer?.evaluations[rule.text] == "需关注" }.count
                    let matches = entries.filter { $0.answer?.evaluations[rule.text] == "符合" }.count
                    NavigationLink(value: ReviewDestination.archive(rule.text, .rule(rule.text))) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(rule.text).lineSpacing(3)
                                Text("需关注 \(issues) · 符合 \(matches) · 依据不足 \(entries.count - issues - matches)")
                                    .font(.caption).foregroundStyle(PaperTheme.muted).monospacedDigit()
                            }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }.frame(minHeight: 44).padding(.vertical, 6).contentShape(Rectangle())
                    }
                }
                NavigationLink("管理原则与偏好", value: ReviewDestination.rules)
                    .font(.subheadline).foregroundStyle(PaperTheme.accent).frame(minHeight: 44)
            } label: {
                rowTitle("原则执行情况", icon: "checkmark.seal")
            }
        }
    }

    private var discoveries: some View {
        VStack(alignment: .leading, spacing: 0) {
            archiveRow("洞察", icon: "lightbulb", scope: .insights, count: insights.count)
            ForEach(insights.filter { $0.hasReviewProposal }.prefix(3)) { job in
                NavigationLink(value: ReviewDestination.report(job.id)) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("待确认的原则").font(.caption.weight(.medium)).foregroundStyle(PaperTheme.amber)
                        Text(job.answer?.proposedPrinciple ?? "").multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            ForEach(insights.filter { !$0.isReport && !$0.dismissed && !$0.hasReviewProposal && $0.answer?.issue == true }.prefix(3)) {
                ReviewLink(job: $0)
            }
        }
    }
}

private extension ReviewJob {
    var hasReviewProposal: Bool { !proposalHandled && answer?.proposedPrinciple?.isEmpty == false }
    var isReviewInsight: Bool { (!isReport && answer?.issue == true) || answer?.proposedPrinciple?.isEmpty == false }
}

private struct ReviewLink: View {
    let job: ReviewJob
    var body: some View {
        NavigationLink(value: ReviewDestination.report(job.id)) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(job.isReport ? "\(job.displayKind) · \(job.period)" : job.label)
                        .font(.caption).foregroundStyle(PaperTheme.muted)
                    Text(job.answer?.title ?? (job.canRetry ? "待处理" : job.state == .sending ? "正在分析" : "等待分析"))
                        .font(.body.weight(.medium)).lineLimit(2)
                    if let feedback = job.feedback { Text(feedback.rawValue).font(.caption).foregroundStyle(PaperTheme.accent) }
                }.multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }.padding(.vertical, 7).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct ReviewArchiveList: View {
    enum Scope: Hashable { case reports, insights, tasks, rule(String) }
    let title: String
    let scope: Scope
    @EnvironmentObject private var store: ReviewStore
    @State private var filter: ReviewRange?
    var body: some View {
        let start = filter?.start(at: store.ledger.now) ?? Date.distantPast
        let end = ReviewRange.tomorrow(store.ledger.now)
        let jobs = store.visible.filter { item in
            switch scope {
            case .reports: item.isReport && item.state == .done && (filter == nil || (item.to > start && item.to <= end))
            case .insights: item.isReviewInsight
            case .tasks: item.state != .done && item.sourceOnly != true
            case .rule(let rule): !item.isReport && item.answer?.evaluations[rule] != nil
            }
        }
        PaperList {
            ForEach(jobs) { job in
                VStack(alignment: .leading) {
                    if case .rule(let text) = scope { ReviewEvaluation(value: job.answer?.evaluations[text] ?? "") }
                    ReviewLink(job: job)
                }
            }
        }
        .overlay {
            if jobs.isEmpty {
                Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                    .accessibilityLabel("暂无记录")
            }
        }
        .toolbar {
            if case .reports = scope {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("报告范围", selection: $filter) {
                            Text("全部").tag(nil as ReviewRange?)
                            ForEach(ReviewRange.allCases, id: \.self) { range in
                                Text(range.rawValue).tag(Optional(range))
                            }
                        }
                    } label: {
                        Label(filter?.rawValue ?? "全部", systemImage: "line.3.horizontal.decrease.circle")
                            .labelStyle(.titleAndIcon)
                    }.accessibilityLabel("报告范围").accessibilityValue(filter?.rawValue ?? "全部")
                }
            }
        }
        .navigationTitle(title).ledgerInlineTitle().paperScreen()
    }
}
