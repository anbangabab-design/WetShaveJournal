import Foundation
import Security

/// Authentication boundary (RFC origin): a path is not a separate server, but a port or scheme is.
struct AIEndpointOrigin: Hashable, Sendable {
    let account: String

    init?(_ raw: String) {
        guard let url = EndpointSecurityValidator.validate(raw).url,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), let encoded = c.percentEncodedHost,
              !encoded.contains("%"), !raw.contains("\\"),
              let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty,
              c.query == nil, c.fragment == nil else { return nil }
        let port = c.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        let visibleHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        account = "\(scheme)://\(visibleHost)" + (port == defaultPort ? "" : ":\(port)")
    }
}

enum KeychainStoreError: LocalizedError {
    case osStatus(OSStatus)
    case unexpectedData
    var errorDescription: String? {
        switch self {
        case .osStatus(let status):
            L10n.t("钥匙串操作失败（错误码 \(status)）", "Keychain operation failed (\(status)).")
        case .unexpectedData:
            L10n.t("钥匙串数据格式无效", "Invalid Keychain data.")
        }
    }
}

/// Separate, non-synchronizing generic-password items in the user's macOS login Keychain.
/// No global key, journal/cloud copy, custom encryption, or plaintext fallback.
enum KeychainStore {
    private static func query(_ origin: AIEndpointOrigin) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.personal.wetshavejournal.ai.origin.v1",
         kSecAttrAccount as String: origin.account,
         kSecAttrSynchronizable as String: false]
    }

    static func read(_ origin: AIEndpointOrigin) throws -> String? {
        var attributes = query(origin)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainStoreError.osStatus(status) }
        guard let data = found as? Data, let key = String(data: data, encoding: .utf8),
              !key.isEmpty else { throw KeychainStoreError.unexpectedData }
        return key
    }

    static func save(_ key: String, for origin: AIEndpointOrigin) throws {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw KeychainStoreError.unexpectedData }
        let identity = query(origin)
        let value = [kSecValueData as String: Data(clean.utf8)]
        var status = SecItemUpdate(identity as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(identity.merging(value) { _, new in new } as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(identity as CFDictionary, value as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw KeychainStoreError.osStatus(status) }
    }

    static func delete(_ origin: AIEndpointOrigin) throws {
        let status = SecItemDelete(query(origin) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainStoreError.osStatus(status) }
    }

    static func redactSecret(_ secret: String, in text: String) -> String {
        let clean = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return text }
        return text.replacingOccurrences(of: clean, with: "[REDACTED]")
    }
}

/// Injection boundary: tests use in-memory values, never the user's Keychain.
struct AIKeyVault {
    var read: (AIEndpointOrigin) throws -> String?
    var save: (String, AIEndpointOrigin) throws -> Void
    var remove: (AIEndpointOrigin) throws -> Void
    static let loginKeychain = AIKeyVault(read: KeychainStore.read, save: KeychainStore.save, remove: KeychainStore.delete)
}

/// These earlier formats had no provable destination. Never decrypt, load, or move their contents.
/// Cleanup is available separately, only after the user explicitly confirms it.
enum LegacyAICredentials {
    static let defaultsKey = "WetShaveJournal.AI.APIKey"
    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WetShaveJournal_Secrets/ai_key.bin")
    }
    static func exist(defaults: UserDefaults = .standard, at url: URL = fileURL) -> Bool {
        defaults.object(forKey: defaultsKey) != nil || FileManager.default.fileExists(atPath: url.path)
    }
    static func remove(defaults: UserDefaults = .standard, at url: URL = fileURL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            // Never recurse into an unexpected folder at the former credential file path.
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true else { throw KeychainStoreError.unexpectedData }
            try FileManager.default.removeItem(at: url)
        }
        defaults.removeObject(forKey: defaultsKey)
    }
}

// MARK: - 网络端点安全校验（远程强制 HTTPS，仅本机回环地址允许 HTTP）

enum EndpointValidationStatus: Equatable {
    case validHTTPS(URL)
    case validLocalHTTP(URL)
    case invalid(String)

    var url: URL? {
        switch self {
        case .validHTTPS(let u), .validLocalHTTP(let u): return u
        case .invalid: return nil
        }
    }

    var isLocalHTTP: Bool {
        if case .validLocalHTTP = self { return true }
        return false
    }

    var errorMessage: String? {
        if case .invalid(let msg) = self { return msg }
        return nil
    }
}

enum EndpointSecurityError: LocalizedError {
    case invalidEndpoint(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let message):
            return message
        }
    }
}

enum EndpointSecurityValidator {
    static func isLoopbackHost(_ rawHost: String) -> Bool {
        let normalized = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        return normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1"
    }

    static func validate(
        _ rawURLString: String,
        allowLocalHTTP: Bool = true,
        contextLabel: String = "Base URL"
    ) -> EndpointValidationStatus {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(L10n.t("\(contextLabel) 不能为空", "\(contextLabel) cannot be empty"))
        }

        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return .invalid(L10n.t("\(contextLabel) 格式无效：包含非法空白字符", "Invalid \(contextLabel): contains whitespace"))
        }

        guard let comps = URLComponents(string: trimmed),
              let url = comps.url,
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host,
              !host.isEmpty else {
            return .invalid(L10n.t("\(contextLabel) 格式无效，请输入完整的 https:// 地址", "Invalid \(contextLabel). Please enter a valid https:// URL."))
        }

        if comps.user != nil || comps.password != nil {
            return .invalid(L10n.t("\(contextLabel) 不允许在地址中内嵌账号密码", "\(contextLabel) must not include embedded credentials"))
        }

        switch scheme {
        case "https":
            return .validHTTPS(url)
        case "http":
            if allowLocalHTTP && isLoopbackHost(host) {
                return .validLocalHTTP(url)
            }
            return .invalid(L10n.t(
                "安全拦截：远程地址必须使用 https://，已拒绝向明文 http:// 端点发送请求（仅 localhost / 127.0.0.1 / ::1 本机服务允许 http://）",
                "Security blocked: remote endpoints must use https://. Plaintext http:// is only allowed for local hosts (localhost, 127.0.0.1, ::1)."
            ))
        default:
            return .invalid(L10n.t(
                "\(contextLabel) 协议不受支持（仅支持 https:// 或本机 http://）",
                "Unsupported URL scheme in \(contextLabel) (only https:// or local http:// is allowed)."
            ))
        }
    }

    static func validatedURL(
        _ rawURLString: String,
        allowLocalHTTP: Bool = true,
        contextLabel: String = "Base URL"
    ) throws -> URL {
        switch validate(rawURLString, allowLocalHTTP: allowLocalHTTP, contextLabel: contextLabel) {
        case .validHTTPS(let url), .validLocalHTTP(let url):
            return url
        case .invalid(let msg):
            throw EndpointSecurityError.invalidEndpoint(msg)
        }
    }
}
