import Foundation

/// Roku over ECP. There is no session, so "connected" means the device answers,
/// and TV state (power, current app) is polled.
public final class RokuDriver: TVDriver, @unchecked Sendable {
    public let platform = TVPlatform.roku
    public let capabilities: Set<TVCapability> = [.keys, .appLaunch, .textInput, .powerState, .currentApp, .installedApps]
    public let events: AsyncStream<RemoteEvent>

    private let continuation: AsyncStream<RemoteEvent>.Continuation
    private let host: String
    private let session = RokuAPI.makeSession(timeout: 3)
    private let lock = NSLock()
    private var pollTask: Task<Void, Never>?
    private var queueTail: Task<Void, Never>?
    private var lastText = ""
    private var lastPower: Bool?
    private var lastApp: String?
    private static let pollInterval: UInt64 = 3_000_000_000

    public init(host: String) {
        self.host = host
        (events, continuation) = AsyncStream.makeStream()
    }

    public func connect() async throws {
        let info = try await RokuAPI.deviceInfo(session, host: host)
        continuation.yield(.connected)
        report(power: info.isPoweredOn)
        await refreshActiveApp()
        pollTask = Task { [weak self] in await self?.poll() }
    }

    public func disconnect() {
        pollTask?.cancel()
        session.invalidateAndCancel()
        continuation.finish()
    }

    private func poll() async {
        var failures = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Self.pollInterval)
            guard !Task.isCancelled else { return }
            do {
                let info = try await RokuAPI.deviceInfo(session, host: host)
                failures = 0
                report(power: info.isPoweredOn)
                await refreshActiveApp()
            } catch {
                failures += 1
                if failures >= 2 {
                    continuation.yield(.disconnected(error.localizedDescription))
                    continuation.finish()
                    return
                }
            }
        }
    }

    private func refreshActiveApp() async {
        guard let data = try? await RokuAPI.get(session, host, "query/active-app") else { return }
        let parsed = RokuXML.parse(data)
        let name = parsed.apps.first?.name ?? parsed.fields["active-app"] ?? ""
        guard !name.isEmpty, noteApp(name) else { return }
        continuation.yield(.currentApp(name))
    }

    /// Records the foreground app; true when it changed.
    private func noteApp(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let changed = name != lastApp
        lastApp = name
        return changed
    }

    private func report(power: Bool) {
        lock.lock()
        let changed = power != lastPower
        lastPower = power
        lock.unlock()
        if changed { continuation.yield(.power(on: power)) }
    }

    /// ECP has no ordering guarantee across requests, so commands run one at a time in order.
    private func enqueue(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock()
        let previous = queueTail
        let task = Task { [session, host] in
            await previous?.value
            for path in paths {
                try? await RokuAPI.post(session, host, path)
            }
        }
        queueTail = task
        lock.unlock()
    }

    public func send(_ key: RemoteKey, direction: KeyDirection) {
        guard let name = RokuAPI.keyName(key) else { return }
        switch direction {
        case .short: enqueue(["keypress/\(name)"])
        case .startLong: enqueue(["keydown/\(name)"])
        case .endLong: enqueue(["keyup/\(name)"])
        }
        if key == .wakeup || key == .power || key == .sleep {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, let info = try? await RokuAPI.deviceInfo(self.session, host: self.host) else { return }
                self.report(power: info.isPoweredOn)
            }
        }
    }

    /// Target is a Roku channel ID, e.g. "837" for YouTube.
    public func launch(_ target: String) {
        let id = target.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        enqueue(["launch/\(encoded)"])
    }

    /// Roku has no "set text" call, so type the difference from what we sent last.
    public func sendText(_ text: String) {
        lock.lock()
        let edits = RokuAPI.textEdits(from: lastText, to: text)
        lastText = text
        lock.unlock()
        enqueue(edits.map { "keypress/\($0)" })
    }

    public func installedApps() async throws -> [InstalledApp] {
        let data = try await RokuAPI.get(session, host, "query/apps")
        return RokuXML.parse(data).apps.filter { !$0.id.isEmpty }
    }
}
