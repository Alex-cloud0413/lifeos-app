import SwiftUI
import SwiftData

private let ledgerRowInsets = EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)

struct LedgerDetailsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var session: AppSession
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingAdd = false
    #if os(iOS)
    private var transactions: [TxRecord] { session.pages.transactions }
    private var subscriptions: [SubscriptionModel] { session.pages.subscriptions }
    private var budgets: [BudgetModel] { session.pages.budgets }
    #else
    @Query(sort: \TxRecord.date, order: .reverse) private var transactions: [TxRecord]
    @Query private var subscriptions: [SubscriptionModel]
    @Query private var budgets: [BudgetModel]
    init(month: Date, today: Date) {
        _transactions = Query(filter: LedgerAnalytics.pageRecords(month: month, today: today),
                              sort: \TxRecord.date, order: .reverse)
    }
    #endif
    @State private var todayExpanded = false
    @State private var editingRecord: TxRecord?
    @State private var editingSubscription: SubscriptionModel?
    @State private var managingInstallment: TxRecord?
    @State private var deletingInstallment: TxRecord?
    private var initialDate: Date {
        if Calendar.current.isDate(session.month, equalTo: .now, toGranularity: .month) { return .now }
        var parts = Calendar.current.dateComponents([.year, .month], from: session.month)
        parts.day = min(Calendar.current.component(.day, from: .now), Calendar.current.range(of: .day, in: .month, for: session.month)?.count ?? 28)
        parts.hour = 12
        return Calendar.current.date(from: parts) ?? session.month
    }
    var body: some View {
        #if os(macOS)
        page
        #else
        NavigationStack { page.toolbar(.hidden, for: .navigationBar) }
        #endif
    }

    private var page: some View {
        #if os(iOS)
        let records = session.pages.records
        let expenses = session.pages.expenses
        let income = session.pages.income
        #else
        let records = LedgerAnalytics.timeline(transactions, month: session.month)
        let calendar = Calendar.current
        let current = calendar.isDate(session.month, equalTo: .now, toGranularity: .month)
        let expenses = (current ? records : transactions).filter {
            $0.isDetailExpense && calendar.isDateInToday(LedgerSnapshot.recognitionDate($0))
        }
        let receipts = LedgerSnapshot(records: transactions.filter { $0.type == .income }, subscriptions: subscriptions)
        let month = calendar.dateInterval(of: .month, for: session.month) ?? DateInterval()
        let income = receipts.amounts(from: month.start, to: month.end, ledger: nil).income
        #endif
        return GeometryReader { geometry in
            let wide = geometry.size.width >= 800 && !typeSize.isAccessibilitySize
            VStack(spacing: 0) {
                LedgerMonthHeader(month: $session.month)
                if wide {
                    HStack(alignment: .top, spacing: 4) {
                        ledgerList { summaryRows(records: records, expenses: expenses, income: income) }
                            .frame(width: min(380, geometry.size.width * 0.34))
                        recordList(records: records, expenses: expenses, income: income, includeSummary: false)
                    }
                } else {
                    recordList(records: records, expenses: expenses, income: income, includeSummary: true)
                }
            }.readableWidth(1200)
        }.paperScreen()
            .financeSheet(isPresented: $showingAdd) { TransactionEditor(initialDate: initialDate) }
            .financeSheet(item: $editingRecord) { TransactionEditor(editing: $0) }
            .financeSheet(item: $editingSubscription) { SubscriptionEditor(editing: $0) }
            .financeSheet(item: $managingInstallment) { InstallmentGroupView(record: $0) }
            .confirmationDialog("删除哪些记录？", isPresented: Binding(
                get: { deletingInstallment != nil },
                set: { if !$0 { deletingInstallment = nil } }
            ), titleVisibility: .visible, presenting: deletingInstallment) { record in
                InstallmentDeleteButtons(record: record, records: transactions) { scope in
                    let targets = InstallmentPlan.deletionTargets(for: record, scope: scope, among: transactions)
                    session.delete(targets, in: context)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("所选记录会移到最近删除，可撤销或恢复。")
            }
    }

    private func summary(records: [TxRecord], income: Double) -> some View {
        let expense = LedgerAnalytics.detailExpenseTotal(records)
        return VStack(alignment: .leading, spacing: 14) {
            ReviewCard()
                .buttonStyle(.plain)
            VStack(spacing: 18) {
                MonthLedgerSummary(expense: expense, income: income)
                if let budget = BudgetRules.effective(budgets, month: session.month).first(where: { $0.isTotal && $0.amount > 0 }) {
                    BudgetProgressCard(title: "预算", spent: expense, limit: budget.amount, compact: true)
                }
            }
            .ledgerPanel()
            AdaptiveRow {
                PinnedCategoryCards(records: records)
                Button {
                    EntryFeedback.tap()
                    showingAdd = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "plus").accessibilityHidden(true)
                        Text("记一笔")
                    }
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(PaperTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(PaperTheme.accent, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addTransaction")
            }
        }
        .padding(.bottom, 10)
    }

    private func summaryRows(records: [TxRecord], expenses: [TxRecord], income: Double) -> some View {
        let todayTotal = LedgerAnalytics.detailExpenseTotal(expenses)
        return Section {
            summary(records: records, income: income).listRowInsets(ledgerRowInsets)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            Button { todayExpanded.toggle() } label: {
                HStack(spacing: 10) {
                    AdaptiveRow {
                        Label("今日支出", systemImage: "calendar")
                            .font(.subheadline.weight(.semibold))
                            .labelStyle(LedgerLabelStyle(color: PaperTheme.accent))
                        AdaptiveSpacer()
                        Text(todayTotal.asCurrency)
                            .font(.system(.subheadline, design: .rounded, weight: .semibold)).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    DisclosureChevron(expanded: todayExpanded)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("todayExpenseToggle")
            .accessibilityLabel("今日支出，\(todayTotal.asCurrency)")
            .accessibilityValue(todayExpanded ? "已展开" : "已收起")
            .listRowInsets(ledgerRowInsets)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)

            if todayExpanded {
                if expenses.isEmpty {
                    Text("今天还没有支出")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                        .listRowInsets(ledgerRowInsets)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    DailyTransactionRows(entries: DailyLedgerRows(expenses), inTodaySummary: true) { record in
                        transactionListRow(record, placement: .todaySummary)
                            .accessibilityIdentifier("todayExpenseRow")
                    }
                    .id(Calendar.current.startOfDay(for: .now))
                }
            }
        }
    }

    private func ledgerList<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        // A completed review must not interrupt browsing. Only a successful entry save resets the list.
        #if os(macOS)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4, pinnedViews: [.sectionHeaders], content: rows)
                .padding(.horizontal, 20).padding(.vertical, 8)
        }
        .id(session.transactionSaveRevision)
        #else
        PaperList(content: rows)
            .id(session.transactionSaveRevision)
            .listStyle(.plain).scrollContentBackground(.hidden)
            .contentMargins(.top, 8, for: .scrollContent)
        #endif
    }

    private func recordList(records: [TxRecord], expenses: [TxRecord], income: Double, includeSummary: Bool) -> some View {
        // Capture one grouping for all lazy section/header closures in this render.
        let grouped = Dictionary(grouping: records) { Calendar.current.startOfDay(for: LedgerSnapshot.recognitionDate($0)) }
        let days = grouped.keys.sorted(by: >)
        return ledgerList {
            if includeSummary { summaryRows(records: records, expenses: expenses, income: income) }
            if records.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.title).accessibilityHidden(true)
                        Text("本月暂无记录").font(.subheadline)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            ForEach(days, id: \.self) { day in
                let dayRecords = grouped[day] ?? []
                Section {
                    DailyTransactionRows(entries: DailyLedgerRows(dayRecords)) { record in
                        transactionListRow(record)
                    }
                } header: {
                    DayHeader(day: day, total: dayRecords.reduce(0) { $0 + $1.signedAmount },
                              includesPlans: dayRecords.contains { !LedgerSnapshot.isRecognized($0) })
                        .listRowInsets(ledgerRowInsets)
                        #if os(macOS)
                        .padding(.vertical, 9).background(Color.paper)
                        #endif
                }
            }
        }
    }

    private func transactionListRow(_ record: TxRecord, placement: TransactionRow.Placement = .timeline) -> some View {
        Button { edit(record) } label: {
            TransactionRow(transaction: record, subscription: subscription(for: record), placement: placement)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain).listRowBackground(Color.clear)
            .listRowSeparator(.hidden).listRowInsets(ledgerRowInsets)
            #if os(macOS)
            .contextMenu {
                if !record.isSubscription { Button("编辑") { edit(record) } }
                rowActions(record)
            }
            #else
            .swipeActions(edge: .trailing, allowsFullSwipe: false) { rowActions(record) }
            #endif
    }

    @ViewBuilder private func rowActions(_ record: TxRecord) -> some View {
        if record.isSubscription {
            Button("管理订阅") { edit(record) }.tint(PaperTheme.accent)
        } else if record.installmentGroupID != nil {
            Button("删除") { deletingInstallment = record }.tint(.red)
            Button("整组分期") { managingInstallment = record }.tint(PaperTheme.accent)
        } else {
            Button("删除", role: .destructive) { session.delete([record], in: context) }
        }
    }

    private func subscription(for record: TxRecord) -> SubscriptionModel? {
        guard record.isSubscription else { return nil }
        return subscriptions.first { $0.uid == record.subscriptionUID }
    }

    private func edit(_ record: TxRecord) {
        if let sub = subscription(for: record) {
            editingSubscription = sub
        } else { editingRecord = record }
    }

}

