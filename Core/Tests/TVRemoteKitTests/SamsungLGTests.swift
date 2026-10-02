import XCTest
@testable import TVRemoteKit

final class SamsungLGTests: XCTestCase {
    func testSamsungDeviceInfo() {
        let json = #"""
        {"device":{"FrameTVSupport":"false","PowerState":"standby","TokenAuthSupport":"true","id":"uuid:abc-123",
         "modelName":"QE55Q80T","name":"[TV] Samsung Q80","type":"Samsung SmartTV","wifiMac":"aa:bb:cc:dd:ee:ff"},
         "id":"uuid:abc-123","name":"[TV] Samsung Q80","type":"Samsung SmartTV","version":"2.0.25"}
        """#
        let info = SamsungAPI.parseDeviceInfo(Data(json.utf8))!
        XCTAssertEqual(info.stableID, "samsung:uuid:abc-123")
        XCTAssertEqual(info.name, "[TV] Samsung Q80")
        XCTAssertTrue(info.tokenAuth)
        XCTAssertFalse(info.isPoweredOn)
        XCTAssertNil(SamsungAPI.parseDeviceInfo(Data(#"{"device":{"type":"Other"}}"#.utf8)))
    }

    func testSamsungChannelURL() {
        let secure = SamsungAPI.channelURL(host: "10.0.0.9", secure: true, token: "123")!.absoluteString
        XCTAssertEqual(secure, "wss://10.0.0.9:8002/api/v2/channels/samsung.remote.control?name=VFYgUmVtb3Rl&token=123")
        let plain = SamsungAPI.channelURL(host: "10.0.0.9", secure: false, token: "123")!.absoluteString
        XCTAssertEqual(plain, "ws://10.0.0.9:8001/api/v2/channels/samsung.remote.control?name=VFYgUmVtb3Rl")
    }

    func testSamsungKeys() {
        XCTAssertEqual(SamsungAPI.keyName(.back), "KEY_RETURN")
        XCTAssertEqual(SamsungAPI.keyName(.center), "KEY_ENTER")
        XCTAssertEqual(SamsungAPI.keyName(.volumeUp), "KEY_VOLUP")
        XCTAssertEqual(SamsungAPI.keyName(.fastForward), "KEY_FF")
        XCTAssertEqual(SamsungAPI.keyName(.digit7), "KEY_7")
        let click = SamsungAPI.remoteKey("Click", "KEY_HOME")
        let params = click["params"] as! [String: String]
        XCTAssertEqual(click["method"] as? String, "ms.remote.control")
        XCTAssertEqual(params, ["Cmd": "Click", "DataOfCmd": "KEY_HOME", "Option": "false", "TypeOfRemote": "SendRemoteKey"])
    }

    func testLGButtonsAndPower() {
        XCTAssertEqual(LGAPI.button("HOME"), "type:button\nname:HOME\n\n")
        XCTAssertEqual(LGAPI.buttonName(.center), "ENTER")
        XCTAssertEqual(LGAPI.buttonName(.volumeMute), "MUTE")
        XCTAssertEqual(LGAPI.buttonName(.digit3), "3")
        XCTAssertTrue(LGAPI.isOn(powerState: "Active"))
        XCTAssertFalse(LGAPI.isOn(powerState: "Active Standby"))
        XCTAssertFalse(LGAPI.isOn(powerState: "Screen Off"))
        XCTAssertTrue(LGAPI.isOn(powerState: nil))
    }

    func testLGRegistration() {
        let fresh = LGAPI.registration(clientKey: nil)
        XCTAssertEqual(fresh["type"] as? String, "register")
        let payload = fresh["payload"] as! [String: Any]
        XCTAssertNil(payload["client-key"])
        XCTAssertEqual(payload["pairingType"] as? String, "PROMPT")
        XCTAssertEqual(((payload["manifest"] as! [String: Any])["permissions"] as! [String]).count, 37)
        let again = LGAPI.registration(clientKey: "k1")["payload"] as! [String: Any]
        XCTAssertEqual(again["client-key"] as? String, "k1")
    }

    func testPlatformPairingStyles() {
        XCTAssertEqual(TVPlatform.androidTV.pairing, .codeOnTV)
        XCTAssertEqual(TVPlatform.roku.pairing, .none)
        XCTAssertEqual(TVPlatform.samsung.pairing, .approveOnTV)
        XCTAssertEqual(TVPlatform.lg.pairing, .approveOnTV)
    }
}
