//
//  LedgerSettingsView.swift
//  MoneyNote
//
//  设置页：外观（深色模式）切换、导出 CSV、关于。
//

import SwiftUI
import SwiftData

private enum ExportTypeFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case expense = "支出"
    case income = "收入"
    var id: String { rawValue }
    var transactionType: TransactionType? {
        switch self {
        case .all: return nil
        case .expense: return .expense
        case .income: return .income
        }
    }
}

struct LedgerSettingsView: View {
    @Query private var ledgers: [LedgerModel]
    @Query private var subscriptions: [SubscriptionModel]
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: AppSession
    @Query(sort: \TxRecord.date, order: .reverse) private var all: [TxRecord]
    private var transactions: [TxRecord] { all.filter(\.isActiveTransaction) }
    private var ledgerChoices: [LedgerChoice] { LedgerChoice.choices(ledgers) }
    private var exportRange: Range<Date>? {
        CSVExport.days(from: exportStart, through: exportEnd)
    }
    @State private var csvURL: URL?
    @State private var exportDate: Date?
    @State private var exportError: String?
    @State private var exporting = false
    @State private var exportStart = Date.now
    @State private var exportEnd = Date.now
    @State private var exportLedger: String?
    @State private var exportType = ExportTypeFilter.all
    @State private var initializedExport = false
    @State private var showCategories = false
    @State private var showSubscriptions = false
    @State private var showPinned = false
    @State private var showTrash = false
    var body: some View {
        NavigationStack {
            PaperForm {
                Section("管理") {
                    NavigationLink {
                        BudgetView()
                    } label: {
                        Label("预算", systemImage: "chart.pie.fill").labelStyle(LedgerLabelStyle(color: PaperTheme.accent))
                    }
                    .accessibilityIdentifier("settingsBudget")
                    Button { showCategories = true } label: { Label("分类管理", systemImage: "square.grid.2x2.fill").labelStyle(LedgerLabelStyle(color: PaperTheme.income)) }
                    Button { showSubscriptions = true } label: { Label("订阅管理", systemImage: "arrow.triangle.2.circlepath").labelStyle(LedgerLabelStyle(color: PaperTheme.accent)) }
                    Button { showPinned = true } label: { Label("关注分类", systemImage: "star.fill").labelStyle(LedgerLabelStyle(color: PaperTheme.yellow)) }
                    Button { showTrash = true } label: { Label("最近删除", systemImage: "trash").labelStyle(LedgerLabelStyle(color: PaperTheme.expense)) }
                }
                Section("数据状态") {
                    DisclosureGroup("复盘与隐私") {
                        Text("个人 iCloud 同步财务资料、原则、分析、反馈和报告。API Key 通过 iCloud 钥匙串同步。")
                        Text("复盘默认关闭。开启后，账目与备注、收支汇总、原则、偏好、相关任务和财务资料将按需发送至所选服务商或自定义接口，可能产生费用。")
                        Text("关闭智能复盘可停止新请求。已发送的数据由服务商按其政策处理。")
                    }
                    Label(session.cloud.message, systemImage: "icloud")
                    if let success = session.cloud.lastSuccess {
                        LabeledContent("最近同步", value: success.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let saved = session.lastSaved {
                        LabeledContent("最近保存", value: saved.formatted(date: .omitted, time: .standard))
                    }
                }
                Section {
                    DatePicker("起始日期", selection: $exportStart, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .accessibilityIdentifier("exportStartDate")
                    DatePicker("结束日期", selection: $exportEnd, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .accessibilityIdentifier("exportEndDate")
                    Picker("归属", selection: $exportLedger) {
                        ForEach(LedgerScope.allCases, id: \.self) { Text($0.rawValue).tag($0.key) }
                        ForEach(ledgerChoices.filter { $0.id != "life" && $0.id != "work" }) {
                            Text($0.name).tag(Optional($0.id))
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("类型").font(.caption).foregroundStyle(PaperTheme.muted)
                        Picker("类型", selection: $exportType) {
                            ForEach(ExportTypeFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    Button(exporting ? "正在准备…" : "生成账单 CSV", action: export)
                        .disabled(exporting || exportRange == nil)
                    if let url = csvURL {
                        ShareLink(item: url) { Label("分享账单", systemImage: "square.and.arrow.up") }
                        if let exportDate { Text("生成于 \(exportDate.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(PaperTheme.muted) }
                    }
                    InlineValidation(message: exportRange == nil ? "结束日期不能早于起始日期。" : exportError)
                } header: { Text("导出") } footer: {
                    Text("含首尾两天，成本与收付分列。分享内容包括金额和备注。")
                }
                LedgerImportSection()
                Section("关于") {
                    LabeledContent("名称", value: "Life · OS")
                    LabeledContent("版本", value: appVersion)
                    LabeledContent("有效账目", value: "\(transactions.count) 笔")
                }
            }.readableWidth().paperScreen().navigationTitle("设置").ledgerInlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Label("完成", systemImage: "checkmark") } } }
                .financeSheet(isPresented: $showCategories) { CategoryManagerView() }
                .financeSheet(isPresented: $showSubscriptions) { SubscriptionsView() }
                .financeSheet(isPresented: $showPinned) { PinnedCategoryPicker() }
                .financeSheet(isPresented: $showTrash) { RecentlyDeletedView() }
                .onAppear {
                    guard !initializedExport else { return }
                    let calendar = Calendar.current
                    if let month = calendar.dateInterval(of: .month, for: session.month) {
                        exportStart = month.start
                        exportEnd = calendar.date(byAdding: .day, value: -1, to: month.end) ?? session.month
                    }
                    initializedExport = true
                }
                .onChange(of: exportStart) { _, _ in invalidateExport() }
                .onChange(of: exportEnd) { _, _ in invalidateExport() }
                .onChange(of: exportLedger) { _, _ in invalidateExport() }
                .onChange(of: exportType) { _, _ in invalidateExport() }
        }
    }
    private var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "1.3")（\(info["CFBundleVersion"] as? String ?? "8")）"
    }
    private func export() {
        guard let exportRange else { return }
        exporting = true
        defer { exporting = false }
        exportError = nil
        csvURL = nil
        exportDate = nil

        do {
            let filtered = transactions.filter {
                (exportLedger == nil || $0.ledgerKey == exportLedger) && exportRange.contains(LedgerSnapshot.recognitionDate($0))
                && (exportType.transactionType == nil || $0.type == exportType.transactionType)
            }
            guard !filtered.isEmpty else {
                exportError = "当前筛选条件下暂无账目。"
                return
            }
            let date = Date.now
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.calendar = Calendar(identifier: .gregorian)
            df.dateFormat = "yyyy-MM-dd HH:mm"
            let choices = ledgerChoices
            let snapshot = LedgerSnapshot(records: filtered, subscriptions: subscriptions, now: date)
            var payments = Dictionary(grouping: snapshot.events, by: \.id)
            var rows = ["日期,类型,金额,大类,子类,账本,备注,分期,状态,平摊方式,原币,原币金额,人民币汇率,汇率时间,收付方式,实际收付日期,实际收付金额"]
            for record in filtered {
                let foreign = record.foreignAmount
                let allocation = record.isInstallment || record.isSubscription ? record.allocation.rawValue : ""
                let baseFields: [String] = [
                    df.string(from: LedgerSnapshot.recognitionDate(record)), record.type.rawValue, String(format: "%.2f", record.amount),
                    record.categoryName, record.subcategoryName,
                    choices.first { $0.id == record.ledgerKey }?.name ?? record.ledgerKey,
                    record.note, record.isInstallment ? "\(record.installmentIndex)/\(record.installmentCount)" : "",
                    record.paymentState(at: date), allocation
                ]
                let currencyFields = foreign.map {
                    [$0.quote.currency.rawValue, String($0.original), String($0.quote.rate), df.string(from: $0.quote.timestamp)]
                } ?? ["", "", "", ""]
                // Keep the original columns. Match actual installment dates with statistics. Cash is reported only on the payment row.
                let payment = payments[record.reviewID]?.popLast()
                let method = record.isSubscription ? "订阅" : record.isInstallment ? record.paymentLabel : payment?.method ?? ""
                let cashFields = [method, payment.map { df.string(from: $0.date) } ?? "",
                                  payment.map { String(format: "%.2f", abs($0.signed)) } ?? ""]
                rows.append((baseFields + currencyFields + cashFields).map(CSVExport.escape).joined(separator: ","))
            }
            let csv = "\u{FEFF}" + rows.joined(separator: "\n")
            df.dateFormat = "yyyy-MM-dd"
            let filename = "Life-OS-\(df.string(from: exportStart))-至-\(df.string(from: exportEnd))-\(UUID().uuidString.prefix(8)).csv"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try Data(csv.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            csvURL = url
            exportDate = date
        } catch {
            exportError = "未能准备账单，请稍后重试。"
        }
    }
    private func invalidateExport() {
        guard initializedExport else { return }
        csvURL = nil
        exportDate = nil
        exportError = nil
    }
}
