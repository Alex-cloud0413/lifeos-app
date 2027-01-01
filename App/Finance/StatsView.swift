import SwiftUI
import SwiftData
import Charts

private enum StatsDestination: Hashable {
    case category(String)
    case transactions(parent: String, child: String)
}

struct StatsView: View {
    @EnvironmentObject private var session: AppSession
    @State private var scope = LedgerScope.all
    @State private var type = StatsMetric.cost
    @State private var localPath = NavigationPath()
    var statsPath: Binding<NavigationPath>? = nil

    var body: some View {
        NavigationStack(path: statsPath ?? $localPath) {
            VStack(spacing: 0) {
                LedgerMonthHeader(month: $session.month)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("归属", selection: $scope) {
                            ForEach(LedgerScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("statsScope")
                        Picker("收支类型", selection: $type) {
                            ForEach(StatsMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("statsMetric")
                        StatsBreakdown(ledger: scope.key, month: session.month, type: type)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 28)
                    .readableWidth(1100)
                }
            }.readableWidth(1200).paperScreen()
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(for: StatsDestination.self) { destination in
                switch destination {
                case .category(let name):
                    ScrollView {
                        StatsBreakdown(ledger: scope.key, month: session.month, type: type, parent: name)
                            .padding(20).readableWidth(1100)
                    }.paperScreen().navigationTitle(name).ledgerInlineTitle()
                case .transactions(let parent, let child):
                    StatsTransactions(ledger: scope.key, month: session.month, type: type, parent: parent, child: child)
                }
            }
        }
    }
}

struct StatsBreakdown: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var records: [TxRecord]
    @Query private var subscriptions: [SubscriptionModel]
    private var metric: String { type.rawValue }
    let ledger: String?; let month: Date; let type: StatsMetric
    var parent: String? = nil
    private struct MonthTotal: Identifiable {
        let id: Int
        let date: Date
        let amount: Double
    }
    private struct Slice: Identifiable {
        let stat: CategoryTotal
        let color: Color
        let icon: String
        var id: String { stat.id }
    }
    var body: some View {
        let series = StatsSeries(records, subscriptions: subscriptions, ledger: ledger, metric: type)
        let monthly = series.inMonth(month)
        let scoped = monthly.filter { parent == nil || $0.categoryName == parent }
        let total = series.total(scoped)
        let overall = series.total(monthly)
        let stats = LedgerAnalytics.categories(scoped, children: parent != nil, value: series.amount)
        let icons = Dictionary(scoped.map { ($0.categoryName, $0.categoryIcon) },
                               uniquingKeysWith: { $0.isEmpty ? $1 : $0 })
        let slices = stats.enumerated().map { index, stat in
            // Keep top-level categories consistent with entry and timeline glyphs.
            Slice(stat: stat, color: parent == nil ? PaperTheme.categoryTint(stat.name) : PaperTheme.chart[index % PaperTheme.chart.count],
                  icon: icons[parent ?? stat.name] ?? "")
        }

        VStack(alignment: .leading, spacing: 22) {
            summary(total: total, overall: overall, count: scoped.count, slices: slices)
            if stats.isEmpty {
                ContentUnavailableView("暂无账目", systemImage: "chart.pie")
            } else {
                let monthTotals = (0..<6).map { index in
                    let date = Calendar.current.date(byAdding: .month, value: index - 5, to: month) ?? month
                    let amount = series.total(series.inMonth(date, parent: parent))
                    return MonthTotal(id: index, date: date, amount: amount)
                }
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(alignment: .top, spacing: 20) {
                            rankings(slices, overall: overall).frame(minWidth: 470)
                            trend(monthTotals).frame(width: 320)
                        }
                    }
                    VStack(spacing: 20) {
                        rankings(slices, overall: overall)
                        trend(monthTotals)
                    }
                }
            }
        }
    }
    private func summary(total: Double, overall: Double, count: Int, slices: [Slice]) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text((parent ?? "本月") + metric)
                    .font(.subheadline.weight(.medium)).foregroundStyle(PaperTheme.muted)
                ViewThatFits(in: .horizontal) {
                    Text(total.asCurrency).font(.system(.title, design: .rounded)).monospacedDigit().fixedSize()
                    MoneyText(value: total, style: .title3, design: .rounded)
                }
                    .fontWeight(.semibold)
                    .accessibilityElement(children: .ignore).accessibilityLabel(total.asCurrency)
                    .accessibilityIdentifier("statsTotal")
                Text("\(count) 笔" + (parent == nil ? "" : " · 占本月\(metric) \(percent(overall > 0 ? total / overall : 0))"))
                    .font(.footnote).foregroundStyle(PaperTheme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if total > 0 && !typeSize.isAccessibilitySize {
                // The list below provides the same categories and exact percentages in reading order.
                Chart(slices) { slice in
                    SectorMark(angle: .value("金额", slice.stat.amount), innerRadius: .ratio(0.67),
                               angularInset: slices.count == 1 ? 0 : min(1.4, CGFloat(slice.stat.share) * 55))
                        .cornerRadius(slices.count == 1 ? 0 : 2)
                        .foregroundStyle(slice.color)
                }
                .frame(width: 94, height: 94)
                .accessibilityHidden(true)
            }
        }
        .ledgerPanel()
    }

    private func rankings(_ slices: [Slice], overall: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(parent == nil ? "分类构成" : "子分类构成").font(.headline).padding(.bottom, 5)
            ForEach(slices) { slice in
                let stat = slice.stat
                if let parent {
                    NavigationLink(value: StatsDestination.transactions(parent: parent, child: stat.name)) {
                        rankRow(slice, overall: overall)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink(value: StatsDestination.category(stat.name)) {
                        rankRow(slice, overall: overall)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("category-" + stat.name)
                }
            }
        }
    }
    private func rankRow(_ slice: Slice, overall: Double) -> some View {
        let stat = slice.stat
        return HStack(spacing: 11) {
            CategoryGlyph(name: parent ?? stat.name, icon: slice.icon, size: 38, tint: slice.color)
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 4) {
                    Text(stat.name).font(.body.weight(.medium))
                    Text(percent(stat.share) + (parent == nil ? "" : " · 占本月\(metric) \(percent(overall > 0 ? stat.amount / overall : 0))"))
                        .font(.caption).monospacedDigit().foregroundStyle(PaperTheme.muted)
                }
                AdaptiveSpacer()
                MoneyText(value: stat.amount, style: .headline, design: .rounded)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 11).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    private func trend(_ totals: [MonthTotal]) -> some View {
        let color: Color = type == .received ? PaperTheme.green : type == .paid ? PaperTheme.red : PaperTheme.blue
        return VStack(alignment: .leading, spacing: 16) {
            Text("近六个月" + metric).font(.headline)
            Chart(totals) { total in
                BarMark(x: .value("月份", total.date.formatted(.dateTime.month(.twoDigits))),
                        y: .value("金额", total.amount), width: .ratio(0.58))
                    .cornerRadius(5)
                    .foregroundStyle(total.id == 5 ? color : color.opacity(0.28))
                    .accessibilityLabel(total.date.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN"))))
                    .accessibilityValue((parent.map { $0 + "，" } ?? "") + metric + total.amount.asCurrency)
            }.frame(height: 170)
            DisclosureGroup("查看每月金额") {
                ForEach(totals) { total in
                    AdaptiveRow {
                        Text(total.date.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN"))))
                        AdaptiveSpacer(); MoneyText(value: total.amount, design: .rounded)
                    }.padding(.vertical, 6).accessibilityElement(children: .combine)
                }
            }.font(.subheadline)
        }
        .ledgerPanel()
    }
    private func percent(_ value: Double) -> String { String(format: "%.1f%%", value * 100) }
}

struct StatsTransactions: View {
    @Query(sort: \TxRecord.date, order: .reverse) private var records: [TxRecord]
    @Query private var subscriptions: [SubscriptionModel]
    @State private var editing: TxRecord?
    @State private var editingSubscription: SubscriptionModel?
    let ledger: String?; let month: Date; let type: StatsMetric; let parent: String; let child: String
    var body: some View {
        let series = StatsSeries(records, subscriptions: subscriptions, ledger: ledger, metric: type)
        let scoped = series.inMonth(month, parent: parent)
            .filter { ($0.subcategoryName.isEmpty ? "未分子类" : $0.subcategoryName) == child }
            .sorted { series.date($0) > series.date($1) }
        PaperList {
            Section {
                Text(month.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN"))) + " · " + parent + " · " + type.rawValue)
                    .font(.subheadline).foregroundStyle(PaperTheme.muted)
                MoneyText(value: series.total(scoped), style: .title, design: .rounded).fontWeight(.semibold)
            }
            ForEach(scoped) { record in
                let subscription = record.isSubscription ? subscriptions.first { $0.uid == record.subscriptionUID } : nil
                Button {
                    if let subscription { editingSubscription = subscription }
                    else { editing = record }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(series.date(record).asDayTitle).font(.caption).foregroundStyle(PaperTheme.muted)
                        TransactionRow(transaction: record, subscription: subscription, displayedAmount: series.amount(record))
                    }
                }.buttonStyle(.plain).listRowBackground(PaperTheme.surface)
            }
        }.readableWidth().paperScreen().navigationTitle(child).ledgerInlineTitle()
            .financeSheet(item: $editing) { TransactionEditor(editing: $0) }
            .financeSheet(item: $editingSubscription) { SubscriptionEditor(editing: $0) }
    }
}
