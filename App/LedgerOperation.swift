import Foundation
import SwiftData

/// Stored in the same SwiftData transaction as the affected rows. No replay
/// keys, snapshots or arbitrary request text are written to UserDefaults/logs.
@Model
final class LedgerOperation {
    var identifier: String = ""
    var command: String = ""
    var fingerprint: String = ""
    var createdAt: Date = Date()
    var targets: [String] = []
    var snapshot: Data = Data()
    var revisions: [String] = []
    var undoneBy: String?

    init(identifier: String, command: String, fingerprint: String, targets: [String],
         snapshot: Data, revisions: [String]) {
        self.identifier = identifier
        self.command = command
        self.fingerprint = fingerprint
        self.targets = targets
        self.snapshot = snapshot
        self.revisions = revisions
    }
}
