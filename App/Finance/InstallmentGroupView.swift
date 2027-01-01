import SwiftUI
import SwiftData

struct InstallmentDeleteButtons: View {
    let record: TxRecord
    let records: [TxRecord]
    let onDelete: (InstallmentPlan.DeletionScope) -> Void

    var body: some View {
        Button("仅删除这一笔", role: .destructive) { onDelete(.single) }
        if record.installmentGroupID != nil {
            let following = InstallmentPlan.deletionTargets(for: record, scope: .following, among: records).count
            let all = InstallmentPlan.deletionTargets(for: record, scope: .all, among: records).count
            if following > 1 {
                Button("删除这一笔及后续（\(following) 笔）", role: .destructive) { onDelete(.following) }
            }
            if all > 1 {
                Button("删除整组分期（\(all) 笔）", role: .destructive) { onDelete(.all) }
            }
        }
    }
}

struct InstallmentGroupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: AppSession
    @Query private var records: [TxRecord]
    let record: TxRecord
    @State private var confirmingDelete = false
    @State private var verifying = false
    @State private var pendingPayment: TxRecord?
    @State private var editing: TxRecord?

    init(record: TxRecord) {
        self.record = record
        let groupID = record.installmentGroupID ?? UUID()
        _records = Query(filter: #Predicate<TxRecord> { $0.installmentGroupID == groupID })
    }

    private var group: [TxRecord] { InstallmentPlan.records(for: record, among: records) }

    var body: some View {
        let entries = group
        let active = entries.filter { !$0.isTrashed }
        return NavigationStack {
            PaperList {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.note.isEmpty ? record.displayCategory : record.note).font(.headline)
                        if let first = entries.first {
                            Text("首笔 \(first.date.formatted(date: .numeric, time: .omitted))" +
                                 (first.isTrashed ? " · 已删除" : ""))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text("\(record.paymentMode.rawValue) · \(record.allocation.rawValue) · 共 \(record.installmentCount) 笔 · 有效 \(active.count) 笔")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text("当前选择第 \(record.installmentIndex) 笔")
                            .font(.footnote).foregroundStyle(.secondary)
                        MoneyText(value: active.reduce(0) { $0 + $1.amount }, style: .title)
                    }
                    .padding(.vertical, 8)
                }
                if record.paymentMode == .legacy {
                    Section {
                        if InstallmentPlan.verifiableLegacyTotal(entries) != nil {
                            Button("核对整组付款方式") { verifying = true }
                        } else {
                            Text("分期记录不完整，暂不推算现金收付。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("按分期顺序") {
                    ForEach(active) { entry in
                        Button { editing = entry } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.date.formatted(date: .numeric, time: .omitted))
                                    .font(.caption).foregroundStyle(.secondary)
                                TransactionRow(transaction: entry)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("installmentGroupRow")
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if entry.paymentMode == .installment && entry.paidAt == nil {
                                Button(entry.type == .expense ? "确认实付" : "确认到账") { pendingPayment = entry }
                                    .tint(PaperTheme.accent)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain).readableWidth().paperScreen()
            .navigationTitle("整组分期").ledgerInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("完成", systemImage: "checkmark") }
                }
                ToolbarItem(placement: .ledgerTrailing) {
                    Button { confirmingDelete = true } label: { Label("删除分期", systemImage: "trash") }
                        .tint(.red).disabled(active.isEmpty)
                        .accessibilityIdentifier("deleteInstallmentGroup")
                }
            }
            .financeSheet(item: $editing) { TransactionEditor(editing: $0) }
            .confirmationDialog("整组付款方式", isPresented: $verifying, titleVisibility: .visible) {
                Button(record.type == .expense ? "已付款平摊" : "已收款平摊") { verify(.prepaid) }
                Button(record.type == .expense ? "分期付款" : "分期收款") { verify(.installment) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("一次付清按首笔日期计入全款。分期按确认的收付计入现金流。")
            }
            .confirmationDialog("确认本期收付", isPresented: Binding(
                get: { pendingPayment != nil }, set: { if !$0 { pendingPayment = nil } }
            ), presenting: pendingPayment) { entry in
                Button(entry.type == .expense ? "今天已付款" : "今天已到账") { confirm(entry) }
                Button("取消", role: .cancel) {}
            } message: { entry in
                Text("第 \(entry.installmentIndex) 期 · \(entry.amount.asCurrency)。其他日期请在编辑中设置。")
            }
            .confirmationDialog("删除哪些记录？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                InstallmentDeleteButtons(record: record, records: entries) { scope in
                    let targets = InstallmentPlan.deletionTargets(for: record, scope: scope, among: group)
                    if session.delete(targets, in: context) { dismiss() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("所选记录会移到最近删除，可撤销或恢复。")
            }
        }
    }

    private func verify(_ mode: PaymentMode) {
        guard InstallmentPlan.verify(group, as: mode) else {
            session.failed("分期记录已变化，请重新核对。")
            return
        }
        persist("已核对付款方式")
    }

    private func confirm(_ entry: TxRecord) {
        guard !entry.isTrashed && entry.paidAt == nil && entry.paymentMode == .installment else { return }
        entry.setPayment(.installment, paid: .now)
        entry.markForReview()
        persist(entry.type == .expense ? "已确认付款" : "已确认到账")
    }

    private func persist(_ message: String) {
        do {
            try context.save()
            session.saved(message)
        } catch {
            context.rollback()
            session.failed("未能保存，请重试。")
        }
    }
}
