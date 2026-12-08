import Foundation
import Security

/// Minimal keychain wrapper for secrets that must never sit in `UserDefaults`.
enum KeychainStore {
    private static let service = "com.velura.app.credentials"

    static func set(_ value: String, for key: String) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    static func string(for key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Spotify OAuth credentials live in the keychain. The expiry timestamp is not a
/// secret and stays in `UserDefaults`.
enum SpotifyCredentialStore {
    private static let accessKey = "spotify.accessToken"
    private static let refreshKey = "spotify.refreshToken"

    static let expiryDefaultsKey = "speedometer.spotify.tokenExpiry"
    private static let legacyAccessKey = "speedometer.spotify.accessToken"
    private static let legacyRefreshKey = "speedometer.spotify.refreshToken"

    static var accessToken: String? { KeychainStore.string(for: accessKey) }
    static var refreshToken: String? { KeychainStore.string(for: refreshKey) }

    static var expiry: Double {
        UserDefaults.standard.double(forKey: expiryDefaultsKey)
    }

    static var isConnected: Bool {
        !(accessToken ?? "").isEmpty
    }

    static func store(accessToken: String, refreshToken: String?, expiresIn: Double) {
        KeychainStore.set(accessToken, for: accessKey)
        if let refreshToken, !refreshToken.isEmpty {
            KeychainStore.set(refreshToken, for: refreshKey)
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970 + expiresIn, forKey: expiryDefaultsKey)
    }

    static func clear() {
        KeychainStore.delete(accessKey)
        KeychainStore.delete(refreshKey)
        UserDefaults.standard.removeObject(forKey: expiryDefaultsKey)
    }

    /// Moves tokens written by older builds out of the preferences plist and
    /// into the keychain. Safe to call on every launch.
    static func migrateLegacyTokensIfNeeded() {
        let defaults = UserDefaults.standard
        if let legacyAccess = defaults.string(forKey: legacyAccessKey), !legacyAccess.isEmpty {
            if accessToken == nil {
                KeychainStore.set(legacyAccess, for: accessKey)
            }
            defaults.removeObject(forKey: legacyAccessKey)
        }
        if let legacyRefresh = defaults.string(forKey: legacyRefreshKey), !legacyRefresh.isEmpty {
            if refreshToken == nil {
                KeychainStore.set(legacyRefresh, for: refreshKey)
            }
            defaults.removeObject(forKey: legacyRefreshKey)
        }
    }
}
