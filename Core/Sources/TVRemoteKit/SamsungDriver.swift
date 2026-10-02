import Foundation

/// Fields from Samsung's REST device info, `GET http://<tv>:8001/api/v2/`.
public struct SamsungDeviceInfo: Sendable, Equatable {
    public let id: String
    public let name: String
    public let model: String
    public let tokenAuth: Bool
    /// "on" or "standby"; older models do not report it (treated as on).
    public let powerState: String
    public let wifiMac: String?

    public var isPoweredOn: Bool { powerState.isEmpty || powerState == "on" }
    public var stableID: String { "samsung:\(id)" }
}

/// Samsung Tizen (2016+): JSON over a WebSocket channel `samsung.remote.control`,
/// on wss:8002 with a TV-issued token when the TV supports token auth, else ws:8001.
/// Reference: https://github.com/xchwarze/samsung-tv-ws-api
public enum SamsungAPI {
    static let restPort = 8001
    /// Name shown in the TV's "Allow" prompt. The token is tied to it, so it must stay stable.
    static let clientName = "TV Remote"

    static func deviceInfo(_ session: URLSession, host: String) async throws -> SamsungDeviceInfo {
        guard let url = URL(string: "http://\(host):\(restPort)/api/v2/") else { throw TVError.protocolViolation("bad address") }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw TVError.http(http.statusCode) }
        guard let info = parseDeviceInfo(data) else { throw TVError.protocolViolation("not a Samsung TV") }
        return info
    }

    static func parseDeviceInfo(_ data: Data) -> SamsungDeviceInfo? {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let device = top["device"] as? [String: Any] else { return nil }
        let type = (top["type"] as? String ?? "") + (device["type"] as? String ?? "")
        guard type.contains("Samsung") else { return nil }
        let id = (device["id"] as? String) ?? (top["id"] as? String) ?? (device["wifiMac"] as? String) ?? ""
        guard !id.isEmpty else { return nil }
        return SamsungDeviceInfo(
            id: id,
            name: (device["name"] as? String) ?? (top["name"] as? String) ?? "Samsung TV",
            model: device["modelName"] as? String ?? "",
            tokenAuth: (device["TokenAuthSupport"] as? String) == "true",
            powerState: device["PowerState"] as? String ?? "",
            wifiMac: device["wifiMac"] as? String)
    }

    public static func probe(host: String, timeout: TimeInterval = 1.5) async -> SamsungDeviceInfo? {
        let session = RokuAPI.makeSession(timeout: timeout)
        defer { session.finishTasksAndInvalidate() }
        return try? await deviceInfo(session, host: host)
    }

    static func channelURL(host: String, secure: Bool, token: String?) -> URL? {
        var c = URLComponents()
        c.scheme = secure ? "wss" : "ws"
        c.host = host
        c.port = secure ? 8002 : 8001
        c.path = "/api/v2/channels/samsung.remote.control"
        var items = [URLQueryItem(name: "name", value: Data(clientName.utf8).base64EncodedString())]
        if secure, let token { items.append(URLQueryItem(name: "token", value: token)) }
        c.queryItems = items
        return c.url
    }

    /// Samsung key names. Play/pause and power are handled in the driver.
    static func keyName(_ key: RemoteKey) -> String? {
        if let d = key.digitValue { return "KEY_\(d)" }
        switch key {
        case .home: return "KEY_HOME"
        case .back: return "KEY_RETURN"
        case .up: return "KEY_UP"
        case .down: return "KEY_DOWN"
        case .left: return "KEY_LEFT"
        case .right: return "KEY_RIGHT"
        case .center, .enter: return "KEY_ENTER"
        case .volumeUp: return "KEY_VOLUP"
        case .volumeDown: return "KEY_VOLDOWN"
        case .volumeMute: return "KEY_MUTE"
        case .power: return "KEY_POWER"
        case .rewind: return "KEY_REWIND"
        case .fastForward: return "KEY_FF"
        case .stop: return "KEY_STOP"
        case .channelUp: return "KEY_CHUP"
        case .channelDown: return "KEY_CHDOWN"
        case .menu, .settings: return "KEY_MENU"
        case .info: return "KEY_INFO"
        case .guide: return "KEY_GUIDE"
        case .tvInput: return "KEY_SOURCE"
        case .tv: return "KEY_TV"
        default: return nil
        }
    }

    static func remoteKey(_ cmd: String, _ key: String) -> [String: Any] {
        ["method": "ms.remote.control",
         "params": ["Cmd": cmd, "DataOfCmd": key, "Option": "false", "TypeOfRemote": "SendRemoteKey"]]
    }
}

public final class SamsungDriver: TVDriver, @unchecked Sendable {
    public let platform = TVPlatform.samsung
    public let capabilities: Set<TVCapability> = [.keys, .appLaunch, .textInput, .powerState, .installedApps]
    public let events: AsyncStream<RemoteEvent>
    public private(set) var pairingResult: PairingResult?

    private let continuation: AsyncStream<RemoteEvent>.Continuation
    private let host: String
    private let token: String?
    private let pinned: Data?
    private let session = RokuAPI.makeSession(timeout: 3)
    private let lock = NSLock()
    private var channel: WebSocketChannel?
    private var tasks: [Task<Void, Never>] = []
    private var lastPower: Bool?
    private var playing = false
    private var appTypes: [String: Int] = [:]
    private var appsWaiter: CheckedContinuation<[InstalledApp], Never>?

    /// Events that arrive before the channel is ready and can be ignored.
    private static let startupNoise: Set<String> = ["ed.edenTV.update", "ms.voiceApp.hide"]

