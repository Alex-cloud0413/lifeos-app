import Foundation
import CloudKit

@MainActor
protocol ReviewZoneStorage {
    var zone: CKRecordZone { get }
    func identity() async throws -> String
    func open(create: Bool) async throws -> Bool
    func changes(since token: CKServerChangeToken?) async throws -> ([CKRecord], CKServerChangeToken?, Bool)
    func saveIfUnchanged(_ items: [CKRecord]) async throws -> [CKRecord]
}

@MainActor
private final class PrivateReviewZone: ReviewZoneStorage {
    let zone: CKRecordZone
    init(zoneName: String = "LifeOSReviews.v3") { zone = CKRecordZone(zoneName: zoneName) }

    #if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
    init(probeID: UUID) {
        zone = CKRecordZone(zoneName: "LifeOSReviewQA.v3." + probeID.uuidString)
    }

    static func clearProbe(_ id: UUID) async throws {
        let qa = PrivateReviewZone(probeID: id)
        do { _ = try await qa.db.deleteRecordZone(withID: qa.zone.zoneID) }
        catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem { }
    }
    #endif
    private let container = CKContainer(identifier: AppConfiguration.cloudContainer)
    private var db: CKDatabase { container.privateCloudDatabase }

    func identity() async throws -> String {
        let user = try await container.userRecordID()
        return reviewDigest(user.recordName)
    }

    func open(create: Bool) async throws -> Bool {
        do { _ = try await db.recordZone(for: zone.zoneID) }
        catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {
            if !create { return false }
            _ = try await db.save(zone)
        }
        return true
    }

    func changes(since token: CKServerChangeToken?) async throws -> ([CKRecord], CKServerChangeToken?, Bool) {
        let result = try await db.recordZoneChanges(inZoneWith: zone.zoneID, since: token)
        return (try result.modificationResultsByID.values.map { try $0.get().record }, result.changeToken, result.moreComing)
    }

    func saveIfUnchanged(_ items: [CKRecord]) async throws -> [CKRecord] {
        let result = try await db.modifyRecords(saving: items, deleting: [],
                                               savePolicy: .ifServerRecordUnchanged, atomically: true)
        return try items.map { item in
            guard let reply = result.saveResults[item.recordID] else { throw CocoaError(.fileWriteUnknown) }
            return try reply.get()
        }
    }
}

/// Keep profile fields at the root so older clients can still read the profile.
/// The rules share its change tag, including deletions from devices that went offline.
private struct CloudReviewProfile: Codable {
    let profile: ReviewProfile
    let rules: [String: ReviewRule]
    private enum CodingKeys: String, CodingKey { case rules }

    init(_ archive: ReviewArchive) {
        profile = archive.profile
        rules = archive.rules
    }

    init(from decoder: Decoder) throws {
        profile = try ReviewProfile(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rules = try values.decodeIfPresent([String: ReviewRule].self, forKey: .rules) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        try profile.encode(to: encoder)
        if !rules.isEmpty {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(rules, forKey: .rules)
        }
    }
}

/// Use a record type independent of SwiftData so jobs cannot appear as ledger rows.
@MainActor
final class ReviewCloud {
    private let database: ReviewZoneStorage
    init(database: ReviewZoneStorage? = nil) { self.database = database ?? PrivateReviewZone() }
    private var token: CKServerChangeToken?
    private var records = [String: CKRecord]()
    private var server = ReviewArchive()
    // Track the actual profile payload separately from the union with older rule-* records.
    private var bundledRules = [String: ReviewRule]()
    private var ready = false

    func identity() async throws -> String { try await database.identity() }

    /// Read an upgrade or reinstall from the old private zone. No creation,
    /// writes, claims or authorization transfer are allowed in this operation.
    static func moneyNoteHistory(account: String, source: ReviewZoneStorage? = nil) async throws
        -> (archive: ReviewArchive, unreadable: Bool) {
        let zone = source ?? PrivateReviewZone(zoneName: "PersonalReviews.v1")
        guard try await zone.identity() == account else { throw CKError(.notAuthenticated) }
        guard try await zone.open(create: false) else { return (ReviewArchive(), false) }
        let reader = ReviewCloud(database: zone)
        var cursor: CKServerChangeToken?
        var unreadable = false
        while true {
            try Task.checkCancellation()
            let (changes, next, more) = try await zone.changes(since: cursor)
            for record in changes {
                // A malformed old payload must not block all subsequent syncs.
                // Account and network errors still abort the import.
                do { try reader.apply(record, field: "CD_note") }
                catch is DecodingError { unreadable = true }
                catch CocoaError.fileReadCorruptFile { unreadable = true }
            }
            if !more { break }
            cursor = next
        }
        guard try await zone.identity() == account else { throw CKError(.notAuthenticated) }
        var history = ReviewArchive()
        history.inherit(reader.server)
        return (history, unreadable)
    }

