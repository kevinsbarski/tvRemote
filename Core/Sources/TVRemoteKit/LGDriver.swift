import Foundation

/// LG webOS: JSON "SSAP" requests over a WebSocket (wss:3001, ws:3000 on pre-2018 firmware),
/// plus a second "pointer input" socket for button presses.
/// Reference: https://github.com/home-assistant-libs/aiowebostv
public enum LGAPI {
    public static let securePort = 3001
    static let plainPort = 3000

    /// The registration manifest used by aiowebostv; the TV shows a prompt the first time.
    static func registration(clientKey: String?) -> [String: Any] {
        var payload: [String: Any] = [
            "forcePairing": false,
            "pairingType": "PROMPT",
            "manifest": [
                "appVersion": "1.1",
                "manifestVersion": 1,
                "permissions": [
                    "APP_TO_APP", "CLOSE", "CONTROL_AUDIO", "CONTROL_DISPLAY", "CONTROL_INPUT_JOYSTICK",
                    "CONTROL_INPUT_MEDIA_PLAYBACK", "CONTROL_INPUT_MEDIA_RECORDING", "CONTROL_INPUT_TEXT",
                    "CONTROL_INPUT_TV", "CONTROL_MOUSE_AND_KEYBOARD", "CONTROL_POWER", "CONTROL_TV_SCREEN",
                    "LAUNCH", "LAUNCH_WEBAPP", "READ_APP_STATUS", "READ_COUNTRY_INFO", "READ_CURRENT_CHANNEL",
                    "READ_INPUT_DEVICE_LIST", "READ_INSTALLED_APPS", "READ_LGE_SDX", "READ_LGE_TV_INPUT_EVENTS",
                    "READ_NETWORK_STATE", "READ_NOTIFICATIONS", "READ_POWER_STATE", "READ_RUNNING_APPS",
                    "READ_SETTINGS", "READ_TV_CHANNEL_LIST", "READ_TV_CURRENT_TIME", "READ_UPDATE_INFO",
                    "SEARCH", "TEST_OPEN", "TEST_PROTECTED", "TEST_SECURE", "UPDATE_FROM_REMOTE_APP",
                    "WRITE_NOTIFICATION_ALERT", "WRITE_NOTIFICATION_TOAST", "WRITE_SETTINGS",
                ],
            ],
        ]
        if let clientKey { payload["client-key"] = clientKey }
        return ["type": "register", "id": "register_0", "payload": payload]
    }

    /// Button names for the pointer input socket. Some keys are SSAP requests instead (see driver).
    static func buttonName(_ key: RemoteKey) -> String? {
        if let d = key.digitValue { return "\(d)" }
        switch key {
        case .home: return "HOME"
        case .back: return "BACK"
        case .up: return "UP"
        case .down: return "DOWN"
        case .left: return "LEFT"
        case .right: return "RIGHT"
        case .center, .enter: return "ENTER"
        case .volumeUp: return "VOLUMEUP"
        case .volumeDown: return "VOLUMEDOWN"
        case .volumeMute: return "MUTE"
        case .rewind: return "REWIND"
        case .fastForward: return "FASTFORWARD"
        case .stop: return "STOP"
        case .channelUp: return "CHANNELUP"
        case .channelDown: return "CHANNELDOWN"
        case .menu, .settings: return "MENU"
        case .info: return "INFO"
        case .guide: return "GUIDE"
        case .tvInput: return "INPUT_HUB"
        case .tv: return "DASH"
        default: return nil
        }
    }

    static func button(_ name: String) -> String { "type:button\nname:\(name)\n\n" }

    /// webOS power states that mean the TV is effectively off.
    static func isOn(powerState state: String?) -> Bool {
        guard let state else { return true }
        return !["Power Off", "Suspend", "Active Standby", "Screen Off"].contains(state)
    }

    /// Identifies an LG TV without pairing: the "hello" reply and pre-registration system info.
    public static func probe(host: String, port: Int = securePort, timeout: Double = 1.5) async -> DiscoveredTV? {
        guard let url = URL(string: "wss://\(host):\(port)") else { return nil }
        let ws = WebSocketChannel(url: url)
        defer { ws.close() }
        do {
            try await ws.start(timeout: timeout)
            ws.send(json: ["id": "hello", "type": "hello", "payload": [String: Any]()])
            let hello = try await withTimeout(timeout) { try await ws.receiveJSON() }
            guard hello["type"] as? String == "hello" else { return nil }
            let payload = hello["payload"] as? [String: Any] ?? [:]
            ws.send(json: ["id": "sysinfo", "type": "request", "uri": "ssap://system/getSystemInfo", "payload": [String: Any]()])
            let sys = try? await withTimeout(timeout) { try await ws.receiveJSON() }
            let model = (sys?["payload"] as? [String: Any])?["modelName"] as? String
            let uuid = payload["deviceUUID"] as? String
            let fingerprint = ws.serverCertificateSHA256.map { $0.prefix(8).map { String(format: "%02x", $0) }.joined() }
            guard let key = uuid ?? fingerprint else { return nil }
            return DiscoveredTV(name: model.map { "LG \($0)" } ?? "LG TV", host: host, platform: .lg, id: "lg:\(key)")
        } catch {
            return nil
        }
    }
}

