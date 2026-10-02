import XCTest
@testable import TVRemoteKit

final class DriverTests: XCTestCase {
    /// The values the TCL TV was verified with before the refactor.
    func testAndroidKeyCodesUnchanged() {
        let expected: [RemoteKey: Int] = [
            .home: 3, .back: 4, .digit0: 7, .digit9: 16, .up: 19, .down: 20, .left: 21, .right: 22, .center: 23,
            .volumeUp: 24, .volumeDown: 25, .power: 26, .enter: 66, .delete: 67, .menu: 82, .search: 84,
            .playPause: 85, .stop: 86, .next: 87, .previous: 88, .rewind: 89, .fastForward: 90,
            .volumeMute: 164, .info: 165, .channelUp: 166, .channelDown: 167, .tv: 170, .guide: 172,
            .settings: 176, .tvInput: 178, .sleep: 223, .wakeup: 224,
        ]
        for (key, code) in expected { XCTAssertEqual(AndroidTVDriver.keyCode(key), code, "\(key)") }
        for key in RemoteKey.allCases { XCTAssertNotNil(AndroidTVDriver.keyCode(key), "\(key) unmapped") }
    }

    func testRokuKeyNames() {
        XCTAssertEqual(RokuAPI.keyName(.home), "Home")
        XCTAssertEqual(RokuAPI.keyName(.center), "Select")
        XCTAssertEqual(RokuAPI.keyName(.playPause), "Play")
        XCTAssertEqual(RokuAPI.keyName(.rewind), "Rev")
        XCTAssertEqual(RokuAPI.keyName(.fastForward), "Fwd")
        XCTAssertEqual(RokuAPI.keyName(.volumeMute), "VolumeMute")
        XCTAssertEqual(RokuAPI.keyName(.wakeup), "PowerOn")
        XCTAssertEqual(RokuAPI.keyName(.delete), "Backspace")
        XCTAssertEqual(RokuAPI.keyName(.digit5), "Lit_5")
        XCTAssertNil(RokuAPI.keyName(.settings))
    }

    func testRokuDeviceInfoParsing() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" ?>
        <device-info>
          <udn>29380007-0800-1025-80a4-d83154332d7e</udn>
          <serial-number>X01234567890</serial-number>
          <model-name>TCL 55R635</model-name>
          <friendly-device-name>55&quot; TCL Roku TV</friendly-device-name>
          <user-device-name></user-device-name>
          <is-tv>true</is-tv>
          <power-mode>DisplayOff</power-mode>
        </device-info>
        """
        let parsed = RokuXML.parse(Data(xml.utf8))
        XCTAssertEqual(parsed.root, "device-info")
        let info = RokuDeviceInfo(fields: parsed.fields)
        XCTAssertEqual(info.serial, "X01234567890")
        XCTAssertEqual(info.name, #"55" TCL Roku TV"#)
        XCTAssertTrue(info.isTV)
        XCTAssertFalse(info.isPoweredOn)
        XCTAssertEqual(info.stableID, "roku:X01234567890")
    }

    func testRokuAppsAndActiveApp() {
        let apps = RokuXML.parse(Data("""
        <apps><app id="12" type="appl" version="4.1">Netflix</app><app id="837" type="appl" version="1.0">YouTube</app></apps>
        """.utf8)).apps
        XCTAssertEqual(apps, [InstalledApp(id: "12", name: "Netflix"), InstalledApp(id: "837", name: "YouTube")])

        let home = RokuXML.parse(Data("<active-app><app>Roku</app></active-app>".utf8))
        XCTAssertEqual(home.apps.first?.name, "Roku")
        let playing = RokuXML.parse(Data(#"<active-app><app id="12" type="appl" version="4.1">Netflix</app></active-app>"#.utf8))
        XCTAssertEqual(playing.apps.first, InstalledApp(id: "12", name: "Netflix"))
    }

    func testRokuTextEdits() {
        XCTAssertEqual(RokuAPI.textEdits(from: "", to: "Hi"), ["Lit_H", "Lit_i"])
        XCTAssertEqual(RokuAPI.textEdits(from: "Hi", to: "Ho"), ["Backspace", "Lit_o"])
        XCTAssertEqual(RokuAPI.textEdits(from: "abc", to: ""), ["Backspace", "Backspace", "Backspace"])
        XCTAssertEqual(RokuAPI.textEdits(from: "", to: "a b"), ["Lit_a", "Lit_%20", "Lit_b"])
        XCTAssertEqual(RokuAPI.textEdits(from: "", to: "€"), ["Lit_%E2%82%AC"])  // example from Roku's docs
    }

    func testLegacyPairedTVDecodesAsAndroid() throws {
        let legacy = #"{"name":"Smart TV Pro","host":"192.168.1.54","certificateSHA256":"AQI=","displayName":"Living Room"}"#
        let tv = try JSONDecoder().decode(PairedTV.self, from: Data(legacy.utf8))
        XCTAssertEqual(tv.platform, .androidTV)
        XCTAssertEqual(tv.certificateSHA256, Data([1, 2]))
        XCTAssertEqual(tv.title, "Living Room")
        let roundTrip = try JSONDecoder().decode(PairedTV.self, from: JSONEncoder().encode(
            PairedTV(name: "roku:X1", host: "10.0.0.5", platform: .roku, certificateSHA256: nil)))
        XCTAssertEqual(roundTrip.platform, .roku)
        XCTAssertNil(roundTrip.certificateSHA256)
    }

    func testSubnetHelpers() {
        XCTAssertTrue(LANScanner.isPrivate(0xC0A8_0180))   // 192.168.1.128
        XCTAssertFalse(LANScanner.isPrivate(0x0808_0808))  // 8.8.8.8
        XCTAssertEqual(LANScanner.dotted(0xC0A8_0136), "192.168.1.54")
    }
}
