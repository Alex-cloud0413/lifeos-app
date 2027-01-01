import AppIntents
import SwiftUI
import WidgetKit

struct WidgetTaskList: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "清单"
    static var defaultQuery = WidgetTaskLists()
    var id: String
    var title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct WidgetTaskLists: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetTaskList] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [WidgetTaskList] {
        let snapshot = (try? PersonalWidgetFiles.shared().snapshot()) ?? PersonalWidgetSnapshot(Projection())
        return snapshot.lists.map { WidgetTaskList(id: $0.id, title: $0.title) }
    }
}

struct PersonalTasksConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "任务清单"
    static var description = IntentDescription("选择今天、收集箱或一个清单。")
    @Parameter(title: "清单") var list: WidgetTaskList?
}

struct PersonalTasksEntry: TimelineEntry {
    let date: Date
    let title: String
    let items: [PersonalWidgetSnapshot.Item]
    let unavailable: Bool
}

struct PersonalTasksProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PersonalTasksEntry {
        PersonalTasksEntry(date: .now, title: "今天", items: [], unavailable: false)
    }
    func snapshot(for configuration: PersonalTasksConfiguration, in context: Context) async -> PersonalTasksEntry {
        entry(configuration)
    }
    func timeline(for configuration: PersonalTasksConfiguration, in context: Context) async -> Timeline<PersonalTasksEntry> {
        let current = entry(configuration)
        let next = TaskTimeScope.today.interval(now: current.date).end
        return Timeline(entries: [current], policy: .after(min(next, current.date.addingTimeInterval(3600))))
    }
    private func entry(_ configuration: PersonalTasksConfiguration) -> PersonalTasksEntry {
        let date = Date()
        do {
            let shared = try PersonalWidgetFiles.shared()
            let snapshot = try shared.snapshot()
            let id = configuration.list?.id ?? "today"
            let list = snapshot.lists.first { $0.id == id }
            let pending = try Set(shared.pending().map(\.taskID))
            let items = snapshot.visible(in: id, at: date, pending: pending)
            return PersonalTasksEntry(date: date, title: list?.title ?? "清单已移除", items: items, unavailable: false)
        } catch {
            return PersonalTasksEntry(date: date, title: configuration.list?.title ?? "今天", items: [], unavailable: true)
        }
    }
}

struct PersonalTasksWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PersonalTasksEntry
    private var compact: Bool { family == .systemSmall }
    private var limit: Int { family == .systemLarge ? 8 : 3 }
    private var addTask: URL { URL(string: AppConfiguration.urlScheme + "://add")! }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                Text(entry.title).font(.headline).lineLimit(1).privacySensitive()
                if !entry.unavailable {
                    Text("\(entry.items.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Link(destination: addTask) {
                    TaskAddGlyph().frame(width: 17, height: 17)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.accessibilityLabel("快速添加")
            }
            if entry.items.isEmpty {
                Spacer(minLength: 0)
                Text(entry.unavailable ? "打开 Life · OS 更新任务" : "暂无待办")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(entry.items.prefix(limit)) { item in
                    HStack(spacing: 5) {
                        Button(intent: CompletePersonalTask(item.id)) {
                            Image(systemName: "circle").font(.body).foregroundStyle(.secondary)
                                .frame(minWidth: 22, minHeight: 23)
                        }.buttonStyle(.plain).accessibilityLabel("完成 \(item.title)")
                        Link(destination: TaskLink.url(item.id)) {
                            HStack(spacing: 4) {
                                Text(item.title).font(.subheadline).lineLimit(1)
                                Spacer(minLength: 0)
                                if let date = item.due, !item.allDay && !compact {
                                    Text(date, style: .time).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                    }.privacySensitive()
                }
                Spacer(minLength: 0)
            }
        }
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }
}

@main struct PersonalTasksWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: PersonalWidgetFiles.kind, intent: PersonalTasksConfiguration.self,
                               provider: PersonalTasksProvider()) { entry in
            PersonalTasksWidgetView(entry: entry)
        }
        .configurationDisplayName("任务")
        .description("查看今天或指定清单的待办，直接勾选完成。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