public final class LGDriver: TVDriver, @unchecked Sendable {
    public let platform = TVPlatform.lg
    public let capabilities: Set<TVCapability> = [.keys, .appLaunch, .textInput, .volumeLevel, .powerState, .currentApp, .installedApps]
    public let events: AsyncStream<RemoteEvent>
    public private(set) var pairingResult: PairingResult?

    private let continuation: AsyncStream<RemoteEvent>.Continuation
    private let host: String
    private let clientKey: String?
    private let pinned: Data?
    private let port: Int
    private let lock = NSLock()
    private var main: WebSocketChannel?
    private var input: WebSocketChannel?
    private var tasks: [Task<Void, Never>] = []
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var counter = 0
    private var powerOn: Bool?
    private var playing = false
    private var lastText = ""

    /// `port` exists for testing against a fake TV; real TVs use 3001.
    public init(host: String, clientKey: String?, pinnedSHA256: Data?, port: Int = LGAPI.securePort) {
        self.host = host
        self.clientKey = clientKey
        self.pinned = pinnedSHA256
        self.port = port
        (events, continuation) = AsyncStream.makeStream()
    }

    private func openMain() async throws -> WebSocketChannel {
        do {
            let ws = WebSocketChannel(url: URL(string: "wss://\(host):\(port)")!, pinnedSHA256: pinned)
            try await ws.start()
            return ws
        } catch TVError.untrustedServer {
            throw TVError.untrustedServer
        } catch where port == LGAPI.securePort {
            // Firmware before 2018 only offers plain ws on 3000.
            let ws = WebSocketChannel(url: URL(string: "ws://\(host):\(LGAPI.plainPort)")!)
            try await ws.start()
            return ws
        }
    }

    public func connect() async throws {
        let ws = try await openMain()
        main = ws

        ws.send(json: ["id": "hello", "type": "hello", "payload": [String: Any]()])
        _ = try await withTimeout(10) { try await ws.receiveJSON() }
        // Newer webOS wants system info requested before registration.
        ws.send(json: ["id": "sysinfo", "type": "request", "uri": "ssap://system/getSystemInfo", "payload": [String: Any]()])
        _ = try? await withTimeout(5) { try await ws.receiveJSON() }

        ws.send(json: LGAPI.registration(clientKey: clientKey))
        let key: String
        do {
            key = try await withTimeout(60) {
                while true {
                    let msg = try await ws.receiveJSON()
                    switch msg["type"] as? String {
                    case "registered":
                        if let k = (msg["payload"] as? [String: Any])?["client-key"] as? String { return k }
                        throw TVError.protocolViolation("registered without a key")
                    case "error":
                        throw TVError.approvalDenied
                    default:
                        continue  // "response" with pairingType PROMPT: the TV is showing the prompt
                    }
                }
            }
        } catch TVError.timeout {
            ws.close()
            throw TVError.approvalTimedOut
        }
        if key != clientKey || (ws.serverCertificateSHA256 != nil && ws.serverCertificateSHA256 != pinned) {
            pairingResult = PairingResult(token: key, certificateSHA256: ws.serverCertificateSHA256)
        }

        tasks.append(Task { [weak self] in await self?.readLoop(ws) })

        let socket = try await request("com.webos.service.networkinput/getPointerInputSocket")
        guard let path = socket["socketPath"] as? String, let url = URL(string: path) else {
            throw TVError.protocolViolation("no input socket")
        }
        let pointer = WebSocketChannel(url: url, pinnedSHA256: ws.serverCertificateSHA256)
        try await pointer.start()
        input = pointer
        tasks.append(Task { while (try? await pointer.receive()) != nil {} })

        subscribe("sub_power", "com.webos.service.tvpower/power/getPowerState")
        subscribe("sub_volume", "audio/getVolume")
        subscribe("sub_app", "com.webos.applicationManager/getForegroundAppInfo")
        continuation.yield(.connected)
    }

    public func disconnect() {
        tasks.forEach { $0.cancel() }
        main?.close()
        input?.close()
        failPending(TVError.closed)
        continuation.finish()
    }

    // MARK: Messages

