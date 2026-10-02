import Foundation
import Security

/// The app's TLS client identity: an RSA-2048 key and self-signed certificate
/// stored in the Keychain. The TV remembers the certificate after pairing.
public struct ClientIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let modulus: Data
    public let exponent: Data
}

public enum IdentityStore {
    public static let defaultLabel = "TCLRemote Client"

    public static func loadOrCreate(label: String = defaultLabel) throws -> ClientIdentity {
        if let existing = try? load(label: label) { return existing }
        try create(label: label)
        return try load(label: label)
    }

    public static func delete(label: String = defaultLabel) {
        for cls in [kSecClassCertificate, kSecClassKey] {
            SecItemDelete(base(cls, label) as CFDictionary)
        }
    }

    private static func base(_ cls: CFString, _ label: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: cls, kSecAttrLabel as String: label]
        #if os(iOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    private static func load(label: String) throws -> ClientIdentity {
        // Identity queries ignore labels, so find our certificate first and
        // ask the Keychain for the identity (cert + matching key) built on it.
        var certQuery = base(kSecClassCertificate, label)
        certQuery[kSecReturnRef as String] = true
        var certRef: CFTypeRef?
        let certStatus = SecItemCopyMatching(certQuery as CFDictionary, &certRef)
        guard certStatus == errSecSuccess, let certRef else { throw TVError.identity("no certificate (\(certStatus))") }

        let ourCert = certRef as! SecCertificate
        let ourData = SecCertificateCopyData(ourCert) as Data

        // Try the direct lookup first, then fall back to listing identities
        // and picking the one whose certificate is ours.
        var identity: SecIdentity?
        var ref: CFTypeRef?
        let direct: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecValueRef as String: ourCert,
            kSecReturnRef as String: true,
        ]
        var status = SecItemCopyMatching(direct as CFDictionary, &ref)
        if status == errSecSuccess, let ref { identity = (ref as! SecIdentity) }

        if identity == nil {
            let listing: [String: Any] = [
                kSecClass as String: kSecClassIdentity,
                kSecMatchLimit as String: kSecMatchLimitAll,
                kSecReturnRef as String: true,
            ]
            var all: CFTypeRef?
            let s2 = SecItemCopyMatching(listing as CFDictionary, &all)
            if s2 == errSecSuccess, let list = all as? [SecIdentity] {
                for candidate in list {
                    var c: SecCertificate?
                    if SecIdentityCopyCertificate(candidate, &c) == errSecSuccess, let c,
                       (SecCertificateCopyData(c) as Data) == ourData {
                        identity = candidate
                        break
                    }
                }
            }
            if identity == nil { status = s2 == errSecSuccess ? errSecItemNotFound : s2 }
        }
        guard let identity else { throw TVError.identity("no identity (\(status))") }

        var keyRef: SecKey?
        guard SecIdentityCopyPrivateKey(identity, &keyRef) == errSecSuccess, let key = keyRef,
              let pub = SecKeyCopyPublicKey(key),
              let pkcs1 = SecKeyCopyExternalRepresentation(pub, nil) as Data?,
              let parts = DER.rsaComponents(pkcs1: pkcs1) else {
            throw TVError.identity("cannot read key")
        }
        return ClientIdentity(identity: identity, modulus: parts.modulus, exponent: parts.exponent)
    }

    private static func create(label: String) throws {
        delete(label: label)

        var privateAttrs: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrLabel as String: label,
            kSecAttrApplicationTag as String: Data(label.utf8),
        ]
        #if os(iOS)
        privateAttrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: privateAttrs,
        ]
        var error: Unmanaged<CFError>?
        guard let priv = SecKeyCreateRandomKey(attrs as CFDictionary, &error),
              let pub = SecKeyCopyPublicKey(priv),
              let pkcs1 = SecKeyCopyExternalRepresentation(pub, nil) as Data? else {
            throw TVError.identity("key generation failed: \(error?.takeRetainedValue().localizedDescription ?? "?")")
        }

        let certDER = try selfSignedCertificate(label: label, privateKey: priv, publicKeyPKCS1: pkcs1)
        guard let cert = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw TVError.identity("certificate encoding rejected")
        }
        var add = base(kSecClassCertificate, label)
        add[kSecValueRef as String] = cert
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw TVError.identity("keychain add failed (\(status))") }
    }

    private static func selfSignedCertificate(label: String, privateKey: SecKey, publicKeyPKCS1: Data) throws -> Data {
        let sha256WithRSA = DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]), DER.null())
        let rsaEncryption = DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]), DER.null())
        let name = DER.sequence(DER.set(DER.sequence(DER.oid([0x55, 0x04, 0x03]), DER.utf8(label))))
        let spki = DER.sequence(rsaEncryption, DER.bitString(publicKeyPKCS1))

        var serial = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        serial[serial.startIndex] &= 0x7F
        serial[serial.startIndex] |= 0x01

        let now = Date()
        let validity = DER.sequence(
            DER.utcTime(now.addingTimeInterval(-86_400)),
            DER.utcTime(now.addingTimeInterval(86_400 * 365 * 20))
        )
        let version = DER.tlv(0xA0, DER.tlv(0x02, Data([0x02])))
        let tbs = DER.sequence(version, DER.integer(serial), sha256WithRSA, name, validity, name, spki)

        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, tbs as CFData, &error) as Data? else {
            throw TVError.identity("signing failed: \(error?.takeRetainedValue().localizedDescription ?? "?")")
        }
        return DER.sequence(tbs, sha256WithRSA, DER.bitString(sig))
    }
}
