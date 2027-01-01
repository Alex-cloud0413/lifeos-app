import SwiftUI
import SwiftData

struct RecentlyDeletedView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var session: AppSession
    @Query(sort: \TxRecord.date, order: .reverse) private var records: [TxRecord]
    @State private var error: String?
    private var trash: [TxRecord] { records.filter { $0.isTrashed && !$0.isReviewMetadata } }
    var body: some View {
        NavigationStack {
            PaperList {
                if trash.isEmpty {
                    ContentUnavailableView("没有已删除账目", systemImage: "trash")
                } else {
                    Text("不计入统计或预算，不自动清空。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(trash) { record in
                    VStack(alignment: .leading, spacing: 10) {
                        TransactionRow(transaction: record)
                        Button("恢复这笔账") {
                            record.deletedAt = nil
                            do { try context.save(); session.saved("账目已恢复") }
                            catch { context.rollback(); self.error = "恢复失败，请稍后重试。" }
                        }.frame(minHeight: 44)
                    }.listRowBackground(PaperTheme.surface)
                }
            }.readableWidth().paperScreen().navigationTitle("最近删除").ledgerInlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Label("完成", systemImage: "checkmark") } } }
                .alert("未能恢复", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("好") { error = nil }
                } message: { Text(error ?? "") }
        }
    }
}
