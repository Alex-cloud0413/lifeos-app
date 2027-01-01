// swiftc -O scripts/MacSwitchTiming.swift -o build/switch-timing
// build/switch-timing [build/mac/Build/Products/Preview/Dayline.app] [rounds] [--stats]
// This tool targets only a fresh local Preview child. No screenshots are saved.
import AppKit
import ApplicationServices
import ScreenCaptureKit
import CoreMedia
import QuartzCore
import SQLite3

struct Failure: Error { let why: String; init(_ why: String) { self.why = why } }
func get(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(item, key as CFString, &value)
    return value
}
func point(_ item: AXUIElement, center: Bool = false) throws -> CGPoint {
    var pt = CGPoint.zero
    guard let raw = get(item, "AXPosition"), CFGetTypeID(raw) == AXValueGetTypeID(),
          AXValueGetValue(raw as! AXValue, .cgPoint, &pt) else { throw Failure("AXPosition unavailable") }
    if center {
        var size = CGSize.zero
        guard let sizeValue = get(item,"AXSize"), CFGetTypeID(sizeValue) == AXValueGetTypeID(),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { throw Failure("AXSize unavailable") }
        pt.x += size.width / 2
        pt.y += size.height / 2
    }
    return pt
}

struct Frame {
    let time: Double
    let pixels: [UInt8]
    let rail: [Int]
    func distance(to target: Frame) -> Int {
        guard pixels.count == target.pixels.count else { return Int.max }
        return zip(pixels, target.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }
}
final class Samples: NSObject, SCStreamOutput {
    private let centers: [Int]
    init(centers: [Int]) { self.centers = centers; super.init() }
    private let lock = NSLock()
    private var frames: [Frame] = []
    func read(reset: Bool = false) -> [Frame] {
        lock.lock(); defer { lock.unlock() }
        let result = frames
        if reset { frames = Array(frames.suffix(1)) }
        return result
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let image = buffer.imageBuffer, CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self) else {return}
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let row = CVPixelBufferGetBytesPerRow(image)
        guard w > 80, let bottom = centers.max(), bottom + 18 < h else { return }
        // In dark mode the active button uses a blue tint. Keep only the sum
        // of blue minus red in each button, no individual rail pixels.
        let rail = centers.map { center -> Int in
            var tint = 0
            for y in stride(from: center-17, through: center+17, by: 2) {
                for x in stride(from: 12, through: 46, by: 2) {
                    let offset = y*row + x*4
                    tint += Int(base[offset]) - Int(base[offset+2])
                }
            }
            return tint
        }
        var values = [UInt8]()
        values.reserveCapacity(w*h/36)
        // Exclude title, rail, and window edges. Retain only sparse green samples in memory.
        for y in stride(from: 64, to: h-16, by: 6) {
            for x in stride(from: 80, to: w-12, by: 6) {
                values.append(base[y*row + x*4 + 1])
            }
        }
        lock.lock()
        frames.append(Frame(time: buffer.presentationTimeStamp.seconds, pixels: values, rail: rail))
        lock.unlock()
    }
}

