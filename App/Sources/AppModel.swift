import Foundation
import Observation
import TVRemoteKit
import UIKit

enum ConnectionState: Equatable {
    case idle, connecting, connected
    case failed(String)
}

/// Owns the TV session. All protocol work lives in TVRemoteKit; this class
/// only translates it into observable UI state.
@MainActor @Observable
final class AppModel {
    // Discovery: Bonjour finds Android TVs, a subnet sweep finds Roku, Samsung and LG.
    private var bonjourTVs: [DiscoveredTV] = []
    private var lanTVs: [DiscoveredTV] = []
    var discovered: [DiscoveredTV] { bonjourTVs + lanTVs }
    var isSearching = false
    private var searchGeneration = 0

    // Pairing
    var pairingTarget: DiscoveredTV?
    /// Samsung / LG: waiting for the user to choose Allow on the TV.
    var approvalTarget: DiscoveredTV?
    var pairingError: String?
    var isPairingBusy = false

    // Session
    var pairedTVs: [PairedTV] = []
    var selectedID: String?
    var isAddingTV = false
    var tvIsOn: Bool?
    /// Launcher buttons for the selected TV (each TV has its own list).
    var shortcuts: [AppShortcut] = []
    var connection: ConnectionState = .idle
    var volume: (level: Int, max: Int, muted: Bool)?
    var currentApp: String?
    /// What the connected TV supports; empty while disconnected.
    var capabilities: Set<TVCapability> = []

    private let discovery = TVDiscovery()
    private var pairing: PairingClient?
    private var remote: TVDriver?
    private var eventTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private let listKey = "pairedTVs"
    private let selectedKey = "selectedTV"
    private let legacyKey = "pairedTV"

