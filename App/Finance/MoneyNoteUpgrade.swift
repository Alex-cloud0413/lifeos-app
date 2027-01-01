import Foundation
import SwiftData

/// The Store update keeps MoneyNote's sandbox and CloudKit record identities.
/// Personal installations and unsigned previews must never open its store.
enum MoneyNoteUpgrade {
    static func matches(bundle: String?, container: String, environment: String) -> Bool {
        bundle == "com.gaoyiming.MoneyNote" && container == "iCloud.com.gaoyiming.MoneyNote"
            && environment == "Production"
    }

    static var active: Bool {
        #if os(iOS) && !DAYLINE_LOCAL
        matches(bundle: Bundle.main.bundleIdentifier, container: AppConfiguration.cloudContainer,
                environment: AppConfiguration.cloudEnvironment)
        #else
        false
        #endif
    }

    static func configuration(schema: Schema, support: URL, database: ModelConfiguration.CloudKitDatabase) -> ModelConfiguration {
        // Specify the original URL even if a new App Group is available. SwiftData
        // performs its lightweight migration in place, including pending WAL rows.
        ModelConfiguration(schema: schema, url: support.appendingPathComponent("default.store"),
                           cloudKitDatabase: database)
    }

    static func localHistory(account: String, support: URL) throws -> ReviewArchive {
        // The suffix is the digest of the CloudKit user record name. Never scan
        // other account files or import history under a guessed identity.
        guard account.utf8.count == 64, account.allSatisfy(\.isHexDigit) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let file = support.appendingPathComponent("PersonalReview-\(account).json")
        var history = ReviewArchive()
        if FileManager.default.fileExists(atPath: file.path) {
            history.inherit(try JSONDecoder().decode(ReviewArchive.self, from: Data(contentsOf: file)))
        }
        return history
    }
}
