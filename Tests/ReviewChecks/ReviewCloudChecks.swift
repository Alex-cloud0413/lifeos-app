import CloudKit
import Foundation

/// Two independent clients, one isolated zone. Simulates record change tags and atomic writes.
@MainActor
final class LocalZone: ReviewZoneStorage {
    enum Conflict: Error { case changed }
    let zone = CKRecordZone(zoneName: "isolated-review-tests")
    var values = [CKRecord.ID: CKRecord]()
    var revision = 0
    var opens: [Bool] = []
    func identity() async throws -> String { "synthetic" }
    func open(create: Bool) async throws -> Bool {
        opens.append(create)
        return create || !values.isEmpty
    }
    func seed<T: Encodable>(_ value: T, name: String) async throws {
        let id = CKRecord.ID(recordName: name, zoneID: zone.zoneID)
        let record = CKRecord(recordType: "LifeOSReview", recordID: id)
        record["payload"] = try JSONEncoder().encode(value).base64EncodedString() as NSString
        _ = try await saveIfUnchanged([record])
    }
    func changes(since token: CKServerChangeToken?) async throws -> ([CKRecord], CKServerChangeToken?, Bool) {
        (values.values.map { $0.copy() as! CKRecord }, nil, false)
    }
    func saveIfUnchanged(_ items: [CKRecord]) async throws -> [CKRecord] {
        for item in items {
            let prior = values[item.recordID]?["testVersion"] as? String
            if prior != item["testVersion"] as? String { throw Conflict.changed }
            precondition(item.recordID.zoneID == zone.zoneID)
            precondition(Set(item.allKeys()).isSubset(of: ["payload", "testVersion"]))
        }
        revision += 1
        for item in items {
            item["testVersion"] = String(revision) as NSString
            values[item.recordID] = item.copy() as? CKRecord
        }
        return items
    }
}

@MainActor
struct ReviewCloudChecks {
    static func moneyNoteHistory() async throws {
        let zone = LocalZone()
        let empty = try await ReviewCloud.moneyNoteHistory(account: "synthetic", source: zone)
        precondition(empty.archive == ReviewArchive() && !empty.unreadable && zone.opens == [false])
        func seed<T: Encodable>(_ value: T, _ name: String) throws {
            let id = CKRecord.ID(recordName: name, zoneID: zone.zone.zoneID)
            let record = CKRecord(recordType: "CD_TxRecord", recordID: id)
            record["CD_note"] = try JSONEncoder().encode(value).base64EncodedString() as NSString
            zone.values[id] = record
        }
        var profile = ReviewProfile()
        profile.goal = "测试目标"
        profile.changed = .now
        profile.enabledAt = .now
        profile.approvedReceivers = "sample"
        profile.authorizationChanged = .now
        let job = ReviewJob.report(.month, from: .now.addingTimeInterval(-86400), to: .now)
        let rule = ReviewRule(text: "测试原则", changed: .now)
        try seed(profile, "profile")
        try seed(job, "job-" + reviewDigest(job.id))
        try seed(rule, "rule-" + rule.id)
        do {
            _ = try await ReviewCloud.moneyNoteHistory(account: "other", source: zone)
            fatalError("must not import another account")
        } catch let error as CKError where error.code == .notAuthenticated {}
        let (restored, unreadable) = try await ReviewCloud.moneyNoteHistory(account: "synthetic", source: zone)
        precondition(!unreadable)
        precondition(restored.profile.goal == profile.goal && restored.rules[rule.id] == rule)
        precondition(restored.profile.enabledAt == nil && restored.profile.approvedReceivers == nil)
        precondition(restored.jobs[job.id]?.state == .uncertain && restored.jobs[job.id]?.sourceOnly == true)
        var retry = restored
        try seed("invalid", "job-invalid")
        let partial = try await ReviewCloud.moneyNoteHistory(account: "synthetic", source: zone)
        precondition(partial.unreadable && partial.archive == restored)
        retry.merge(partial.archive)
        precondition(retry == restored && zone.revision == 0 && zone.opens == [false, false, false])
        print("PASS: MoneyNote history read-only in the matching account, no approvals or resends")
    }

