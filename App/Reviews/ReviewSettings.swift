import SwiftUI

private func cashInput(_ raw: String) -> Double? {
    var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "。", with: ".").replacingOccurrences(of: "，", with: ",")
    if normalized.hasPrefix("¥") || normalized.hasPrefix("￥") { normalized.removeFirst() }
    if normalized.contains(",") {
        let grouped = normalized.range(of: #"^-?[0-9]{1,3}(,[0-9]{3})+(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil
        normalized = normalized.replacingOccurrences(of: ",", with: grouped ? "" : ".")
    }
    guard let n = Double(normalized), n.isFinite, abs(n) < 1e12 else { return nil }
    return (n * 100).rounded() / 100
}

struct ReviewSettings: View {
    @EnvironmentObject private var store: ReviewStore
    @Environment(\.dismiss) private var dismiss
    @State private var income = ""
    @State private var goal = ""
    @State private var loaded = false
    @State private var initialIncome = ""
    @State private var initialGoal = ""
    @State private var consent = false
    @State private var confirmHistory = false
    @State private var disable = false
    @State private var showCash = false
    @State private var daily: String?
    @State private var deep: String?
    private var hasPlan: Bool {
        store.archive.profile.incomeMonths?[SubscriptionEngine.monthKey(store.ledger.now)] != nil
    }
    private var valid: Bool {
        store.canEdit && (hasPlan || income.isEmpty || (cashInput(income) ?? -1) >= 0)
    }
    private var dirty: Bool {
        (!hasPlan && cashInput(income) != store.archive.profile.expected) || goal != store.archive.profile.goal
    }

    var body: some View {
        PaperForm {
            Section("目标与记忆") {
                TextField("长期目标", text: $goal, axis: .vertical)
                    .lineLimit(2...8).accessibilityIdentifier("reviewGoal")
                NavigationLink("个人原则、偏好与纠正") { ReviewRuleList() }
            }
            Section("财务资料") {
                if !hasPlan {
                    LabeledContent("每月预期收入") {
                        TextField("金额", text: $income).ledgerDecimalPad().multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("reviewExpected")
                    }
                }
                NavigationLink { ReviewIncomeList() } label: {
                    if hasPlan {
                        LabeledContent("每月预期收入", value: store.expectedIncome?.asCurrency ?? "未设置")
                    } else { Text("按月设置收入") }
                }.disabled(!store.canEdit).accessibilityIdentifier("monthlyIncomes")
                Button { showCash = true } label: {
                    LabeledContent("当前可动用现金", value: store.archive.profile.cash(in: store.ledger)?.asCurrency ?? "选填")
                }.disabled(!store.canEdit)
            }
            Section {
                NavigationLink { ReviewModelSettings() } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("模型设置")
                        if let daily { Text(daily).font(.footnote).foregroundStyle(.secondary) }
                        if let deep, daily != deep { Text(deep).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                if !store.enabled || !store.approved {
                    Button(store.enabled ? "授权所选服务商" : "开启智能复盘") { consent = true }
                        .disabled(!valid || daily == nil || deep == nil).accessibilityIdentifier("reviewEnable")
                }
                if store.enabled {
                    Button("关闭智能复盘", role: .destructive) { disable = true }
                }
            } header: { Text("分析服务") }
            if let status = store.status { Section { Text(status).font(.footnote) } }
            Section {
                Toggle("完成后通知", isOn: Binding(get: { store.notify }, set: { flag in
                    Task { await store.setNotifications(flag) }
                }))
                let missing = store.missing
                if !missing.isEmpty && store.enabled {
                    Button("补齐历史报告（\(missing.count) 份）") { confirmHistory = true }
                        .disabled(!store.approved)
                }
            }
        }
        .navigationTitle("关于我").ledgerInlineTitle().paperScreen()
        .onAppear { initialize(); models() }
        .onChange(of: store.account) { _, _ in
            income = ""; goal = ""; loaded = false; initialize()
        }
        .onChange(of: store.archive.profile) { _, _ in
            if initialIncome == income && initialGoal == goal { loaded = false; initialize() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reviewConfigurationChanged)) { _ in models() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save(); dismiss() }.disabled(!valid || !dirty)
            }
        }
        .financeSheet(isPresented: $showCash) { NavigationStack { ReviewCashForm() } }
        .alert("授权所选服务商用于复盘和对话？", isPresented: $consent) {
            Button("取消", role: .cancel) {}
            Button("同意并开启") {
                save()
                store.enable()
                if store.setupAfterEnable { confirmHistory = true }
            }
        } message: {
            Text("单笔、周报与对话\n\(daily ?? "")\n月报和自定义复盘\n\(deep ?? "")\n\n按需发送任务正文、清单、计划与完成记录、账目及备注、预算、分期和付款、个人资料、偏好、历史复盘及相关对话。默认不发图片与截图。模型和密钥通过 iCloud 钥匙串同步，双端共用本次授权。记账后分析单笔，每周一和每月 1 日生成综合复盘，任务不逐条分析。服务商可能收费，可随时关闭。")
        }
        .alert("关闭所有设备的智能复盘？", isPresented: $disable) {
            Button("取消", role: .cancel) {}
            Button("确认关闭", role: .destructive) { store.disable() }
        } message: { Text("同步后停止新请求，保留报告和资料。已发出的请求仍可能完成。") }
        .alert("补齐全部历史报告？", isPresented: $confirmHistory) {
            Button("暂不补齐", role: .cancel) { store.setupAfterEnable = false }
            Button("开始补齐") { store.backfill() }.disabled(store.missing.isEmpty)
        } message: { Text(historyDescription) }
    }

    private var historyDescription: String {
        let missing = store.missing
        let weekly = missing.filter { $0.kind == .week }.count
        guard let first = missing.map(\.from).min(), let last = missing.map(\.to).max() else { return "已经全部补齐。" }
        return "\(ReviewRange.day(first)) 至 \(ReviewRange.day(last.addingTimeInterval(-1)))\n周报 \(weekly) 份，月报 \(missing.count - weekly) 份，预计调用 \(missing.count) 次。服务商可能按用量收费。只补报告，不逐笔重放。"
    }
    private func initialize() {
        guard !loaded, store.canEdit else { return }
        income = store.archive.profile.expected.map { String(format: "%.2f", $0) } ?? ""
        goal = store.archive.profile.goal
        initialGoal = goal
        initialIncome = income
        loaded = true
    }
    private func models() {
        daily = ReviewClient.destination(deep: false)
        deep = ReviewClient.destination(deep: true)
    }
    private func save() {
        guard valid else { return }
        var profile = store.archive.profile
        if !hasPlan { profile.expected = cashInput(income) }
        profile.goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        store.updateProfile(profile)
    }
}

