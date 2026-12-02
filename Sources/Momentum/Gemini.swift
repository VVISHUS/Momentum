import Foundation
import Security

enum Keychain {
    private static let service = "Momentum"
    private static let account = "gemini-api-key"

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(key.utf8),
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

struct GeminiError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Minimal Gemini REST client. Request/response bodies are kept as raw JSON dictionaries so
/// that fields we don't model (e.g. thought signatures) are passed back to the API untouched.
struct GeminiClient {
    let apiKey: String
    let model: String

    static let base = "https://generativelanguage.googleapis.com/v1beta"

    func generateContent(_ body: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: "\(Self.base)/models/\(model):generateContent") else {
            throw GeminiError(message: "Invalid model name: \(model)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        var attempt = 0
        while true {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw GeminiError(message: "Gemini returned a response that isn't JSON.")
                }
                return obj
            }
            if [429, 500, 502, 503, 504].contains(code), attempt < 3 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(2 << attempt) * 1_000_000_000)
                continue
            }
            throw GeminiError(message: Self.describe(data, code: code))
        }
    }

    /// Lists models that support generateContent.
    static func listModels(apiKey: String) async throws -> [String] {
        var names: [String] = []
        var pageToken: String?
        repeat {
            var comps = URLComponents(string: "\(base)/models")!
            comps.queryItems = [URLQueryItem(name: "pageSize", value: "200")]
            if let pageToken { comps.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            var req = URLRequest(url: comps.url!)
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw GeminiError(message: describe(data, code: code)) }
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            for m in obj["models"] as? [[String: Any]] ?? [] {
                let methods = m["supportedGenerationMethods"] as? [String] ?? []
                guard methods.contains("generateContent"), let name = m["name"] as? String else { continue }
                names.append(name.replacingOccurrences(of: "models/", with: ""))
            }
            pageToken = obj["nextPageToken"] as? String
        } while pageToken != nil
        return names.filter { $0.hasPrefix("gemini") }.sorted()
    }

    /// Picks a sensible default: the newest stable "flash" model, else the newest "pro".
    static func pickDefault(from models: [String]) -> String? {
        func version(_ name: String) -> Double {
            let parts = name.split(separator: "-")
            return parts.count > 1 ? Double(parts[1]) ?? 0 : 0
        }
        let stable = models.filter { !$0.contains("preview") && !$0.contains("exp") && !$0.contains("lite")
            && !$0.contains("image") && !$0.contains("tts") && !$0.contains("audio") && !$0.contains("live") }
        let flash = stable.filter { $0.range(of: #"^gemini-[0-9.]+-flash$"#, options: .regularExpression) != nil }
        if let best = flash.max(by: { version($0) < version($1) }) { return best }
        let pro = stable.filter { $0.range(of: #"^gemini-[0-9.]+-pro$"#, options: .regularExpression) != nil }
        if let best = pro.max(by: { version($0) < version($1) }) { return best }
        return models.first
    }

    private static func describe(_ data: Data, code: Int) -> String {
        var msg = String(data: data, encoding: .utf8)?.prefix(300).description ?? ""
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any], let m = err["message"] as? String {
            msg = m
        }
        let hint = [404, 429, 503].contains(code) ? " Try a different model in Settings (⌘,)." : ""
        return "Gemini error \(code): \(msg)\(hint)"
    }
}
