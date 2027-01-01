#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import Foundation
import Security

/// Uses the real keychain attributes, configuration encoding, consent digest and
/// CloudKit profile merge. Neither the app's credential nor its review zone is opened.
@MainActor
enum PairedReviewProbe {
    private enum Failure: LocalizedError {
        case parameters, key(OSStatus), mismatch, pending
        var errorDescription: String? {
            switch self {
            case .parameters: "授权探针参数无效。"
            case .key(let status): "测试钥匙串操作失败，OSStatus \(status)。"
            case .mismatch: "合成配置与本次探针授权不一致。"
            case .pending: "本次授权探针仍在同步，保留数据供重试。"
            }
        }
    }

    static func run(id: String, role: String) async throws -> String {
        let args = ProcessInfo.processInfo.arguments
        func arg(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), args.indices.contains(i + 1) else { return nil }
            return args[i + 1]
        }
        guard let uuid = UUID(uuidString: id), let requested = arg("--lifeos-keychain-probe"),
              UUID(uuidString: requested) == uuid, arg("--role") == role else { throw Failure.parameters }
        let pass = "PASS " + role
        let query = SyncedReviewItem.query(service: "com.gaoyiming.LifeOS.synthetic-permit.v3",
                                           account: uuid.uuidString)
        func cleanup() async throws {
            let result = SecItemDelete(query as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure.key(result) }
            try await ReviewCloud.clearIsolatedProbe(uuid)
        }
        if role == "permitCleanup" {
            try await cleanup()
            return pass
        }
        #if os(macOS)
        guard role == "permitMac" || role == "permitVerify" else { throw Failure.parameters }
        #else
        guard role == "permitPhone" else { throw Failure.parameters }
        #endif

        var endpoint = ReviewEndpoint(.custom)
        endpoint.customURL = "https://example.invalid/" + uuid.uuidString
        endpoint.model = "synthetic-only"
        func lookup() throws -> ReviewConfiguration? {
            var options = query
            options[kSecReturnData as String] = true
            options[kSecMatchLimit as String] = kSecMatchLimitOne
            var object: CFTypeRef?
            let code = SecItemCopyMatching(options as CFDictionary, &object)
            if code == errSecItemNotFound { return nil }
            guard code == errSecSuccess else { throw Failure.key(code) }
            guard let data = object as? Data,
                  let test = try? JSONDecoder().decode(ReviewConfiguration.self, from: data),
                  test.daily.endpoint == endpoint, test.monthly == nil,
                  UUID(uuidString: test.daily.key) != nil else { throw Failure.mismatch }
            return test
        }

        if role == "permitMac", try lookup() == nil {
            let fake = try ReviewCredential(endpoint, key: UUID().uuidString)
            let test = ReviewConfiguration(daily: fake, monthly: nil)
            var attrs = query
            attrs[kSecAttrAccessible as String] = SyncedReviewItem.accessible
            attrs[kSecValueData as String] = try JSONEncoder().encode(test)
            let result = SecItemAdd(attrs as CFDictionary, nil)
            guard result == errSecSuccess else { throw Failure.key(result) }
        }

        let zone = ReviewCloud.isolatedProbe(uuid)
        let account = try await zone.identity()
        for attempt in 0...15 {
            try Task.checkCancellation()
            if let test = try lookup(), let digest = test.consentDigest(account: account) {
                let binding = reviewDigest(uuid.uuidString + ":" + digest + ":" + test.daily.key)
                let granted = "synthetic-enabled-" + binding
                let revoked = "synthetic-disabled-" + binding
                var archive = try await zone.read(create: role == "permitMac")
                let marker = archive.profile.goal
                let authorized = marker == granted && archive.profile.approvedReceivers == digest &&
                    archive.profile.enabledAt != nil
                let disabled = marker == revoked && archive.profile.approvedReceivers == nil &&
                    archive.profile.enabledAt == nil && archive.profile.scheduleFrom == nil
                if role == "permitMac" {
                    if authorized { return pass }
                    guard marker.isEmpty else { throw Failure.mismatch }
                    let now = Date.now
                    archive.profile.goal = granted
                    archive.profile.changed = now
                    archive.profile.enabledAt = now
                    archive.profile.scheduleFrom = now
                    archive.profile.approvedReceivers = digest
                    archive.profile.authorizationChanged = now
                    try await zone.upload(archive)
                    return pass
                }
                if role == "permitPhone" {
                    if disabled { return pass }
                    if authorized {
                        let stamp = max(Date.now, archive.profile.authorizationChanged.addingTimeInterval(1))
                        archive.profile.goal = revoked
                        archive.profile.changed = stamp
                        archive.profile.enabledAt = nil
                        archive.profile.scheduleFrom = nil
                        archive.profile.approvedReceivers = nil
                        archive.profile.authorizationChanged = stamp
                        try await zone.upload(archive)
                        return pass
                    }
                } else if role == "permitVerify", disabled {
                    try await cleanup()
                    return pass
                }
                if !marker.isEmpty && !authorized && !disabled { throw Failure.mismatch }
            }
            if attempt < 15 { try await Task.sleep(for: .seconds(1)) }
        }
        throw Failure.pending
    }
}
#endif
