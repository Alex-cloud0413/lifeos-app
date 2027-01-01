import SwiftUI
import SwiftData
import Combine
#if os(iOS)
import UIKit
#endif
import CoreData

/// Navigation changes notify only the native tab shell.
@MainActor
final class AppTabSelection: ObservableObject {
    @Published var value = 0
}

@MainActor
final class AppSession: ObservableObject {
    @Published var month = Date.now
    // A retained ledger can outlive midnight while browsing an older month.
    @Published var localDay = Calendar.current.startOfDay(for: .now)
    let tabs = AppTabSelection()
    var selection: Int {
        get { tabs.value }
        set { if tabs.value != newValue { tabs.value = newValue } }
    }
    @Published var notice: String?
    @Published var undoAction: (() -> Void)?
    let cloud = LedgerCloudStatus()
    #if os(iOS)
    let pages = PhoneLedgerPages()
    #endif
    @Published var lastSaved: Date?
    @Published var transactionSaveRevision = 0
    private var noticeTask: Task<Void, Never>?

    func saved(_ message: String, undo: (() -> Void)? = nil) {
        noticeTask?.cancel()
        lastSaved = .now
        notice = message
        undoAction = undo
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: message)
        let seconds = UIAccessibility.isVoiceOverRunning ? 10 : 6
        #else
        let seconds = 6
        #endif
        if undo == nil {
            noticeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                self?.notice = nil
            }
        }
    }
    func failed(_ message: String) {
        noticeTask?.cancel()
        notice = message; undoAction = nil
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
    @discardableResult
    func delete(_ records: [TxRecord], in context: ModelContext) -> Bool {
        let records = records.filter(\.isActiveTransaction)
        guard !records.isEmpty else { return false }
        let deletedAt = Date.now
        for record in records { record.deletedAt = deletedAt }
        do {
            try context.save()
            saved("已移到最近删除 · \(records.count) 笔", undo: { [weak self] in
                for record in records { record.deletedAt = nil }
                do { try context.save(); self?.saved("已恢复账目") }
                catch { context.rollback(); self?.failed("恢复失败，请在最近删除中重试。") }
            })
            return true
        } catch { context.rollback(); failed("删除失败，原账目已保留。"); return false }
    }
}

// Setup, import and export can each produce many progress notifications.
// Only settings displays this state. Keep it out of the ledger's change stream.
@MainActor @Observable
final class LedgerCloudStatus {
    var message = "等待 iCloud 同步状态"
    private(set) var lastSuccess: Date?
    @ObservationIgnored private var cloudEvents: Set<UUID> = []

    func cloudEvent(_ notification: Notification) {
        guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event else { return }
        if event.endDate == nil {
            cloudEvents.insert(event.identifier)
            message = "iCloud 正在同步"
        } else {
            cloudEvents.remove(event.identifier)
            if event.succeeded {
                if event.type != .setup { lastSuccess = event.endDate }
                message = cloudEvents.isEmpty ? (event.type == .setup ? "iCloud 已连接，等待账目同步" : "最近一次同步已完成") : "iCloud 正在同步"
            } else {
                message = "iCloud 同步未完成，系统会自动重试"
            }
        }
    }
}

struct SessionNotice: View {
    @EnvironmentObject private var session: AppSession
    var body: some View {
        if let notice = session.notice {
            AdaptiveRow {
                Text(notice).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let undo = session.undoAction { Button("撤销", action: undo).fontWeight(.semibold).frame(minHeight: 44) }
                    Button { session.notice = nil; session.undoAction = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("关闭提示")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(PaperTheme.rule, lineWidth: 0.5) }
            .padding(.horizontal, 16).padding(.bottom, 8)
            .accessibilityElement(children: .contain)
        }
    }
}
