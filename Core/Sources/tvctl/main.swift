import Foundation
import TVRemoteKit
import Security

setbuf(stdout, nil)
let args = Array(CommandLine.arguments.dropFirst())
let storePath = NSString(string: "~/.tvctl.json").expandingTildeInPath

func loadPins() -> [String: Data] {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: storePath)),
          let m = try? JSONDecoder().decode([String: Data].self, from: d) else { return [:] }
    return m
}
func savePin(host: String, pin: Data) {
    var m = loadPins(); m[host] = pin
    try? JSONEncoder().encode(m).write(to: URL(fileURLWithPath: storePath))
}
func fail(_ s: String) -> Never { print("error: \(s)"); exit(1) }

guard let cmd = args.first else {
    print("usage: tvctl discover | scan [hosts...] | pair <ip> [codefile] | key|listen|text|app|apps <ip | roku:ip | samsung:ip | lg:ip> ...")
    exit(2)
}

do {
    switch cmd {
    case "discover":
        let d = TVDiscovery()
        d.start { list in
            for tv in list { print("\(tv.name)  \(tv.host ?? "resolving...")  bt=\(tv.bluetoothMAC ?? "-")") }
            print("--")
        }
        try await Task.sleep(nanoseconds: 5_000_000_000)

    case "identity":
        let id = try IdentityStore.loadOrCreate(label: "tvctl")
        var cert: SecCertificate?
        SecIdentityCopyCertificate(id.identity, &cert)
        print("modulus bytes: \(id.modulus.count), exponent: \(id.exponent.map { String(format: "%02x", $0) }.joined())")
        print("cert: \(cert.map { SecCertificateCopySubjectSummary($0) as String? ?? "?" } ?? "none")")
        if let key = { () -> SecKey? in var k: SecKey?; SecIdentityCopyPrivateKey(id.identity, &k); return k }() {
            var err: Unmanaged<CFError>?
            let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("x".utf8) as CFData, &err)
            print("sign test:", sig != nil ? "ok" : "FAILED \(String(describing: err?.takeRetainedValue()))")
        }

    case "pair":
        guard args.count >= 2 else { fail("pair <ip> [codefile]") }
        let host = args[1]
        let identity = try IdentityStore.loadOrCreate(label: "tvctl")
        let client = PairingClient(host: host, identity: identity)
        try await client.begin(clientName: "tvctl")
        print("Pairing started. Read the code on the TV screen.")
        var code = ""
        if args.count >= 3 {
            while code.isEmpty {
                if let s = try? String(contentsOfFile: args[2], encoding: .utf8) { code = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        } else {
            print("Code: ", terminator: "")
            code = readLine() ?? ""
        }
        let pin = try await client.finish(code: code)
        savePin(host: host, pin: pin)
        print("PAIRED. cert sha256 = \(pin.map { String(format: "%02x", $0) }.joined())")

    case "lg-probe":
        // tvctl lg-probe <ip> [port]
        let tv = await LGAPI.probe(host: args[1], port: args.count > 2 ? Int(args[2]) ?? LGAPI.securePort : LGAPI.securePort)
        print(tv.map { "\($0.name)  \($0.host ?? "?")  \($0.id)" } ?? "no LG TV")

    case "scan":
        // Optional explicit hosts, e.g. `tvctl scan 127.0.0.1`; default is the local /24.
        let found = args.count > 1 ? await LANScanner.scan(hosts: Array(args.dropFirst())) : await LANScanner.scan()
        if found.isEmpty { print("no Roku, Samsung or LG TV found") }
        for tv in found { print("\(tv.name)  \(tv.host ?? "?")  \(tv.id)") }

    case "key", "listen", "text", "app", "apps", "smoke":
        // Target is "<ip>" for Android TV, or "roku:<ip>", "samsung:<ip>", "lg:<ip>".
        guard args.count >= 2 else { fail("\(cmd) <ip | roku:ip | samsung:ip | lg:ip> ...") }
        let target = args[1]
        let driver: TVDriver
        let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
        let tokenKey = "token:\(target)"
        let token = loadPins()[tokenKey].flatMap { String(data: $0, encoding: .utf8) }
        switch parts.count == 2 ? parts[0] : "" {
        case "roku": driver = RokuDriver(host: parts[1])
        case "samsung": driver = SamsungDriver(host: parts[1], token: token, pinnedSHA256: loadPins()[target])
        case "lg":
            // "lg:<ip>" or "lg:<ip>:<port>" (port only for the fake TV)
            let hp = parts[1].split(separator: ":").map(String.init)
            driver = LGDriver(host: hp[0], clientKey: token, pinnedSHA256: loadPins()[target],
                              port: hp.count > 1 ? Int(hp[1]) ?? LGAPI.securePort : LGAPI.securePort)
        default:
            let identity = try IdentityStore.loadOrCreate(label: "tvctl")
            driver = AndroidTVDriver(host: target, identity: identity, pinnedSHA256: loadPins()[target])
        }
        if cmd == "smoke" {
            let start = Date()
            exit(await DriverSmokeTest.run(driver) { print(String(format: "%5.2fs ", Date().timeIntervalSince(start)) + $0) } ? 0 : 1)
        }
        let events = Task { for await e in driver.events { print("event: \(e)") } }
        try await driver.connect()
        if let result = driver.pairingResult {
            if let t = result.token { savePin(host: tokenKey, pin: Data(t.utf8)); print("saved new token") }
            if let fp = result.certificateSHA256 { savePin(host: target, pin: fp) }
        }
        print("connected")
        switch cmd {
        case "key":
            for name in args.dropFirst(2) {
                guard let k = RemoteKey(name: name) else { fail("unknown key \(name)") }
                driver.send(k)
                print("sent \(k)")
                try await Task.sleep(nanoseconds: 700_000_000)
            }
        case "text":
            driver.sendText(args[2]); try await Task.sleep(nanoseconds: 1_500_000_000)
        case "app":
            driver.launch(args[2]); try await Task.sleep(nanoseconds: 6_000_000_000)
        case "apps":
            for app in try await driver.installedApps() { print("\(app.id)\t\(app.name)") }
        default:
            try await Task.sleep(nanoseconds: UInt64((Double(args.count > 2 ? args[2] : "10") ?? 10) * 1_000_000_000))
        }
        driver.disconnect()
        _ = events

    default:
        fail("unknown command \(cmd)")
    }
} catch {
    fail("\(error.localizedDescription) [\(error)]")
}
