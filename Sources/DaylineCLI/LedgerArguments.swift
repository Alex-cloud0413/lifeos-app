import DaylineCore
import Foundation

enum LedgerArguments {
    static let usage = """
    lifeos ledger list [--from DATE] [--until DATE] [--ledger life|work] [--search TEXT] [--limit N] [--offset N]
    lifeos ledger get ID | ledger history [ID] | ledger undo EVENT_ID
    lifeos ledger add --amount 35.00 [--note 午饭] [--category 餐饮] [--date DATE] [--type expense|income]
    lifeos ledger update ID [ID ...] [--amount 38] [--note TEXT] [--category NAME] [--subcategory NAME]
    lifeos ledger delete ID [ID ...]
    lifeos ledger pay ID [ID ...] --paid true|false [--date DATE]
    金额单位为元。--from 含起点，--until 不含终点。删除、批量更改和付款标记先返回预览。
    确认后重复原指令并附 --confirm 预览返回的eventID。用相同 --request-id 重试同一次写入。
    """

    static func request(_ arguments: [String], options: [String: String], requestID: String) throws -> AgentRequest {
        guard let op = arguments.first, ["list", "get", "add", "update", "delete", "pay", "history", "undo"].contains(op) else {
            throw CommandError("usage", usage)
        }
        let ids = Array(arguments.dropFirst())
        let count: ClosedRange<Int>
        switch op {
        case "history": count = 0...1
        case "list", "add": count = 0...0
        case "update", "delete", "pay": count = 1...100
        default: count = 1...1
        }
        guard count.contains(ids.count) else { throw CommandError("usage", usage) }
        var q = AgentRequest(command: "ledger." + op, id: ids.count == 1 ? ids[0] : nil,
                             requestID: requestID, expectedRevision: options["--revision"])
        if ids.count > 1 { q.fields["ids"] = .strings(ids) }
        for (name, text) in options {
            let key = String(name.dropFirst(2))
            switch key {
            case "revision", "socket", "request-id": continue
            case "amount", "category", "subcategory", "type", "ledger", "search", "note": q.fields[key] = .string(text)
            case "limit", "offset", "cents":
                guard let n = Int(text) else { throw CommandError("integer", "\(key) 必须是整数。") }
                q.fields[key] = .number(n)
            case "from", "until", "date":
                guard let date = ExplicitDate.parseDate(text) else { throw CommandError("invalid_date", "\(key) 日期格式无效。") }
                q.fields[key] = .date(date)
            case "paid":
                guard let paid = Bool(text) else { throw CommandError("boolean", "--paid 只能是 true 或 false。") }
                q.fields[key] = .flag(paid)
            case "confirm": q.fields["confirmation"] = .string(text)
            default: throw CommandError("unknown_option", "未知账本选项 \(name)")
            }
        }
        return q
    }
}
