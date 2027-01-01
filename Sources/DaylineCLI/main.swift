import Foundation
import DaylineCore

let help = """
Life · OS 个人版 · 本地任务、日历与记账

lifeos status
lifeos tasks [--list ID] [--view all|inbox|today|completed|trash] [--search TEXT]
lifeos lists | new-list NAME [--color blue] | update-list ID --title NAME
lifeos get ID | link ID | history [ID] | undo EVENT_ID
lifeos add "写周报" [--due "2027-01-05 09:00"] [--list ID] [--parent ID]
lifeos update ID [--title TEXT] [--notes TEXT] [--due DATE|none] [--end DATE|none]
                 [--reminder due|DATE|none] [--repeat daily|weekdays|weekends|weekly|monthly|yearly|custom|afterCompletion|none]
                 [--interval DAYS] [--until DATE] [--count N] [--scope this|future]
                 [--pinned true|false] [--parent ID|none] [--revision REVISION]
lifeos duplicate ID | complete ID | reopen ID | trash ID [--confirm TOKEN] | restore ID
lifeos add-many < tasks.json    # 输入 task.add 字段对象数组
lifeos attach ID IMAGE_PATH | image ID INDEX OUTPUT_PATH   # 图片从 1 开始编号
\(LedgerArguments.usage)
lifeos rpc < request.json
通用参数 --request-id ID、--socket PATH。日期使用本机时区或带时区的 ISO 8601。
首次在 Mac 设置里启用本地 Agent。以后默认按应用标识在后台唤起。
"""

private func send(_ request: AgentRequest, path: String?) throws -> AgentResponse {
    do { return try LocalTransport.call(request, path: path) }
    catch let error as CommandError where error.code == "app_unavailable" {
        let env = ProcessInfo.processInfo.environment
        guard path == nil, env["LIFEOS_SOCKET"] == nil else { throw error }
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if let app = env["LIFEOS_APP_PATH"] {
            launch.arguments = ["-g", app]
        } else {
            launch.arguments = ["-g", "-b", env["LIFEOS_BUNDLE_ID"] ?? "com.example.LifeOS.Personal"]
        }
        try launch.run(); launch.waitUntilExit()
        guard launch.terminationStatus == 0 else { throw error }
        for _ in 0..<50 {
            Thread.sleep(forTimeInterval: 0.15)
            do { return try LocalTransport.call(request, path: nil) }
            catch let failure as CommandError where failure.code == "app_unavailable" { continue }
        }
        throw error
    }
}

private func transfer(_ command: String, _ args: [String], _ request: AgentRequest, _ path: String?) throws -> AgentResponse {
    var request = request
    if command == "attach" {
        guard args.count == 2 else { throw CommandError("usage", "attach 需要任务 ID 和本地图片路径。") }
        let url = URL(fileURLWithPath: args[1])
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let key = UUID().uuidString
        var offset = 0
        while let bytes = try file.read(upToCount: 450_000), !bytes.isEmpty {
            let response = try send(AgentRequest(command: "image.chunk", id: key, fields: ["offset":.number(offset), "data":.string(bytes.base64EncodedString())]), path: path)
            guard response.ok else { return response }
            offset += bytes.count
        }
        request.id = args[0]; request.fields = ["transfer":.string(key)]
        return try send(request, path: path)
    }
    guard args.count == 3, let index = Int(args[1]), index > 0 else { throw CommandError("usage", "image 需要任务 ID、从 1 开始的图片序号和另存路径。") }
    let output = URL(fileURLWithPath: args[2])
    request.id = args[0]
    var data = Data()
    while true {
        request.fields = ["index":.number(index - 1), "offset":.number(data.count)]
        let response = try send(request, path: path)
        guard response.ok else { return response }
        guard let revision = response.sourceRevision, request.expectedRevision == nil || request.expectedRevision == revision else {
            throw CommandError("revision_conflict", "任务版本已变化，未写入输出文件。")
        }
        request.expectedRevision = revision
        guard let chunk = Data(base64Encoded: response.message) else { throw CommandError("transfer", "图片传输失败。") }
        data.append(chunk)
        if chunk.count < 450_000 { break }
    }
    try data.write(to: output, options: .withoutOverwriting)
    return AgentResponse(message: output.path)
}

