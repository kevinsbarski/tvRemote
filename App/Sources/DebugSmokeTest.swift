#if DEBUG
import Foundation
import TVRemoteKit

/// Debug-only network check, run with launch arguments:
///   -tvSmokeTest <roku|samsung|lg> <ip> [port]   drives one driver against a (fake) TV
///   -scanSmokeTest                               runs the LAN scan
/// Does not touch saved TVs or the Keychain.
enum DebugSmokeTest {
    static func runIfRequested() {
        setvbuf(stdout, nil, _IOLBF, 0)  // line-buffer so the attached console sees each line
        let args = ProcessInfo.processInfo.arguments
        let start = Date()
        let log: @Sendable (String) -> Void = { print(String(format: "[SmokeTest] %5.2fs ", Date().timeIntervalSince(start)) + $0) }
        if args.contains("-scanSmokeTest") {
            Task.detached {
                log("scanning")
                let found = await LANScanner.scan()
                log("scan found: \(found.map { "\($0.platform.displayName) \($0.name) @ \($0.host ?? "?") id=\($0.id)" })")
            }
        }
        guard let i = args.firstIndex(of: "-tvSmokeTest"), i + 2 < args.count,
              let platform = TVPlatform(rawValue: args[i + 1]) else { return }
        let host = args[i + 2]
        let port = i + 3 < args.count ? Int(args[i + 3]) : nil
        Task.detached {
            log("\(platform.displayName) at \(host)")
            let driver: TVDriver
            switch platform {
            case .lg: driver = LGDriver(host: host, clientKey: nil, pinnedSHA256: nil, port: port ?? LGAPI.securePort)
            case .samsung: driver = SamsungDriver(host: host, token: nil, pinnedSHA256: nil)
            case .roku: driver = RokuDriver(host: host)
            case .androidTV: log("use the normal app for Android TV"); return
            }
            _ = await DriverSmokeTest.run(driver, log: log)
        }
    }
}
#endif
