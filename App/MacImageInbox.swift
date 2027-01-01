#if os(macOS)
import Foundation
import Darwin
import OSLog

@MainActor final class MacImageInbox {
    static let shared = MacImageInbox()
    private var watcher: DispatchSourceFileSystemObject?

    func start(store: DaylineStore) {
        #if !DAYLINE_LOCAL
        guard store.ready else { return }
        if watcher == nil, let directory = try? SharedInbox.directory() {
            let fd = open(directory.path, O_EVTONLY)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
                source.setEventHandler { [weak store] in
                    Task { @MainActor in store?.consumeSharedInbox() }
                }
                source.setCancelHandler { close(fd) }
                watcher = source
                source.resume()
            }
        }
        refresh(store: store)
        store.consumeSharedInbox()
        #endif
    }

    func refresh(store: DaylineStore) {
        #if !DAYLINE_LOCAL
        guard store.ready else { return }
        do {
            try MacImageTarget.publish(MacImageTarget.available(in: store.projection), in: SharedInbox.directory())
            store.shareIndexIssue = nil
        } catch {
            store.shareIndexIssue = "分享扩展暂时无法更新任务列表。"
            Logger().error("Cannot update image share tasks: \(error.localizedDescription, privacy: .private)")
        }
        #endif
    }

    #if DEBUG && !DAYLINE_LOCAL
    func check(_ store: DaylineStore) throws -> AgentResponse {
        let directory = try SharedInbox.directory()
        let probe = directory.appendingPathComponent(".share-check-" + UUID().uuidString)
        let bytes = Data(UUID().uuidString.utf8)
        try bytes.write(to: probe, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: probe) }
        guard try Data(contentsOf: probe) == bytes,
              try MacImageTarget.read(in: directory) == MacImageTarget.available(in: store.projection),
              watcher != nil, store.sharedInboxIssue == nil, store.shareIndexIssue == nil else {
            throw CommandError("share_check", "共享目录、任务列表或文件监听未就绪。")
        }
        return AgentResponse(message: "共享目录读写、任务列表回读和文件监听正常。")
    }
    #endif
}
#endif
