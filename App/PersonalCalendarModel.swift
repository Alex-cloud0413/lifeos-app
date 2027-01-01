import Foundation

/// A calendar drop changes the current plan. The command layer owns the original date.
enum CalendarPlacement {
    case undated
    case allDay(Date)
    case time(Date, minute: Int)
    case resize(Date, start: Int, end: Int)

    func patch(for task: Record, in calendar: Calendar) -> [String: Value]? {
        guard !task.completed, !task.isNote else { return nil }
        switch self {
        case .undated:
            guard task.due != nil else { return nil }
            var patch: [String: Value] = ["due": .null, "end": .null, "allDay": .flag(true)]
            if task.remindAtDue {
                patch["remindAtDue"] = .flag(false)
                patch["reminder"] = .null
            }
            if task.recurrence != "none" {
                patch["recurrence"] = .string("none")
                patch["repeatUntil"] = .null
                patch["repeatCount"] = .null
            }
            return patch
        case .allDay(let day):
            return ["due": .date(calendar.startOfDay(for: day)), "end": .null, "allDay": .flag(true)]
        case .time(let day, let minute):
            let low = min(1425, max(0, minute))
            guard let start = instant(day, low, calendar) else { return nil }
            // A point-in-time task stays a point. Unscheduled and all-day items get a
            // bounded first slot, whose edges can then be adjusted independently.
            var finish: Date?
            if let old = task.due, let end = task.end {
                finish = start.addingTimeInterval(end.timeIntervalSince(old))
            } else if task.due == nil || task.allDay {
                finish = start.addingTimeInterval(3600)
            }
            if let end = finish, !calendar.isDate(day, inSameDayAs: end) {
                finish = instant(day, 1439, calendar)
            }
            if let finish, finish <= start { return nil }
            return ["due": .date(start), "end": .date(finish), "allDay": .flag(false)]
        case .resize(let day, let start, let end):
            guard let a = instant(day, start, calendar), let b = instant(day, end, calendar), b > a else { return nil }
            return ["due": .date(a), "end": .date(b), "allDay": .flag(false)]
        }
    }

    private func instant(_ day: Date, _ minute: Int, _ calendar: Calendar) -> Date? {
        guard (0..<1440).contains(minute),
              let date = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day),
              calendar.isDate(date, inSameDayAs: day) else { return nil }
        return date
    }
}

/// Keep both timelines independent. An item completed in a different year may
/// contribute to this year's completion count without a plan in this year.
struct PersonalCalendarTotals {
    private(set) var scheduled: [Date: [Record]] = [:]
    private(set) var finished: [Date: [Record]] = [:]

    init(tasks: [Record], year: Int, calendar: Calendar) {
        for task in tasks where !task.trashed && !task.purged && !task.isNote {
            if let due = task.originalDue, calendar.component(.year, from: due) == year {
                scheduled[calendar.startOfDay(for: due), default: []].append(task)
            }
            if task.completed, let completion = task.completedAt, calendar.component(.year, from: completion) == year {
                finished[calendar.startOfDay(for: completion), default: []].append(task)
            }
        }
    }
}

struct PersonalDayLabel {
    let lunar: String
    let holiday: String?
    let adjustment: String?

    // Mainland holiday notices. Do not extrapolate compensating workdays.
    // https://www.beijing.gov.cn/fuwu/bmfw/sy/jrts/202511/t20251104_4258838.html
    // https://chinajob.mohrss.gov.cn/c/2026-11-09/635850.shtml
    private static let rest: [Int: [ClosedRange<Int>]] = [
        2026: [101...103, 215...223, 404...406, 501...505, 619...621, 925...927, 1001...1007],
        2027: [101...103, 205...213, 403...405, 501...505, 609...609, 915...915, 1001...1007]
    ]
    private static let work: [Int: Set<Int>] = [
        2026: [104, 214, 228, 509, 920, 1010],
        2027: [131, 214, 508, 926, 1009]
    ]
    private static let monthNames = ["正","二","三","四","五","六","七","八","九","十","冬","腊"]
    private static let tens = ["初","十","廿"]
    private static let units = ["一","二","三","四","五","六","七","八","九","十"]

    init(_ date: Date, in calendar: Calendar) {
        let year = calendar.component(.year, from: date)
        let key = 100 * calendar.component(.month, from: date) + calendar.component(.day, from: date)
        if Self.work[year]?.contains(key) == true { adjustment = "班" }
        else if Self.rest[year]?.contains(where: { $0.contains(key) }) == true { adjustment = "休" }
        else { adjustment = nil }

        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let parts = chinese.dateComponents([.day, .month, .isLeapMonth], from: date)
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        if day == 1 { lunar = (parts.isLeapMonth == true ? "闰" : "") + Self.monthNames[month - 1] + "月" }
        else if day == 20 { lunar = "二十" }
        else if day == 30 { lunar = "三十" }
        else { lunar = Self.tens[(day - 1) / 10] + Self.units[(day - 1) % 10] }

        let solar = [101: "元旦", 501: "劳动节", 1001: "国庆节"]
        let traditional = [101: "春节", 115: "元宵节", 505: "端午节", 707: "七夕", 815: "中秋节", 909: "重阳节", 1208: "腊八节"]
        if let festival = solar[key] { holiday = festival }
        else if [2026, 2027].contains(year), key == 405 { holiday = "清明节" }
        else if month == 12, let next = calendar.date(byAdding: .day, value: 1, to: date),
                chinese.component(.month, from: next) == 1 { holiday = "除夕" }
        else { holiday = parts.isLeapMonth == true ? nil : traditional[month * 100 + day] }
    }
}
