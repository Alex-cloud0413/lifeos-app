import SwiftUI
import SwiftData

struct SubscriptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \SubscriptionModel.createdAt) private var subscriptions: [SubscriptionModel]
    @State private var adding = false
    @State private var editing: SubscriptionModel?
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PaperList {
                    if subscriptions.isEmpty {
                        ContentUnavailableView {
                            Label("还没有订阅", systemImage: "arrow.triangle.2.circlepath")
                        } actions: {
                            Button("添加订阅") { adding = true }.buttonStyle(PrimaryButtonStyle())
                        }.listRowBackground(Color.clear)
                    } else {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("每月常规平摊").font(.subheadline).foregroundStyle(.secondary)
                                MoneyText(value: subscriptions.filter(\.isActive).reduce(0) { $0 + $1.monthlyAmortized }, style: .largeTitle)
                                Text("\(subscriptions.filter(\.isActive).count) 个进行中 · 不含首期优惠差额").font(.caption).foregroundStyle(.secondary)
                            }
                                .ledgerPanel()
                                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                        }
                        Section("订阅清单") {
                            ForEach(subscriptions) { sub in
                                Button { editing = sub } label: { SubscriptionRow(sub: sub) }.buttonStyle(.plain)
                                    .listRowBackground(Color.clear)
                                    .swipeActions(allowsFullSwipe: false) { Button("管理") { editing = sub }.tint(PaperTheme.accent) }
                            }
                        }
                    }
                }.listStyle(.plain).readableWidth()
            }.paperScreen().navigationTitle("订阅").ledgerInlineTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Label("完成", systemImage: "checkmark") } }
                    ToolbarItem(placement: .ledgerTrailing) {
                        if !subscriptions.isEmpty {
                            Button { adding = true } label: { Label("添加订阅", systemImage: "plus") }
                        }
                    }
                }.financeSheet(isPresented: $adding) { SubscriptionEditor() }
                .financeSheet(item: $editing) { SubscriptionEditor(editing: $0) }
        }
    }
}
struct SubscriptionRow: View {
    let sub: SubscriptionModel
    var body: some View {
        AdaptiveRow {
            HStack(alignment: .top, spacing: 10) {
                CategoryGlyph(name: sub.categoryName, icon: sub.categoryIcon)
                VStack(alignment: .leading, spacing: 5) {
                    Text(sub.name + (sub.ledgerKey == "work" ? " · 个人事业" : "")).font(.body)
                    Text(sub.cycle.rawValue + " · " + (sub.foreignAmount.map { $0.quote.currency.display($0.original) } ?? sub.amount.asCurrency) + (sub.isActive ? "" : " · 已停止"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            AdaptiveSpacer()
            VStack(alignment: .leading, spacing: 4) {
                MoneyText(value: sub.amortized, style: .headline)
                Text(sub.allocation.averageLabel).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 8).accessibilityElement(children: .combine)
    }
}
