import Foundation
import CryptoKit

/// Android TV "polo" pairing on port 6467.
/// Flow: pairing request -> options -> configuration -> (TV shows code) -> secret.
public final class PairingClient: @unchecked Sendable {
    public static let port: UInt16 = 6467
    private let channel: TLSChannel
    private let identity: ClientIdentity

    public init(host: String, identity: ClientIdentity) {
        self.identity = identity
        channel = TLSChannel(host: host, port: Self.port, identity: identity, pinnedSHA256: nil)
    }

    private func outer(_ build: (inout PBWriter) -> Void) -> Data {
        var w = PBWriter()
        w.varint(1, 2)     // protocol_version
        w.varint(2, 200)   // status OK
        build(&w)
        return w.data
    }

    private func encoding(_ w: inout PBWriter, field: Int) {
        w.message(field) { e in
            e.varint(1, 3)   // ENCODING_TYPE_HEXADECIMAL
            e.varint(2, 6)   // symbol_length
        }
    }

    private func expect(_ field: Int) async throws {
        let frame = try await withTimeout(15) { [channel] in try await channel.receiveFrame() }
        let fields = try PB.parse(frame)
        let status = Int(fields.first(2)?.uint ?? 0)
        guard status == 200 else { throw TVError.pairingRejected(status: status) }
        guard fields.first(field) != nil else {
            throw TVError.protocolViolation("expected pairing field \(field)")
        }
    }

    /// Connects and drives the handshake until the TV shows its code.
    public func begin(clientName: String) async throws {
        try await channel.start()

        channel.send(message: outer { w in
            w.message(10) { r in
                r.string(1, "atvremote")
                r.string(2, clientName)
            }
        })
        try await expect(11)

        channel.send(message: outer { w in
            w.message(20) { o in
                encoding(&o, field: 1)  // input_encodings
                o.varint(3, 1)          // preferred_role = INPUT
            }
        })
        try await expect(20)

        channel.send(message: outer { w in
            w.message(30) { c in
                encoding(&c, field: 1)
                c.varint(2, 1)          // client_role = INPUT
            }
        })
        try await expect(31)
    }

    /// Checks the TV code and returns the TV certificate fingerprint to pin.
    public func finish(code rawCode: String) async throws -> Data {
        let code = rawCode.trimmingCharacters(in: .whitespaces).uppercased()
        guard code.count == 6, code.allSatisfy(\.isHexDigit) else { throw TVError.badCode }
        guard let server = channel.serverKey else { throw TVError.protocolViolation("no server certificate") }

        let secret = Self.secret(client: identity, server: server, code: code)
        // The first code byte is a checksum of the hash; catch typos locally.
        guard secret[0] == UInt8(code.prefix(2), radix: 16) else { throw TVError.badCode }

        channel.send(message: outer { w in w.message(40) { $0.bytes(1, secret) } })
        try await expect(41)
        channel.close()
        return server.certificateSHA256
    }

    public func cancel() { channel.close() }

    static func secret(client: ClientIdentity, server: ServerKey, code: String) -> Data {
        var hash = SHA256()
        hash.update(data: client.modulus)
        hash.update(data: client.exponent)
        hash.update(data: server.modulus)
        hash.update(data: server.exponent)
        hash.update(data: hexBytes(String(code.dropFirst(2))))
        return Data(hash.finalize())
    }

    static func hexBytes(_ s: String) -> Data {
        var out = Data()
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            out.append(UInt8(s[idx..<next], radix: 16) ?? 0)
            idx = next
        }
        return out
    }
}
