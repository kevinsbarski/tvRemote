# Multi-protocol TV support: research and design

Status: Android TV (verified on a TCL Google TV), Roku, Samsung and LG are implemented. Roku, Samsung and LG are tested only against
the fake TVs in `Core/Tools/` (built from Roku's docs and the samsungtvws / aiowebostv clients), not real hardware.
Everything else below comes from public documentation and open-source clients, not from tests on real hardware.

## 1. Protocols

| Platform | Discovery | Port / transport | Auth / pairing | Control model | Effort | Confidence |
|---|---|---|---|---|---|---|
| Android TV / Google TV (done). Also covers most Sony (2015+), Philips Android, Hisense Google TV, TCL Google TV, Sharp, Xiaomi, Nvidia Shield | mDNS `_androidtvremote2._tcp` | 6467 pair, 6466 remote, mutual TLS + protobuf | 6-char code on TV, SHA-256 secret, client cert pinned by TV | Android keycodes, app deep links, IME text, volume/app/power events | done | verified |
| Roku (incl. TCL/Hisense/Sharp Roku TVs) | SSDP `roku:ecp`; on iOS without SSDP use the port probe (8060 + `GET /query/device-info`) | 8060, plain HTTP | none | `POST /keypress/<Key>`, `/launch/<id>`, `GET /query/device-info`, `/query/apps` | very low | official docs |
| Samsung Tizen | SSDP `urn:samsung.com:...`; Bonjour `_airplay._tcp` with TXT manufacturer Samsung (AirPlay-capable models); probe `GET http://ip:8001/api/v2/` (JSON with `TokenAuthSupport`, `PowerState`) | WebSocket 8001 (ws) / 8002 (wss, self-signed) at `/api/v2/channels/samsung.remote.control` | on-screen "Allow" prompt, TV returns a token to store | JSON `ms.remote.control` key events (`KEY_HOME`...), app launch by app id | low-medium | reverse engineered, many clients |
| LG webOS | SSDP `urn:lge-com:service:webos-second-screen:1` | SSAP WebSocket 3001 (wss) / 3000 (ws, old) | prompt on TV, returns `client-key` | JSON requests: key events via a pointer input socket, app launch, volume, input switch. Power-on is Wake-on-LAN (needs the multicast entitlement on iOS, see risks) | low-medium | reverse engineered, many clients |
| Fire TV | mDNS `_amzn-wplay._tcp` (one source); subnet scan in another client | "Lightning" REST over HTTPS 8080 (self-signed); wake via `POST http://ip:8009/apps/FireTVRemote` | `POST /v1/FireTV/pin/display` then `/pin/verify`; requests carry `X-Api-Key` and `X-Client-Token` headers | `POST /v1/FireTV?action=dpad_up/select/back/home...`, keyDown/keyUp for hold | medium | reverse engineered, one detailed client. The `X-Api-Key` is likely a fixed value from Amazon's own app (see risks). ADB on 5555 is the other, developer-mode-only route |
| Vizio SmartCast | mDNS `_viziocast._tcp` | HTTPS 7345 (9000 on old firmware), self-signed | PIN shown on TV, returns auth token | REST `PUT /key_command/` | low | reverse engineered |
| Sony Bravia REST (optional extra) | SSDP `urn:schemas-sony-com:service:ScalarWebAPI:1` | HTTP `/sony/...` JSON-RPC and IRCC | pre-shared key set on the TV by the user | IRCC codes, app control | low, setup is the friction | Sony pro docs. Not needed for basic control: Android/Google TV Bravias already work with the existing driver |
| Philips (non-Android, Saphi etc.) | mDNS `_philipstv_rpc._tcp` / `_philipstv_s_rpc._tcp` | JointSpace: non-Android TVs on 1925 (HTTP), Android TVs on 1926 (HTTPS) | Android models: pairing + PIN, HMAC signature, then digest auth; older models: none | JointSpace REST, API v5/v6 | medium | reverse engineered. Android Philips TVs are already covered by the existing driver |
| Hisense VIDAA | mDNS `_hisense._tcp` | MQTT over TLS 36669 | varies by firmware: static credentials (pre-2022), RemoteNOW dynamic auth (2018-2023), 4-digit PIN (2024+). Modern models require mutual TLS with a client certificate taken from the official VIDAA app | JSON key names like `KEY_HOME` | medium-high | reverse engineered; the extracted-certificate requirement is a blocker (see risks) |
| Apple TV | mDNS `_companion-link._tcp`, `_airplay._tcp`, `_mediaremotetv._tcp` | Companion Link (HID/power/volume), AirPlay 2 | on-screen PIN, HAP-style pairing | complex crypto | high | pyatv docs |
| Chromecast (non-TV) | mDNS `_googlecast._tcp` | CASTv2 | none | media control only, not a full remote | n/a | out of scope |

Cheap generic fallback: DIAL and UPnP/DLNA can launch some apps and play media on many TVs, but they are not a remote.

## 2. Identifying a TV

Goal: after discovery, know the platform without the user choosing it.

1. **Bonjour (works on iOS, no special entitlement).** Browse several service types in parallel:
   `_androidtvremote2._tcp`, `_amzn-wplay._tcp`, `_hisense._tcp`, `_viziocast._tcp`, `_philipstv_rpc._tcp`,
   `_philipstv_s_rpc._tcp`, `_companion-link._tcp`, `_airplay._tcp`.
   The service type is the platform signal. `_airplay._tcp` TXT `manufacturer`/`model` helps identify Samsung, LG, Roku and Apple TV
   when they support AirPlay. Every type must also be listed in `NSBonjourServices` in Info.plist.
   A TV can advertise several types (a Google TV advertises `_androidtvremote2._tcp` and `_googlecast._tcp`); prefer the richest control protocol.
2. **Port-probe fallback.** Many TVs (Roku, Samsung, LG, Sony) do not advertise a Bonjour service we can use.
   Sweep the phone's /24 with short TCP connects and fingerprint:
   `8060` Roku (confirm with `GET /query/device-info`), `8001/8002` Samsung (`GET /api/v2/` returns JSON),
   `3000/3001` LG, `7345/9000` Vizio, `36669` VIDAA, `1926/1925` Philips, `80 /sony/system` Sony, `6466` Android.
   A /24 sweep of ~10 ports is cheap and needs only the Local Network permission.
3. **SSDP (M-SEARCH).** Gives the richest answer (manufacturer, model) but needs the iOS multicast entitlement (see risks), so it is optional, used only if Apple grants it.
4. **Manual add** always works: user enters an IP, we fingerprint with step 2 against that host.
5. Show the detected brand with a confidence note, and let the user override ("This is a Samsung").

## 3. App design

Keep the protocol code independent of the UI, as it is now. Add one abstraction:

```swift
enum TVPlatform: String, Codable { case androidTV, roku, samsung, lg, vizio, sony, philips, vidaa }

enum PairingStyle {
    case none                         // Roku
    case approveOnTV                  // Samsung, LG
    case codeOnTV(length: Int, hex: Bool)  // Android TV 6, Vizio / VIDAA / Philips PIN
    case preSharedKey                 // Sony
}

enum Capability { case keys, appLaunch, textInput, volumeState, powerState, wakeOnLAN }

protocol TVDriver: AnyObject {
    static var platform: TVPlatform { get }
    static var pairingStyle: PairingStyle { get }
    var capabilities: Set<Capability> { get }
    var events: AsyncStream<TVEvent> { get }        // connected, power, volume, current app, disconnected
    func pair(step: PairingInput) async throws -> Credentials?   // nil when no pairing needed
    func connect(using: Credentials?) async throws
    func send(_ key: Key) throws                    // neutral key, driver maps it
    func launch(_ target: LaunchTarget) throws
    func sendText(_ text: String) throws            // optional capability
    func disconnect()
}
```

Changes needed in the current code:
- **Neutral `Key` enum** (home, back, dpad, ok, volume, mute, playPause, ff, rew, channel, power, wake, digits). Each driver owns its mapping, e.g. Android keycode 3, Roku `Home`, Samsung `KEY_HOME`. Today `RemoteKey` is Android keycodes.
- **`PairedTV`** gains `platform` and an opaque `credentials` blob (token, client-key, cert pin) kept in the Keychain.
- **`LaunchTarget` per platform.** Today an app is one deep link. It becomes `[TVPlatform: String]`, e.g. YouTube is `https://www.youtube.com` on Android TV, channel id `837` on Roku, an app id on Samsung/LG. Editable per TV as now.
- **Pairing UI is driven by `PairingStyle`**: reuse the code-entry screen for `codeOnTV`, show "Approve on your TV" for `approveOnTV`, nothing for `none`.
- **Capabilities hide unsupported UI** (no keyboard tab if no `textInput`, no Wake if no `wakeOnLAN`, no volume bar without `volumeState`).
- **Discovery** returns `(platform, host, name)` from the pipeline in section 2.
- **One active driver at a time.** Close the old session before switching TVs, and retry connections with backoff (see risks).

## 4. Suggested order

1. Refactor to `TVDriver` with the Android TV driver as the first implementation (no behavior change).
2. **Roku**: easiest, no auth, official docs, validates the abstraction.
3. **Samsung** and **LG**: the biggest remaining market share, both approve-on-TV. Power-on blocked by the multicast entitlement at first.
4. **Vizio**, then non-Android **Philips**. (Sony and Android Philips already work through the Android TV driver.)
5. **Fire TV** and **Hisense VIDAA** only after confirming a method that does not depend on keys extracted from the vendors' apps.
6. **Apple TV** last: heavy crypto and a smaller remote-app need (the iPhone already has a built-in Apple TV remote).

## 5. Risks and unknowns

- **Multicast on iOS (confirmed by Apple DTS on the developer forums).** Since iOS 14, sending or receiving multicast *or broadcast* UDP needs the `com.apple.developer.networking.multicast` entitlement, granted by Apple on request. That covers SSDP and Wake-on-LAN magic packets. Bonjour via `NWBrowser` does not need it. Managed entitlements generally are not available to a free Personal Team, so assume no SSDP and no Wake-on-LAN until a paid account requests and gets it. Consequence: power-on for Samsung and LG (both rely on WoL) will not work at first. Android TV wake works because it is a normal TCP connection to a TV in networked standby. Fire TV wake is a plain HTTP request, so it should be unaffected.
- **Vendor secrets.** Modern Hisense VIDAA needs a client certificate extracted from Hisense's app, and the Fire TV REST API likely uses Amazon's app key. Shipping those in our app is legally and practically risky (they can be revoked at any time). Treat both as "only if a clean method exists".
- **Unofficial protocols change.** Samsung, LG and Vizio have changed ports and auth across firmware versions. Expect per-model fixes.
- **Self-signed TLS everywhere**: reuse the pinning approach we already use.
- **Connection refusals.** On the TCL, new connections were sometimes refused for a few seconds, both while the phone app held a session and with no other client. Keep the retry-with-backoff in every driver; do not assume a hard one-session limit.
- **No hardware to test.** I only have your TCL. Each new driver needs a real TV (or a friend's) to verify; the open-source clients are the reference, not proof.
- **Mixed information in public sources**: for example, one article lists the Android TV mDNS type as `_androidtvremote._tcp`, but on your network it is `_androidtvremote2._tcp`. Treat every external detail as a lead to verify.

## Sources
Roku ECP: https://developer.roku.com/dev/docs/external-control-api ; Samsung: https://github.com/iobroker-community-adapters/ioBroker.samsung_tizen ;
LG: https://github.com/hobbyquaker/lgtv2 ; Vizio: https://github.com/exiva/Vizio_SmartCast_API ; Sony: https://pro-bravia.sony.net/remote-display-control/rest-api/guide/ ;
Philips: https://github.com/eslavnov/pylips/blob/master/docs/Home.md ; VIDAA: https://pypi.org/project/vidaa-control/ ;
Apple TV: https://github.com/postlund/pyatv/blob/master/docs/documentation/protocols.md ;
Home Assistant discovery tables: https://github.com/home-assistant/core/blob/dev/homeassistant/generated/zeroconf.py and ssdp.py ;
Multi-platform iOS write-up (contains errors, e.g. Android TV ports swapped): https://dev.to/hisuperdev/i-built-one-ios-app-that-controls-four-different-hisense-smart-tv-platforms-heres-how-each-10m7 ;
Fire TV Lightning protocol client: https://github.com/hms-homelab/hms-firetv ; Samsung device info: https://github.com/xchwarze/samsung-tv-ws-api ;
Apple multicast entitlement: https://developer.apple.com/forums/thread/655920 ; VIDAA auth generations: https://github.com/stevene1919/hisense_vidaa/issues/11
