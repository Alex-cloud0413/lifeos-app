import SwiftUI

struct PersonalCalendarSchedule: View {
    let days: [Date]
    let calendar: Calendar
    let tasks: [Record]
    let showNow: Bool
    let showAllDay: Bool
    let showLunar: Bool
    let showHolidays: Bool
    let selectedID: String?
    let todayTrigger: Int
    let tint: (Record) -> Color
    let select: (String) -> Void
    let goToDay: (Date) -> Void
    let move: (String, CalendarPlacement) -> Bool

    @State private var droppingInTray = false
    @State private var dropDay: Date?
    @State private var dropAllDay: Date?

    private let gutter: CGFloat = 43
    private let hourHeight: CGFloat = 72
    private var scale: CGFloat { hourHeight / 60 }
    private var currentHour: Int { calendar.component(.hour, from: .now) }
    private var initialHour: Int {
        if days.contains(where: calendar.isDateInToday) { return max(0, currentHour - 2) }
        return 8
    }
    private var undated: [Record] { tasks.filter { $0.due == nil && !$0.completed } }

    var body: some View {
        let byDay = Dictionary(grouping: tasks.filter { $0.due != nil }) { calendar.startOfDay(for: $0.due!) }
        VStack(spacing: 0) {
            tray
            Divider()
            GeometryReader { proxy in
                let width = max(1, (proxy.size.width - gutter) / CGFloat(max(1, days.count)))
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: gutter, height: 1)
                        ForEach(days, id: \.self) { date in
                            dayLabel(date, width: width)
                        }
                    }.padding(.vertical, 7)
                    if showAllDay { allDayBar(byDay, width: width) }
                    Divider()
                    ScrollViewReader { reader in
                        ScrollView(.vertical) {
                            HStack(alignment: .top, spacing: 0) {
                                hours
                                ForEach(days, id: \.self) { date in
                                    column(date, items: byDay[date] ?? [], width: width)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                        .onAppear { reader.scrollTo(initialHour, anchor: .top) }
                        .onChange(of: todayTrigger) { _, _ in reader.scrollTo(initialHour, anchor: .top) }
                    }
                }
            }
        }
    }