private struct DisclosureChevron: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let expanded: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(PaperTheme.muted)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
            .accessibilityHidden(true)
    }
}

private struct DailyTransactionRows<Row: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entries: DailyLedgerRows
    var inTodaySummary = false
    let row: (TxRecord) -> Row
    @State private var expanded = false

    private var allocationSummary: String {
        var label = "\(entries.allocations.count) 笔"
        if !expanded {
            if entries.allocations.contains(where: { $0.isInstallment && $0.paymentMode == .installment && $0.paidAt == nil }) {
                label += " · 含待付"
            } else if entries.allocations.contains(where: { $0.isInstallment && $0.paymentMode == .legacy }) {
                label += " · 待核对"
            }
        }
        return label
    }

    var body: some View {
        ForEach(entries.regular, content: row)
        if !entries.allocations.isEmpty {
            Button { expanded.toggle() } label: {
                AdaptiveRow {
                    HStack(spacing: 8) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.body.weight(.medium))
                            .foregroundStyle(PaperTheme.accent)
                            .frame(width: 38, height: 38)
                            .background(PaperTheme.tone(PaperTheme.blue), in: Circle())
                            .padding(.trailing, 4)
                        Text("分期摊销").font(.subheadline.weight(.medium)).foregroundStyle(PaperTheme.ink)
                        Text(allocationSummary).font(.caption).foregroundStyle(PaperTheme.muted)
                        DisclosureChevron(expanded: expanded)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    MoneyText(value: entries.allocationTotal, style: .subheadline, prefix: "−", design: .rounded)
                        .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
                        .layoutPriority(1)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(inTodaySummary ? "todayAllocationToggle" : "dayAllocationToggle")
            .accessibilityLabel("分期摊销，\(allocationSummary)，合计 \(entries.allocationTotal.asCurrency)")
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .listRowInsets(ledgerRowInsets)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            if expanded {
                ForEach(entries.allocations, content: row)
            }
        }
    }
}

