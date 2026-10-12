import Foundation
import Security

/// API keys, kept in the user's login Keychain (never in UserDefaults or on disk in plain text).
/// One generic-password item per provider: service `com.heydecent.api-keys`, account = provider ID.
/// The item's access control trusts this app's signature, so other apps can't read it silently.
@Observable
final class KeyStore {
    static let shared = KeyStore()

    let service: String
    /// Providers that currently have a key saved.
    private(set) var saved: Set<ProviderID> = []
    /// Last four characters of each saved key, for "••••abcd" labels.
    private(set) var hints: [ProviderID: String] = [:]
    /// Result of the last validation, per provider.
    var checks: [ProviderID: KeyCheck] = [:]
    @ObservationIgnored private var cache: [ProviderID: String] = [:]

    init(service: String = "com.heydecent.api-keys") {
        self.service = service
        refresh()
    }

    func hasKey(_ id: ProviderID) -> Bool { saved.contains(id) }

    /// The saved key, or nil. Cached in memory after the first Keychain read.
    func key(for id: ProviderID) -> String? {
        if let k = cache[id] { return k }
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        cache[id] = key
        return key
    }

    func save(_ rawKey: String, for id: ProviderID) throws {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw KeychainError.emptyKey }
        let data = Data(key.utf8)
        let name = ProviderCatalog.info(id)?.name ?? id.rawValue
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: "HeyDecent API key (\(name))",
        ]
        var status = SecItemUpdate(baseQuery(id) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(id)
            add.merge(update) { $1 }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            add[kSecAttrDescription as String] = "API key"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        cache[id] = key
        checks[id] = nil
        refresh()
    }

    func remove(_ id: ProviderID) throws {
        let status = SecItemDelete(baseQuery(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
        cache[id] = nil
        checks[id] = nil
        refresh()
    }

    /// Re-reads which providers have keys (attributes only; secrets are read on demand).
    func refresh() {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        query[kSecUseDataProtectionKeychain as String] = false
        var out: CFTypeRef?
        var ids: Set<ProviderID> = []
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] {
            for item in items {
                if let account = item[kSecAttrAccount as String] as? String { ids.insert(ProviderID(rawValue: account)) }
            }
        }
        saved = ids
        var newHints: [ProviderID: String] = [:]
        for id in ids {
            if let k = cache[id] { newHints[id] = String(k.suffix(4)) } else if let h = hints[id] { newHints[id] = h }
        }
        hints = newHints
    }

    /// Fills `hints` for saved keys (reads each secret once).
    func loadHints() {
        for id in saved where hints[id] == nil {
            if let k = key(for: id) { hints[id] = String(k.suffix(4)) }
        }
    }

    private func baseQuery(_ id: ProviderID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.rawValue,
            kSecUseDataProtectionKeychain as String: false,
        ]
    }
}

nonisolated enum KeychainError: Error, LocalizedError {
    case emptyKey
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyKey: "The key is empty."
        case .status(let s): (SecCopyErrorMessageString(s, nil) as String?) ?? "Keychain error \(s)."
        }
    }
}
