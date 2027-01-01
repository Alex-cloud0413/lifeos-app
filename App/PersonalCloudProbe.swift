#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import CloudKit
import CryptoKit
import Foundation

/// Read-only probes for this developer build. The per-run comparison never returns
/// an Apple ID, a CloudKit user record name, or the contents of any private row.
enum PersonalCloudProbe {
    static func check(run: UUID) async -> [String:String] {
        let container = CKContainer(identifier: AppConfiguration.cloudContainer)
        let db = container.privateCloudDatabase
        var checks = [String:String]()
        func errorCode(_ error: Error) -> String {
            let ns = error as NSError
            let http = ns.userInfo["CKHTTPStatus"].map { " HTTP \($0)" } ?? ""
            return "\(ns.domain) \(ns.code)\(http)"
        }
        do {
            let account = try await container.accountStatus()
            checks["account"] = account == .available ? "available" : "unavailable"
            guard account == .available else { return checks }
        } catch { checks["account"] = errorCode(error); return checks }
        do {
            let name = try await container.userRecordID().recordName
            checks["comparison"] = SHA256.hash(data: Data((run.uuidString + name).utf8))
                .map { String(format: "%02x", $0) }.joined()
        } catch { checks["identity"] = errorCode(error) }
        do {
            let zones = try await db.allRecordZones()
            checks["zones"] = String(zones.count)
        } catch { checks["zones"] = errorCode(error) }
        do {
            _ = try await db.record(for: CKRecord.ID(recordName: "LifeOS-QA-check-" + run.uuidString))
            checks["recordRead"] = "ok"
        } catch let err as CKError where err.code == .unknownItem {
            checks["recordRead"] = "missing-as-expected"
        } catch { checks["recordRead"] = errorCode(error) }
        do {
            let sub = try await db.subscription(for: RecentCloudSync.subscriptionID)
            checks["recentPush"] = sub.notificationInfo?.shouldSendContentAvailable == true ? "enabled" : "missing"
        } catch { checks["recentPush"] = errorCode(error) }
        return checks
    }
}
#endif
