#if os(iOS) && (DAYLINE_LOCAL || DEBUG)
import SwiftUI
import UIKit

/// Test-only marker embedded behind the four tab buttons in an instrumented build.
/// Invoke the actual button closure, then wait for the selected tab's layer to
/// draw and commit. No screenshots, user content, model or store access.
struct PhoneBenchMarker: UIViewRepresentable {
    let name: String
    let active: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        guard ProcessInfo.processInfo.arguments.contains("--phone-switch-timing"),
              let index = PhoneSwitchProbe.names.firstIndex(of: name) else { return }
        PhoneSwitchProbe.shared.register(index, view: view, action: action)
        if view.selected != active {
            view.selected = active
            view.drawnAt = nil
            view.updatedAt = CACurrentMediaTime()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer.opacity = active ? 1 : 0.5
            CATransaction.commit()
            view.setNeedsDisplay()
        }
    }

    final class Marker: UIView {
        var selected: Bool?
        var updatedAt = 0.0
        var drawnAt: Double?
        override func draw(_ rect: CGRect) {
            if selected == true && drawnAt == nil { drawnAt = CACurrentMediaTime() }
        }
    }
}

@MainActor private final class PhoneSwitchProbe: NSObject {
    static let names = ["任务", "日历", "记账", "复盘"]
    static let shared = PhoneSwitchProbe()
    private var views = [Int:PhoneBenchMarker.Marker]()
    private var actions = [Int:() -> Void]()
    private var link: CADisplayLink?
    private var started = 0.0, deadline = 0.0, previousFrame = 0.0, longestGap = 0.0
    private var index = 0, previous = 0
    private var hit: Double?
    private var finished = false
    private let tour = [1,2,0,3,1,0,2,3,2,1,3,0]
    private let coldStart = ProcessInfo.processInfo.arguments.contains("--phone-switch-cold")
    private var sequence = [Int]()
    private var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }
    private var log = ""
    private func emit(_ line: String) {
        let message = "PHONE_BENCH \(line)\n"
        log += message
        print(message, terminator: "")
        fflush(stdout)
        if finished {
            let file = URL.cachesDirectory.appendingPathComponent("LifeOS-PhoneSwitchTiming.log")
            do { try Data(log.utf8).write(to: file, options: .atomic) }
            catch { print("PHONE_BENCH FAIL writing timing log") }
        }
    }

    func register(_ index: Int, view: PhoneBenchMarker.Marker, action: @escaping () -> Void) {
        guard !finished else { return }
        views[index] = view
        actions[index] = action
        guard views.count == 4, link == nil else { return }
        let rounds = ProcessInfo.processInfo.arguments.contains("--phone-switch-short") ? 1 : 4
        let arguments = ProcessInfo.processInfo.arguments
        let first: [Int]
        if arguments.contains("--ledger-first") { first = [2,3,1,0] }
        else if arguments.contains("--review-first") { first = [3,1,2,0] }
        else { first = [1,2,3,0] }
        sequence = first + Array(repeating: tour, count: rounds).flatMap { $0 }
        deadline = CACurrentMediaTime() + (coldStart ? 0 : 2.0)
        let display = CADisplayLink(target: self, selector: #selector(tick))
        display.add(to: .main, forMode: .common)
        link = display
        emit("build=\(build) rounds=\(rounds)")
    }

    private func stop(_ result: String) {
        link?.invalidate()
        link = nil
        finished = true
        actions.removeAll()
        views.removeAll()
        emit(result)
    }

    @objc private func tick(_ display: CADisplayLink) {
        let now = CACurrentMediaTime()
        let target = sequence[index]
        guard let view = views[target], let action = actions[target] else { return }
        if started == 0 {
            guard now >= deadline else { return }
            if coldStart && index == 0 {
                // Start on the first active frame with the Today selection presented.
                guard UIApplication.shared.applicationState == .active, view.window != nil,
                      let initial = views[0], let drawn = initial.drawnAt, display.timestamp >= drawn,
                      initial.layer.presentation()?.opacity == 1 else { return }
                emit("homeAfterRegistrationMS=\(Int((now - deadline) * 1000))")
            }
            guard UIApplication.shared.applicationState == .active, view.window != nil,
                  views[previous]?.selected == true, view.selected == false else {
                stop("FAIL inactive or unexpected previous page at \(index)")
                return
            }
            started = now
            previousFrame = display.timestamp
            longestGap = 0
            hit = nil
            action()
            return
        }
        let frame = display.timestamp
        longestGap = max(longestGap, frame - previousFrame)
        previousFrame = frame
        if hit == nil, let drawn = view.drawnAt, drawn >= started, frame >= drawn,
           view.selected == true, view.layer.presentation()?.opacity == 1 {
            hit = frame
        }
        guard let hit else {
            if now - started > 3 {
                stop("FAIL index=\(index) active=\(view.selected == true) drawn=\(view.drawnAt != nil) presented=\(view.layer.presentation()?.opacity ?? -1)")
            }
            return
        }
        guard now - hit >= 0.30 else { return }
        func ms(_ value: Double) -> Int { Int((1000*value).rounded()) }
        let stage = index < 4 ? "first" : "round=\((index - 4)/tour.count + 1)"
        emit("\(stage) \(Self.names[previous])->\(Self.names[target]) ms=\(ms(hit-started)) updateMS=\(ms(view.updatedAt-started)) drawMS=\(ms((view.drawnAt ?? hit)-started)) maxGapMS=\(ms(longestGap))")
        previous = target
        started = 0
        index += 1
        deadline = now + 0.08
        if index == sequence.count { stop("PASS n=\(index)") }
    }
}
#endif
