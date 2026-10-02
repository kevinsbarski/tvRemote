import Foundation

/// A TV the app has added. For Android TV the certificate fingerprint pins the TV's identity.
public struct PairedTV: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier: the Bonjour service name for Android TV, "roku:<serial>" for Roku.
    public var name: String
    public var host: String
    public var platform: TVPlatform
    public var certificateSHA256: Data?
    public var bluetoothMAC: String?
    /// User-chosen name; falls back to `name`.
    public var displayName: String?

    public var id: String { name }
    public var title: String {
        let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? name : trimmed
    }

    public init(name: String, host: String, platform: TVPlatform = .androidTV, certificateSHA256: Data?,
                bluetoothMAC: String? = nil, displayName: String? = nil) {
        self.name = name
        self.host = host
        self.platform = platform
        self.certificateSHA256 = certificateSHA256
        self.bluetoothMAC = bluetoothMAC
        self.displayName = displayName
    }

    private enum CodingKeys: String, CodingKey {
        case name, host, platform, certificateSHA256, bluetoothMAC, displayName
    }

    // TVs saved before multi-platform support have no `platform`; they are Android TVs.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        platform = try c.decodeIfPresent(TVPlatform.self, forKey: .platform) ?? .androidTV
        certificateSHA256 = try c.decodeIfPresent(Data.self, forKey: .certificateSHA256)
        bluetoothMAC = try c.decodeIfPresent(String.self, forKey: .bluetoothMAC)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
    }
}