private struct MonthLedgerSummary: View {
    let expense: Double
    let income: Double

    var body: some View {
        // Fit both values together, so a longer amount never shrinks just one side.
        ViewThatFits(in: .horizontal) {
            row(.title2)
            row(.title3)
            row(.body)
            row(.callout)
            row(.body, labelsAbove: true)
            row(.caption, labelsAbove: true)
            row(.system(size: 16), labelsAbove: true)
            ScrollView(.horizontal) { row(.body, labelsAbove: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ font: Font, labelsAbove: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            metric("支出", expense, color: PaperTheme.expense, labelsAbove: labelsAbove)
            Spacer(minLength: 12)
            metric("收入", income, color: PaperTheme.income, labelsAbove: labelsAbove)
        }
        .font(font.weight(.semibold))
    }

    private func metric(_ title: String, _ value: Double, color: Color, labelsAbove: Bool) -> some View {
        let layout = labelsAbove
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(color)
            Text(value.asCurrency).fontDesign(.rounded).monospacedDigit()
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当月\(title)")
        .accessibilityValue(value.asCurrency)
    }
}

struct MoneyText: View {
    let value: Double
    var style: Font.TextStyle = .body
    var prefix = ""
    var design: Font.Design = .rounded
    var body: some View {
        ViewThatFits(in: .horizontal) {
            amount
            ScrollView(.horizontal, showsIndicators: false) {
                amount
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(prefix + value.asCurrency)
    }
    private var amount: some View {
        Text(prefix + value.asCurrency).font(.system(style, design: design)).monospacedDigit().fixedSize()
    }
}

struct DayHeader: View {
    let day: Date
    let total: Double
    let includesPlans: Bool
    var body: some View {
        AdaptiveRow {
            Text(day.asDayTitle)
            AdaptiveSpacer()
            let net = abs(total) < 0.005 ? 0 : total
            HStack(spacing: 5) {
                Text(includesPlans ? "结余（含计划）" : "结余")
                Text((net > 0 ? "+" : "") + net.asCurrency)
                    .foregroundStyle(net > 0 ? PaperTheme.income : PaperTheme.muted)
            }
            .accessibilityElement(children: .combine)
        }
            .font(.footnote.weight(.medium)).monospacedDigit().foregroundStyle(PaperTheme.muted)
    }
}

struct TransactionRow: View {
    enum Placement { case standard, timeline, todaySummary }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    let transaction: TxRecord
    var subscription: SubscriptionModel? = nil
    var placement: Placement = .standard
    var displayedAmount: Double? = nil

    var body: some View {
        let ink = rowInk
        AdaptiveRow {
            HStack(spacing: 12) {
                CategoryGlyph(name: transaction.categoryName, icon: transaction.categoryIcon, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.78)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(ink)
                    let metadata = detail
                    if !metadata.isEmpty {
                        Text(metadata)
                            .font(.caption)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.85)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(contrast == .increased ? PaperTheme.ink : PaperTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            MoneyText(value: displayedAmount ?? transaction.amount, prefix: transaction.type == .expense ? "−" : "+")
                .fontWeight(.medium)
                .foregroundStyle(transaction.type == .income ? PaperTheme.income : ink)
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
                .layoutPriority(1)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
    private var rowInk: Color {
        let muted = (placement == .todaySummary && isAllocation) || isLaterAllocation
        if contrast == .increased || !muted { return PaperTheme.ink }
        return PaperTheme.muted
    }
    private var isAllocation: Bool { transaction.isInstallment || transaction.isSubscription }
    private var isLaterAllocation: Bool {
        if let subscription {
            return SubscriptionEngine.isLaterAllocation(on: transaction.date, unit: transaction.allocation,
                                                        for: subscription)
        }
        return transaction.isInstallment && transaction.installmentIndex > 1
    }
    private var title: String {
        let note = transaction.note.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return note.isEmpty ? transaction.displayCategory : note
    }
    private var detail: String {
        var parts: [String] = []
        if transaction.ledgerKey == "work" { parts.append("个人事业") }
        else if transaction.ledgerKey != LedgerChoice.legacyKey { parts.append("原自定义账本") }
        if transaction.isInstallment {
            switch transaction.paymentMode {
            case .legacy: parts.append("待核对")
            case .prepaid:
                if let total = transaction.prepaidTotal {
                    let label = transaction.type == .expense ? "已付 " : "已收 "
                    parts.append(label + total.asCurrency)
                }
            case .installment:
                let paid = transaction.paidAt != nil
                if transaction.type == .expense { parts.append(paid ? "已付" : "待付") }
                else { parts.append(paid ? "已收" : "待收") }
            }
            let label = transaction.allocation == .day ? "按天平摊" : "分期"
            parts.append("\(label) \(transaction.installmentIndex)/\(transaction.installmentCount)")
        }
        if transaction.isSubscription {
            parts.append(transaction.allocation == .day ? "订阅 · 按天平摊" : "订阅平摊")
        }
        if let foreign = transaction.foreignAmount, (displayedAmount ?? transaction.amount) == transaction.amount {
            parts.append(foreign.quote.currency.display(foreign.original))
        }
        if transaction.paymentState(at: .now) == "计划" { parts.append("计划") }
        return parts.joined(separator: " · ")
    }
}
