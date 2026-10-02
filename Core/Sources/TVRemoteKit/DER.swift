import Foundation

/// Just enough ASN.1 DER to build a self-signed X.509 certificate and to
/// read RSA public key components. iOS has no public API for either.
enum DER {
    static func length(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + length(content.count) + content
    }

    static func sequence(_ parts: Data...) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: Data...) -> Data { tlv(0x31, parts.reduce(Data(), +)) }
    static func null() -> Data { Data([0x05, 0x00]) }
    static func oid(_ bytes: [UInt8]) -> Data { tlv(0x06, Data(bytes)) }
    static func utf8(_ s: String) -> Data { tlv(0x0C, Data(s.utf8)) }
    static func bitString(_ content: Data) -> Data { tlv(0x03, Data([0x00]) + content) }

    /// Unsigned big-endian integer; adds a leading zero when the top bit is set.
    static func integer(_ value: Data) -> Data {
        var v = Data(value.drop(while: { $0 == 0 }))
        if v.isEmpty { v = Data([0]) }
        if v[v.startIndex] & 0x80 != 0 { v = Data([0]) + v }
        return tlv(0x02, v)
    }

    static func utcTime(_ date: Date) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Data(f.string(from: date).utf8))
    }

    // MARK: Reading

    /// Parses one TLV at `index`, returning tag and content.
    static func read(_ b: [UInt8], _ index: inout Int) -> (tag: UInt8, content: [UInt8])? {
        guard index + 2 <= b.count else { return nil }
        let tag = b[index]
        var len = Int(b[index + 1])
        var i = index + 2
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n > 0, n <= 4, i + n <= b.count else { return nil }
            len = 0
            for _ in 0..<n { len = len << 8 | Int(b[i]); i += 1 }
        }
        guard i + len <= b.count else { return nil }
        index = i + len
        return (tag, Array(b[i..<i + len]))
    }

    /// Splits a PKCS#1 RSAPublicKey into (modulus, exponent) with leading zeros removed.
    static func rsaComponents(pkcs1: Data) -> (modulus: Data, exponent: Data)? {
        let b = [UInt8](pkcs1)
        var i = 0
        guard let seq = read(b, &i), seq.tag == 0x30 else { return nil }
        var j = 0
        guard let n = read(seq.content, &j), n.tag == 0x02,
              let e = read(seq.content, &j), e.tag == 0x02 else { return nil }
        return (Data(n.content.drop(while: { $0 == 0 })), Data(e.content.drop(while: { $0 == 0 })))
    }
}
