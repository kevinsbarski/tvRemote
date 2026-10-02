import Foundation

/// A fixed sequence of commands used to check a driver end to end against a (fake) TV.
/// Shared by `tvctl smoke` and the app's debug launch arguments.
public enum DriverSmokeTest {
    public static func run(_ driver: TVDriver, log: @escaping @Sendable (String) -> Void) async -> Bool {
        let events = Task { for await e in driver.events { log("event: \(e)") } }
        defer { events.cancel(); driver.disconnect() }
        do {
            try await driver.connect()
            log("connected; token issued: \(driver.pairingResult?.token != nil)")
            for key in [RemoteKey.home, .up, .center, .volumeUp] {
                driver.send(key)
                log("sent \(key)")
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            log("asking for installed apps")
            let apps = try await driver.installedApps()
            log("installed apps: \(apps.map(\.name))")
            if let first = apps.first { driver.launch(first.id); log("launched \(first.id)") }
            driver.sendText("ok")
            log("typed ok")
            try await Task.sleep(nanoseconds: 2_000_000_000)
            log("PASS")
            return true
        } catch {
            log("FAIL: \(error)")
            return false
        }
    }
}