private struct ReviewIncomeList: View {
    @EnvironmentObject private var store: ReviewStore
    @State private var year = ReviewRange.calendar.component(.year, from: Date.now)
    @State private var editing: IncomeForecast.Month?

    var body: some View {
        let profile = store.archive.profile
        let months = IncomeForecast(profile: profile, ledger: store.ledger).months
        PaperForm {
            Section {
                HStack {
                    Button { year -= 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        .accessibilityLabel("上一年").disabled(year <= 1900)
                    Spacer()
                    Text("\(String(year)) 年").font(.headline)
                    Spacer()
                    Button { year += 1 } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                        .accessibilityLabel("下一年").disabled(year >= 9999)
                }.buttonStyle(.plain)
                ForEach(1...12, id: \.self) { number in
                    let key = String(format: "%04d-%02d", year, number)
                    let month = months[key] ?? IncomeForecast.Month(id: key, plan: nil, actualSalary: nil,
                                                                   regularSalary: nil, projected: profile.expected)
                    Button { editing = month } label: {
                        AdaptiveRow {
                            Text("\(number) 月")
                            AdaptiveSpacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(month.expected?.asCurrency ?? "未设置").monospacedDigit()
                                if let original = month.plan?.original, original != month.expected {
                                    Text("原预测 \(original.asCurrency)").font(.caption).foregroundStyle(.secondary)
                                }
                                if let actual = month.actualSalary {
                                    Text("已记工资 \(actual.asCurrency)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("income-" + key)
                }
            }
        }
        .navigationTitle("每月预期收入").ledgerInlineTitle().paperScreen()
        .financeSheet(item: $editing) { month in NavigationStack { IncomeMonthEditor(month: month) } }
    }
}

private struct IncomeMonthEditor: View {
    @EnvironmentObject private var store: ReviewStore
    @Environment(\.dismiss) private var dismiss
    let month: IncomeForecast.Month
    @State private var raw: String
    @State private var skip: Bool

    init(month: IncomeForecast.Month) {
        self.month = month
        _raw = State(initialValue: month.plan?.manual.map { String(format: "%.2f", $0) } ?? "")
        _skip = State(initialValue: month.plan?.skipSalary ?? false)
    }

    var body: some View {
        PaperForm {
            if let plan = month.plan {
                Section {
                    LabeledContent("原预测", value: plan.original.asCurrency)
                    if plan.oneOff > 0 { LabeledContent("其中一次性收入", value: plan.oneOff.asCurrency) }
                    if let projected = month.projected { LabeledContent("自动预测", value: projected.asCurrency) }
                }
            }
            Section {
                TextField(month.plan == nil ? "金额" : "自动预测", text: $raw)
                    .ledgerDecimalPad().accessibilityIdentifier("monthlyEstimate")
            } header: { Text(month.plan == nil ? "本月预期收入" : "手动调整本月预期") }
            if let actual = month.actualSalary {
                Section {
                    LabeledContent("已记工资", value: actual.asCurrency)
                    if month.plan?.mixed == true {
                        LabeledContent("含临时收入", value: "不参与校准")
                    } else {
                        Toggle("本月工资不参与后续校准", isOn: $skip)
                    }
                }
            }
        }
        .navigationTitle(month.id).ledgerInlineTitle().paperScreen()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let amount = cashInput(raw)
                    guard var plan = month.plan ?? amount.map({ MonthlyIncomePlan(original: $0) }) else { return }
                    plan.manual = month.plan == nil ? nil : amount
                    plan.skipSalary = skip
                    store.saveIncomeMonth(month.id, plan: plan)
                    dismiss()
                }.disabled(!store.canEdit || (!(raw.isEmpty && month.plan != nil) && (cashInput(raw) ?? -1) < 0))
            }
        }
    }
}

struct ReviewCashForm: View {
    @EnvironmentObject private var store: ReviewStore
    @Environment(\.dismiss) private var dismiss
    @State private var raw = ""
    var body: some View {
        PaperForm {
            Section {
                TextField("金额", text: $raw).ledgerDecimalPad().accessibilityIdentifier("reviewCash")
            }
            if let stamp = store.archive.profile.calibratedAt {
                Section {
                    LabeledContent("上次校准", value: stamp.formatted(date: .numeric, time: .shortened))
                    LabeledContent("当前推算", value: store.archive.profile.cash(in: store.ledger)?.asCurrency ?? "—")
                    Button("不再推算余额", role: .destructive) { set(nil) }
                }
            }
        }
        .navigationTitle("当前可动用现金").ledgerInlineTitle().paperScreen()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { set(cashInput(raw)) }.disabled(cashInput(raw) == nil || !store.canEdit)
            }
        }
    }
    private func set(_ value: Double?) {
        var profile = store.archive.profile
        profile.calibratedAt = value == nil ? nil : .now
        profile.calibration = value
        store.updateProfile(profile)
        dismiss()
    }
}

