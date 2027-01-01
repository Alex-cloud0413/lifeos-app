import SwiftUI

/// Edit as one value so changing a day never produces a transient cross-day
/// duration or a repeat without a date.
private struct ScheduleDraft {
    enum Kind: String, CaseIterable { case none = "无日期", day = "全天", instant = "时间", range = "时间段" }
    enum Alert: String, CaseIterable { case none = "不提醒", due = "到点", custom = "自定义" }
    enum Limit: String, CaseIterable { case unlimited = "永不", date = "指定日期", count = "指定次数" }
    var kind: Kind
    var start: Date
    var finish: Date
    var alert: Alert
    var alarm: Date
    var rule: String
    var every: Int
    var limit: Limit
    var until: Date
    var count: Int
    var currentOnly: Bool

    init(_ record: Record, currentOnly: Bool) {
        let now = Date()
        let calendar = Calendar.current
        let date = record.due ?? now
        let day = calendar.startOfDay(for: date)
        start = record.allDay ? (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date) : date
        finish = record.end ?? start.addingTimeInterval(3600)
        kind = record.due == nil ? .none : record.allDay ? .day : record.end == nil ? .instant : .range
        alert = record.remindAtDue ? .due : record.reminder != nil ? .custom : .none
        alarm = record.reminder ?? start
        rule = record.recurrence
        every = record.repeatInterval
        limit = record.repeatUntil != nil ? .date : record.repeatCount != nil ? .count : .unlimited
        until = record.repeatUntil ?? (calendar.date(byAdding: .month, value: 1, to: day) ?? day)
        count = record.repeatCount ?? 10
        self.currentOnly = currentOnly
    }

    var day: Date { Calendar.current.startOfDay(for: start) }
    var endOnDay: Date? {
        let c = Calendar.current
        let clock = c.dateComponents([.hour, .minute], from: finish)
        guard let end = c.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: start),
              c.isDate(end, inSameDayAs: start), end > start else { return nil }
        return end
    }
    var repeats: Bool { kind != .none && rule != "none" }
    var problem: String? {
        if kind == .range && endOnDay == nil { return "结束时间须晚于开始时间，且在同一天。" }
        if repeats && limit == .date && until < day { return "结束日期不能早于首次安排。" }
        if repeats && limit == .count && !(1...36500).contains(count) { return "次数须在 1–36500 之间。" }
        if repeats && !(1...36500).contains(every) { return "间隔须在 1–36500 天之间。" }
        return nil
    }
    var fields: [String: Value] {
        let date: Date? = kind == .none ? nil : kind == .day ? day : start
        return [
            "due": .date(date), "allDay": .flag(kind == .none || kind == .day),
            "end": .date(kind == .range ? endOnDay : nil),
            "remindAtDue": .flag(kind != .none && alert == .due),
            "reminder": .date(alert == .custom ? alarm : nil),
            "recurrence": .string(kind == .none ? "none" : rule),
            "repeatInterval": repeats && ["custom", "afterCompletion"].contains(rule) ? .number(every) : .null,
            "repeatUntil": .date(repeats && limit == .date ? until : nil),
            "repeatCount": repeats && limit == .count ? .number(count) : .null,
            "repeatScope": .string(currentOnly ? "this" : "future")
        ]
    }
}

struct PersonalEditorSchedule: View {
    let task: Record
    let apply: ([String: Value]) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ScheduleDraft
    private static let rules = [
        "none": "不重复", "daily": "每天", "weekdays": "工作日", "weekends": "周末",
        "weekly": "每周", "biweekly": "每两周", "monthly": "每月", "yearly": "每年",
        "custom": "自定义间隔", "afterCompletion": "按完成时间"
    ]
    init(task: Record, currentOnly: Bool, apply: @escaping ([String: Value]) -> Bool) {
        self.task = task
        self.apply = apply
        _draft = State(initialValue: ScheduleDraft(task, currentOnly: currentOnly))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $draft.kind) {
                        ForEach(ScheduleDraft.Kind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
                    }.pickerStyle(.segmented).labelsHidden()
                    if draft.kind != .none {
                        DatePicker("日期", selection: $draft.start, displayedComponents: .date)
                        if draft.kind == .instant || draft.kind == .range {
                            DatePicker(draft.kind == .instant ? "时间" : "开始", selection: $draft.start, displayedComponents: .hourAndMinute)
                        }
                        if draft.kind == .range {
                            DatePicker("结束", selection: $draft.finish, displayedComponents: .hourAndMinute)
                        }
                    }
                }
                Section {
                    Picker("提醒", selection: $draft.alert) {
                        ForEach(ScheduleDraft.Alert.allCases, id: \.self) { choice in
                            if choice != .due || draft.kind != .none { Text(choice.rawValue).tag(choice) }
                        }
                    }
                    if draft.alert == .custom { DatePicker("提醒时间", selection: $draft.alarm) }
                }
                if draft.kind != .none { recurrence }
                if task.recurrence != "none" {
                    Picker("应用到", selection: $draft.currentOnly) {
                        Text("仅本次").tag(true)
                        Text("本次及以后").tag(false)
                    }.pickerStyle(.inline)
                }
                if let problem = draft.problem { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .onChange(of: draft.kind) { _, new in
                if new == .none && draft.alert == .due { draft.alert = .none }
                if new == .range && draft.endOnDay == nil { draft.finish = draft.start.addingTimeInterval(3600) }
            }
            .onChange(of: draft.rule) { _, rule in
                if rule == "afterCompletion" && draft.every == 1 { draft.every = 30 }
            }
            .navigationTitle("日期与提醒")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { if apply(draft.fields) { dismiss() } }
                        .disabled(draft.problem != nil)
                }
            }
        }
        #if os(macOS)
        .frame(width: 410, height: 548)
        #endif
    }
    private var recurrence: some View {
        Section {
            Picker("重复", selection: $draft.rule) {
                ForEach(Recurrence.choices, id: \.self) { key in Text(Self.rules[key] ?? key).tag(key) }
            }
            if draft.repeats {
                if ["custom", "afterCompletion"].contains(draft.rule) {
                    number(draft.rule == "custom" ? "间隔天数" : "完成后间隔天数", $draft.every)
                }
                Picker("结束重复", selection: $draft.limit) {
                    ForEach(ScheduleDraft.Limit.allCases, id: \.self) { limit in Text(limit.rawValue).tag(limit) }
                }
                switch draft.limit {
                case .unlimited: EmptyView()
                case .date: DatePicker("结束日期", selection: $draft.until, displayedComponents: .date)
                case .count: number("总次数（含本次）", $draft.count)
                }
            }
        }
    }
    private func number(_ label: String, _ value: Binding<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: value, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing).frame(width: 66)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Stepper(label, value: value, in: 1...36500).labelsHidden()
        }
    }
}
