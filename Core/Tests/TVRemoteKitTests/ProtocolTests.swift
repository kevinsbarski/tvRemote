import XCTest
@testable import TVRemoteKit

final class ProtocolTests: XCTestCase {
    func testVarintFraming() throws {
        var w = PBWriter(); w.varint(1, 300); w.string(2, "hi")
        var buf = PB.frame(w.data) + PB.frame(Data([1, 2]))
        let first = PB.takeFrame(&buf)!
        let f = try PB.parse(first)
        XCTAssertEqual(f.first(1)?.uint, 300)
        XCTAssertEqual(f.first(2)?.string, "hi")
        XCTAssertEqual(PB.takeFrame(&buf), Data([1, 2]))
        XCTAssertNil(PB.takeFrame(&buf))
    }

    /// Byte sequences documented for the protocol (key inject / ping).
    func testKnownWireBytes() {
        var w = PBWriter()
        w.message(10) { $0.varint(1, 24); $0.varint(2, 3) }
        XCTAssertEqual([UInt8](w.data), [82, 4, 8, 24, 16, 3])
        var p = PBWriter(); p.message(9) { $0.varint(1, 25) }
        XCTAssertEqual([UInt8](p.data), [74, 2, 8, 25])
        var c = PBWriter(); c.message(2) { $0.varint(1, 622) }
        XCTAssertEqual([UInt8](c.data), [18, 3, 8, 238, 4])
    }

    func testPartialFrameWaits() {
        var buf = Data([5, 1, 2])
        XCTAssertNil(PB.takeFrame(&buf))
        buf.append(contentsOf: [3, 4, 5])
        XCTAssertEqual(PB.takeFrame(&buf), Data([1, 2, 3, 4, 5]))
    }

    func testRSAComponents() throws {
        // SEQ{ INT 0x00C1.., INT 65537 }
        let n = DER.integer(Data([0xC1, 0x02, 0x03]))
        let e = DER.integer(Data([0x01, 0x00, 0x01]))
        let parts = DER.rsaComponents(pkcs1: DER.sequence(n, e))!
        XCTAssertEqual(parts.modulus, Data([0xC1, 0x02, 0x03]))
        XCTAssertEqual(parts.exponent, Data([0x01, 0x00, 0x01]))
    }

    func testHexBytes() {
        XCTAssertEqual(PairingClient.hexBytes("F32C"), Data([0xF3, 0x2C]))
    }
}
