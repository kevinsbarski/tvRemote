import Foundation
import TVRemoteKit

/// A launcher button. `link` is what the TV opens: a deep link on Android TV, a channel ID on Roku.
struct AppShortcut: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var link: String
    var icon: String = "app.fill"
    /// Android package, used only to show a friendly name for the foreground app.
    var package: String?

    static let icons = [
        "play.rectangle.fill", "play.tv.fill", "tv.fill", "music.note", "sparkles", "film.fill",
        "gamecontroller.fill", "globe", "photo.fill", "cart.fill", "figure.run", "app.fill",
    ]

    static func defaults(for platform: TVPlatform) -> [AppShortcut] {
        switch platform {
        case .androidTV: androidDefaults
        case .roku: rokuDefaults
        case .samsung: samsungDefaults
        case .lg: lgDefaults
        }
    }

    /// Links verified on the TCL Google TV.
    static let androidDefaults: [AppShortcut] = [
        AppShortcut(name: "YouTube", link: "https://www.youtube.com", icon: "play.rectangle.fill", package: "com.google.android.youtube.tv"),
        AppShortcut(name: "Netflix", link: "https://www.netflix.com/title.*", icon: "film.fill", package: "com.netflix.ninja"),
        AppShortcut(name: "Disney+", link: "https://www.disneyplus.com", icon: "sparkles", package: "com.disney.disneyplus"),
        AppShortcut(name: "Prime Video", link: "https://app.primevideo.com", icon: "play.tv.fill", package: "com.amazon.amazonvideo.livingroom"),
        AppShortcut(name: "Spotify", link: "spotify://", icon: "music.note", package: "com.spotify.tv.android"),
        AppShortcut(name: "Stremio", link: "stremio:///", icon: "play.circle.fill", package: "com.stremio.one"),
        AppShortcut(name: "Apple TV", link: "https://tv.apple.com", icon: "tv.fill", package: "com.apple.atve.androidtv.appletv"),
        AppShortcut(name: "Crunchyroll", link: "crunchyroll://", icon: "sparkles.tv.fill", package: "com.crunchyroll.crunchyroid"),
    ]

    /// Well-known Roku channel IDs. Not verified on a real Roku; the editor can
    /// replace them with the IDs reported by the TV itself.
    static let rokuDefaults: [AppShortcut] = [
        AppShortcut(name: "YouTube", link: "837", icon: "play.rectangle.fill"),
        AppShortcut(name: "Netflix", link: "12", icon: "film.fill"),
        AppShortcut(name: "Prime Video", link: "13", icon: "play.tv.fill"),
        AppShortcut(name: "Disney+", link: "291097", icon: "sparkles"),
        AppShortcut(name: "Hulu", link: "2285", icon: "tv.fill"),
        AppShortcut(name: "Apple TV", link: "551012", icon: "tv.fill"),
        AppShortcut(name: "Spotify", link: "22297", icon: "music.note"),
        AppShortcut(name: "Crunchyroll", link: "2595", icon: "sparkles.tv.fill"),
    ]

    /// Well-known Samsung Tizen app IDs. Not verified on a real Samsung.
    static let samsungDefaults: [AppShortcut] = [
        AppShortcut(name: "YouTube", link: "111299001912", icon: "play.rectangle.fill"),
        AppShortcut(name: "Netflix", link: "3201907018807", icon: "film.fill"),
        AppShortcut(name: "Prime Video", link: "3201910019365", icon: "play.tv.fill"),
        AppShortcut(name: "Disney+", link: "3201901017640", icon: "sparkles"),
        AppShortcut(name: "Apple TV", link: "3201807016597", icon: "tv.fill"),
        AppShortcut(name: "Spotify", link: "3201606009684", icon: "music.note"),
    ]

    /// Well-known LG webOS app IDs. Not verified on a real LG.
    static let lgDefaults: [AppShortcut] = [
        AppShortcut(name: "YouTube", link: "youtube.leanback.v4", icon: "play.rectangle.fill"),
        AppShortcut(name: "Netflix", link: "netflix", icon: "film.fill"),
        AppShortcut(name: "Prime Video", link: "amazon", icon: "play.tv.fill"),
        AppShortcut(name: "Disney+", link: "com.disney.disneyplus-prod", icon: "sparkles"),
        AppShortcut(name: "Apple TV", link: "com.apple.appletv", icon: "tv.fill"),
        AppShortcut(name: "Spotify", link: "spotify-beehive", icon: "music.note"),
    ]

    /// Readable name for the foreground app: Android reports a package, Roku a name, LG an app ID.
    static func friendlyName(for package: String) -> String {
        if package.contains("launcher") || package == "Roku" || package == "com.webos.app.home" { return "Home" }
        if package == "com.android.tv.settings" { return "Settings" }
        return androidDefaults.first { $0.package == package }?.name ?? package.split(separator: ".").last.map(String.init) ?? package
    }
}
