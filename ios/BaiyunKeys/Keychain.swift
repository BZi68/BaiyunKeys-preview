import Foundation
import Security

/// 极简 Keychain 封装：存会话 token、抓包凭据等敏感数据。
enum Keychain {
    private static let service = "com.baiyunkeys.app"

    static func save(_ value: String, forKey key: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func read(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func delete(forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: 会话（自动获取/短信登录的 token）

    struct Session: Codable {
        var token: String
        var loginUser: String
        var phone: String
    }

    private static let sessionKey = "baiyunSession"

    static func saveSession(_ session: Session) {
        if let data = try? JSONEncoder().encode(session),
           let string = String(data: data, encoding: .utf8) {
            save(string, forKey: sessionKey)
        }
    }

    static func readSession() -> Session? {
        guard let string = read(forKey: sessionKey),
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    static func clearSession() {
        delete(forKey: sessionKey)
    }

    // MARK: 抓包凭据

    struct CaptureCredentials: Codable {
        var openId: String
        var encryptedHex: String
        var cloudShieldToken: String?
    }

    private static let captureKey = "baiyunCaptureCredentials"

    static func saveCaptureCredentials(_ credentials: CaptureCredentials) {
        if let data = try? JSONEncoder().encode(credentials),
           let string = String(data: data, encoding: .utf8) {
            save(string, forKey: captureKey)
        }
    }

    static func readCaptureCredentials() -> CaptureCredentials? {
        guard let string = read(forKey: captureKey),
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CaptureCredentials.self, from: data)
    }

    static func clearCaptureCredentials() {
        delete(forKey: captureKey)
    }
}