func run() throws -> AgentResponse? {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first, !["help", "--help", "-h"].contains(command) else { print(help); return nil }
    args.removeFirst()
    var opts: [String:String] = [:]
    var positions = [String]()
    while let arg = args.first {
        args.removeFirst()
        if arg.hasPrefix("--") {
            guard let value = args.first, !value.hasPrefix("--") else { throw CommandError("missing_option", "\(arg) 缺少参数。") }
            opts[arg] = args.removeFirst()
        } else { positions.append(arg) }
    }
    if command == "ledger" {
        let request = try LedgerArguments.request(positions, options: opts, requestID: opts["--request-id"] ?? UUID().uuidString)
        return try send(request, path: opts["--socket"])
    }
    let allowed: Set<String> = ["--confirm","--view","--list","--search","--title","--notes","--due","--end","--parent","--repeat","--revision",
                                "--request-id","--socket","--color","--pinned","--limit","--offset","--reminder","--scope","--interval","--count","--until"]
    for key in opts.keys where !allowed.contains(key) { throw CommandError("unknown_option", "未知选项 \(key)") }
    let path = opts["--socket"]
    let requestID = opts["--request-id"] ?? UUID().uuidString
    if command == "rpc" || command == "add-many" {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard input.count <= 1_048_576 else { throw CommandError("too_large", "输入超过 1 MB。") }
        if command == "rpc" { return try send(JSONDecoder().decode(AgentRequest.self, from: input), path: path) }
        let items = try JSONDecoder().decode([[String: Value]].self, from: input)
        let strings = try items.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        return try send(AgentRequest(command:"task.createBatch", requestID: requestID, fields: ["items": .strings(strings)]), path: path)
    }
    let names = ["status":"status", "tasks":"task.list", "lists":"list.list", "new-list":"list.add", "update-list":"list.update",
                 "get":"task.get", "add":"task.add", "update":"task.update", "complete":"task.complete", "reopen":"task.reopen",
                 "trash":"task.trash", "restore":"task.restore", "duplicate":"task.duplicate", "history":"history.list",
                 "undo":"event.undo", "link":"task.get", "attach":"image.append", "image":"image.read"]
    guard let operation = names[command] else { throw CommandError("unknown_command", "运行 lifeos help 查看用法。") }
    var request = AgentRequest(command: operation, requestID: requestID, expectedRevision: opts["--revision"])
    if let proof = opts["--confirm"] {
        guard command == "trash" else { throw CommandError("unknown_option", "此命令不接受确认令牌。") }
        request.fields["confirmation"] = .string(proof)
    }
    if ["attach","image"].contains(command) { return try transfer(command, positions, request, path) }
    if ["get","update","update-list","complete","reopen","trash","restore","duplicate","undo","link"].contains(command) {
        guard positions.count == 1 else { throw CommandError("missing_id", "需要一个完整 ID。") }
        request.id = positions[0]
    }
    if command == "history" { request.id = positions.first }
    if command == "add" || command == "new-list" { request.fields["title"] = .string(positions.joined(separator: " ")) }
    if command == "tasks" {
        let view = opts["--view"] ?? "all"
        guard ["today","all","inbox","completed","trash"].contains(view) else { throw CommandError("view", "不支持这个视图。") }
        request.filter = TaskFilter(view: view == "inbox" ? "all" : view, listID: view == "inbox" ? "inbox" : opts["--list"],
                                    search: opts["--search"] ?? "", includeCompleted: opts["--search"] != nil)
    } else {
        for (flag,key) in ["--title":"title","--notes":"notes","--repeat":"recurrence","--scope":"repeatScope","--list":"listID","--color":"color"] {
            if let value = opts[flag] { request.fields[key] = .string(value) }
        }
    }
    for (flag,key) in ["--offset":"offset","--limit":"limit","--interval":"repeatInterval","--count":"repeatCount"] {
        if let value = opts[flag] {
            guard let number = Int(value) else { throw CommandError("integer", "参数必须为整数。") }
            request.fields[key] = .number(number)
        }
    }
    for (flag,key) in ["--due":"due","--end":"end","--reminder":"reminder","--until":"repeatUntil"] {
        guard let value = opts[flag] else { continue }
        if key == "reminder" {
            request.fields["remindAtDue"] = .flag(value == "due")
            if value == "due" { request.fields["reminder"] = .null; continue }
        }
        if value == "none" { request.fields[key] = .null; continue }
        guard let date = ExplicitDate.parseDate(value) else { throw CommandError("invalid_date", "日期格式无效。") }
        request.fields[key] = .date(date)
        if key == "due" { request.fields["allDay"] = .flag(value.count == 10) }
    }
    if let parent = opts["--parent"] { request.fields["parentID"] = parent == "none" ? .null : .string(parent) }
    if let value = opts["--pinned"] {
        guard let state = Bool(value) else { throw CommandError("bool", "置顶请使用 true 或 false。") }
        request.fields["pinned"] = .flag(state)
    }
    let result = try send(request, path: path)
    if command == "link", result.ok, let id = request.id { return AgentResponse(message: TaskLink.url(id).absoluteString) }
    return result
}

do {
    if let response = try run() {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(response), as: UTF8.self))
        if !response.ok { exit(1) }
    }
} catch {
    let e = error as? CommandError
    let response = AgentResponse(ok: false, message: error.localizedDescription, errorCode: e?.code ?? "error")
    if let data = try? JSONEncoder().encode(response) { print(String(decoding: data, as: UTF8.self)) }
    exit(1)
}
