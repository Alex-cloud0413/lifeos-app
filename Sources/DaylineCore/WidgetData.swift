import Foundation

/// Only a title, identifiers and dates are exposed to the widget. Notes and images
/// remain in the app. Each immutable completion action is a separate atomic file.
struct PersonalWidgetSnapshot: Codable, Equatable {
    struct ListName: Codable, Equatable, Identifiable {
        let id: String
        let title: String
    }
    struct Item: Codable, Equatable, Identifiable {
        let id: String
        let parentID: String?
        let title: String
        let listID: String
        let due: Date?
        let allDay: Bool
        let pinned: Bool
        let todayRank: Int
        let listRank: Int
    }

    let lists: [ListName]
    let items: [Item]

    init(_ projection: Projection) {
        lists = [ListName(id: "today", title: "今天"), ListName(id: "inbox", title: "收集箱")]
            + projection.lists.filter { !$0.archived && $0["listType"].string != "note" }
                .map { ListName(id: $0.id, title: $0.title) }
        let today = TaskReordering.rankKey(for: "view:today")
        items = projection.query(TaskFilter()).map { task in
            let list = TaskReordering.rankKey(for: "view:" + task.listID)
            return Item(id: task.id, parentID: task.parentID, title: String(task.title.prefix(150)), listID: task.listID,
                        due: task.due, allDay: task.allDay, pinned: task.pinned,
                        todayRank: task[today].number ?? task.rank, listRank: task[list].number ?? task.rank)
        }
    }

    func visible(in list: String, at now: Date, pending: Set<String>, calendar: Calendar = .current) -> [Item] {
        let today = list == "today"
        let interval = TaskTimeScope.today.interval(now: now, calendar: calendar)
        return items.filter { task in
            guard !pending.contains(task.id), !pending.contains(task.parentID ?? "") else { return false }
            if !today { return task.listID == list }
            guard let due = task.due else { return false }
            return TaskTimeScope.today.includes(due, in: interval)
        }.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            let a = today ? lhs.todayRank : lhs.listRank
            let b = today ? rhs.todayRank : rhs.listRank
            return a == b ? lhs.id < rhs.id : a < b
        }
    }
}

struct PersonalWidgetFiles {
    static let kind = "LifeOS.PersonalTasks"
    struct Completion: Codable {
        let requestID: UUID
        let taskID: String
        let completedAt: Date

        var command: AgentRequest {
            AgentRequest(command: "task.complete", id: taskID, requestID: "widget-" + requestID.uuidString)
        }
    }

    let root: URL

    static func atGroup(_ group: URL, environment: String) throws -> Self {
        let suffix = environment == "Production" ? "Production" : "Development"
        let url = group.appendingPathComponent("PersonalTasks-" + suffix, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return Self(root: url)
    }

    static func shared() throws -> Self {
        #if os(iOS) && !DAYLINE_LOCAL
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup) {
            return try atGroup(group, environment: AppConfiguration.cloudEnvironment)
        }
        #endif
        throw CommandError("widget_unavailable", "小组件无法访问共享空间。")
    }

    private var dataURL: URL { root.appendingPathComponent("snapshot.json") }

    func snapshot() throws -> PersonalWidgetSnapshot {
        try JSONDecoder().decode(PersonalWidgetSnapshot.self, from: Data(contentsOf: dataURL))
    }

    func save(_ value: PersonalWidgetSnapshot) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        if let existing = try? Data(contentsOf: dataURL), existing == data { return false }
        try data.write(to: dataURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }

    func pending() throws -> [Completion] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "completion" }
            .map { try JSONDecoder().decode(Completion.self, from: Data(contentsOf: $0)) }
            .sorted { $0.completedAt < $1.completedAt }
    }

    private func url(for action: Completion) -> URL {
        root.appendingPathComponent(action.requestID.uuidString + ".completion")
    }

    func enqueue(_ action: Completion) throws {
        try JSONEncoder().encode(action).write(to: url(for: action), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func acknowledge(_ action: Completion) throws {
        try FileManager.default.removeItem(at: url(for: action))
    }
}

#if os(iOS) && (LIFEOS_PHONE || LIFEOS_WIDGET)
import AppIntents
import WidgetKit

struct CompletePersonalTask: AppIntent {
    static var title: LocalizedStringResource = "完成任务"
    static var isDiscoverable: Bool { false }
    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    @Parameter(title: "任务") var taskID: String
    init() {}
    init(_ id: String) { taskID = id }

    @MainActor func perform() async throws -> some IntentResult {
        let action = PersonalWidgetFiles.Completion(requestID: UUID(), taskID: taskID, completedAt: .now)
        #if LIFEOS_PHONE
        do {
            try DaylineStore.shared.execute(action.command, at: action.completedAt)
        } catch let error as CommandError where error.code == "not_found" && DaylineStore.shared.projection.records[taskID] == nil {
            try PersonalWidgetFiles.shared().enqueue(action)
            DaylineStore.shared.requestCloudChanges()
            WidgetCenter.shared.reloadTimelines(ofKind: PersonalWidgetFiles.kind)
        }
        #else
        // Extension execution on earlier OS versions cannot open the app's private
        // SwiftData store. Persist first, then hide the pending item in the widget.
        let shared = try PersonalWidgetFiles.shared()
        try shared.enqueue(action)
        WidgetCenter.shared.reloadTimelines(ofKind: PersonalWidgetFiles.kind)
        #endif
        return .result()
    }
}
#endif
