import Foundation
import SwiftData

// Separate rows avoid replacing a conversation when two devices append offline.
// The deletion marker wins over late messages. No transcript is kept in a marker.
@Model final class DialogueThread {
    var key: String = ""
    var name: String = ""
    var updated: Date = Date.now
    var removed: Date?
    init(name: String) {
        key = UUID().uuidString
        self.name = name
    }
}

@Model final class DialogueMessage {
    var key: String = ""
    var thread: String = ""
    var sent: Date = Date.now
    var body: String = ""
    var mine: Bool = false
    var evidence: [String] = []
    var event: String?
    var financial: Bool = false
    var target: String?
    init(thread: String, body: String, mine: Bool = false) {
        key = UUID().uuidString
        self.thread = thread
        self.body = body
        self.mine = mine
    }
}

@MainActor enum DialogueArchive {
    static func discard(_ thread: DialogueThread, in context: ModelContext) throws {
        let id = thread.key
        let old = try context.fetch(FetchDescriptor<DialogueMessage>(predicate: #Predicate { $0.thread == id }))
        thread.removed = Date()
        thread.name = ""
        for message in old { context.delete(message) }
        try context.save()
    }

    static func cleanLateArrivals(in context: ModelContext) throws {
        let removed = try context.fetch(FetchDescriptor<DialogueThread>(predicate: #Predicate { $0.removed != nil }))
        for item in removed {
            let id = item.key
            let rows = try context.fetch(FetchDescriptor<DialogueMessage>(predicate: #Predicate { $0.thread == id }))
            for message in rows { context.delete(message) }
            if !rows.isEmpty { try context.save() }
        }
    }
}
