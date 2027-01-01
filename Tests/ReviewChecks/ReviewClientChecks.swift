// Run with Tests/run-review-client-checks.sh. Never uses a provider or the real Keychain.
import Foundation


struct ReviewClientChecks {
    static func expect(_ expected: ReviewClientError, _ test: () throws -> Void) {
        do { try test(); fatalError("expected \(expected)") }
        catch { precondition((error as? ReviewClientError) == expected) }
    }

    static func reply(_ text: String, reason: String = "stop") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": text], "finish_reason": reason]]
        ])
    }

    @MainActor static func main() async throws {
        #if DEBUG
        precondition(ProcessInfo.processInfo.arguments.contains("--preview-data"))
        #else
        fatalError("This test requires DEBUG and --preview-data")
        #endif
        let fakeKey = "test-credential-abcdefghijklmnopqrstuvwxyz"
        let synthetic = "连接测试样本"
        for provider in ReviewProvider.allCases where provider != .custom {
            let credential = try ReviewCredential(ReviewEndpoint(provider), key: fakeKey)
            let request = try ReviewTransport.request(credential, prompt: synthetic, deep: false)
            precondition(request.url?.absoluteString == provider.baseURL + "/chat/completions")
            precondition(request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(fakeKey)")
            let body = request.httpBody!
            precondition(!String(decoding: body, as: UTF8.self).contains(fakeKey))
            let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            precondition(json["model"] as? String == provider.model && !provider.model.isEmpty)
            precondition((json["messages"] as? [[String: String]])?.last?["content"] == synthetic)
        }

        var endpoint = ReviewEndpoint(.custom)
        endpoint.model = "demo"
        for url in ["https://example.com", "https://example.com/v1/", "https://example.com/v1/chat/completions"] {
            endpoint.customURL = url
            let target = try endpoint.url()
            precondition(target.absoluteString == "https://example.com/v1/chat/completions")
        }
        let daily = try ReviewCredential(endpoint, key: fakeKey)
        endpoint.model = "other"
        let deep = try ReviewCredential(endpoint, key: "", replacing: daily)
        precondition(deep.key == daily.key)
        let config = ReviewConfiguration(daily: daily, monthly: deep)
        let decoded = try JSONDecoder().decode(ReviewConfiguration.self, from: JSONEncoder().encode(config))
        precondition(decoded.credential(deep: true).endpoint.model == "other")
        precondition(decoded.credential(deep: false).endpoint.model == "demo")
        precondition(ReviewConfiguration(daily: daily, monthly: nil).credential(deep: true).endpoint.model == "demo")
        endpoint.customURL = "https://another.example.com/v1"
        expect(.missingKey) { _ = try ReviewCredential(endpoint, key: "", replacing: daily) }
        endpoint.customURL = "https://example.com/v2"
        expect(.missingKey) { _ = try ReviewCredential(endpoint, key: "", replacing: daily) }
        expect(.missingKey) { _ = try ReviewCredential(endpoint, key: "key\r\nAuthorization: value") }
        for url in ["", "http://example.com/v1", "https://", "https://user@host.com", "https://x.com?q=1",
                    "https://x.com/#secret", "file:///etc", "https://x.com/../v1", "https://x.com:70000/"] {
            endpoint.customURL = url
            expect(.address) { _ = try endpoint.url() }
        }

        let result = ReviewAnswer(issue: true, title: "提醒", detail: "本周累计", suggestion: "核对费用",
                                  proposedPrinciple: nil, evaluations: ["个人原则": "需关注"])
        let text = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        let parsed = try ReviewTransport.answer(reply(text), status: 200)
        let fenced = try ReviewTransport.answer(reply("```json\n\(text)\n```"), status: 200)
        precondition(parsed == result && fenced == result)
        expect(.invalidResult) { _ = try ReviewTransport.answer(reply(text, reason: "length"), status: 200) }
        expect(.invalidResult) { _ = try ReviewTransport.answer(reply("{}"), status: 200) }
        expect(.invalidResult) {
            _ = try ReviewTransport.answer(reply(text.replacingOccurrences(of: "需关注", with: "未知")), status: 200)
        }
        expect(.redirected) { _ = try ReviewTransport.answer(Data(), status: 307) }
        expect(.rejected(403)) { _ = try ReviewTransport.answer(Data(), status: 403) }
        precondition(!ReviewClientError.rejected(429).uncertain && ReviewClientError.rejected(502).uncertain)
        precondition(ReviewClientError.transport(URLError(.timedOut)).uncertain)
        precondition(ReviewClientError.transport(URLError(.networkConnectionLost)).uncertain)
        precondition(ReviewClientError.transport(URLError(.notConnectedToInternet)) == .offline)
        precondition(!ReviewClient.hasKey(deep: false))
        expect(.preview) { try ReviewClient.save(config) }
        do { try await ReviewClient.test(daily); fatalError("preview must not access the network") }
        catch { precondition(error as? ReviewClientError == .preview) }
        print("Review client passed · 5 presets, custom URL and credential isolation, responses, failure handling, preview isolation")
    }
}
