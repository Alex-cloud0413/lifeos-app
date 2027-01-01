#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import Foundation
import Security

/// A fresh synthetic challenge per explicit invocation. Never reads ReviewVault or an API key.
@MainActor
enum KeychainV3Probe {
    enum Failure: LocalizedError {
        case invalid, pending, mismatch, status(OSStatus)
        var errorDescription: String? {
            switch self {
            case .invalid: "缺少匹配的钥匙串测试参数。"
            case .pending: "探针尚未同步到本机，请稍后用同一编号重试。"
            case .mismatch: "收到的探针与本轮不匹配。"
            case let .status(status): "测试钥匙串操作失败，OSStatus \(status)。"
            }
        }
    }
    private struct Challenge: Codable {
        let id: UUID
        let nonce: UUID
        var phone: UUID?
    }

    static func run(id: String, role: String) async throws -> String {
        let args = ProcessInfo.processInfo.arguments
        guard let uuid = UUID(uuidString: id),
              let index = args.firstIndex(of: "--lifeos-keychain-probe"),
              args.indices.contains(index + 1), UUID(uuidString: args[index + 1]) == uuid else { throw Failure.invalid }
        if let index = args.firstIndex(of: "--role") {
            guard args.indices.contains(index + 1), args[index + 1] == role else { throw Failure.invalid }
        }
        let name = "LifeOS-Keychain-Probe-" + uuid.uuidString
        let query = SyncedReviewItem.query(service: "com.gaoyiming.LifeOS.synthetic-probe.v3", account: name)
        func cleanup() throws {
            let result = SecItemDelete(query as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure.status(result) }
            UserDefaults.standard.removeObject(forKey: name)
        }
        if role == "cleanup" {
            try cleanup()
            return "PASS cleanup"
        }
        #if os(macOS)
        guard role == "mac" || role == "macVerify" else { throw Failure.invalid }
        #else
        guard role == "phone" else { throw Failure.invalid }
        #endif

        func read() throws -> Challenge? {
            var lookup = query
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            let result = SecItemCopyMatching(lookup as CFDictionary, &value)
            if result == errSecItemNotFound { return nil }
            guard result == errSecSuccess else { throw Failure.status(result) }
            guard let data = value as? Data, let challenge = try? JSONDecoder().decode(Challenge.self, from: data),
                  challenge.id == uuid else { throw Failure.mismatch }
            return challenge
        }
        if role == "mac" {
            if let item = try read() {
                guard UserDefaults.standard.string(forKey: name) == reviewDigest(item.nonce.uuidString) else { throw Failure.mismatch }
                return "PASS mac existing"
            }
            let item = Challenge(id: uuid, nonce: UUID())
            var insert = query
            insert[kSecAttrAccessible as String] = SyncedReviewItem.accessible
            insert[kSecValueData as String] = try JSONEncoder().encode(item)
            let result = SecItemAdd(insert as CFDictionary, nil)
            guard result == errSecSuccess else { throw Failure.status(result) }
            UserDefaults.standard.set(reviewDigest(item.nonce.uuidString), forKey: name)
            let saved = try read()
            guard saved?.nonce == item.nonce else { throw Failure.mismatch }
            return "PASS mac"
        }
        for attempt in 0...15 {
            if var item = try read() {
                if role == "phone" {
                    if item.phone == nil {
                        item.phone = UUID()
                        let change = [kSecValueData as String: try JSONEncoder().encode(item)]
                        let result = SecItemUpdate(query as CFDictionary, change as CFDictionary)
                        guard result == errSecSuccess else { throw Failure.status(result) }
                        let updated = try read()
                        guard updated?.phone == item.phone else { throw Failure.mismatch }
                    }
                    return "PASS phone"
                }
                guard UserDefaults.standard.string(forKey: name) == reviewDigest(item.nonce.uuidString) else { throw Failure.mismatch }
                if item.phone != nil {
                    try cleanup()
                    guard try read() == nil else { throw Failure.mismatch }
                    return "PASS macVerify"
                }
            }
            if attempt < 15 { try await Task.sleep(for: .seconds(1)) }
        }
        throw Failure.pending
    }
}
#endif
