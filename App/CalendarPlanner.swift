import SwiftUI

struct CalendarPlanner: View {
    @Environment(DaylineStore.self) private var store
    let selectedTask: String?
    let selectTask: (String) -> Void
    // Supplied by the all-tasks query, which already removes notes, hidden
    // tasks and archived lists. Do not walk the hierarchy again on redraw.
    let tasks: [Record]

    @State private var focusDate = Date()
    @State private var showDatePicker = false
    @State private var todayTrigger = 0
    private struct RepeatingEdit {
        let task: Record
        let placement: CalendarPlacement
        var removal: Bool {
            if case .undated = placement { return true }
            return false
        }
    }
    @State private var repeatingEdit: RepeatingEdit?
    @AppStorage("personalCalendar.page") private var display = "week"
    @AppStorage("personalCalendar.firstWeekday") private var firstWeekday = 2
    @AppStorage("personalCalendar.now") private var showNow = true
    @AppStorage("personalCalendar.allDay") private var showAllDay = true
    @AppStorage("personalCalendar.completed") private var showCompleted = true
    @AppStorage("personalCalendar.colors") private var useListColors = true
    @AppStorage("personalCalendar.lunar") private var showLunar = true
    @AppStorage("personalCalendar.holidays") private var showHolidays = true

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .autoupdatingCurrent
        #if os(iOS)
        // The year overview always runs Sunday–Saturday. Leave the saved
        // week preference untouched when opening a day from a thumbnail.
        value.firstWeekday = display == "year" ? 1 : firstWeekday
        #else
        value.firstWeekday = firstWeekday
        #endif
        return value
    }
    private var year: Int { calendar.component(.year, from: focusDate) }
    private var visibleDays: [Date] {
        guard display == "week", let start = calendar.dateInterval(of: .weekOfYear, for: focusDate)?.start else {
            return [calendar.startOfDay(for: focusDate)]
        }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
    private var period: String {
        if display == "year" { return "\(year)年" }
        if display == "week", let first = visibleDays.first, let last = visibleDays.last,
           !calendar.isDate(first, equalTo: last, toGranularity: .month) {
            if !calendar.isDate(first, equalTo: last, toGranularity: .year) {
                return "\(calendar.component(.year, from: first)).12 – \(calendar.component(.year, from: last)).01"
            }
            return "\(calendar.component(.year, from: first))年 \(calendar.component(.month, from: first))–\(calendar.component(.month, from: last))月"
        }
        return "\(year)年\(calendar.component(.month, from: focusDate))月"
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if display == "year" {
                PersonalCalendarYear(year: year, calendar: calendar, tasks: tasks, select: selectTask) { date in
                    focusDate = date
                    display = "day"
                }
            } else {
                PersonalCalendarSchedule(
                    days: visibleDays, calendar: calendar,
                    tasks: tasks.filter { showCompleted || !$0.completed },
                    showNow: showNow, showAllDay: showAllDay, showLunar: showLunar, showHolidays: showHolidays,
                    selectedID: selectedTask, todayTrigger: todayTrigger,
                    tint: tint, select: selectTask,
                    goToDay: { focusDate = $0; display = "day" },
                    move: move
                )
            }
        }
        .confirmationDialog("修改重复任务", isPresented: Binding(
            get: { repeatingEdit != nil },
            set: { if !$0 { repeatingEdit = nil } }
        ), titleVisibility: .visible, presenting: repeatingEdit) { edit in
            if edit.removal {
                Button("移出排期并停止重复", role: .destructive) { apply(edit.task, .undated) }
            } else {
                Button("仅本次") { apply(edit.task, edit.placement, scope: "this") }
                Button("本次及以后") { apply(edit.task, edit.placement, scope: "future") }
            }
            Button("取消", role: .cancel) {}
        } message: { edit in
            if edit.removal { Text("「\(edit.task.title)」将变为无日期任务，已有的完成记录会保留。") }
            else { Text("此次改期要应用到「\(edit.task.title)」的哪些任务？") }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                periodButton
                navigation
                Spacer(minLength: 16)
                modePicker.frame(width: 156)
                settings
            }.fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    periodButton
                    Spacer(minLength: 2)
                    navigation
                }
                HStack(spacing: 10) {
                    modePicker
                    settings
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var periodButton: some View {
        Button { showDatePicker.toggle() } label: {
            HStack(spacing: 6) {
                Text(verbatim: period).font(.headline).minimumScaleFactor(0.8)
                    #if os(iOS)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    #else
                    .lineLimit(1)
                    #endif
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("跳转日期")
        .popover(isPresented: $showDatePicker) {
            DatePicker("跳转日期", selection: Binding(get: { focusDate }, set: {
                focusDate = $0
                showDatePicker = false
            }), displayedComponents: .date)
            .environment(\.calendar, calendar)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .datePickerStyle(.graphical)
            .labelsHidden()
            .frame(width: 300).padding(12)
            .presentationCompactAdaptation(.popover)
        }
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            Button { shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 32, height: 32).contentShape(Rectangle()) }
                .accessibilityLabel("上一页")
            Button {
                focusDate = Date()
                todayTrigger += 1
            } label: {
                Text("今天").font(.callout.weight(.semibold)).foregroundStyle(Color.todayInk)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Color.lifeYellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
            }
            Button { shift(1) } label: { Image(systemName: "chevron.right").frame(width: 32, height: 32).contentShape(Rectangle()) }
                .accessibilityLabel("下一页")
        }.buttonStyle(.plain).fixedSize()
    }

    private var modePicker: some View {
        Picker("日历视图", selection: $display) {
            Text("日").tag("day")
            Text("周").tag("week")
            Text("年").tag("year")
        }.labelsHidden().pickerStyle(.segmented)
    }

    private var settings: some View {
        Menu {
            Picker(selection: $firstWeekday) {
                Text("周一").tag(2)
                Text("周日").tag(1)
            } label: {
                #if os(iOS)
                Text("周视图起始日")
                #else
                Text("每周起始日")
                #endif
            }
            Section("日与周") {
                Toggle("当前时间线", isOn: $showNow)
                Toggle("全天任务", isOn: $showAllDay)
                Toggle("已完成任务", isOn: $showCompleted)
                Toggle("清单颜色", isOn: $useListColors)
                Toggle("农历", isOn: $showLunar)
                Toggle("节假日", isOn: $showHolidays)
            }
        } label: {
            Image(systemName: "slider.horizontal.3").font(.body).frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("日历显示设置")
    }

    private func shift(_ delta: Int) {
        let component: Calendar.Component = display == "day" ? .day : (display == "week" ? .weekOfYear : .year)
        if let date = calendar.date(byAdding: component, value: delta, to: focusDate) { focusDate = date }
    }

    private func tint(_ task: Record) -> Color {
        if task.completed { return .lifeGreen }
        guard useListColors, let key = store.projection.records[task.listID]?.color else { return .ocean }
        return .dayline(key)
    }

    private func move(_ id: String, _ placement: CalendarPlacement) -> Bool {
        guard let task = store.projection.records[id], task.kind == "task",
              !store.projection.isHidden(task), !task.completed else { return false }
        if task.recurrence != "none" {
            repeatingEdit = RepeatingEdit(task: task, placement: placement)
            return true
        }
        return apply(task, placement)
    }

    @discardableResult
    private func apply(_ task: Record, _ placement: CalendarPlacement, scope: String? = nil) -> Bool {
        guard var fields = placement.patch(for: task, in: calendar) else { return false }
        if let scope { fields["repeatScope"] = .string(scope) }
        return store.perform("task.update", id: task.id, fields: fields, revision: task.revision) != nil
    }
}