func run() async throws {
    let args = CommandLine.arguments
    let path = args.count > 1 ? args[1] : "build/mac/Build/Products/Preview/Dayline.app"
    let rounds = args.count > 2 ? Int(args[2]) ?? 4 : 4
    guard rounds > 0, AXIsProcessTrusted(), let app = Bundle(path: path),
          app.bundleIdentifier == "com.example.LifeOS.V3Preview",
          app.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String == "3.0.0",
          let exe = app.executableURL else { throw Failure("Requires AX and the isolated 3.0 Preview") }
    let folder = URL(fileURLWithPath:"/tmp",isDirectory:true).appendingPathComponent("lifeos-switch-" + UUID().uuidString)
    try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
    defer { try? FileManager.default.removeItem(at:folder) }
    let child = Process()
    child.executableURL = exe
    child.environment = ProcessInfo.processInfo.environment.merging(["LIFEOS_PREVIEW_DATA_DIR":folder.path, "LIFEOS_PREVIEW_AGENT":"1", "LIFEOS_PREVIEW_APPEARANCE":"dark"]) { _,new in new }
    child.arguments = ["--mac-switch-fixture","--review-fixture"]
    try child.run()
    defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
    let pid = child.processIdentifier
    let ax = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(ax, 3)
    let names = ["任务","日历","记账","复盘"]
    let stats = args.contains("--stats")
    let keys = ["finance.today.add","年",stats ? "成本" : "addTransaction","life.chat"]
    func scan(_ target: Int) async throws -> ([AXUIElement], [Int]) {
        for _ in 0..<120 {
            if !child.isRunning { throw Failure("Preview exited") }
            if let win = (get(ax, "AXWindows") as? [AXUIElement])?.first {
                var buttons: [String:AXUIElement] = [:]
                var found = false
                func visit(_ node: AXUIElement, depth:Int) {
                    guard depth < 20, !found || buttons.count < 4 else { return }
                    let role = get(node, "AXRole") as? String
                    if role == "AXButton" || role == "AXRadioButton" || role == "AXCheckBox" {
                        for key in ["AXDescription","AXIdentifier","AXTitle","AXHelp"] {
                            guard let value = get(node,key) as? String else {continue}
                            if let label = names.first(where: { value == "rail." + $0 }) { buttons[label] = node }
                            if value == keys[target] { found = true }
                        }
                    }
                    for item in (get(node, "AXChildren") as? [AXUIElement] ?? []).prefix(50) { visit(item,depth:depth+1) }
                }
                visit(win,depth:0)
                if found && buttons.count == 4 {
                    let group = names.compactMap {buttons[$0]}
                    let origin = try point(win)
                    let positions = try group.map { Int((try point($0,center:true).y-origin.y).rounded()) }
                    return (group, positions)
                }
            }
            try await Task.sleep(for:.milliseconds(20))
        }
        throw Failure("Missing target " + keys[target])
    }
    for _ in 0..<150 {
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("Agent/cli.sock").path),
           FileManager.default.fileExists(atPath: folder.appendingPathComponent("Finance-Preview.store").path) { break }
        try await Task.sleep(for:.milliseconds(100))
    }
    guard FileManager.default.fileExists(atPath:folder.appendingPathComponent("Finance-Preview.store").path),
          FileManager.default.fileExists(atPath:folder.appendingPathComponent("Agent/cli.sock").path) else { throw Failure("Preview store absent") }
    var state = try await scan(0)
    let centers = state.1
    if stats {
        // Select statistics once. Every subsequent ledger visit must restore it.
        func statisticsButton(_ item: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
            guard depth < 16 else { return nil }
            if let role = get(item, "AXRole") as? String,
               ["AXRadioButton", "AXButton", "AXCheckBox"].contains(role),
               ["AXDescription","AXTitle","AXHelp"].contains(where: { get(item, $0) as? String == "统计" }) {
                return item
            }
            for nested in (get(item, "AXChildren") as? [AXUIElement] ?? []).prefix(32) {
                if let result = statisticsButton(nested, depth + 1) { return result }
            }
            return nil
        }
        guard AXUIElementPerformAction(state.0[2], kAXPressAction as CFString) == .success else { throw Failure("Ledger") }
        try await Task.sleep(for: .milliseconds(600))
        guard let win = (get(ax, "AXWindows") as? [AXUIElement])?.first,
              let button = statisticsButton(win),
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { throw Failure("Statistics") }
        try await Task.sleep(for: .milliseconds(700))
        let ledger = try await scan(2)
        guard AXUIElementPerformAction(ledger.0[0], kAXPressAction as CFString) == .success else { throw Failure("Tasks") }
        state = try await scan(0)
        print("ledger=statistics")
    }
    var db: OpaquePointer?
    let store = folder.appendingPathComponent("Finance-Preview.store").path
    guard sqlite3_open_v2(store, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw Failure("Preview DB check failed") }
    var query: OpaquePointer?
    let prepared = sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM ZTXRECORD", -1, &query, nil)
    let count = prepared == SQLITE_OK && sqlite3_step(query) == SQLITE_ROW ? sqlite3_column_int(query, 0) : -1
    sqlite3_finalize(query)
    sqlite3_close(db)
    guard count == 2400 else { throw Failure("Expected 2400 synthetic rows, got \(count)") }
    let version = app.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    print("build=\(version) rows=\(count) start railCenterY=\(centers)")
    let samples = Samples(centers: centers)
    var stream: SCStream?
    let preflight = CGPreflightScreenCaptureAccess()
    print("captureAccess=\(preflight)")
    if preflight {
        try await Task.sleep(for:.milliseconds(380))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly:false)
        if let win = content.windows.first(where: {$0.owningApplication?.processID == pid &&  $0.frame.width > 700 && $0.frame.height > 300 && $0.windowLayer == 0}) {
            print("window=\(win.frame.size), onscreen=\(win.isOnScreen)")
            let config = SCStreamConfiguration()
            config.width = Int(win.frame.width); config.height = Int(win.frame.height)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            config.minimumFrameInterval = CMTime(value:1,timescale:120)
            let capture = SCStream(filter: SCContentFilter(desktopIndependentWindow:win), configuration:config, delegate:nil)
            try capture.addStreamOutput(samples,type:.screen,sampleHandlerQueue:DispatchQueue(label:"frames"))
            try await capture.startCapture()
            stream = capture
        }
    }
    try await Task.sleep(for:.seconds(1))
    print("SCStream=\(stream != nil), samples=\(samples.read().count)")
    guard stream != nil, !samples.read().isEmpty else { throw Failure("No preview window frames") }
    // First access to each destination is recorded outside measured steady-state rounds.
    // The remaining tour starts and ends at Tasks, with every directed edge exactly once.
    let firstVisits = [1,2,3,0]
    let tour = [1,2,0,3,1,0,2,3,2,1,3,0]
    var previous = 0
    var missing = 0
    var paths: [String: [Int]] = [:]
    var selectionTimes: [Int] = []
    for round in 0...rounds {
        for target in (round == 0 ? firstVisits : tour) {
            let path = "\(names[previous])->\(names[target])"
            let before = samples.read(reset:true).last
            let start = CACurrentMediaTime()
            guard child.isRunning,
                  AXUIElementPerformAction(state.0[target],kAXPressAction as CFString) == .success
            else { throw Failure("AXPress failed on " + path) }
            func ms(_ time: Double) -> Int { Int(((time-start)*1000).rounded()) }
            let pressMS = ms(CACurrentMediaTime())

            // Do not traverse AX during the transition. Check the destination only
            // once the 450 ms settling window has elapsed.
            try await Task.sleep(for: .milliseconds(450))
            state = try await scan(target)
            guard state.1 == centers else { throw Failure("Rail moved on " + path) }
            let frames = samples.read().filter { $0.time >= start }
            let label = round == 0 ? "first" : "round=\(round)"
            guard let final = frames.last, let initial = before, final.distance(to: initial) > 500 else {
                print("\(label) \(path) ms=unavailable pressMS=\(pressMS) frames=\(frames.count)")
                missing += 1
                previous = target
                continue
            }
            // Same threshold as the build 32 test: remaining absolute difference
            // from the settled content at most 10% of the initial difference.
            let threshold = final.distance(to:initial) / 10
            guard let first = frames.first(where: { $0.distance(to:final) <= threshold }) else { throw Failure("No target frame") }
            let latency = ms(first.time)
            let change = final.rail[target] - initial.rail[target]
            let railFrame = change > 300 && final.rail[target] == final.rail.max() ?
                frames.first { $0.rail[target] - initial.rail[target] >= change * 9 / 10 } : nil
            let selected = railFrame.map { ms($0.time) }
            print("\(label) \(path) ms=\(latency) selectedMS=\(selected.map(String.init) ?? "unavailable") pressMS=\(pressMS) frames=\(frames.count) railCenterY=\(state.1)")
            if round > 0 {
                paths[path,default:[]].append(latency)
                if let selected { selectionTimes.append(selected) }
            }
            previous = target
        }
    }
    try await stream?.stopCapture()
    guard missing == 0, paths.count == 12, paths.values.allSatisfy({$0.count == rounds})
    else { throw Failure("Incomplete rendered timings, missing \(missing)") }
    func summary(_ key: String, _ values: [Int]) {
        let sorted = values.sorted()
        let n = sorted.count
        let median = Double(sorted[(n-1)/2] + sorted[n/2]) / 2
        let p95 = sorted[(95*n+99)/100 - 1]
        print("summary \(key) n=\(n) medianMS=\(median) p95MS=\(p95) maxMS=\(sorted.last!)")
    }
    for key in paths.keys.sorted() { summary(key, paths[key]!) }
    summary("content", paths.values.flatMap { $0 })
    if !selectionTimes.isEmpty { summary("selected", selectionTimes) }

}
setbuf(stdout, nil)
_ = NSApplication.shared
Task {
    do { try await run(); exit(0) }
    catch { print("FAIL",error); exit(1) }
}
RunLoop.main.run()
