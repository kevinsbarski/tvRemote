import Foundation
import Network

public struct DiscoveredTV: Identifiable, Hashable, Sendable {
    /// Matches `PairedTV.id` once the TV is added.
    public let id: String
    public let name: String
    public var host: String?
    public var bluetoothMAC: String?
    public var platform: TVPlatform

    public init(name: String, host: String? = nil, bluetoothMAC: String? = nil,
                platform: TVPlatform = .androidTV, id: String? = nil) {
        self.id = id ?? name
        self.name = name
        self.host = host
        self.bluetoothMAC = bluetoothMAC
        self.platform = platform
    }
}

/// Bonjour discovery of Android TV Remote v2 devices. Roku is found by `RokuScanner`.
public final class TVDiscovery: @unchecked Sendable {
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "tvremote.discovery")
    private var found: [String: DiscoveredTV] = [:]
    private var resolving: Set<String> = []
    private var onUpdate: (([DiscoveredTV]) -> Void)?

    public init() {}

    public func start(onUpdate: @escaping ([DiscoveredTV]) -> Void) {
        stop()
        self.onUpdate = onUpdate
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_androidtvremote2._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in self?.handle(results) }
        browser.start(queue: queue)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        found = [:]
        resolving = []
    }

    private func handle(_ results: Set<NWBrowser.Result>) {
        var current: [String: DiscoveredTV] = [:]
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            var tv = found[name] ?? DiscoveredTV(name: name)
            if case .bonjour(let txt) = result.metadata { tv.bluetoothMAC = txt.dictionary["bt"] }
            current[name] = tv
            if tv.host == nil, !resolving.contains(name) {
                resolving.insert(name)
                Task { [weak self] in
                    let host = await Self.resolve(result.endpoint)
                    self?.queue.async { self?.resolved(name: name, host: host) }
                }
            }
        }
        found = current
        publish()
    }

    private func resolved(name: String, host: String?) {
        resolving.remove(name)
        guard var tv = found[name] else { return }
        tv.host = host
        found[name] = tv
        publish()
    }

    private func publish() {
        let list = found.values.sorted { $0.name < $1.name }
        onUpdate?(list)
    }

    /// Resolves a Bonjour service to an IPv4 address by opening (and dropping) a TCP connection.
    static func resolve(_ endpoint: NWEndpoint) async -> String? {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let conn = NWConnection(to: endpoint, using: params)
        let q = DispatchQueue(label: "tvremote.resolve")
        return await withCheckedContinuation { cont in
            let done = Box(false)
            conn.stateUpdateHandler = { state in
                guard !done.get() else { return }
                switch state {
                case .ready:
                    done.set(true)
                    var host: String?
                    if case .hostPort(let h, _)? = conn.currentPath?.remoteEndpoint {
                        host = "\(h)".components(separatedBy: "%").first
                    }
                    conn.cancel()
                    cont.resume(returning: host)
                case .failed, .cancelled:
                    done.set(true)
                    cont.resume(returning: nil)
                default: break
                }
            }
            conn.start(queue: q)
            q.asyncAfter(deadline: .now() + 6) {
                guard !done.get() else { return }
                done.set(true)
                conn.cancel()
                cont.resume(returning: nil)
            }
        }
    }
}
