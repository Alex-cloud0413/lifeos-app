import SwiftUI
import SwiftData

struct BudgetView: View {
    @EnvironmentObject private var session: AppSession
    @Query(sort: \BudgetModel.sortOrder) private var allBudgets: [BudgetModel]
    @Query private var transactions: [TxRecord]
    @State private var editing: BudgetModel?
    @State private var addingTotal = false
    @State private var addingCategory = false
    var body: some View {
        let budgets = BudgetRules.effective(allBudgets, month: session.month)
        let records = budgets.isEmpty ? [] : LedgerAnalytics.timeline(transactions, month: session.month)
        let totalSpent = LedgerAnalytics.detailExpenseTotal(records)
        let spentByCategory = Dictionary(grouping: records, by: \.categoryName)
            .mapValues { LedgerAnalytics.detailExpenseTotal($0) }

        VStack(spacing: 0) {
            LedgerMonthHeader(month: $session.month)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let total = budgets.first(where: \.isTotal) {
                        Button { editing = total } label: {
                            BudgetProgressCard(title: "总预算", spent: totalSpent, limit: total.amount)
                                .ledgerPanel()
                        }.buttonStyle(.plain)
                    } else {
                        Button("设置本月总预算") { addingTotal = true }.buttonStyle(PrimaryButtonStyle())
                    }
                    HStack {
                        Text("分类预算").font(.headline); Spacer()
                        Button { addingCategory = true } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                            .accessibilityLabel("添加分类预算")
                    }
                    ForEach(budgets.filter { !$0.isTotal }) { budget in
                        Button { editing = budget } label: {
                            BudgetProgressCard(title: budget.categoryName, spent: spentByCategory[budget.categoryName, default: 0], limit: budget.amount)
                                .ledgerPanel()
                        }.buttonStyle(.plain)
                    }
                }.padding(20).readableWidth()
            }
        }.readableWidth(1200).paperScreen().navigationTitle("预算").ledgerInlineTitle()
            .financeSheet(item: $editing) { BudgetEditView(budget: $0, month: session.month) }
            .financeSheet(isPresented: $addingTotal) { BudgetEditView(budget: nil, isTotalNew: true, month: session.month) }
            .financeSheet(isPresented: $addingCategory) { BudgetEditView(budget: nil, month: session.month) }
    }
}