    private func nextID() -> String {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        return "req_\(counter)"
    }

    private func command(_ uri: String, _ payload: [String: Any] = [:], id: String? = nil, type: String = "request") {
        main?.send(json: ["id": id ?? nextID(), "type": type, "uri": "ssap://\(uri)", "payload": payload])
    }

    private func request(_ uri: String, _ payload: [String: Any] = [:]) async throws -> [String: Any] {
        let id = nextID()
        return try await withTimeout(10) { [self] in
            try await withCheckedThrowingContinuation { cont in
                lock.lock(); pending[id] = cont; lock.unlock()
                command(uri, payload, id: id)
            }
        }
    }

    private func subscribe(_ id: String, _ uri: String) { command(uri, id: id, type: "subscribe") }

    private func takePending(_ id: String) -> CheckedContinuation<[String: Any], Error>? {
        lock.lock(); defer { lock.unlock() }
        return pending.removeValue(forKey: id)
    }

    private func failPending(_ error: Error) {
        lock.lock()
        let waiting = pending
        pending = [:]
        lock.unlock()
        waiting.values.forEach { $0.resume(throwing: error) }
    }

    private func readLoop(_ ws: WebSocketChannel) async {
        do {
            while !Task.isCancelled {
                let msg = try await ws.receiveJSON()
                let id = "\(msg["id"] ?? "")"
                let payload = msg["payload"] as? [String: Any] ?? [:]
                if let waiter = takePending(id) {
                    if msg["type"] as? String == "error" { waiter.resume(throwing: TVError.protocolViolation("\(msg["error"] ?? "error")")) }
                    else { waiter.resume(returning: payload) }
                    continue
                }
                handleSubscription(id, payload)
            }
        } catch {
            guard !Task.isCancelled else { return }
            failPending(error)
            continuation.yield(.disconnected(error.localizedDescription))
            continuation.finish()
        }
    }

    private func handleSubscription(_ id: String, _ payload: [String: Any]) {
        switch id {
        case "sub_power":
            guard let state = payload["state"] as? String else { return }
            let on = LGAPI.isOn(powerState: state)
            lock.lock(); powerOn = on; lock.unlock()
            continuation.yield(.power(on: on))
        case "sub_volume":
            let status = payload["volumeStatus"] as? [String: Any] ?? payload
            guard let volume = status["volume"] as? Int else { return }
            let muted = (status["muteStatus"] as? Bool) ?? (status["muted"] as? Bool) ?? (status["mute"] as? Bool) ?? false
            continuation.yield(.volume(level: volume, max: (status["maxVolume"] as? Int) ?? 100, muted: muted))
        case "sub_app":
            if let app = payload["appId"] as? String, !app.isEmpty { continuation.yield(.currentApp(app)) }
        default:
            break
        }
    }

    private var isOn: Bool { lock.lock(); defer { lock.unlock() }; return powerOn ?? true }

    // MARK: Commands

    public func send(_ key: RemoteKey, direction: KeyDirection) {
        guard direction != .endLong else { return }  // buttons are single presses
        switch key {
        case .power: command(isOn ? "system/turnOff" : "system/turnOn")
        case .sleep: if isOn { command("system/turnOff") }
        case .wakeup: if !isOn { command("system/turnOn") }
        case .delete: command("com.webos.service.ime/deleteCharacters", ["count": 1])
        case .playPause:
            lock.lock(); playing.toggle(); let play = playing; lock.unlock()
            input?.send(LGAPI.button(play ? "PLAY" : "PAUSE"))
        default:
            guard let name = LGAPI.buttonName(key) else { return }
            input?.send(LGAPI.button(name))
        }
    }

    /// Target is a webOS app ID, e.g. "youtube.leanback.v4".
    public func launch(_ target: String) {
        command("system.launcher/launch", ["id": target])
    }

    /// webOS edits the focused field directly: delete the changed tail, insert the new one.
    public func sendText(_ text: String) {
        lock.lock()
        let old = lastText
        lastText = text
        lock.unlock()
        let common = zip(old, text).prefix { $0 == $1 }.count
        if old.count > common { command("com.webos.service.ime/deleteCharacters", ["count": old.count - common]) }
        let added = String(text.dropFirst(common))
        if !added.isEmpty { command("com.webos.service.ime/insertText", ["text": added, "replace": 0]) }
    }

    public func installedApps() async throws -> [InstalledApp] {
        let payload = try await request("com.webos.applicationManager/listLaunchPoints")
        let points = payload["launchPoints"] as? [[String: Any]] ?? []
        return points.compactMap { p in
            guard let id = p["id"] as? String else { return nil }
            return InstalledApp(id: id, name: p["title"] as? String ?? id)
        }
    }
}
