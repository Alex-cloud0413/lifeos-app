import Foundation
@preconcurrency import UserNotifications

extension DaylineStore {
    /// Called when the app enters the foreground, crosses midnight or imports a
    /// remote change. The command rechecks after reloading to avoid stale writes.
    func rolloverIfNeeded() {
        guard ready, !PersonalRollover.changes(in: projection).isEmpty else { return }
        perform("task.rollover")
    }

    func refreshReminders() {
        PersonalReminderScheduler.shared.refresh(projection)
    }
}

/// Keep this app's task notifications in sync without clearing unrelated notifications.
@MainActor private final class PersonalReminderScheduler {
    static let shared = PersonalReminderScheduler()
    private let prefix = "lifeos.task."
    private var work: Task<Void, Never>?

    func refresh(_ projection: Projection) {
        work?.cancel()
        work = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await sync(projection)
        }
    }

    private func sync(_ projection: Projection) async {
        let center = UNUserNotificationCenter.current()
        let now = Date()
        let active = projection.tasks.compactMap { item -> (task: Record, time: Date)? in
            guard !item.completed, !item.isNote, !projection.isHidden(item),
                  let time = item.reminder, time > now else { return nil }
            return (item, time)
        }.sorted { $0.time == $1.time ? $0.task.id < $1.task.id : $0.time < $1.time }
        // Keep the nearest reminders in the pending queue on iOS.
        #if os(iOS)
        let queue = active.prefix(64)
        #else
        let queue = active
        #endif
        let pending = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return }
        let ours = pending.filter { $0.identifier.hasPrefix(prefix) }
        let wanted = Set(queue.map { prefix + $0.task.id })
        let stale = ours.map(\.identifier).filter { !wanted.contains($0) }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        guard !queue.isEmpty else { return }
        do {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                guard !Task.isCancelled,
                      try await center.requestAuthorization(options: [.alert, .sound]) else { return }
            } else if settings.authorizationStatus == .denied { return }
            for (item, time) in queue {
                let id = prefix + item.id
                if let request = ours.first(where: { $0.identifier == id }),
                   request.content.title == item.title,
                   let trigger = request.trigger as? UNCalendarNotificationTrigger,
                   let scheduled = trigger.nextTriggerDate(), abs(scheduled.timeIntervalSince(time)) < 1 { continue }
                guard !Task.isCancelled else { return }
                let body = UNMutableNotificationContent()
                body.title = item.title
                body.sound = .default
                body.userInfo = ["taskID": item.id]
                let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second, .timeZone], from: time)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                try await center.add(UNNotificationRequest(identifier: id, content: body, trigger: trigger))
            }
        } catch {
            if !Task.isCancelled {
                DaylineStore.shared.errorMessage = "任务已保存，提醒未能同步到通知中心。\(error.localizedDescription)"
            }
        }
    }
}
