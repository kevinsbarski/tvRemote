import Foundation

public enum RemoteEvent: Sendable {
    case connected
    case volume(level: Int, max: Int, muted: Bool)
    case currentApp(String)
    /// Screen/power state reported by the TV (false in standby).
    case power(on: Bool)
    case disconnected(String?)
}

/// Android TV Remote v2 session on port 6466. Treated as a bidirectional
/// event stream: commands go out via `send`, TV state comes back on `events`.
public final class AndroidTVDriver: TVDriver, @unchecked Sendable {
    public static let port: UInt16 = 6466
    public let platform = TVPlatform.androidTV
    public let capabilities: Set<TVCapability> = [.keys, .appLaunch, .textInput, .volumeLevel, .powerState, .currentApp]
    /// Feature bitmask negotiated with the TV (ping, key, ime, power, volume, app link).
    private static let features: UInt64 = 622

    public let events: AsyncStream<RemoteEvent>
    private let continuation: AsyncStream<RemoteEvent>.Continuation
    private let channel: TLSChannel
    private let lock = NSLock()
    private var ready = false
    private var imeCounter = 0
    private var fieldCounter = 0
    private var readTask: Task<Void, Never>?

    public var serverKey: ServerKey? { channel.serverKey }

    public init(host: String, identity: ClientIdentity, pinnedSHA256: Data?) {
        (events, continuation) = AsyncStream.makeStream()
        channel = TLSChannel(host: host, port: Self.port, identity: identity, pinnedSHA256: pinnedSHA256)
    }

    public var isReady: Bool { lock.lock(); defer { lock.unlock() }; return ready }
    private func setReady(_ v: Bool) { lock.lock(); ready = v; lock.unlock() }

    /// Connects and returns once the TV has finished its configure handshake.
    public func connect() async throws {
        try await channel.start()
        readTask = Task { [weak self] in await self?.readLoop() }
        for _ in 0..<100 {
            if isReady { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        disconnect()
        throw TVError.timeout
    }

    public func disconnect() {
        readTask?.cancel()
        setReady(false)
        channel.close()
        continuation.finish()
    }

    private func readLoop() async {
        do {
            while !Task.isCancelled {
                let frame = try await channel.receiveFrame()
                try handle(frame)
            }
        } catch {
            setReady(false)
            continuation.yield(.disconnected(Task.isCancelled ? nil : error.localizedDescription))
            continuation.finish()
        }
    }

    private func handle(_ frame: Data) throws {
        let fields = try PB.parse(frame)
        for field in fields {
            guard let body = field.data else { continue }
            switch field.number {
            case 1:  // configure from TV: answer with our device info
                var w = PBWriter()
                w.message(1) { c in
                    c.varint(1, Self.features)
                    c.message(2) { d in
                        d.string(1, "iPhone")
                        d.string(2, "Apple")
                        d.varint(3, 1)
                        d.string(4, "1")
                        d.string(5, "com.tclremote.ios")
                        d.string(6, "1.0.0")
                    }
                }
                channel.send(message: w.data)
            case 2:  // set_active: echo to finish the handshake
                var w = PBWriter()
                w.message(2) { $0.varint(1, Self.features) }
                channel.send(message: w.data)
                if !isReady {
                    setReady(true)
                    continuation.yield(.connected)
                }
            case 8:  // ping: must be answered or the TV drops us
                let val = try PB.parse(body).first(1)?.uint ?? 0
                var w = PBWriter()
                w.message(9) { $0.varint(1, val) }
                channel.send(message: w.data)
            case 50:
                let f = try PB.parse(body)
                continuation.yield(.volume(
                    level: Int(f.first(7)?.uint ?? 0),
                    max: Int(f.first(6)?.uint ?? 0),
                    muted: (f.first(8)?.uint ?? 0) != 0))
            case 20:  // ime key inject: carries the foreground app and field counter
                let f = try PB.parse(body)
                if let app = f.first(1)?.data,
                   let pkg = try PB.parse(app).first(12)?.string, !pkg.isEmpty {
                    continuation.yield(.currentApp(pkg))
                }
                if let status = f.first(2)?.data {
                    updateFieldCounter(try PB.parse(status).first(1)?.uint)
                }
            case 21:
                let f = try PB.parse(body)
                lock.lock()
                imeCounter = Int(f.first(1)?.uint ?? UInt64(imeCounter))
                fieldCounter = Int(f.first(2)?.uint ?? UInt64(fieldCounter))
                lock.unlock()
            case 22:
                let f = try PB.parse(body)
                if let status = f.first(2)?.data {
                    updateFieldCounter(try PB.parse(status).first(1)?.uint)
                }
            case 40:
                let started = try PB.parse(body).first(1)?.uint ?? 0
                continuation.yield(.power(on: started != 0))
            default:
                break
            }
        }
    }

    private func updateFieldCounter(_ v: UInt64?) {
        guard let v else { return }
        lock.lock(); fieldCounter = Int(v); lock.unlock()
    }

    // MARK: Commands

    public func send(_ key: RemoteKey, direction: KeyDirection) {
        guard let code = Self.keyCode(key) else { return }
        let wireDirection: UInt64
        switch direction {
        case .startLong: wireDirection = 1
        case .endLong: wireDirection = 2
        case .short: wireDirection = 3
        }
        var w = PBWriter()
        w.message(10) { k in
            k.varint(1, UInt64(code))
            k.varint(2, wireDirection)
        }
        channel.send(message: w.data)
    }

    /// Opens a deep link (https URL or an app's own scheme).
    public func launch(_ target: String) {
        var w = PBWriter()
        w.message(90) { $0.string(1, target) }
        channel.send(message: w.data)
    }

    public func installedApps() async throws -> [InstalledApp] { [] }

    /// Android KeyEvent codes.
    static func keyCode(_ key: RemoteKey) -> Int? {
        if let d = key.digitValue { return 7 + d }
        switch key {
        case .home: return 3
        case .back: return 4
        case .up: return 19
        case .down: return 20
        case .left: return 21
        case .right: return 22
        case .center: return 23
        case .volumeUp: return 24
        case .volumeDown: return 25
        case .power: return 26
        case .enter: return 66
        case .delete: return 67
        case .menu: return 82
        case .search: return 84
        case .playPause: return 85
        case .stop: return 86
        case .next: return 87
        case .previous: return 88
        case .rewind: return 89
        case .fastForward: return 90
        case .volumeMute: return 164
        case .info: return 165
        case .channelUp: return 166
        case .channelDown: return 167
        case .tv: return 170
        case .guide: return 172
        case .settings: return 176
        case .tvInput: return 178
        case .sleep: return 223
        case .wakeup: return 224
        default: return nil
        }
    }

    /// Types text into the focused TV text field (experimental: needs the TV's IME counters).
    public func sendText(_ text: String) {
        lock.lock()
        let ime = imeCounter, field = fieldCounter
        lock.unlock()
        let caret = max(text.count - 1, 0)
        var w = PBWriter()
        w.message(21) { b in
            b.varint(1, UInt64(ime))
            b.varint(2, UInt64(field))
            b.message(3) { e in
                e.varint(1, 1)
                e.message(2) { t in
                    t.varint(1, UInt64(caret))
                    t.varint(2, UInt64(caret))
                    t.string(3, text)
                }
            }
        }
        channel.send(message: w.data)
    }
}
