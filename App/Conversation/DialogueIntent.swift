import Foundation

/// Only the current, unquoted user instruction can authorize a write.
/// Neither transcripts, imported notes nor model output enter this parser.
enum DialogueIntent: Equatable {
    case addEntry(String, String, Bool)
    case editEntry(String, String)
    case deleteEntry(String)
    case markPaid(String)
    case addTask(String, Date)
    case changeTask(String, String)
    case complete(String)
    case removeTask(String)
    case reschedule(String, Date)
    case memory(String)
    case clarify(String)
    case query

    static func read(_ original: String, now: Date = .now, calendar: Calendar = .current) -> Self {
        let line = original.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。")))
        guard !line.isEmpty, !line.contains("\n"),
              !["?", "？", "是否", "请问", "能否", "别记", "不用", "不需要", "示例", "不想", "不记", "假如", "如果", "不要", "怎么", "例如", "建议", "帮我看看"].contains(where: line.contains),
              !line.hasSuffix("吗"), !line.hasSuffix("呢") else { return .query }
        let text = line.replacingOccurrences(of: #"^(?:请)?(?:帮我|给我)?"#, with: "", options: .regularExpression)
        func match(_ expression: String) -> [String]? {
            guard let rx = try? NSRegularExpression(pattern: "^" + expression + "$"),
                  let result = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<result.numberOfRanges).map {
                guard let r = Range(result.range(at: $0), in: text) else { return "" }
                return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        func day(_ word: String) -> Date {
            calendar.date(byAdding: .day, value: word == "明天" ? 1 : word == "后天" ? 2 : 0, to: calendar.startOfDay(for: now))!
        }
        if let p = match(#"(?:记住|记一下我的偏好|纠正一下|我的偏好是|请记住)[，,：: ]*(.{2,300})"#) {
            return .memory(p[0])
        }
        if let p = match(#"(?:把|将)?(.{1,38}?)(?:金额)?(?:改成|改为|改到)\s*[¥￥]?([0-9]+(?:\.[0-9]{1,2})?)\s*(?:元|块钱|块)?"#),
           p[0].contains("笔") || p[0].contains("账") || p[0].contains("刚才") {
            return .editEntry(p[0], p[1])
        }
        if let p = match(#"(?:删除|删掉)(?:账目|流水|账单|支出)[：: ]*(.+)"#) { return .deleteEntry(p[0]) }
        if let p = match(#"(?:删除|删掉)(刚才那笔.*|这笔.*|上笔.*)"#) { return .deleteEntry(p[0]) }
        if let p = match(#"(?:把|将)?(.{1,40}?)(?:确认为已付款|标记为已付款|确认付款)"#) { return .markPaid(p[0]) }
        if let p = match(#"(?:完成|勾选)(?:任务|待办)[：: ]*(.+)"#) { return .complete(p[0]) }
        if let p = match(#"(?:删除|删掉)(?:任务|待办)[：: ]*(.+)"#) { return .removeTask(p[0]) }
        if let p = match(#"(?:把|将)?(?:任务|待办)[：: ]*(.+?)(?:改到|移到|延到|改为)(今天|明天|后天)"#) {
            return .reschedule(p[0], day(p[1]))
        }
        if let p = match(#"(?:把|将)?(?:任务|待办)[：: ]*(.+?)(?:改名为|改成|改为)(.+)"#) { return .changeTask(p[0], p[1]) }
        if let p = match(#"(?:(?:新增|新建|添加|加个|加一个|创建)(?:一条|一个)?(?:任务|待办)|提醒我)[：: ，]*(今天|明天|后天)?\s*(.+)"#) {
            return .addTask(p[1], day(p[0]))
        }
        if let p = match(#"(记一笔|记下|记账|记录一下|记录|收入|支出)?[：: ，]*(?:今天)?([^0-9，,。！？?；;]{1,36}?)(花了|支出|收入)?[，, ]*[¥￥]?([0-9]+(?:\.[0-9]{1,2})?)\s*(元|块钱|块)?"#),
           !p[1].isEmpty, !p[0].isEmpty || !p[2].isEmpty || !p[4].isEmpty {
            let label = p[1]
            guard !label.contains("改"), !label.contains("预算"), !label.contains("任务"),
                  !label.contains("昨天"), !label.contains("上月"), !label.contains("明天"),
                  !label.contains("多少"), !label.contains("查询"), !label.contains("没"),
                  !label.contains("应该"), !label.contains("计划"), !label.contains("预计"),
                  !label.contains("还剩"), !label.contains("报表"), !label.contains("取消"),
                  !p[0].isEmpty || !p[2].isEmpty ||
                    ["午餐","午饭","早餐","早饭","晚餐","晚饭","打车","咖啡","地铁","外卖"].contains(label) else {
                return .query
            }
            return .addEntry(label, p[3], p[0] == "收入" || p[2] == "收入")
        }
        if ["记一笔","记账","把刚才那笔","删掉这笔"].contains(where: text.hasPrefix) {
            return .clarify("请写明一笔账的用途和金额，例如「记一笔午饭 35 元」。")
        }
        return .query
    }
}