struct ReviewPeriodForm: View {
    @EnvironmentObject private var store: ReviewStore
    @Environment(\.dismiss) private var dismiss
    @State private var scope = ReportScope.combined
    @State private var setup = false
    @State private var start = ReviewRange.month.start(at: .now)
    @State private var end = Date.now
    var body: some View {
        PaperForm {
            Section {
                Picker("复盘内容", selection: $scope) {
                    ForEach(ReportScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                DatePicker("开始日期", selection: $start, in: ...end, displayedComponents: .date)
                DatePicker("结束日期", selection: $end, in: start...Date.now, displayedComponents: .date)
                LabeledContent("深度模型", value: "1 次调用 · 可能计费")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if store.approved {
                Button("生成复盘") {
                    guard store.approved else { return }
                    store.custom(from: start, through: end, scope: scope)
                    dismiss()
                }.accessibilityIdentifier("review.generate")
            } else {
                Button("设置智能复盘") { setup = true }
                    .accessibilityIdentifier("review.setup")
            }
        }
        .financeSheet(isPresented: $setup) { NavigationStack { ReviewSettings() }.id(store.account) }
        .navigationTitle("自定义复盘").ledgerInlineTitle().paperScreen()
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }
}

struct ReviewRuleList: View {
    @EnvironmentObject private var store: ReviewStore
    @State private var editing: ReviewRule?
    var body: some View {
        PaperList {
            Section("个人原则") {
                rows(false)
                Button("新增原则") { editing = ReviewRule(text: "") }.disabled(!store.canEdit)
            }
            Section {
                rows(true)
                Button("新增偏好") { editing = ReviewRule(text: "", preference: true) }.disabled(!store.canEdit)
            } header: { Text("偏好与纠正") }
        }
        .navigationTitle("原则与偏好").ledgerInlineTitle().paperScreen()
        .financeSheet(item: $editing) { rule in
            ReviewTextForm(title: rule.preference ? "个人偏好" : "个人原则", text: rule.text) { text in
                var copy = rule
                copy.text = text
                store.saveRule(copy)
            }
        }
    }
    private func rows(_ preference: Bool) -> some View {
        ForEach(store.archive.active.filter { $0.preference == preference }) { rule in
            HStack {
                Button(rule.text) { editing = rule }.buttonStyle(.plain)
                Spacer()
                Button(role: .destructive) {
                    var old = rule
                    old.deleted = true
                    store.saveRule(old)
                } label: { Image(systemName: "trash") }
                    .accessibilityLabel("删除").buttonStyle(.borderless)
            }
                .swipeActions {
                    Button("删除", role: .destructive) {
                        var old = rule
                        old.deleted = true
                        store.saveRule(old)
                    }
                }
        }
    }
}

struct ReviewTextForm: View {
    @Environment(\.dismiss) private var dismiss
    var title: String
    @State var text: String
    var save: (String) -> Void
    var body: some View {
        NavigationStack {
            PaperForm {
                TextField("内容", text: $text, axis: .vertical)
                    .lineLimit(4...15).accessibilityIdentifier("reviewText")
            }
            .navigationTitle(title).ledgerInlineTitle().paperScreen()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { save(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