    public init(host: String, token: String?, pinnedSHA256: Data?) {
        self.host = host
        self.token = token
        self.pinned = pinnedSHA256
        (events, continuation) = AsyncStream.makeStream()
    }

    public func connect() async throws {
        let info = try await SamsungAPI.deviceInfo(session, host: host)
        report(power: info.isPoweredOn)
        let secure = info.tokenAuth
        guard let url = SamsungAPI.channelURL(host: host, secure: secure, token: token) else {
            throw TVError.protocolViolation("bad address")
        }
        let ws = WebSocketChannel(url: url, pinnedSHA256: secure ? pinned : nil)
        try await ws.start()
        channel = ws

        // Without a valid token the TV shows "Allow?" and only answers once the user decides.
        let first: [String: Any]
        do {
            first = try await withTimeout(45) {
                while true {
                    let msg = try await ws.receiveJSON()
                    if let event = msg["event"] as? String, !Self.startupNoise.contains(event) { return msg }
                }
            }
        } catch TVError.timeout {
            ws.close()
            throw TVError.approvalTimedOut
        }
        switch first["event"] as? String {
        case "ms.channel.connect":
            let newToken = (first["data"] as? [String: Any])?["token"] as? String
            let fingerprint = ws.serverCertificateSHA256
            if (newToken != nil && newToken != token) || (fingerprint != nil && fingerprint != pinned) {
                pairingResult = PairingResult(token: newToken ?? token, certificateSHA256: fingerprint)
            }
        case "ms.channel.unauthorized":
            ws.close()
            throw TVError.approvalDenied
        case "ms.channel.timeOut":
            ws.close()
            throw TVError.approvalTimedOut
        default:
            ws.close()
            throw TVError.protocolViolation("unexpected \(first["event"] ?? "message")")
        }

        continuation.yield(.connected)
        tasks.append(Task { [weak self] in await self?.readLoop(ws) })
        tasks.append(Task { [weak self] in await self?.pollPower() })
    }

    public func disconnect() {
        tasks.forEach { $0.cancel() }
        channel?.close()
        session.invalidateAndCancel()
        resumeApps([])
        continuation.finish()
    }

    private func readLoop(_ ws: WebSocketChannel) async {
        do {
            while !Task.isCancelled {
                let msg = try await ws.receiveJSON()
                if msg["event"] as? String == "ed.installedApp.get" {
                    let list = ((msg["data"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
                    resumeApps(storeApps(list))
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            continuation.yield(.disconnected(error.localizedDescription))
            continuation.finish()
        }
    }

    /// Remembers each app's type (it decides how to launch it) and returns the list.
    private func storeApps(_ list: [[String: Any]]) -> [InstalledApp] {
        lock.lock(); defer { lock.unlock() }
        return list.compactMap { item in
            guard let id = item["appId"] as? String else { return nil }
            if let type = item["app_type"] as? Int { appTypes[id] = type }
            return InstalledApp(id: id, name: item["name"] as? String ?? id)
        }
    }

    private func pollPower() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if let info = try? await SamsungAPI.deviceInfo(session, host: host) { report(power: info.isPoweredOn) }
        }
    }

    private func report(power: Bool) {
        lock.lock()
        let changed = power != lastPower
        lastPower = power
        lock.unlock()
        if changed { continuation.yield(.power(on: power)) }
    }

    private var isOn: Bool { lock.lock(); defer { lock.unlock() }; return lastPower ?? true }

    public func send(_ key: RemoteKey, direction: KeyDirection) {
        let name: String?
        switch key {
        // KEY_POWER toggles, so only send it when it moves the TV the way asked.
        case .wakeup: name = isOn ? nil : "KEY_POWER"
        case .sleep: name = isOn ? "KEY_POWER" : nil
        case .playPause:
            lock.lock(); playing.toggle(); let play = playing; lock.unlock()
            name = play ? "KEY_PLAY" : "KEY_PAUSE"
        default: name = SamsungAPI.keyName(key)
        }
        guard let name else { return }
        let cmd: String
        switch direction {
        case .short: cmd = "Click"
        case .startLong: cmd = "Press"
        case .endLong: cmd = "Release"
        }
        channel?.send(json: SamsungAPI.remoteKey(cmd, name))
    }

    /// Target is a Samsung app ID, e.g. "111299001912" for YouTube.
    public func launch(_ target: String) {
        lock.lock()
        let type = appTypes[target]
        lock.unlock()
        let action = (type == nil || type == 2) ? "DEEP_LINK" : "NATIVE_LAUNCH"
        channel?.send(json: ["method": "ms.channel.emit",
                             "params": ["event": "ed.apps.launch", "to": "host",
                                        "data": ["appId": target, "action_type": action, "metaTag": ""]]])
    }

    /// Replaces the text of the focused field (the TV must be showing its keyboard).
    public func sendText(_ text: String) {
        let encoded = Data(text.utf8).base64EncodedString()
        channel?.send(json: ["method": "ms.remote.control",
                             "params": ["Cmd": encoded, "DataOfCmd": "base64", "TypeOfRemote": "SendInputString"]])
    }

    public func installedApps() async throws -> [InstalledApp] {
        let apps: [InstalledApp] = await withCheckedContinuation { cont in
            lock.lock()
            appsWaiter?.resume(returning: [])
            appsWaiter = cont
            lock.unlock()
            channel?.send(json: ["method": "ms.channel.emit", "params": ["event": "ed.installedApp.get", "to": "host"]])
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.resumeApps([])  // some newer models never answer
            }
        }
        return apps
    }

    private func resumeApps(_ apps: [InstalledApp]) {
        lock.lock()
        let waiter = appsWaiter
        appsWaiter = nil
        lock.unlock()
        waiter?.resume(returning: apps)
    }
}
