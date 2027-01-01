import SwiftUI
import SwiftData

/// Until the first edit, resolve the union of all previous lists. Keep the original
/// preference keys untouched, including when the user later clears the unified list.
private struct PinnedPreferences: DynamicProperty {
    @AppStorage("unifiedPinnedCategories") private var saved: String?
    @Query private var ledgers: [LedgerModel]

    func names(in categories: [CategoryModel]) -> [String] {
        let raw = saved ?? LedgerChoice.choices(ledgers).compactMap { ledger in
            let key = ledger.id == LedgerChoice.legacyKey ? "pinnedCategoryNames" : "pinnedCategoryNames." + ledger.id
            return UserDefaults.standard.string(forKey: key)
        }.joined(separator: "\n")
        return CategoryOperations.resolvedPins(raw, categories: categories)
    }

    func save(_ names: [String]) { saved = names.joined(separator: "\n") }
}

struct PinnedCategoryCards: View {
    let records: [TxRecord]
    private var pins = PinnedPreferences()
    @Query private var categories: [CategoryModel]
    @State private var showing = false

    init(records: [TxRecord]) {
        self.records = records
    }

    var body: some View {
        let names = pins.names(in: categories)
        if !names.isEmpty {
            Button {
                EntryFeedback.tap()
                showing = true
            } label: {
                Label("关注分类", systemImage: "star.fill")
                    .labelStyle(LedgerLabelStyle(color: PaperTheme.yellow))
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .center)
                    .background(PaperTheme.surface, in: Capsule())
                    .overlay { Capsule().strokeBorder(PaperTheme.rule, lineWidth: 0.75) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pinnedCategorySummary")
            .financeSheet(isPresented: $showing) {
                PinnedCategorySummary(names: names, records: records, categories: categories)
                    .presentationDetents([.medium, .large])

            }
        }
    }
}

private struct PinnedCategorySummary: View {
    @Environment(\.dismiss) private var dismiss
    let names: [String]
    let records: [TxRecord]
    let categories: [CategoryModel]
    var body: some View {
        NavigationStack {
            PaperList {
                ForEach(names, id: \.self) { name in
                    AdaptiveRow {
                        HStack {
                            CategoryGlyph(name: name, icon: categories.first {
                                $0.parent == nil && $0.type == .expense && $0.name == name
                            }?.icon ?? "", size: 30)
                            Text(name)
                        }
                        AdaptiveSpacer()
                        MoneyText(value: LedgerAnalytics.detailExpenseTotal(records.filter { $0.categoryName == name }))
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .paperScreen()
            .navigationTitle("关注分类 · 全部归属")
            .ledgerInlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Label("完成", systemImage: "checkmark") } } }
        }
    }
}
struct PinnedCategoryPicker: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PinnedSelection()
                .paperScreen().navigationTitle("关注分类").ledgerInlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Label("完成", systemImage: "checkmark") } } }
        }
    }
}
private struct PinnedSelection: View {
    private var pins = PinnedPreferences()
    @Query(sort: \CategoryModel.sortOrder) private var categories: [CategoryModel]
    var body: some View {
        let names = pins.names(in: categories)
        PaperList {
            ForEach(categories.filter { $0.parent == nil && $0.type == .expense && (!$0.isArchived || names.contains($0.name)) }) { category in
                Button {
                    var selected = names
                    if selected.contains(category.name) { selected.removeAll { $0 == category.name } } else { selected.append(category.name) }
                    pins.save(selected)
                } label: {
                    HStack {
                        CategoryGlyph(name: category.name, icon: category.icon)
                        Text(category.name); Spacer()
                        if names.contains(category.name) { Image(systemName: "checkmark") }
                    }.frame(minHeight: 44)
                }.accessibilityAddTraits(names.contains(category.name) ? .isSelected : [])
                    .listRowBackground(PaperTheme.surface)
            }
        }.scrollContentBackground(.hidden)
    }
}
