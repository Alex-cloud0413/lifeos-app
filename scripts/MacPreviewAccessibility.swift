import Foundation
import AppKit
import ApplicationServices

// This tool only inspects/presses controls of its own freshly launched
// Preview child. Optional screenshots target only its synthetic preview window.
enum Check: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): message } }
}

func get(_ e: AXUIElement, _ attr: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, attr as CFString, &value)
    return value
}
struct Item {
    let element: AXUIElement
    let role: String
    let values: [String]
    init(_ element: AXUIElement) {
        self.element = element
        role = get(element, "AXRole") as? String ?? "?"
        values = ["AXIdentifier","AXDescription","AXTitle","AXValue","AXHelp","AXPlaceholderValue"].compactMap {
            get(element, $0) as? String
        }.filter { !$0.isEmpty }
    }
    var label: String { "\(role) \(values.joined(separator: " | "))" }
    var button: Bool { ["AXButton", "AXRadioButton", "AXCheckBox"].contains(role) }
}

func walk(_ element: AXUIElement, into items: inout [Item], depth: Int = 0) {
    guard depth < 19 && items.count < 230 else { return }
    let role = get(element, "AXRole") as? String
    if role == "AXMenuBar" { return }
    if role != "AXGroup" && role != "AXScrollArea" { items.append(Item(element)) }
    if ["AXTable", "AXOutline"].contains(role ?? ""),
       (get(element, "AXRows") as? [AXUIElement] ?? []).count >= 40 { return }
    for child in get(element, "AXChildren") as? [AXUIElement] ?? [] {
        walk(child, into: &items, depth: depth + 1)
    }
}
func waitForPreview(_ seconds: TimeInterval = 0.3) { Thread.sleep(forTimeInterval: seconds) }
func verify() throws {
    guard AXIsProcessTrusted() else { throw Check.failed("当前进程没有辅助功能权限") }
    let url = URL(fileURLWithPath: "build/mac/Build/Products/Preview/Dayline.app")
    guard let bundle = Bundle(url: url), bundle.bundleIdentifier == "com.example.LifeOS.V3Preview",
          (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?.hasPrefix("3.") == true,
          let executable = bundle.executableURL else { throw Check.failed("仅允许独立 3.0 Preview") }
    let folder = URL(fileURLWithPath: "/tmp/lifeos-ui-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let proc = Process()
    let visual = CommandLine.arguments.contains("--appearance")
    let rail = CommandLine.arguments.contains("--rail")
    let switchState = CommandLine.arguments.contains("--switch-state")
    proc.executableURL = executable
    if switchState {
        proc.arguments = ["--review-fixture"]
    } else if rail {
        proc.arguments = ["--mac-switch-fixture", "--review-fixture"]
    } else if visual {
        let appearance = CommandLine.arguments.contains("--light") ? "Light" : "Dark"
        proc.arguments = ["-AppleInterfaceStyle",appearance,"-AppleInterfaceStyleSwitchesAutomatically","NO"]
        if !CommandLine.arguments.contains("--empty") {
            let data = CommandLine.arguments.contains("--volume") ? "--mac-switch-fixture" : "--preview-data"
            proc.arguments! += ["--review-fixture", data]
        }
    }
    proc.environment = ProcessInfo.processInfo.environment.merging(["LIFEOS_PREVIEW_DATA_DIR": folder.path, "LIFEOS_PREVIEW_AGENT":"1"]) { _, new in new }
    if visual { proc.environment?["LIFEOS_PREVIEW_APPEARANCE"] = CommandLine.arguments.contains("--light") ? "light" : "dark" }
    try proc.run()
    defer { if proc.isRunning { proc.terminate(); proc.waitUntilExit() } }
    let ax = AXUIElementCreateApplication(proc.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 2)
    let socket = folder.appendingPathComponent("Agent/cli.sock")
    for _ in 0..<150 {
        if !proc.isRunning || FileManager.default.fileExists(atPath: socket.path) &&
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("Finance-Preview.store").path) { break }
        waitForPreview(0.1)
    }
    guard FileManager.default.fileExists(atPath:socket.path),
          FileManager.default.fileExists(atPath:folder.appendingPathComponent("Finance-Preview.store").path)
    else {
        print(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        throw Check.failed("未检测到隔离预览数据目录")
    }
    func read() -> [Item] {
        var items = [Item]()
        for w in get(ax, "AXWindows") as? [AXUIElement] ?? [] { walk(w, into: &items) }
        return items
    }
    func find(_ label: String, button: Bool = false) throws -> Item {
        var items = [Item]()
        for _ in 0..<8 {
            items = read()
            if let item = items.first(where: { (!button || $0.button) && $0.values.contains(label) }) { return item }
            if let item = items.first(where: { (!button || $0.button) && $0.values.contains(where: { $0.contains(label) }) }) { return item }
            waitForPreview()
        }
        print(items.filter { !$0.values.isEmpty }.map(\.label).joined(separator:"\n"))
        throw Check.failed("找不到控件 " + label)
    }
    func press(_ name: String) throws {
        let el = try find(name, button: true)
        guard AXUIElementPerformAction(el.element, kAXPressAction as CFString) == .success else {
            throw Check.failed("不能触发 " + el.label)
        }
        waitForPreview()
    }
    func fill(_ title: String, field: String) throws {
        guard let box = read().first(where: { $0.role == "AXTextField" && $0.values.contains(field) }) else {
            print(read().filter { $0.role == "AXTextField" }.map(\.label))
            throw Check.failed("找不到输入框 " + field)
        }
        _ = AXUIElementSetAttributeValue(box.element, "AXFocused" as CFString, kCFBooleanTrue)
        guard AXUIElementSetAttributeValue(box.element, "AXValue" as CFString, title as CFString) == .success else {
            throw Check.failed("无法填写 " + field)
        }
    }
    func submit(_ title: String, field: String, action: String) throws {
        try fill(title, field: field)
        waitForPreview()
        try press(action)
        let row = try find(title)
        guard row.role != "AXTextField" else { throw Check.failed("输入未保存至列表") }
    }
    func sendKey(_ key: CGKeyCode, flags: CGEventFlags = .maskCommand) throws {
        let pid = proc.processIdentifier
        guard proc.isRunning, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle.bundleIdentifier,
              FileManager.default.fileExists(atPath: socket.path) else { throw Check.failed("预览进程已退出") }
        // Direct events cannot dispatch the user's registered global shortcut.
        // They exercise the Preview's own keyboard shortcut / quick-add action.
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
                throw Check.failed("快捷键事件不可用")
            }
            event.flags = flags
            event.postToPid(pid)
        }
        waitForPreview(0.8)
    }
    func checkShortcut() throws {
        try sendKey(49, flags: [.maskCommand, .maskShift])
        func logWindows(_ step: String) {
            guard switchState else { return }
            let windows = (get(ax, "AXWindows") as? [AXUIElement] ?? []).map { Item($0).label }
            let focus = get(ax, "AXFocusedUIElement").map { Item($0 as! AXUIElement).label } ?? "无"
            print("QUICK", step, "前台", get(ax, "AXFrontmost") as? Bool == true, "窗口", windows, "焦点", focus)
        }
        logWindows("⌘⇧空格")
        do {
            _ = try find("快速添加")
            _ = try find("任务标题")
            try submit("预览快捷录入", field: "任务标题", action: "添加")
        } catch {
            logWindows("录入失败")
            throw error
        }
        print("PASS A01 Mac ⌘⇧空格定向送入 Preview，快速添加窗口保存任务，今日列表回读")
    }
    func populateToday() throws {
        let cli = Process()
        cli.executableURL = URL(fileURLWithPath: "build/lifeos")
        cli.arguments = ["add-many", "--socket", socket.path]
        let input = Pipe()
        cli.standardInput = input
        cli.standardOutput = FileHandle.nullDevice
        let date = ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: Date()))
        let rows: [[String:Any]] = (1...40).map { ["title":"预览位置-\($0)", "due":date, "allDay":true] }
        try cli.run()
        input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: rows))
        input.fileHandleForWriting.closeFile()
        cli.waitUntilExit()
        guard cli.terminationStatus == 0 else { throw Check.failed("隔离测试任务初始化失败") }
        waitForPreview(0.6)
    }
    func position(scroll: Bool) throws -> [Int] {
        for item in read() where item.role == "AXTable" || item.role == "AXOutline" {
            guard let rows = get(item.element, "AXRows") as? [AXUIElement], rows.count == 40 else { continue }
            if scroll {
                let status = AXUIElementPerformAction(rows[31], "AXScrollToVisible" as CFString)
                if status != .success, let area = get(item.element, "AXParent"),
                   let bar = get(area as! AXUIElement, "AXVerticalScrollBar") {
                    _ = AXUIElementSetAttributeValue(bar as! AXUIElement, "AXValue" as CFString, NSNumber(value: 0.75))
                }
                waitForPreview(0.6)
            }
            let visible = get(item.element, "AXVisibleRows") as? [AXUIElement] ?? []
            let indices = visible.compactMap { el in rows.firstIndex(of: el) }
            guard let first = indices.first, first > 0 else { throw Check.failed("未滚动到列表中部 " + String(describing: indices)) }
            return indices
        }
        throw Check.failed("未识别到 40 行的今日任务列表")
    }
    if rail || switchState {
        // Check centers: the active icon has a larger AX frame than its glyph.
        func frame(_ item: AXUIElement) throws -> CGRect {
            var position = CGPoint.zero
            var size = CGSize.zero
            guard let p = get(item, "AXPosition"), let s = get(item, "AXSize"),
                  AXValueGetValue(p as! AXValue, .cgPoint, &position),
                  AXValueGetValue(s as! AXValue, .cgSize, &size) else { throw Check.failed("缺少控件坐标") }
            return CGRect(origin: position, size: size)
        }
        let pages = ["finance.today.add", "年", "addTransaction", "成本", "子分类构成", "life.chat", "review.correct", "搜索全部任务和正文"]
        var reference: [Int]?
        var headerCenter: Int?
        var problems = [String]()
        func verifyPage(_ marker: String) throws {
            _ = try find(marker)
            let items = read()
            guard let window = (get(ax, "AXWindows") as? [AXUIElement])?.first else { throw Check.failed("没有主窗口") }
            let bounds = try frame(window)
            let centers = try ["任务", "日历", "记账", "复盘"].map { name in
                let matches = items.filter { $0.button && $0.values.contains("rail." + name) }
                guard matches.count == 1, let button = matches.first else { throw Check.failed("侧栏 \(name) 数量 \(matches.count)") }
                return Int((try frame(button.element).midY - bounds.minY).rounded())
            }
            if reference == nil { reference = centers }
            if centers != reference { problems.append("\(marker) 侧栏位移 \(centers)") }
            // A stable rail alone can miss a module extending under the title bar.
            let headerButton = ["finance.today.add": "清单侧栏", "年": "清单侧栏",
                                "addTransaction": "ledger.settings", "life.chat": "life.chat"][marker]
            if let key = headerButton {
                guard let item = items.first(where: { $0.button && $0.values.contains(key) }) else {
                    throw Check.failed("缺少页头按钮 " + key)
                }
                let y = Int((try frame(item.element).midY - bounds.minY).rounded())
                print("HEADER", marker, "centerY", y)
                if headerCenter == nil { headerCenter = y }
                if y < 54 || abs(y - (headerCenter ?? y)) > 2 {
                    problems.append("\(marker) 页头位置异常 \(y)")
                }
            }
            for key in pages + ["ledger.settings"] {
                let count = items.filter { $0.values.contains(key) }.count
                let expected = key == marker || (key == "ledger.settings" && ["addTransaction", "成本", "子分类构成"].contains(marker))
                if count != (expected ? 1 : 0) { problems.append("\(marker) 中 \(key) 数量 \(count)") }
            }
            if (switchState || CommandLine.arguments.contains("--rows")) &&
                !["review.correct", "子分类构成"].contains(marker) {
                let back = items.filter { $0.button && ($0.values.contains("chevron.backward") || $0.values.contains("返回")) }
                let windowTitle = get(window, "AXTitle") as? String ?? ""
                if !back.isEmpty || windowTitle != "Life · OS" {
                    throw Check.failed("\(marker) 导航未清除，标题「\(windowTitle)」，返回按钮 \(back.count) 个")
                }
            }
            if switchState {
                guard let control = items.first(where: { $0.values.contains(marker) }) else {
                    throw Check.failed("没有当前页控件 " + marker)
                }
                let box = try frame(control.element)
                if box.isEmpty || !bounds.contains(box) { problems.append("\(marker) 超出窗口 \(box)") }
                let fields = items.filter { $0.role == "AXTextField" || $0.role == "AXTextArea" }
                let expectedFields = ["finance.today.add", "搜索全部任务和正文"].contains(marker) ? 1 : 0
                if fields.count != expectedFields {
                    problems.append("\(marker) 输入框数量 \(fields.count)，预期 \(expectedFields)")
                }
                if let element = get(ax, "AXFocusedUIElement") {
                    let focus = Item(element as! AXUIElement)
                    if ["AXTextField","AXTextArea"].contains(focus.role) &&
                        !fields.contains(where: { $0.element == focus.element }) {
                        problems.append("\(marker) 隐藏输入框仍有焦点")
                    }
                }
            }
            print("PAGE", marker, "railCenterY=\(centers)")
        }
        try verifyPage("finance.today.add")
        if switchState {
            let task = "finance.today.add", search = "搜索全部任务和正文"
            // AXPress can work on a background Preview. The cursor and quick panel require activation.
            func activatePreview() throws {
                guard proc.isRunning, let child = NSRunningApplication(processIdentifier: proc.processIdentifier),
                      child.bundleIdentifier == bundle.bundleIdentifier else { throw Check.failed("独立预览已退出") }
                for _ in 0..<3 {
                    if get(ax, "AXFrontmost") as? Bool == true { return }
                    _ = child.activate(options: [])
                    _ = AXUIElementSetAttributeValue(ax, "AXFrontmost" as CFString, kCFBooleanTrue)
                    if let window = (get(ax, "AXWindows") as? [AXUIElement])?.first {
                        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                        _ = AXUIElementSetAttributeValue(window, "AXMain" as CFString, kCFBooleanTrue)
                    }
                    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                }
                guard get(ax, "AXFrontmost") as? Bool == true else { throw Check.failed("独立预览未进入前台，无法验证焦点") }
            }
            func show(_ tab: String, _ marker: String) throws {
                try press("rail." + tab)
                try verifyPage(marker)
            }
            func expectFocus(_ name: String, via action: String) throws -> Item {
                guard let field = read().first(where: { $0.role == "AXTextField" && $0.values.contains(name) }) else {
                    throw Check.failed("找不到输入框 " + name)
                }
                for _ in 0..<10 {
                    if get(field.element, "AXFocused") as? Bool == true { return field }
                    waitForPreview(0.05)
                }
                let focused = get(ax, "AXFocusedUIElement").map { Item($0 as! AXUIElement).label } ?? "无"
                let active = get(ax, "AXFrontmost") as? Bool == true
                print("FOCUS", action, "Preview active=\(active)", focused)
                problems.append(action + " 后未自动聚焦 " + name)
                return field
            }
            let draft = "未提交的预览草稿"
            try activatePreview()
            try press("添加任务")
            try fill(draft, field: "添加任务")
            try show("日历", "年")
            try show("记账", "addTransaction")
            try show("复盘", "life.chat")
            try press("review.latest")
            try verifyPage("review.correct")
            try show("任务", task)
            print("PASS A01 Mac 离开复盘详情，任务页已恢复原窗口标题且无残留返回按钮")
            let drafts = read().filter { $0.values.contains(draft) }
            guard drafts.count == 1, drafts.first?.role == "AXTextField" else { throw Check.failed("草稿丢失或意外提交") }
            try show("复盘", "life.chat")
            _ = try find("review.latest", button: true)
            try show("任务", task)
            print("PASS A01 Mac 跨四页未提交草稿仍在，离开复盘详情后重返首页")

            try press("保存任务")
            try press(draft)
            _ = try find("任务标题")
            // Resolve the rail before editing, then leave without waiting for autosave.
            let ledger = try find("rail.记账", button: true)
            let edited = "已修改的预览任务 1"
            try fill(edited, field: "任务标题")
            guard AXUIElementPerformAction(ledger.element, kAXPressAction as CFString) == .success else {
                throw Check.failed("编辑后无法切换到记账")
            }
            waitForPreview()
            try verifyPage("addTransaction")
            try show("任务", task)
            _ = try find(edited, button: true)
            try press(edited)
            let title = try find("任务标题")
            guard title.values.contains(edited) else { throw Check.failed("详情修改未保存") }
            print("PASS A01 Mac 详情改标题后立即离开，列表及重新打开的详情一致")

            let pending = "不能混入搜索的预览草稿"
            func checkSearch(via action: String, key: CGKeyCode, value: String, matches: Bool) throws {
                let field = try expectFocus(search, via: action)
                if (get(field.element, "AXValue") as? String) != "" {
                    problems.append(action + " 初始搜索框混入草稿或旧查询")
                }
                // Leave focus untouched. A directed keystroke must reach the field and filter the list.
                try activatePreview()
                try sendKey(key, flags: [])
                let items = read()
                let input = items.first { $0.role == "AXTextField" && $0.values.contains(search) }
                let found = items.contains { $0.button && $0.values.contains(where: { $0.contains(edited) }) }
                if let input, get(input.element, "AXValue") as? String == value, found == matches {
                    print("PASS A01 Mac", action, "键入并回读", value, "匹配结果", matches)
                } else {
                    print("SEARCH", action, input?.label ?? "无输入框", "命中", found, "前台", get(ax, "AXFrontmost") as? Bool == true)
                    problems.append(action + " 未能键入或筛选任务")
                }
            }
            try fill(pending, field: "添加任务")
            try activatePreview()
            try show("搜索", search)
            try checkSearch(via: "侧栏搜索", key: 18, value: "1", matches: true)
            try show("记账", "addTransaction")
            try activatePreview()
            try sendKey(3) // ⌘F
            try verifyPage(search)
            try checkSearch(via: "⌘F", key: 19, value: "2", matches: false)
            try show("复盘", "life.chat")
            try activatePreview()
            try sendKey(45) // ⌘N
            try verifyPage(task)
            let restored = try expectFocus("添加任务", via: "⌘N")
            if get(restored.element, "AXValue") as? String != pending {
                problems.append("⌘N 之后草稿被搜索内容覆盖或丢失")
            }
            if problems.isEmpty {
                print("PASS A01 Mac 页面唯一、控件在窗口内、焦点与返回按钮正确，⌘N 恢复原草稿，与搜索内容独立")
            } else {
                print("CHECK", problems.joined(separator: "、"))
            }
            try activatePreview()
            try checkShortcut()
            guard problems.isEmpty else { throw Check.failed(problems.joined(separator: "、")) }
            return
        }
        try press("记账")
        try verifyPage("addTransaction")
        if CommandLine.arguments.contains("--rows") {
            let sample = try find("示例 · 学习 200", button: true)
            try press("示例 · 学习 200")
            _ = try find("编辑账目")
            try press("取消")
            try verifyPage("addTransaction")
            func scrollBar(_ row: AXUIElement) -> AXUIElement? {
                var current = row
                for _ in 0..<20 {
                    if let bar = get(current, "AXVerticalScrollBar") { return (bar as! AXUIElement) }
                    guard let parent = get(current, "AXParent") else { break }
                    current = parent as! AXUIElement
                }
                return nil
            }
            guard let bar = scrollBar(sample.element) else { throw Check.failed("账本滚动条不可用") }
            let result = AXUIElementSetAttributeValue(bar, "AXValue" as CFString, 0.5 as CFNumber)
            waitForPreview(0.4)
            guard result == .success, let before = get(bar, "AXValue") as? Double, before > 0.1 else {
                throw Check.failed("账本未滚动")
            }
            try press("任务")
            try verifyPage("finance.today.add")
            try press("记账")
            try verifyPage("addTransaction")
            guard let after = get(bar, "AXValue") as? Double, abs(after - before) < 0.02 else {
                throw Check.failed("记账切回时丢失滚动位置")
            }
            print("PASS Mac 明细编辑取消、滚动位置", before, after)
        }
        try press("ledger.settings")
        _ = try find("settingsBudget")
        try press("完成")
        try verifyPage("addTransaction")
        try press("统计")
        try verifyPage("成本")
        try press("category-餐饮")
        try verifyPage("子分类构成")
        if CommandLine.arguments.contains("--rows") {
            try press("rail.日历")
            try verifyPage("年")
            try press("rail.记账")
            try verifyPage("成本")
            print("PASS Mac 从子分类切至日历，重进记账保留成本统计首页，无残留返回按钮")
        }
        try press("明细")
        try verifyPage("addTransaction")
        try press("日历")
        try verifyPage("年")
        try press("复盘")
        try verifyPage("life.chat")
        try press("review.latest")
        try verifyPage("review.correct")
        try press("任务")
        try verifyPage("finance.today.add")
        try press("搜索")
        try verifyPage("搜索全部任务和正文")
        try press("任务")
        try verifyPage("finance.today.add")
        guard problems.isEmpty else { throw Check.failed(problems.joined(separator: "、")) }
        print("PASS Mac 侧栏位置、页面唯一性、账本设置、统计、报告下钻与任务搜索")
        return
    }
    if visual {
        let output = URL(fileURLWithPath: "build/ui-inspection",isDirectory:true)
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        func capture(_ name:String) throws {
            waitForPreview(0.6)
            guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]],
                  let win = windows.first(where: { $0["kCGWindowOwnerPID"] as? Int == Int(proc.processIdentifier) && $0["kCGWindowLayer"] as? Int == 0 && (($0["kCGWindowBounds"] as? [String:Any])?["Width"] as? Double ?? 0) > 700 }),
                  let windowID = win["kCGWindowNumber"] as? Int else { throw Check.failed("Preview window missing") }
            let file = output.appendingPathComponent(name + ".png")
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
            shot.arguments = ["-x","-o","-l",String(windowID),file.path]
            try shot.run()
            shot.waitUntilExit()
            guard shot.terminationStatus==0 else {throw Check.failed("preview capture unavailable")}
            print("PASS",name)
        }
        _ = try find("finance.today.add")
        try capture("today")
        for (tab,control,file) in [("日历","年","calendar"), ("记账","统计","ledger"), ("复盘","life.chat","review")] {
            try press(tab)
            _ = try find(control)
            try capture(file)
        }
        if !CommandLine.arguments.contains("--empty") {
            try press("life.chat")
            _ = try find("新对话")
            try capture("chat")
        }
        return
    }
    if CommandLine.arguments.contains("--quick-only") {
        _ = try find("finance.today.summary")
        try checkShortcut()
        try press("添加任务")
        try submit("预览直接录入", field: "添加任务", action: "保存任务")
        print("PASS A01 Mac 今天直接添加任务并回读，无类型选择")
        return
    }
    _ = try find("finance.today.add")
    for name in ["任务","日历","记账","复盘"] { _ = try find(name, button:true) }
    try press("日历")
    _ = try find("年")
    try press("记账")
    _ = try find("统计")
    _ = try find("addTransaction")
    try press("复盘")
    _ = try find("综合复盘")
    _ = try find("life.chat")
    try press("任务")
    _ = try find("finance.today.summary")
    print("PASS A01 Mac 四个入口切换、今日摘要、账本明细与统计、综合复盘与对话入口")
    var before: [Int]?
    if CommandLine.arguments.contains("--position") {
        try populateToday()
        before = try position(scroll: true)
    }
    try press("finance.today.add")
    try press("3")
    try press("5")
    try press("entryNext")
    try press("餐饮")
    try press("外卖")
    try press("完成记账")
    let bar = try find("finance.today.summary")
    guard bar.values.contains(where: { $0.contains("35") }) else { throw Check.failed("保存后未刷新今日支出 " + bar.label) }
    _ = try find("finance.today.add")
    print("PASS A01 Mac 从今天直接录入 35 元餐饮，返回原页面，支出金额刷新")
    if let before {
        let after = try position(scroll: false)
        guard before == after else { throw Check.failed("可见行不一致 \(before) -> \(after)") }
        print("PASS A01 Mac 40 行今日任务记账前后可见行一致，索引 \(before)")
    }
}
setbuf(stdout, nil)
do { try verify() } catch { print("FAIL", error); exit(1) }
