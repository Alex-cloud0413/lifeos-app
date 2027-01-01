import SwiftUI

/// Both graphs stay visible when switching years. The completion graph uses
/// weeks as columns, and the planning graph keeps the familiar month layout.
struct PersonalCalendarYear: View {
    let year: Int
    let calendar: Calendar
    let tasks: [Record]
    let select: (String) -> Void
    let openDay: (Date) -> Void
    @State private var inspection: DayInspection?

    private struct DayInspection: Identifiable {
        let day: Date
        let completed: Bool
        var id: Date { day }
    }

    private var labels: [String] {
        calendar.firstWeekday == 2 ? ["一", "二", "三", "四", "五", "六", "日"] : ["日", "一", "二", "三", "四", "五", "六"]
    }

    var body: some View {
        let totals = PersonalCalendarTotals(tasks: tasks, year: year, calendar: calendar)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                legend("完成热力图", completed: true, count: totals.finished.values.reduce(0) { $0 + $1.count })
                finishedMap(totals.finished)
                Divider().padding(.vertical, 2)
                legend("任务密度", completed: false, count: totals.scheduled.values.reduce(0) { $0 + $1.count })
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 280), spacing: 18)], alignment: .center, spacing: 22) {
                    ForEach(1...12, id: \.self) { month in
                        monthView(month, totals.scheduled)
                    }
                }
            }.padding(16)
        }
        .sheet(item: $inspection) { item in
            let records = (item.completed ? totals.finished : totals.scheduled)[item.day] ?? []
            NavigationStack {
                List {
                    Section(item.completed ? "当天完成" : "原始计划") {
                        ForEach(records) { task in
                            Button {
                                inspection = nil
                                select(task.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(task.completed ? Color.completedInk : .secondary)
                                    Text(task.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .navigationTitle(item.day.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { inspection = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("查看日程") { inspection = nil; openDay(item.day) }
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 360, minHeight: 320)
            #else
            .presentationDetents([.medium, .large])
            #endif
        }
    }

    private func legend(_ title: String, completed: Bool, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.headline).foregroundStyle(completed ? Color.completedInk : .accentColor)
            Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text("少")
            ForEach([0, 1, 2, 3, 5], id: \.self) { count in
                RoundedRectangle(cornerRadius: 2.5).fill(heatColor(count, completed: completed)).frame(width: 11, height: 11)
            }
            Text("多")
        }.font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func monthView(_ month: Int, _ plans: [Date: [Record]]) -> some View {
        if let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
           let range = calendar.range(of: .day, in: .month, for: start) {
            let offset = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
            VStack(alignment: .leading, spacing: 7) {
                Text("\(month)月").font(.subheadline.weight(.semibold))
                    .foregroundStyle(calendar.isDate(start, equalTo: Date(), toGranularity: .month) ? Color.accentColor : .primary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 1), spacing: 2), count: 7), spacing: 2) {
                    ForEach(labels, id: \.self) { label in
                        Text(label).font(.system(size: 10)).foregroundStyle(.secondary).frame(height: 16)
                    }
                    ForEach(0..<42, id: \.self) { cell in
                        if range.contains(cell - offset + 1), let day = calendar.date(byAdding: .day, value: cell - offset, to: start) {
                            dayButton(day, count: plans[day]?.count ?? 0, completed: false, height: 22)
                        } else {
                            Color.clear.frame(height: 22)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func finishedMap(_ completions: [Date: [Record]]) -> some View {
        if let jan = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
           let start = calendar.dateInterval(of: .weekOfYear, for: jan)?.start,
           let dayCount = calendar.range(of: .day, in: .year, for: jan)?.count {
            let offset = (calendar.component(.weekday, from: jan) - calendar.firstWeekday + 7) % 7
            let weeks = (offset + dayCount + 6) / 7
            let nowWeek = (calendar.dateComponents([.day], from: start, to: Date()).day ?? 0) / 7
            HStack(spacing: 5) {
                VStack(spacing: 3) {
                    Color.clear.frame(height: 16)
                    ForEach(labels, id: \.self) { label in
                        Text(label).frame(height: 14)
                    }
                }.frame(width: 14)
                GeometryReader { geometry in
                    let width = max(14, (geometry.size.width + 3) / CGFloat(weeks) - 3)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            weekColumns {
                                ForEach(0..<weeks, id: \.self) { index in
                                    let first = calendar.date(byAdding: .day, value: index * 7, to: start) ?? start
                                    VStack(spacing: 3) {
                                        let isMonthStart = calendar.component(.day, from: first) <= 7
                                        let label = index == 0 ? "1" : String(calendar.component(.month, from: first))
                                        Text(index == 0 || (isMonthStart && label != "1") ? label : "")
                                            .frame(width: width, height: 16).minimumScaleFactor(0.7).lineLimit(1)
                                        ForEach(0..<7, id: \.self) { row in
                                            if let day = calendar.date(byAdding: .day, value: row, to: first),
                                               calendar.component(.year, from: day) == year {
                                                dayButton(day, count: completions[day]?.count ?? 0, completed: true, height: 14)
                                            } else {
                                                Color.clear.frame(height: 14)
                                            }
                                        }
                                    }.frame(width: width).id(index)
                                }
                            }
                        }
                        .onAppear { proxy.scrollTo((0..<weeks).contains(nowWeek) ? nowWeek : 0, anchor: .center) }
                    }
                }
            }
            .id(year)
            .font(.system(size: 10)).foregroundStyle(.secondary)
            .frame(height: 135)
        }
    }

    @ViewBuilder private func weekColumns<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(iOS)
        // Only build the weeks visible in the narrow horizontal viewport.
        LazyHStack(spacing: 3, content: content)
        #else
        HStack(spacing: 3, content: content)
        #endif
    }

    private func dayButton(_ date: Date, count: Int, completed: Bool, height: CGFloat) -> some View {
        let label = date.formatted(date: .abbreviated, time: .omitted) + (completed ? " 完成 " : " 计划 ") + "\(count) 项"
        return Button {
            if count > 0 { inspection = DayInspection(day: date, completed: completed) }
            else { openDay(date) }
        } label: {
            RoundedRectangle(cornerRadius: 3.5)
                .fill(heatColor(count, completed: completed))
                .frame(maxWidth: .infinity).frame(height: height)
                .overlay {
                    if !completed {
                        Text("\(calendar.component(.day, from: date))").font(.system(size: 11, weight: .medium))
                            .foregroundStyle(count >= 5 ? Color.onOcean : .primary)
                    }
                }
                .overlay {
                    if calendar.isDateInToday(date) {
                        RoundedRectangle(cornerRadius: 3.5).strokeBorder(count >= 5 ? Color.onOcean : .todayInk, lineWidth: 1.5)
                    }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }

    private func heatColor(_ count: Int, completed: Bool) -> Color {
        let base = completed ? Color.lifeGreen : .ocean
        switch count {
        case 0: return .secondary.opacity(0.08)
        case 1: return base.opacity(0.25)
        case 2: return base.opacity(0.45)
        case 3...4: return base.opacity(0.74)
        default: return base
        }
    }
}
