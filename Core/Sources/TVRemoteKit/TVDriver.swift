import Foundation

public enum TVPlatform: String, Codable, CaseIterable, Sendable {
    case androidTV
    case roku
    case samsung
    case lg

    public var displayName: String {
        switch self {
        case .androidTV: "Android TV"
        case .roku: "Roku"
        case .samsung: "Samsung"
        case .lg: "LG webOS"
        }
    }

    /// How a new TV of this platform is added.
    public var pairing: PairingStyle {
        switch self {
        case .androidTV: .codeOnTV
        case .roku: .none
        case .samsung, .lg: .approveOnTV
        }
    }
}

public enum PairingStyle: Sendable {
    /// Nothing to approve (Roku).
    case none
    /// The TV shows a code to type on the phone (Android TV).
    case codeOnTV
    /// The TV asks the user to allow the phone (Samsung, LG); the TV returns a token.
    case approveOnTV
}

/// What an approve-on-TV connection produced, to be saved for later connections.
public struct PairingResult: Sendable {
    public let token: String?
    public let certificateSHA256: Data?
}

public enum TVCapability: Sendable {
    case keys, appLaunch, textInput, volumeLevel, powerState, currentApp, installedApps
}

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One connection to one TV. Commands go out through the methods; TV state
/// comes back on `events`. Implementations must be safe to call from any thread.
public protocol TVDriver: AnyObject, Sendable {
    var platform: TVPlatform { get }
    var capabilities: Set<TVCapability> { get }
    var events: AsyncStream<RemoteEvent> { get }

    /// Returns once the TV is ready for commands.
    func connect() async throws
    func disconnect()
    func send(_ key: RemoteKey, direction: KeyDirection)
    /// Opens an app. The target is platform specific: a deep link on Android TV, a channel ID on Roku.
    func launch(_ target: String)
    /// Sets the text of the focused text field on the TV.
    func sendText(_ text: String)
    func installedApps() async throws -> [InstalledApp]
    /// Set after `connect()` when the TV issued a new token or presented a certificate to pin.
    var pairingResult: PairingResult? { get }
}

extension TVDriver {
    public func send(_ key: RemoteKey) { send(key, direction: .short) }
    public var pairingResult: PairingResult? { nil }
}

public enum TVDrivers {
    /// Builds the driver for a TV. Android TV needs the client identity from the Keychain;
    /// Samsung and LG need the token they issued (nil starts a new approval on the TV).
    public static func make(for tv: PairedTV, token: String?, identityLabel: String = IdentityStore.defaultLabel) throws -> TVDriver {
        switch tv.platform {
        case .androidTV:
            let identity = try IdentityStore.loadOrCreate(label: identityLabel)
            return AndroidTVDriver(host: tv.host, identity: identity, pinnedSHA256: tv.certificateSHA256)
        case .roku:
            return RokuDriver(host: tv.host)
        case .samsung:
            return SamsungDriver(host: tv.host, token: token, pinnedSHA256: tv.certificateSHA256)
        case .lg:
            return LGDriver(host: tv.host, clientKey: token, pinnedSHA256: tv.certificateSHA256)
        }
    }
}
