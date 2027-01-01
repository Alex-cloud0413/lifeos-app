import Foundation
#if os(iOS)
import WidgetKit
import OSLog
#endif

extension DaylineStore {
    func publishWidgetSnapshot() {
        #if os(iOS) && !DAYLINE_LOCAL
        do {
            let files = try PersonalWidgetFiles.shared()
            if try files.save(PersonalWidgetSnapshot(projection)) {
                WidgetCenter.shared.reloadTimelines(ofKind: PersonalWidgetFiles.kind)
            }
        } catch {
            Logger().error("Cannot update the tasks widget: \(error.localizedDescription, privacy: .private)")
        }
        #endif
    }

    func consumeWidgetActions() {
        #if os(iOS) && !DAYLINE_LOCAL
        guard ready else { return }
        do {
            let shared = try PersonalWidgetFiles.shared()
            // The first launch of an empty store may have no events to publish.
            if projection.eventIDs.isEmpty { publishWidgetSnapshot() }
            let pending = try shared.pending()
            for item in pending {
                do {
                    try execute(item.command, at: item.completedAt)
                    try shared.acknowledge(item)
                } catch let error as CommandError where ["in_trash", "not_found"].contains(error.code) {
                    // A widget may already display an early arrival that the mirror
                    // hasn't imported yet. Keep the action until its task is known.
                    if error.code == "not_found", projection.records[item.taskID] == nil { continue }
                    // Never restore a deliberately deleted task from a stale snapshot.
                    try shared.acknowledge(item)
                }
            }
            if !pending.isEmpty {
                WidgetCenter.shared.reloadTimelines(ofKind: PersonalWidgetFiles.kind)
            }
        } catch {
            errorMessage = "小组件操作暂未同步。\(error.localizedDescription)"
        }
        #endif
    }
}