    private var tray: some View {
        HStack(spacing: 8) {
            Image(systemName: droppingInTray ? "calendar.badge.minus" : "tray")
                .foregroundStyle(droppingInTray ? Color.accentColor : .secondary)
            Text(droppingInTray ? "移出排期" : "待安排").font(.caption).foregroundStyle(.secondary).fixedSize()
            if undated.isEmpty || droppingInTray {
                Spacer(minLength: 0)
                #if os(macOS)
                if !droppingInTray {
                    Text("拖到这里取消排期").font(.caption2).foregroundStyle(.tertiary)
                }
                #endif
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 7) {
                        ForEach(undated) { task in
                            chip(task, narrow: false).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(droppingInTray ? Color.accentColor.opacity(0.09) : .clear)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { tokens, _ in
            guard let id = CalendarDrag.id(tokens) else { return false }
            return move(id, .undated)
        } isTargeted: { droppingInTray = $0 }
    }

    private func dayLabel(_ date: Date, width: CGFloat) -> some View {
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
        let today = calendar.isDateInToday(date)
        let labels = PersonalDayLabel(date, in: calendar)
        let festival = showHolidays ? labels.holiday : nil
        let adjustment = showHolidays ? labels.adjustment : nil
        let detail = festival ?? (showLunar ? labels.lunar : "")
        return Button {
            goToDay(date)
        } label: {
            VStack(spacing: 3) {
                HStack(spacing: 2) {
                    Text("周" + weekday).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(today ? Color.todayInk : .secondary)
                    if let adjustment {
                        Text(adjustment).font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(adjustment == "休" ? Color.red : .secondary)
                    }
                }
                Text("\(calendar.component(.day, from: date))")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(today ? Color.onOcean : .primary)
                    .frame(width: 28, height: 28)
                    .background(today ? Color.lifeYellow : .clear, in: Circle())
                if showLunar || showHolidays {
                    Text(detail.isEmpty ? " " : detail).font(.system(size: 10)).lineLimit(1)
                        .foregroundStyle(festival == nil ? Color.secondary : .red)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([date.formatted(date: .complete, time: .omitted), detail, adjustment ?? ""].joined(separator: " "))
        .accessibilityHint("查看当天")
    }

    private func allDayBar(_ items: [Date: [Record]], width: CGFloat) -> some View {
        let grouped = items.mapValues { $0.filter(\.allDay) }
        let count = max(1, days.map { grouped[$0]?.count ?? 0 }.max() ?? 0)
        let height = CGFloat(count) * 27
        #if os(macOS)
        let limit = 5
        #else
        let limit = 3
        #endif
        return HStack(alignment: .top, spacing: 0) {
            Text("全天").font(.caption2).foregroundStyle(.secondary).frame(width: gutter, height: 32)
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(days, id: \.self) { day in
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(grouped[day] ?? []) { task in
                                chip(task, narrow: width < 92).frame(width: max(1, width - 4))
                            }
                        }
                        .frame(width: width, height: height, alignment: .top)
                        .background(dropAllDay == day ? Color.accentColor.opacity(0.12) : .clear)
                        .overlay(alignment: .leading) { Divider().opacity(0.4) }
                        .contentShape(Rectangle())
                        .dropDestination(for: String.self) { tokens, _ in
                            guard let id = CalendarDrag.id(tokens) else { return false }
                            return move(id, .allDay(day))
                        } isTargeted: { entered in
                            if entered { dropAllDay = day }
                            else if day == dropAllDay { dropAllDay = nil }
                        }
                    }
                }
            }
            .scrollDisabled(count <= limit)
            .frame(height: min(CGFloat(limit) * 27, height))
        }
    }

    private func chip(_ task: Record, narrow: Bool) -> some View {
        let color = tint(task)
        return Button { select(task.id) } label: {
            Text(task.title)
                .font(.system(size: narrow ? 10 : 12, weight: .medium))
                .lineLimit(1).strikethrough(task.completed)
                .padding(.horizontal, narrow ? 3 : 7)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 24)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(task.id == selectedID ? 1 : 0), lineWidth: 1.5) }
                .opacity(task.completed ? 0.58 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(task.title)
        .calendarActions(task, move: move)
    }

    private var hours: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%02d:00", hour))
                    .font(.system(size: 10, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                    .frame(width: gutter, height: hourHeight, alignment: .top)
                    .id(hour)
            }
        }
    }

    private func column(_ day: Date, items: [Record], width: CGFloat) -> some View {
        let today = calendar.isDateInToday(day)
        let blocks = CalendarLayout.blocks(items, day: day, calendar: calendar)
        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                var grid = Path()
                grid.move(to: .zero)
                grid.addLine(to: CGPoint(x: 0, y: size.height))
                for index in 0...24 {
                    let y = CGFloat(index) * hourHeight
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.secondary.opacity(0.26)), lineWidth: 0.7)
            }
            ForEach(blocks) { block in
                let lane = width / CGFloat(block.lanes)
                CalendarEventCard(
                    block: block, day: day, width: max(1, lane - 4), scale: scale,
                    color: tint(block.task), selected: selectedID == block.id, select: select, move: move
                )
                .offset(x: CGFloat(block.lane) * lane + 2, y: CGFloat(block.start) * scale)
            }
            if today && showNow {
                TimelineView(.everyMinute) { context in
                    let parts = calendar.dateComponents([.hour, .minute], from: context.date)
                    let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                    Rectangle().fill(Color.lifeRed).frame(width: width, height: 1)
                        .overlay(alignment: .leading) { Circle().fill(Color.lifeRed).frame(width: 6, height: 6).offset(x: -3) }
                        .offset(y: CGFloat(minute) * scale)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(width: width, height: hourHeight * 24)
        .background(dropDay == day ? Color.ocean.opacity(0.11) : Color.lifeYellow.opacity(today ? 0.045 : 0))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { tokens, point in
            guard let id = CalendarDrag.id(tokens) else { return false }
            return move(id, .time(day, minute: CalendarLayout.snap(minutes: point.y / scale)))
        } isTargeted: { entered in
            if entered { dropDay = day }
            else if day == dropDay { dropDay = nil }
        }
    }
}

private enum CalendarDrag {
    static let prefix = "lifeos-calendar:"
    static func id(_ items: [String]) -> String? {
        guard let token = items.first, token.hasPrefix(prefix) else { return nil }
        return String(token.dropFirst(prefix.count))
    }
}

private extension View {
    @ViewBuilder func calendarActions(_ task: Record, move: @escaping (String, CalendarPlacement) -> Bool) -> some View {
        if task.completed {
            self
        } else {
            self.draggable(CalendarDrag.prefix + task.id) {
                Text(task.title).lineLimit(1).frame(maxWidth: 200)
                    .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
            }
            .contextMenu {
                if let date = task.due {
                    if !task.allDay {
                        Button("设为全天", systemImage: "sun.max") { _ = move(task.id, .allDay(date)) }
                    }
                    Button("移出排期", systemImage: "calendar.badge.minus") { _ = move(task.id, .undated) }
                } else {
                    Button("安排到今天", systemImage: "calendar") { _ = move(task.id, .allDay(Date())) }
                }
            }
        }
    }
}

private struct CalendarEventCard: View {
    let block: TimeBlock
    let day: Date
    let width: CGFloat
    let scale: CGFloat
    let color: Color
    let selected: Bool
    let select: (String) -> Void
    let move: (String, CalendarPlacement) -> Bool
    @GestureState private var topShift = 0
    @GestureState private var bottomShift = 0
    private var task: Record { block.task }
    private var upperBound: Int { min(1439, Int(block.end)) }
    private var start: Int { Int(block.start) + topShift }
    private var end: Int { upperBound + bottomShift }
    private var height: CGFloat { max(17, CGFloat(end - start) * scale - 2) }

