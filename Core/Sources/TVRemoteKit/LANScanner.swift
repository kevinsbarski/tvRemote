import Foundation
import Darwin

/// Finds Roku, Samsung and LG TVs by probing every address on the local /24.
/// These TVs announce themselves with SSDP, which needs Apple's multicast
/// entitlement on iOS, so a unicast sweep of their known ports is used instead:
/// Roku 8060 (device-info), Samsung 8001 (REST device info), LG 3001 (webOS hello).
public enum LANScanner {
    public static func scan(concurrency: Int = 32, timeout: TimeInterval = 1.2) async -> [DiscoveredTV] {
        guard let hosts = localSubnetHosts() else { return [] }
        return await scan(hosts: hosts, concurrency: concurrency, timeout: timeout)
    }

    public static func scan(hosts: [String], concurrency: Int = 32, timeout: TimeInterval = 1.2) async -> [DiscoveredTV] {
        var found: [DiscoveredTV] = []
        await withTaskGroup(of: DiscoveredTV?.self) { group in
            var next = hosts.makeIterator()
            func addNext() {
                guard let host = next.next() else { return }
                group.addTask { await identify(host: host, timeout: timeout) }
            }
            for _ in 0..<concurrency { addNext() }
            for await result in group {
                if let tv = result, !found.contains(where: { $0.id == tv.id }) { found.append(tv) }
                addNext()
            }
        }
        return found.sorted { $0.name < $1.name }
    }

    /// Probes one address for every supported non-Bonjour platform.
    public static func identify(host: String, timeout: TimeInterval = 1.5) async -> DiscoveredTV? {
        async let roku = RokuAPI.probe(host: host, timeout: timeout)
        async let samsung = SamsungAPI.probe(host: host, timeout: timeout)
        async let lg = LGAPI.probe(host: host, timeout: timeout)
        if let info = await roku { return DiscoveredTV(name: info.name, host: host, platform: .roku, id: info.stableID) }
        if let info = await samsung { return DiscoveredTV(name: info.name, host: host, platform: .samsung, id: info.stableID) }
        return await lg
    }

    /// Finds a specific TV again after its address changed.
    public static func find(stableID: String) async -> String? {
        await scan().first { $0.id == stableID }?.host
    }

    /// Addresses on the Wi-Fi interface's /24 (never larger, to keep the sweep short), excluding our own.
    static func localSubnetHosts() -> [String]? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var best: (name: String, ip: UInt32)?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  ifa.ifa_flags & UInt32(IFF_UP) != 0, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard isPrivate(ip) else { continue }
            if best == nil || name == "en0" { best = (name, ip) }
        }
        guard let own = best?.ip else { return nil }
        let base = own & 0xFFFF_FF00
        return (1...254).map { base | UInt32($0) }.filter { $0 != own }.map(dotted)
    }

    static func isPrivate(_ ip: UInt32) -> Bool {
        let a = ip >> 24, b = (ip >> 16) & 0xFF
        return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
    }

    static func dotted(_ ip: UInt32) -> String {
        "\(ip >> 24).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"
    }
}
