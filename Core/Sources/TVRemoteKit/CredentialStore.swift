import Foundation
import Security

/// Secrets a TV hands out after pairing (Samsung token, LG client key), kept in the Keychain.
public enum CredentialStore {
    private static let service = "TVRemote.credentials"

    private static func query(_ account: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(iOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    public static func token(for tvID: String) -> String? {
        var q = query(tvID)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func setToken(_ token: String?, for tvID: String) {
        SecItemDelete(query(tvID) as CFDictionary)
        guard let token else { return }
        var q = query(tvID)
        q[kSecValueData as String] = Data(token.utf8)
        #if os(iOS)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        SecItemAdd(q as CFDictionary, nil)
    }
}
