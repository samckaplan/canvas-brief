import Foundation
import Security

/// Secrets live only in the Keychain, readable while unlocked, never synced
/// to iCloud and never restored onto another device.
enum Keychain {
    private static let service = "app.canvas.secrets"

    enum Account {
        static let vaultKey = "vault-key"
        static let openRouterKey = "openrouter-key"
        static let canvasToken = "canvas-token"
        static let notionToken = "notion-token"
        static let serverKey = "server-key"
        static let moodleToken = "moodle-token"
        static func mcpToken(_ id: UUID) -> String { "mcp-token-\(id.uuidString)" }
    }

    /// One item, or every item of this app when `account` is nil.
    private static func query(_ account: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let account { q[kSecAttrAccount as String] = account }
        #if os(macOS)
        // Same device-only semantics as iOS instead of the legacy file keychain.
        if hasDataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return q
    }

    #if os(macOS)
    /// Builds without a Team (ad-hoc signed) can't use the data protection keychain. It answers their
    /// reads with "not found", not "missing entitlement", which made the app think the vault key was
    /// missing and replace it on every launch. A delete of a name that can't exist tells the two apart.
    static let hasDataProtection: Bool = {
        let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: "entitlement-probe", kSecUseDataProtectionKeychain as String: true]
        return SecItemDelete(probe as CFDictionary) != errSecMissingEntitlement
    }()
    #endif

    /// Views read tokens while drawing (is Canvas connected? Google?), and every Keychain call is a
    /// slow round trip to securityd, so each item is read once per launch; writes keep it current.
    private static let lock = NSLock()
    private static var cache: [String: Data?] = [:]

    static func data(_ account: String) -> Data? { read(account).value }

    private static func read(_ account: String) -> (value: Data?, status: OSStatus) {
        if let hit = lock.withLock({ cache[account] }) { return (hit, hit == nil ? errSecItemNotFound : errSecSuccess) }
        var out: AnyObject?
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        let value = status == errSecSuccess ? out as? Data : nil
        // Only definite answers are kept; a locked or failing keychain is asked again next time.
        if status == errSecSuccess || status == errSecItemNotFound { lock.withLock { cache[account] = .some(value) } }
        return (value, status)
    }

    @discardableResult
    static func set(_ data: Data?, _ account: String) -> Bool {
        lock.withLock { _ = cache.removeValue(forKey: account) }
        SecItemDelete(query(account) as CFDictionary)
        guard let data, !data.isEmpty else { return true }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func string(_ account: String) -> String? {
        data(account).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func setString(_ value: String?, _ account: String) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        set(trimmed.flatMap { $0.isEmpty ? nil : Data($0.utf8) }, account)
    }

    /// The vault key, created on first launch.
    static func vaultKey(in directory: URL) throws -> Data {
        #if os(macOS)
        // Ad-hoc builds: a login-keychain item belongs to one exact build, so every update asked for the
        // login password, and "Deny" locked the data. The key lives in this app's sandbox container instead,
        // which macOS keeps other apps out of. Signed builds use the Keychain.
        if !hasDataProtection { return try fileKey(directory.appending(path: "vault.key")) }
        #endif
        let (existing, status) = read(Account.vaultKey)
        if let key = existing, key.count == 32 { return key }
        // A denied or failed read (the Mac asks for the login password after an update) is not a
        // missing key: making a new one here would delete the real key and lock the vault for good.
        guard status == errSecItemNotFound else {
            throw NSError(domain: "Keychain", code: Int(status), userInfo: [NSLocalizedDescriptionKey:
                "Couldn't read your encryption key from the Keychain (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")). Nothing was changed. Quit and reopen the app, and choose Always Allow if your Mac asks."])
        }
        let key = generateKey()
        guard set(key, Account.vaultKey) else {
            throw NSError(domain: "Keychain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not save the encryption key to the Keychain."])
        }
        return key
    }

    private static func fileKey(_ url: URL) throws -> Data {
        if FileManager.default.fileExists(atPath: url.path) {
            // Never replaced once written: a new key would make the vault unreadable.
            let key = try Data(contentsOf: url)
            guard key.count == 32 else {
                throw NSError(domain: "Keychain", code: 2, userInfo: [NSLocalizedDescriptionKey: "The encryption key file is damaged. Nothing was changed."])
            }
            return key
        }
        let key = generateKey()
        try key.write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return key
    }

    static func wipeAll() {
        lock.withLock { cache.removeAll() }
        // The legacy keychain deletes only one match per call without kSecMatchLimitAll.
        var q = query(nil)
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        SecItemDelete(q as CFDictionary)
    }
}
