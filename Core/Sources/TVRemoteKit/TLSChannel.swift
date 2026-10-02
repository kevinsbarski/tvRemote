import Foundation
import Network
import Security

public struct ServerKey: Sendable {
    public let modulus: Data
    public let exponent: Data
    public let certificateSHA256: Data
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}

/// A TLS connection to the TV using our client identity. The TV's certificate
/// is self-signed, so verification is replaced by pinning: on first contact we
/// record the certificate; afterwards it must match `pinnedSHA256`.
public final class TLSChannel: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tvremote.tls")
    private let serverKeyBox = Box<ServerKey?>(nil)
    private let pinRejected = Box(false)
    private var buffer = Data()

    public var serverKey: ServerKey? { serverKeyBox.get() }

    public init(host: String, port: UInt16, identity: ClientIdentity, pinnedSHA256: Data?) {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        if let id = sec_identity_create(identity.identity) {
            sec_protocol_options_set_local_identity(sec, id)
        }
        let keyBox = serverKeyBox
        let rejected = pinRejected
        TLSPinning.install(on: sec, pinned: pinnedSHA256, queue: queue, onCertificate: { leaf, fingerprint in
            guard let key = SecCertificateCopyKey(leaf),
                  let pkcs1 = SecKeyCopyExternalRepresentation(key, nil) as Data?,
                  let parts = DER.rsaComponents(pkcs1: pkcs1) else { return false }
            keyBox.set(ServerKey(modulus: parts.modulus, exponent: parts.exponent, certificateSHA256: fingerprint))
            return true
        }, onPinMismatch: { rejected.set(true) })

        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
    }

    public func start() async throws {
        let rejected = pinRejected
        try await withTimeout(10) { [connection, queue] in
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let done = Box(false)
                connection.stateUpdateHandler = { state in
                    func finish(_ r: Result<Void, Error>) {
                        guard !done.get() else { return }
                        done.set(true)
                        cont.resume(with: r)
                    }
                    switch state {
                    case .ready: finish(.success(()))
                    case .failed(let e), .waiting(let e):
                        finish(.failure(rejected.get() ? TVError.untrustedServer : e))
                    case .cancelled: finish(.failure(TVError.closed))
                    case .preparing: if ProcessInfo.processInfo.environment["TV_DEBUG"] != nil { print("tls: preparing") }
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    /// Queues a framed message. Ordering is preserved by NWConnection.
    public func send(message: Data) {
        connection.send(content: PB.frame(message), completion: .contentProcessed { _ in })
    }

    public func receiveFrame() async throws -> Data {
        while true {
            if let frame = PB.takeFrame(&buffer) { return frame }
            buffer.append(try await receiveChunk())
        }
    }

    private func receiveChunk() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error { cont.resume(throwing: error) }
                else if let data, !data.isEmpty { cont.resume(returning: data) }
                else if isComplete { cont.resume(throwing: TVError.closed) }
                else { cont.resume(returning: Data()) }
            }
        }
    }

    public func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}
