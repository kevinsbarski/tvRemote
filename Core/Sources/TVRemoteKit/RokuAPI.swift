import Foundation

/// Fields from `GET /query/device-info`.
public struct RokuDeviceInfo: Sendable, Equatable {
    public let serial: String
    public let name: String
    public let model: String
    public let isTV: Bool
    public let powerMode: String

    /// "PowerOn" means the screen is on; "DisplayOff" / "Ready" are standby states.
    public var isPoweredOn: Bool { powerMode.isEmpty || powerMode == "PowerOn" }
    public var stableID: String { "roku:\(serial)" }

    init(fields f: [String: String]) {
        serial = f["serial-number"] ?? f["device-id"] ?? f["udn"] ?? ""
        let candidates = [f["user-device-name"], f["friendly-device-name"], f["default-device-name"], f["model-name"]]
        name = candidates.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "Roku"
        model = f["model-name"] ?? ""
        isTV = f["is-tv"] == "true"
        powerMode = f["power-mode"] ?? ""
    }
}

/// Roku External Control Protocol over plain HTTP on port 8060.
/// https://developer.roku.com/dev/docs/external-control-api
public enum RokuAPI {
    static let port = 8060

    static func url(_ host: String, _ path: String) -> URL? {
        URL(string: "http://\(host):\(port)/\(path)")
    }

    static func makeSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }

    static func get(_ session: URLSession, _ host: String, _ path: String) async throws -> Data {
        guard let url = url(host, path) else { throw TVError.protocolViolation("bad address \(host)") }
        let (data, response) = try await session.data(from: url)
        try check(response)
        return data
    }

    static func post(_ session: URLSession, _ host: String, _ path: String) async throws {
        guard let url = url(host, path) else { throw TVError.protocolViolation("bad address \(host)") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let (_, response) = try await session.upload(for: request, from: Data())
        try check(response)
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403: throw TVError.rokuControlDisabled
        default: throw TVError.http(http.statusCode)
        }
    }

    static func deviceInfo(_ session: URLSession, host: String) async throws -> RokuDeviceInfo {
        let data = try await get(session, host, "query/device-info")
        let parsed = RokuXML.parse(data)
        guard parsed.root == "device-info" else { throw TVError.protocolViolation("not a Roku") }
        return RokuDeviceInfo(fields: parsed.fields)
    }

    /// Quick check used by discovery and manual add.
    public static func probe(host: String, timeout: TimeInterval = 1.5) async -> RokuDeviceInfo? {
        let session = makeSession(timeout: timeout)
        defer { session.finishTasksAndInvalidate() }
        return try? await deviceInfo(session, host: host)
    }

    /// ECP key names. Nil for keys Roku does not have.
    static func keyName(_ key: RemoteKey) -> String? {
        if let d = key.digitValue { return "Lit_\(d)" }
        switch key {
        case .home: return "Home"
        case .back: return "Back"
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        case .center: return "Select"
        case .volumeUp: return "VolumeUp"
        case .volumeDown: return "VolumeDown"
        case .volumeMute: return "VolumeMute"
        case .power: return "Power"
        case .wakeup: return "PowerOn"
        case .sleep: return "PowerOff"
        case .playPause: return "Play"
        case .rewind: return "Rev"
        case .fastForward: return "Fwd"
        case .channelUp: return "ChannelUp"
        case .channelDown: return "ChannelDown"
        case .menu, .info: return "Info"
        case .search: return "Search"
        case .enter: return "Enter"
        case .delete: return "Backspace"
        case .tvInput: return "InputTuner"
        case .previous: return "InstantReplay"
        default: return nil
        }
    }

    /// `Lit_` key for one character, URL-encoded as the ECP docs require for non-ASCII.
    static func literal(_ ch: Character) -> String {
        let allowed = CharacterSet.alphanumerics.subtracting(CharacterSet(charactersIn: "\u{80}"..."\u{10FFFF}"))
        let encoded = String(ch).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "Lit_\(encoded)"
    }

    /// Keystrokes that turn the field from `old` into `new`: backspaces, then typed characters.
    static func textEdits(from old: String, to new: String) -> [String] {
        let common = zip(old, new).prefix { $0 == $1 }.count
        let deletes = Array(repeating: "Backspace", count: old.count - common)
        return deletes + new.dropFirst(common).map(literal)
    }
}

/// Flat XML reader for ECP responses: element text by name, plus every `<app>` element.
struct RokuXML {
    var root = ""
    var fields: [String: String] = [:]
    var apps: [InstalledApp] = []

    static func parse(_ data: Data) -> RokuXML {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.result
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var result = RokuXML()
        private var text = ""
        private var appID: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if result.root.isEmpty { result.root = name }
            text = ""
            if name == "app" { appID = attributes["id"] ?? "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "app" {
                result.apps.append(InstalledApp(id: appID ?? "", name: value))
                appID = nil
            } else if result.fields[name] == nil {
                result.fields[name] = value
            }
            text = ""
        }
    }
}