    static func main() async throws {
        try await moneyNoteHistory()
        try await profileRules()
        let zone = LocalZone()
        let phone = ReviewCloud(database: zone)
        let tablet = ReviewCloud(database: zone)
        var original = try await phone.read(create: true)
        original.profile.enabledAt = .now
        original.profile.approvedReceivers = "fakeReceiver"
        original.profile.authorizationChanged = .now
        original.profile.changed = .now
        original.profile.goal = "测试目标"
        let job = ReviewJob.report(.month, from: .now.addingTimeInterval(-86400), to: .now)
        original.jobs[job.id] = job
        try await phone.upload(original)
        var offline = try await tablet.read(create: false)
        precondition(offline == original)
        var request = try await phone.claim(job, receivers: "fakeReceiver")!
        do {
            _ = try await tablet.claim(job, receivers: "fakeReceiver")
            fatalError("stale tablet claim should conflict")
        } catch LocalZone.Conflict.changed {}
        var tabletCopy = try await tablet.read(create: false)
        precondition(tabletCopy.jobs[job.id]?.state == .sending)
        let double = try await tablet.claim(job, receivers: "fakeReceiver")
        precondition(double == nil)
        print("PASS: only one device may claim each request during a race")

        request.state = .done
        request.changed = .now
        request.answer = ReviewAnswer(issue: false, title: "测试", detail: "已完成", suggestion: "", evaluations: [:])
        original.jobs[job.id] = request
        try await phone.upload(original)
        tabletCopy.jobs[job.id]?.attempt += 1
        tabletCopy.jobs[job.id]?.state = .queued
        tabletCopy.merge(try await tablet.read(create: false))
        try await tablet.upload(tabletCopy)
        precondition(tabletCopy.jobs[job.id] == request)
        let later = ReviewCloud(database: zone)
        let restored = try await later.read(create: false)
        precondition(restored.jobs[job.id] == request)
        print("PASS: completion survives offline retry and restart without a second submission")

        let second = ReviewJob.report(.week, from: job.from, to: job.to)
        original.jobs[second.id] = second
        try await phone.upload(original)
        _ = try await tablet.read(create: false)
        original.profile.enabledAt = nil
        original.profile.authorizationChanged = .now
        try await phone.upload(original)
        do {
            _ = try await tablet.claim(second, receivers: "fakeReceiver")
            fatalError("remote opt-out should block an in-flight reservation")
        } catch LocalZone.Conflict.changed {}
        offline.profile.calibration = 500
        offline.profile.balanceChanged = .now
        offline.merge(try await tablet.read(create: false))
        try await tablet.upload(offline)
        let result = try await phone.read(create: false)
        precondition(result.profile.enabledAt == nil && result.profile.calibration == 500)
        let blocked = try await tablet.claim(second, receivers: "fakeReceiver")
        precondition(blocked == nil)
        print("PASS: opt-out wins against stale permission and unrelated balance changes")
    }

    static func profileRules() async throws {
        let zone = LocalZone()
        let now = Date(timeIntervalSinceReferenceDate: 1200)
        var profile = ReviewProfile()
        profile.goal = "旧版目标"
        profile.enabledAt = now
        profile.approvedReceivers = "fakeReceiver"
        profile.authorizationChanged = now
        profile.changed = now
        try await zone.seed(profile, name: "profile")
        let phone = ReviewCloud(database: zone)
        var first = try await phone.read(create: false)
        precondition(first.profile == profile && first.rules.isEmpty)
        let a = ReviewRule(text: "原则", changed: now)
        let b = ReviewRule(text: "偏好", preference: true, changed: now)
        first.rules = [a.id: a, b.id: b]
        try await phone.upload(first)
        precondition(zone.values.count == 1)
        let profileID = CKRecord.ID(recordName: "profile", zoneID: zone.zone.zoneID)
        let data = Data(base64Encoded: zone.values[profileID]!["payload"] as! String)!
        let legacyRead = try JSONDecoder().decode(ReviewProfile.self, from: data)
        precondition(legacyRead == profile)
        print("PASS: old profile stays readable and all new rules share its record")

        let old = ReviewRule(text: "旧规则", changed: now)
        try await zone.seed(old, name: "rule-" + old.id)
        first = try await phone.read(create: false)
        let tablet = ReviewCloud(database: zone)
        var second = try await tablet.read(create: false)
        precondition(first == second && first.rules.count == 3 && first.rules[old.id] == old)
        first.rules[old.id]?.deleted = true
        first.rules[old.id]?.text = ""
        first.rules[old.id]?.changed = now.addingTimeInterval(2)
        first.rules[a.id]?.text = "新原则"
        first.rules[a.id]?.changed = now.addingTimeInterval(2)
        try await phone.upload(first)
        second.rules[old.id]?.text = "离线旧稿"
        second.rules[old.id]?.changed = now.addingTimeInterval(1)
        second.rules[b.id]?.text = "新偏好"
        second.rules[b.id]?.changed = now.addingTimeInterval(3)
        do {
            try await tablet.upload(second)
            fatalError("stale profile change tag must reject a concurrent rule edit")
        } catch LocalZone.Conflict.changed {}
        second.merge(try await tablet.read(create: false))
        try await tablet.upload(second)
        precondition(zone.values.count == 2)
        let current = try await phone.read(create: false)
        precondition(current.rules[old.id] == first.rules[old.id])
        precondition(current.rules[a.id] == first.rules[a.id] && current.rules[b.id]?.text == "新偏好")
        precondition(current.active.count == 2)
        let revision = zone.revision
        try await phone.upload(current)
        precondition(zone.revision == revision)
        print("PASS: rule conflicts merge independently and old records cannot revive deleted rules")

        let job = ReviewJob.report(.week, from: now, to: now.addingTimeInterval(86400))
        try await phone.upload(ReviewArchive(jobs: [job.id: job]))
        let claim = try await phone.claim(job, receivers: "fakeReceiver")
        precondition(claim != nil && zone.values.count == 3)
        let restarted = try await ReviewCloud(database: zone).read(create: false)
        precondition(restarted.profile == profile && restarted.rules == current.rules)
        precondition(restarted.jobs[job.id] == claim)
        print("PASS: atomic claim retains the bundled profile, preferences and tombstones on restart")
    }
}
