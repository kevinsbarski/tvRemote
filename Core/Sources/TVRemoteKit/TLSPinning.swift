import Foundation
import Network
import CryptoKit
import Security

/// TVs use self-signed certificates, so normal verification is replaced by
/// trust-on-first-use pinning: the first connection records the certificate's
/// SHA-256; later connections must present the same certificate.
enum TLSPinning {
    static func install(on options: sec_protocol_options_t, pinned: Data?, queue: DispatchQueue,
                        onCertificate: @escaping @Sendable (SecCertificate, Data) -> Bool,
                        onPinMismatch: @escaping @Sendable () -> Void) {
        sec_protocol_options_set_verify_block(options, { _, secTrust, complete in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
                complete(false)
                return
            }
            let fingerprint = Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
            if let pinned, pinned != fingerprint {
                onPinMismatch()
                complete(false)
                return
            }
            complete(onCertificate(leaf, fingerprint))
        }, queue)
    }
}