    var body: some View {
        Button { select(task.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.system(size: width < 75 ? 10 : 12, weight: .medium))
                    .lineLimit(width < 38 ? max(1, Int((height - 18) / 13)) : (height > 56 ? 2 : 1))
                    .strikethrough(task.completed)
                if height > 44, width >= 38 {
                    Text(duration).lineLimit(1).minimumScaleFactor(0.77)
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, width < 54 ? 3 : 7)
            .padding(.top, height > 32 ? 8 : 1)
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .leading) { Capsule().fill(color).frame(width: 2) }
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(selected ? 1 : 0), lineWidth: 1.5) }
            .opacity(task.completed ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(task.title) · \(duration)")
        .accessibilityLabel("\(task.title) \(duration)")
        .calendarActions(task, move: move)
        .overlay(alignment: .top) {
            if !task.completed { handle(top: true) }
        }
        .overlay(alignment: .bottom) {
            if !task.completed { handle(top: false) }
        }
        .offset(y: CGFloat(topShift) * scale)
    }

    private var duration: String {
        let from = String(format: "%02d:%02d", start / 60, start % 60)
        if width < 74 || (task.end == nil && topShift == 0 && bottomShift == 0) { return from }
        return from + String(format: " – %02d:%02d", end / 60, end % 60)
    }

    private func handle(top: Bool) -> some View {
        let gesture = DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onEnded { value in resize(top, delta: snapped(value.translation.height)) }
        return Capsule().fill(color.opacity(0.55))
            .frame(width: min(20, width * 0.5), height: 2)
            .frame(width: width, height: min(14, height / 3))
            .contentShape(Rectangle())
            .highPriorityGesture(
                gesture.updating(top ? $topShift : $bottomShift) { value, offset, _ in
                    offset = limited(top, delta: snapped(value.translation.height))
                }
            )
            .accessibilityLabel(top ? "调整开始时间" : "调整结束时间")
            .accessibilityAdjustableAction { direction in resize(top, delta: direction == .increment ? 15 : -15) }
    }

    private func snapped(_ distance: CGFloat) -> Int {
        CalendarLayout.snap(minutes: distance / scale)
    }
    private func limited(_ top: Bool, delta: Int) -> Int {
        let lower = Int(block.start)
        let minimum = min(15, upperBound - lower)
        return top
            ? min(upperBound - lower - minimum, max(-lower, delta))
            : min(1439 - upperBound, max(lower + minimum - upperBound, delta))
    }
    private func resize(_ top: Bool, delta: Int) {
        let shift = limited(top, delta: delta)
        guard shift != 0 else { return }
        let placement = CalendarPlacement.resize(day, start: Int(block.start) + (top ? shift : 0), end: upperBound + (top ? 0 : shift))
        _ = move(task.id, placement)
    }
}