    var pairedTV: PairedTV? { pairedTVs.first { $0.id == selectedID } }

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: listKey), let list = try? JSONDecoder().decode([PairedTV].self, from: data) {
            pairedTVs = list
        } else if let data = defaults.data(forKey: legacyKey), let tv = try? JSONDecoder().decode(PairedTV.self, from: data) {
            pairedTVs = [tv]  // migrate the single-TV version
        }
        selectedID = defaults.string(forKey: selectedKey)
        if pairedTV == nil { selectedID = pairedTVs.first?.id }
        persist()
        loadShortcuts()
        if pairedTV != nil { connectToPaired() } else { startDiscovery() }
    }

    private func shortcutsKey(_ id: String) -> String { "shortcuts.\(id)" }

    private func loadShortcuts() {
        guard let id = selectedID else { shortcuts = []; return }
        if let data = UserDefaults.standard.data(forKey: shortcutsKey(id)),
           let list = try? JSONDecoder().decode([AppShortcut].self, from: data) {
            shortcuts = list
        } else {
            shortcuts = AppShortcut.defaults(for: pairedTV?.platform ?? .androidTV)
        }
    }

    func saveShortcuts() {
        guard let id = selectedID, let data = try? JSONEncoder().encode(shortcuts) else { return }
        UserDefaults.standard.set(data, forKey: shortcutsKey(id))
    }

    func resetShortcuts() {
        shortcuts = AppShortcut.defaults(for: pairedTV?.platform ?? .androidTV)
        if let id = selectedID { UserDefaults.standard.removeObject(forKey: shortcutsKey(id)) }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(pairedTVs) { defaults.set(data, forKey: listKey) }
        defaults.set(selectedID, forKey: selectedKey)
    }

    // MARK: Discovery

    func startDiscovery() {
        searchGeneration += 1
        let generation = searchGeneration
        isSearching = true
        discovery.start { [weak self] list in
            Task { @MainActor in self?.bonjourTVs = list }
        }
        Task {
            async let lan = LANScanner.scan()
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            let found = await lan
            guard generation == searchGeneration else { return }
            lanTVs = found
            isSearching = false
            log("discovery: \(bonjourTVs.count) via Bonjour, \(found.map { "\($0.platform.displayName) \($0.name)" }) via scan")
        }
    }

    func stopDiscovery() {
        searchGeneration += 1
        discovery.stop()
        bonjourTVs = []
        lanTVs = []
        isSearching = false
    }

    // MARK: Adding TVs

    /// Adds a discovered TV the way its platform pairs: Roku directly,
    /// Android TV with a code, Samsung and LG by approving on the TV.
    func add(_ tv: DiscoveredTV) {
        guard let host = tv.host else { return }
        switch tv.platform.pairing {
        case .none: addRoku(host: host)
        case .codeOnTV: beginPairing(tv)
        case .approveOnTV: beginApproval(tv)
        }
    }

    /// Adds a TV by IP address, detecting its platform first.
    func addManually(host: String) {
        pairingError = nil
        isPairingBusy = true
        Task {
            let found = await LANScanner.identify(host: host)
            isPairingBusy = false
            add(found ?? DiscoveredTV(name: "TV \(host)", host: host))  // nothing else answered: try Android TV
        }
    }

    private var approvalDriver: TVDriver?

    private func beginApproval(_ target: DiscoveredTV) {
        guard let host = target.host else { return }
        pairingError = nil
        approvalTarget = target
        let draft = PairedTV(name: target.id, host: host, platform: target.platform, certificateSHA256: nil,
                             displayName: pairedTVs.first { $0.id == target.id }?.displayName ?? target.name)
        Task {
            do {
                let driver = try TVDrivers.make(for: draft, token: nil)
                approvalDriver = driver
                try await driver.connect()  // returns once the user chose Allow
                guard approvalTarget?.id == target.id else { driver.disconnect(); return }
                var tv = draft
                tv.certificateSHA256 = driver.pairingResult?.certificateSHA256
                CredentialStore.setToken(driver.pairingResult?.token, for: tv.id)
                driver.disconnect()
                approvalDriver = nil
                log("approved on \(tv.platform.displayName) \(tv.title)")
                save(tv)
                approvalTarget = nil
                stopDiscovery()
                select(tv.id)
            } catch {
                guard approvalTarget?.id == target.id else { return }
                approvalDriver = nil
                pairingError = error.localizedDescription
                log("approval failed: \(error.localizedDescription)")
            }
        }
    }

    func retryApproval() {
        guard let target = approvalTarget else { return }
        beginApproval(target)
    }

    func cancelApproval() {
        approvalDriver?.disconnect()
        approvalDriver = nil
        approvalTarget = nil
        pairingError = nil
    }

    private func addRoku(host: String) {
        pairingError = nil
        isPairingBusy = true
        Task {
            defer { isPairingBusy = false }
            guard let info = await RokuAPI.probe(host: host) else {
                pairingError = "Could not reach the Roku at \(host). Check that it is on and on this Wi-Fi."
                return
            }
            let existingName = pairedTVs.first { $0.id == info.stableID }?.displayName
            let tv = PairedTV(name: info.stableID, host: host, platform: .roku, certificateSHA256: nil,
                              displayName: existingName ?? info.name)
            log("added Roku \(info.name) at \(host)")
            save(tv)
            stopDiscovery()
            select(tv.id)
        }
    }

    private func beginPairing(_ target: DiscoveredTV) {
        guard let host = target.host else { return }
        pairingError = nil
        isPairingBusy = true
        pairingTarget = target
        Task {
            do {
                let identity = try IdentityStore.loadOrCreate()
                let client = PairingClient(host: host, identity: identity)
                pairing = client
                try await client.begin(clientName: UIDevice.current.name)
            } catch {
                pairingError = error.localizedDescription
                pairingTarget = nil
            }
            isPairingBusy = false
        }
    }

    func submitCode(_ code: String) {
        guard let client = pairing, let target = pairingTarget, let host = target.host else { return }
        pairingError = nil
        isPairingBusy = true
        Task {
            do {
                let pin = try await client.finish(code: code)
                let existingName = pairedTVs.first { $0.id == target.id }?.displayName
                let tv = PairedTV(name: target.id, host: host, platform: .androidTV, certificateSHA256: pin,
                                  bluetoothMAC: target.bluetoothMAC, displayName: existingName)
                save(tv)
                pairing = nil
                pairingTarget = nil
                isAddingTV = false
                stopDiscovery()
                select(tv.id)
            } catch {
                pairingError = error.localizedDescription
            }
            isPairingBusy = false
        }
    }

    func cancelPairing() {
        pairing?.cancel()
        pairing = nil
        pairingTarget = nil
        pairingError = nil
    }

    private func save(_ tv: PairedTV) {
        if let i = pairedTVs.firstIndex(where: { $0.id == tv.id }) { pairedTVs[i] = tv } else { pairedTVs.append(tv) }
        persist()
    }

    func rename(_ tv: PairedTV, to name: String) {
        guard let i = pairedTVs.firstIndex(where: { $0.id == tv.id }) else { return }
        pairedTVs[i].displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        persist()
    }

    /// Switches the active TV and connects to it.
    func select(_ id: String) {
        guard pairedTVs.contains(where: { $0.id == id }) else { return }
        let changed = selectedID != id
        selectedID = id
        persist()
        loadShortcuts()
        if changed || connection != .connected { disconnectCurrent() }
        isAddingTV = false
        connectToPaired()
    }

    func startAddingTV() {
        isAddingTV = true
        startDiscovery()
    }

    func cancelAddingTV() {
        isAddingTV = false
        stopDiscovery()
    }

    func forget(_ tv: PairedTV) {
        let wasSelected = tv.id == selectedID
        pairedTVs.removeAll { $0.id == tv.id }
        UserDefaults.standard.removeObject(forKey: shortcutsKey(tv.id))
        CredentialStore.setToken(nil, for: tv.id)
        if wasSelected {
            disconnectCurrent()
            selectedID = pairedTVs.first?.id
            loadShortcuts()
            connection = .idle
        }
        persist()
        if let next = selectedID, wasSelected { select(next) } else if pairedTVs.isEmpty { startDiscovery() }
    }

    private func disconnectCurrent() {
        reconnectTask?.cancel()
        eventTask?.cancel()
        remote?.disconnect()
        remote = nil
        connection = .idle
        tvIsOn = nil
        volume = nil
        currentApp = nil
        capabilities = []
    }

    // MARK: Connection lifecycle

    func appBecameActive() {
        guard pairedTV != nil, connection != .connected, connection != .connecting else { return }
        connectToPaired()
    }

    func appWentToBackground() {
        // iOS suspends sockets in the background; close cleanly and reconnect on return.
        disconnectCurrent()
    }

    func connectToPaired() {
        guard let tv = pairedTV else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            var delay: UInt64 = 1
            while !Task.isCancelled {
                guard let self else { return }
                if await self.attemptConnect(tv) { return }
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 10)
            }
        }
    }

    private func attemptConnect(_ tv: PairedTV) async -> Bool {
        guard tv.id == selectedID else { return true }
        connection = .connecting
        // The TV's address can change (DHCP); look it up by name first.
        let host = await currentHost(for: tv)
        do {
            var target = tv
            target.host = host
            let client = try TVDrivers.make(for: target, token: CredentialStore.token(for: tv.id))
            try await client.connect()
            guard tv.id == selectedID else { client.disconnect(); return true }
            remote = client
            capabilities = client.capabilities
            if let result = client.pairingResult {
                // The TV issued a new token or showed its certificate for the first time.
                if let token = result.token { CredentialStore.setToken(token, for: tv.id) }
                if let fingerprint = result.certificateSHA256 { target.certificateSHA256 = fingerprint }
            }
            if target != tv { save(target) }
            connection = .connected
            log("connected to \(tv.title) (\(tv.platform.displayName)) at \(host)")
            eventTask?.cancel()
            eventTask = Task { [weak self] in
                for await event in client.events { self?.handle(event) }
            }
            return true
        } catch TVError.untrustedServer {
            connection = .failed(TVError.untrustedServer.localizedDescription)
            return true  // stop retrying; user must re-pair
        } catch let error as TVError where [.rokuControlDisabled, .approvalDenied, .approvalTimedOut].contains(error) {
            connection = .failed(error.localizedDescription)
            log("connect failed: \(error.localizedDescription)")
            return true  // retrying will not help until the user acts
        } catch {
            connection = .failed(error.localizedDescription)
            log("connect failed: \(error.localizedDescription)")
            return false
        }
    }

    private func currentHost(for tv: PairedTV) async -> String {
        switch tv.platform {
        case .androidTV: return await bonjourHost(for: tv)
        case .roku, .samsung, .lg:
            if let found = await LANScanner.identify(host: tv.host), found.id == tv.id { return tv.host }
            return await LANScanner.find(stableID: tv.id) ?? tv.host
        }
    }

    private func bonjourHost(for tv: PairedTV) async -> String {
        let probe = TVDiscovery()
        let found: String? = await withCheckedContinuation { cont in
            let once = OnceFlag()
            probe.start { list in
                if let match = list.first(where: { $0.name == tv.name }), let host = match.host, once.take() {
                    cont.resume(returning: host)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
                if once.take() { cont.resume(returning: nil) }
            }
        }
        probe.stop()
        return found ?? tv.host
    }

    private func handle(_ event: RemoteEvent) {
        switch event {
        case .connected: connection = .connected
        case .volume(let level, let max, let muted): volume = (level, max, muted)
        case .currentApp(let pkg): currentApp = pkg
        case .power(let on): tvIsOn = on; log("power on=\(on)")
        case .disconnected(let reason):
            log("disconnected: \(reason ?? "-")")
            guard pairedTV != nil, connection == .connected else { return }
            tvIsOn = nil
            connection = .connecting
            connectToPaired()
        }
    }

    // MARK: Commands

    func tap(_ key: RemoteKey) {
        guard connection == .connected else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        remote?.send(key)
    }

    func launch(_ target: String) {
        guard connection == .connected else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        remote?.launch(target)
    }

    /// Readable name for the foreground app: the matching launcher button's name if there is one.
    func appName(for id: String) -> String {
        shortcuts.first { $0.link == id || $0.package == id }?.name ?? AppShortcut.friendlyName(for: id)
    }

    /// Apps installed on the TV, for platforms that can list them.
    func installedApps() async -> [InstalledApp] {
        (try? await remote?.installedApps()) ?? []
    }

    private func log(_ message: String) {
        #if DEBUG
        print("[TVRemote] \(message)")
        #endif
    }

    func type(_ text: String) {
        guard connection == .connected else { return }
        remote?.sendText(text)
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}
