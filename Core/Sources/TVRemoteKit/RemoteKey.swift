import Foundation

/// Brand-neutral remote keys. Each driver maps them to its own protocol;
/// a key a platform does not have is silently ignored by that driver.
public enum RemoteKey: String, CaseIterable, Sendable {
    case home, back
    case up, down, left, right, center
    case volumeUp, volumeDown, volumeMute
    case power, wakeup, sleep
    case playPause, stop, next, previous, rewind, fastForward
    case channelUp, channelDown
    case menu, info, search, enter, delete
    case settings, guide, tv, tvInput
    case digit0, digit1, digit2, digit3, digit4, digit5, digit6, digit7, digit8, digit9

    public init?(name: String) {
        let n = name.lowercased()
        guard let k = RemoteKey.allCases.first(where: { $0.rawValue.lowercased() == n }) else { return nil }
        self = k
    }

    var digitValue: Int? {
        guard rawValue.hasPrefix("digit") else { return nil }
        return Int(rawValue.dropFirst(5))
    }
}

public enum KeyDirection: Sendable {
    case startLong, endLong, short
}
