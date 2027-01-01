import SwiftUI
import CloudKit

#if os(macOS)
@MainActor final class RecentPushDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == RecentCloudSync.subscriptionID else { return }
        DaylineStore.shared.requestCloudChanges()
    }
}
#else
@MainActor final class RecentPushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        if CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID == RecentCloudSync.subscriptionID,
           application.applicationState == .active {
            DaylineStore.shared.requestCloudChanges()
        }
        completionHandler(.noData)
    }
}
#endif

@main struct DaylineApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(RecentPushDelegate.self) private var pushDelegate
    #else
    @UIApplicationDelegateAdaptor(RecentPushDelegate.self) private var pushDelegate
    #endif
    @State private var store = DaylineStore.shared
    private var root: some View {
        RootView().financeEnvironment().environment(store)
            .daylineTheme()
            .frame(minWidth: minimumWidth, minHeight: minimumHeight)
            #if DAYLINE_LOCAL
            .task { await DialogueSmoke.run() }
            #elseif DEBUG && !targetEnvironment(simulator)
            .task { await V3Acceptance.run() }
            #endif
            #if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
            .task { await PersonalLatencyProbe.runIfRequested() }
            .task { await PersonalImageLatencyProbe.runIfRequested() }
            #endif
    }
    var body: some Scene {
        #if os(macOS)
        Window("Life · OS", id: "main") {
            root
                // Keep a compact native toolbar even when the navigation stack
                // has no back button, so pushing a detail never resizes the rail.
                .toolbar { ToolbarItem(placement: .automatic) { Spacer() } }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onAppear {
                    if store.cloudEnabled { NSApplication.shared.registerForRemoteNotifications() }
                    #if DAYLINE_LOCAL
                    if let style = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_APPEARANCE"],
                       ["light", "dark"].contains(style) {
                        NSApplication.shared.appearance = NSAppearance(named: style == "light" ? .aqua : .darkAqua)
                    }
                    #endif
                    QuickCaptureController.shared.start()
                    MacImageInbox.shared.start(store: store)
                }
                .onChange(of: store.projection.clock) { _, _ in MacImageInbox.shared.refresh(store: store) }
        }
        .defaultSize(width: 1360, height: 860)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("全局快速添加") { QuickCaptureController.shared.show() }.keyboardShortcut(.space, modifiers: [.command, .shift])
                Button("快速添加任务") { NotificationCenter.default.post(name: .daylineQuickAdd, object: nil) }.keyboardShortcut("n", modifiers: .command)
                Button("搜索任务") { NotificationCenter.default.post(name: .daylineSearch, object: nil) }.keyboardShortcut("f", modifiers: .command)
            }
        }
        Settings { SettingsView().environment(store).daylineTheme().frame(width: 560, height: 600) }
        #else
        WindowGroup(id: "main") {
            root
                .onAppear {
                    if store.cloudEnabled { UIApplication.shared.registerForRemoteNotifications() }
                }
                #if DEBUG && os(iOS) && !targetEnvironment(simulator) && !DAYLINE_LOCAL
                .task { await PersonalDeviceCheck.runIfRequested(store) }
                #endif
        }
        #if !DAYLINE_LOCAL
        .backgroundTask(.appRefresh(ReviewStore.refreshID)) {
            await DaylineApp.refreshReports()
        }
        #endif
        #endif
    }
    #if os(iOS) && !DAYLINE_LOCAL
    @MainActor private static func refreshReports() async {
        let finance = FinanceRuntime.shared
        if let context = finance.container?.mainContext {
            await finance.reviews.backgroundRefresh(context)
        }
    }
    #endif
    private var minimumWidth: CGFloat? {
        #if os(macOS)
        860
        #else
        nil
        #endif
    }
    private var minimumHeight: CGFloat? {
        #if os(macOS)
        660
        #else
        nil
        #endif
    }
}

extension Notification.Name {
    static let daylineRevealTask = Notification.Name("dayline.revealTask")
    static let daylineOpenTask = Notification.Name("dayline.openTask")
    static let daylineQuickAdd = Notification.Name("dayline.quickAdd")
    static let daylineSearch = Notification.Name("dayline.search")
}

extension Record {
    var scheduleInk: Color {
        guard let due else { return .secondary }
        if completed { return .completedInk }
        let now = Date()
        // A time range remains active until its end. An all-day item has no midnight alarm.
        let late = allDay ? due < Calendar.current.startOfDay(for: now) : (end ?? due) < now
        return late ? .overdueInk : .accentColor
    }
}

extension Color {
    static func dayline(_ name: String) -> Color {
        ["blue":Color.ocean, "red":.lifeRed, "orange":.orange, "purple":.purple, "green":.lifeGreen, "teal":.teal][name] ?? .ocean
    }
    static var daylineBackground: Color {
        .paper
    }
    static var daylineSecondary: Color {
        .paperInset
    }
}

@MainActor enum Labels {
    static func repeatRule(_ rule: String) -> String {
        ["none": "不重复", "daily": "每天", "weekdays": "工作日", "weekends":"周末", "custom":"自定义", "afterCompletion":"完成后", "weekly": "每周", "biweekly": "每两周", "monthly": "每月", "yearly": "每年"][rule] ?? rule
    }
    static func priority(_ priority: Int) -> String { ["无优先级", "低优先级", "中优先级", "高优先级"][max(0, min(3, priority))] }
    static func priorityColor(_ priority: Int) -> Color { priority == 0 ? .secondary : .ink }
    private static let dayFormatter = formatter("M月d日 EEE")
    private static let timeFormatter = formatter("M月d日 HH:mm")
    private static func formatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN"); formatter.dateFormat = pattern
        formatter.timeZone = .autoupdatingCurrent; return formatter
    }
    static func date(_ date: Date, allDay: Bool = true) -> String {
        (allDay ? dayFormatter : timeFormatter).string(from: date)
    }
}
