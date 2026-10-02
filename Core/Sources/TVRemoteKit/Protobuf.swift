import Foundation

/// Minimal protobuf wire-format reader/writer. The Android TV Remote v2
/// messages are small, so a hand-rolled codec avoids a heavy dependency.
public enum PBValue: Sendable {
    case varint(UInt64)
    case bytes(Data)
}

public struct PBField: Sendable {
    public let number: Int
    public let value: PBValue

    public var uint: UInt64? {
        if case .varint(let v) = value { return v }
        return nil
    }
    public var data: Data? {
        if case .bytes(let d) = value { return d }
        return nil
    }
    public var string: String? { data.flatMap { String(data: $0, encoding: .utf8) } }
}

public struct PBWriter {
    public private(set) var data = Data()
    public init() {}

    public static func varintBytes(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
        return out
    }

    public mutating func varint(_ field: Int, _ value: UInt64) {
        data.append(PBWriter.varintBytes(UInt64(field) << 3))
        data.append(PBWriter.varintBytes(value))
    }

    public mutating func bytes(_ field: Int, _ value: Data) {
        data.append(PBWriter.varintBytes(UInt64(field) << 3 | 2))
        data.append(PBWriter.varintBytes(UInt64(value.count)))
        data.append(value)
    }

    public mutating func string(_ field: Int, _ value: String) {
        bytes(field, Data(value.utf8))
    }

    public mutating func message(_ field: Int, _ build: (inout PBWriter) -> Void) {
        var inner = PBWriter()
        build(&inner)
        bytes(field, inner.data)
    }
}

public enum PB {
    public static func parse(_ data: Data) throws -> [PBField] {
        let b = [UInt8](data)
        var i = 0
        var out: [PBField] = []

        func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while i < b.count {
                let byte = b[i]
                i += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
                if shift > 63 { throw TVError.protocolViolation("varint too long") }
            }
            throw TVError.protocolViolation("truncated varint")
        }

        while i < b.count {
            let key = try readVarint()
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                out.append(PBField(number: number, value: .varint(try readVarint())))
            case 1:
                guard i + 8 <= b.count else { throw TVError.protocolViolation("truncated fixed64") }
                i += 8
            case 2:
                let len = Int(try readVarint())
                guard len >= 0, i + len <= b.count else { throw TVError.protocolViolation("truncated field") }
                out.append(PBField(number: number, value: .bytes(Data(b[i..<i + len]))))
                i += len
            case 5:
                guard i + 4 <= b.count else { throw TVError.protocolViolation("truncated fixed32") }
                i += 4
            default:
                throw TVError.protocolViolation("unsupported wire type \(key & 7)")
            }
        }
        return out
    }

    /// Wraps a message in the varint length prefix used on both TV ports.
    public static func frame(_ message: Data) -> Data {
        PBWriter.varintBytes(UInt64(message.count)) + message
    }

    /// Removes and returns one complete frame from `buffer`, if present.
    public static func takeFrame(_ buffer: inout Data) -> Data? {
        var length: UInt64 = 0
        var shift: UInt64 = 0
        var idx = buffer.startIndex
        while true {
            guard idx < buffer.endIndex else { return nil }
            let byte = buffer[idx]
            idx = buffer.index(after: idx)
            length |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
            if shift > 28 { return nil }
        }
        let total = buffer.distance(from: buffer.startIndex, to: idx) + Int(length)
        guard buffer.count >= total else { return nil }
        let payload = Data(buffer[idx..<buffer.index(buffer.startIndex, offsetBy: total)])
        buffer = Data(buffer.dropFirst(total))
        return payload
    }
}

extension Array where Element == PBField {
    public func first(_ number: Int) -> PBField? { first { $0.number == number } }
    public func all(_ number: Int) -> [PBField] { filter { $0.number == number } }
}