    private func apply(_ record: CKRecord, field: String = "payload") throws {
        let name = record.recordID.recordName
        guard let encoded = record[field] as? String,
              let data = Data(base64Encoded: encoded) else { throw CocoaError(.fileReadCorruptFile) }
        let decoder = JSONDecoder()
        if name == "profile" {
            let payload = try decoder.decode(CloudReviewProfile.self, from: data)
            server.profile = payload.profile
            bundledRules = payload.rules
            server.merge(ReviewArchive(rules: payload.rules))
        } else if name.hasPrefix("rule-") {
            let value = try decoder.decode(ReviewRule.self, from: data)
            server.merge(ReviewArchive(rules: [value.id: value]))
        } else if name.hasPrefix("job-") {
            let value = try decoder.decode(ReviewJob.self, from: data)
            server.jobs[value.id] = value
        }
        records[name] = record
    }

    private func record<T: Encodable>(_ value: T, name: String) throws -> CKRecord {
        let id = CKRecord.ID(recordName: name, zoneID: database.zone.zoneID)
        let record = records[name]?.copy() as? CKRecord ?? CKRecord(recordType: "LifeOSReview", recordID: id)
        record["payload"] = try JSONEncoder().encode(value).base64EncodedString() as NSString
        return record
    }

    func read(create: Bool) async throws -> ReviewArchive {
        if !ready {
            ready = try await database.open(create: create)
            if !ready { return server }
        }
        do {
            while true {
                let (modified, next, more) = try await database.changes(since: token)
                for change in modified { try apply(change) }
                token = next
                if !more { return server }
            }
        } catch let error as CKError where error.code == .changeTokenExpired || error.code == .zoneNotFound {
            token = nil
            ready = false
            records.removeAll()
            server = ReviewArchive()
            bundledRules.removeAll()
            throw error
        }
    }

    private func put(_ items: [CKRecord]) async throws {
        guard !items.isEmpty else { return }
        for saved in try await database.saveIfUnchanged(items) { try apply(saved) }
    }

    func upload(_ archive: ReviewArchive) async throws {
        var writes = [CKRecord]()
        var merged = ReviewArchive(profile: server.profile, rules: server.rules)
        merged.merge(ReviewArchive(profile: archive.profile, rules: archive.rules))
        if merged.profile != server.profile || merged.rules != bundledRules {
            writes.append(try record(CloudReviewProfile(merged), name: "profile"))
        }
        for job in archive.jobs.values {
            if let prior = server.jobs[job.id], !job.newer(than: prior) { continue }
            // Only claim() is allowed to start a request.
            if job.state == .sending { continue }
            writes.append(try record(job, name: "job-" + reviewDigest(job.id)))
            if writes.count >= 32 { try await put(writes); writes.removeAll() }
        }
        try await put(writes)
    }

    /// A successful compare-and-set is the only permission to call a billable endpoint.
    func claim(_ job: ReviewJob, receivers: String?) async throws -> ReviewJob? {
        guard let receivers, !receivers.isEmpty, job.sourceOnly != true, server.profile.enabledAt != nil,
              server.profile.approvedReceivers == receivers, let prior = server.jobs[job.id], prior.sourceOnly != true,
              prior.state == .queued, prior.attempt == job.attempt,
              prior.fingerprint == job.fingerprint else { return nil }
        var value = job
        value.state = .sending
        value.changed = .now
        value.requestID = UUID().uuidString
        // Compare the profile change tag in the same atomic operation. A concurrent
        // opt-out must invalidate an earlier device's permission to send.
        try await put([record(CloudReviewProfile(server), name: "profile"),
                       record(value, name: "job-" + reviewDigest(value.id))])
        return value
    }
}

#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
extension ReviewCloud {
    static func isolatedProbe(_ id: UUID) -> ReviewCloud {
        ReviewCloud(database: PrivateReviewZone(probeID: id))
    }
    static func clearIsolatedProbe(_ id: UUID) async throws {
        try await PrivateReviewZone.clearProbe(id)
    }
}
#endif