struct BudgetProgressCard: View {
    let title: String
    let spent: Double
    let limit: Double
    var compact = false
    private var budgetLabel: some View {
        Text(compact ? "\(title) \(limit.asCurrency)" : title)
            .font(compact ? .footnote : .headline)
            .foregroundStyle(compact ? PaperTheme.muted : PaperTheme.ink)
    }
    private var balanceLabel: some View {
        Text(spent > limit ? "超支 \((spent - limit).asCurrency)" : "剩余 \((limit - spent).asCurrency)")
            .font(compact ? .footnote.weight(.medium) : .subheadline)
            .foregroundStyle(spent > limit ? PaperTheme.expense : PaperTheme.ink)
            .monospacedDigit()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 13) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    budgetLabel.fixedSize()
                    Spacer(minLength: 12)
                    balanceLabel.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    budgetLabel
                    balanceLabel
                }.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            GeometryReader { geometry in
                let progress = min(max(spent / max(limit, 0.01), 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(PaperTheme.soft)
                    Capsule().fill(spent > limit ? PaperTheme.red : PaperTheme.blue)
                        .frame(width: geometry.size.width * progress)
                }
            }
                .frame(height: compact ? 6 : 8)
            .clipShape(Capsule())
                .accessibilityLabel("预算使用进度")
                .accessibilityValue(limit > 0 ? "\(Int(spent / limit * 100))%" : "未设置")
            if !compact {
                AdaptiveRow {
                    Text("已计入 \(spent.asCurrency)"); AdaptiveSpacer(); Text("预算 \(limit.asCurrency)")
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct BudgetEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: AppSession
    private let ledger = LedgerChoice.legacyKey
    @Query private var all: [BudgetModel]
    @Query(sort: \CategoryModel.sortOrder) private var categories: [CategoryModel]
    var budget: BudgetModel?
    var isTotalNew = false
    var month: Date = .now
    @State private var amountText = ""
    @State private var category = ""
    @State private var baseline = ""
    @State private var didSetup = false
    @State private var discard = false
    @State private var deleting = false
    @State private var error: String?
    private var isTotal: Bool { budget?.isTotal ?? isTotalNew }
    private var fingerprint: String { amountText + "|" + category }
    private var available: [CategoryModel] {
        categories.filter { $0.parent == nil && $0.type == .expense && !$0.isArchived }
    }
    private var validation: String? {
        guard let amount = Double(amountText), amount.isFinite, amount > 0, amount < 1_000_000_000 else { return "预算需为 0.01 元至 10 亿元之间的有效金额。" }
        if (amount * 100).rounded() < 1 { return "预算至少为 0.01 元。" }
        if !isTotal && category.isEmpty { return "请选择分类。" }
        return nil
    }
    var body: some View {
        NavigationStack {
            PaperForm {
                if !isTotal {
                    Section("分类") {
                        if budget != nil { Text(category) }
                        else { Picker("分类", selection: $category) {
                            Text("请选择").tag("")
                            ForEach(available) { Text($0.name).tag($0.name) }
                        } }
                    }
                }
                Section {
                    TextField("金额", text: $amountText).ledgerDecimalPad()
                    InlineValidation(message: amountText.isEmpty ? nil : validation)
                } header: {
                    Text("\(month.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN")))) · 预算金额")
                } footer: {
                    Text("仅限当月，按明细支出计算。")
                }
                if budget != nil {
                    Section { Button("删除本月设置", role: .destructive) { deleting = true } }
                }
            }.paperScreen().navigationTitle(isTotal ? "总预算" : "分类预算").ledgerInlineTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button { if didSetup && fingerprint != baseline { discard = true } else { dismiss() } } label: { Label("取消", systemImage: "xmark") } }
                    ToolbarItem(placement: .confirmationAction) { Button(action: save) { Label("保存", systemImage: "checkmark") }.disabled(validation != nil) }
                }
                .onAppear {
                    guard !didSetup else { return }
                    amountText = budget.map { Calc.format($0.amount) } ?? ""; category = budget?.categoryName ?? ""
                    baseline = fingerprint; didSetup = true
                }
                .protectDraft(didSetup && fingerprint != baseline, confirming: $discard) { dismiss() }
                .confirmationDialog("删除本月设置？", isPresented: $deleting, titleVisibility: .visible) {
                    Button("删除预算设置", role: .destructive) {
                        guard let budget else { return }
                        let old = BudgetModel(categoryName: budget.categoryName, amount: budget.amount, sortOrder: budget.sortOrder, ledgerKey: budget.ledgerKey)
                        old.monthKey = budget.monthKey
                        old.importOrder = budget.importOrder
                        old.bookID = budget.bookID
                        context.delete(budget)
                        do {
                            try context.save(); session.saved("预算设置已删除", undo: {
                                context.insert(old)
                                do { try context.save(); session.saved("预算设置已恢复") }
                                catch { context.rollback(); session.failed("恢复失败，请重试。") }
                            }); dismiss()
                        } catch { context.rollback(); self.error = "删除失败，请重试。" }
                    }
                } message: { Text("只删除当前月份的预算，账目和其他月份不会改变。") }
                .alert("未能保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("好") { error = nil }
                } message: { Text(error ?? "") }
        }
    }
    private func save() {
        guard validation == nil, let value = Double(amountText) else { return }
        let key = SubscriptionEngine.monthKey(month)
        let name = isTotal ? "" : category
        if let existing = budget ?? BudgetRules.effective(all, ledger: ledger, month: month).first(where: { $0.categoryName == name }) {
            existing.amount = (value * 100).rounded() / 100
        } else {
            let new = BudgetModel(categoryName: name, amount: (value * 100).rounded() / 100, sortOrder: isTotal ? -1 : (all.map(\.sortOrder).max() ?? 0) + 1, ledgerKey: ledger)
            new.monthKey = key; context.insert(new)
        }
        do { try context.save(); session.saved("所选月份预算已保存"); dismiss() }
        catch { context.rollback(); self.error = "输入已保留，请稍后重试。" }
    }
}
