import Foundation
import Network

/// A text WebSocket over Network.framework (ws:// or wss:// with certificate pinning).
public final class WebSocketChannel: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tvremote.websocket")
    private let fingerprintBox = Box<Data?>(nil)
    private let pinRejected = Box(false)

    /// SHA-256 of the server certificate (wss only), available after `start()`.
    public var serverCertificateSHA256: Data? { fingerprintBox.get() }

    public init(url: URL, pinnedSHA256: Data? = nil) {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 4 * 1024 * 1024

        let params: NWParameters
        if url.scheme == "wss" {
            let tls = NWProtocolTLS.Options()
            let box = fingerprintBox
            let rejected = pinRejected
            TLSPinning.install(on: tls.securityProtocolOptions, pinned: pinnedSHA256, queue: queue,
                               onCertificate: { _, fingerprint in box.set(fingerprint); return true },
                               onPinMismatch: { rejected.set(true) })
            params = NWParameters(tls: tls)
        } else {
            params = NWParameters.tcp
        }
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        connection = NWConnection(to: .url(url), using: params)
    }

    public func start(timeout: Double = 8) async throws {
        let rejected = pinRejected
        try await withTimeout(timeout) { [connection, queue] in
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
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    public func send(_ text: String) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    public func send(json: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let text = String(data: data, encoding: .utf8) else { return }
        send(text)
    }

    /// Next text (or binary) message; throws when the socket closes.
    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receiveMessage { data, context, _, error in
                if let error { cont.resume(throwing: error); return }
                if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
                   meta.opcode == .close {
                    cont.resume(throwing: TVError.closed)
                    return
                }
                guard let data else { cont.resume(throwing: TVError.closed); return }
                cont.resume(returning: data)
            }
        }
    }

    public func receiveJSON() async throws -> [String: Any] {
        while true {
            let data = try await receive()
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return obj }
        }
    }

    public func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}
