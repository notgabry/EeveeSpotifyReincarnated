import Foundation

struct UnstreamOptions: Codable, Equatable {
    /// Master switch for the feature.
    var enabled: Bool
    /// Address of the person's own unstream server, e.g. http://192.168.1.10:8080.
    var serverURL: String
    var quality: UnstreamQuality
    /// Ask the server to embed lyrics into the saved file's tags.
    var embedLyrics: Bool
    /// Save a song whenever Spotify finishes downloading it for offline use.
    var autoWithSpotifyDownloads: Bool
    /// Save every song that plays for a while.
    var autoOnPlay: Bool
    /// Seconds a song must play before autoOnPlay saves it.
    var autoOnPlayDelay: Double
    /// Only talk to the server on Wi-Fi.
    var wifiOnly: Bool

    static let `default` = UnstreamOptions(
        enabled: false,
        serverURL: "",
        quality: .kbps320,
        embedLyrics: true,
        autoWithSpotifyDownloads: true,
        autoOnPlay: false,
        autoOnPlayDelay: 20,
        wifiOnly: false
    )

    init(enabled: Bool, serverURL: String, quality: UnstreamQuality, embedLyrics: Bool,
         autoWithSpotifyDownloads: Bool, autoOnPlay: Bool, autoOnPlayDelay: Double, wifiOnly: Bool) {
        self.enabled = enabled
        self.serverURL = serverURL
        self.quality = quality
        self.embedLyrics = embedLyrics
        self.autoWithSpotifyDownloads = autoWithSpotifyDownloads
        self.autoOnPlay = autoOnPlay
        self.autoOnPlayDelay = autoOnPlayDelay
        self.wifiOnly = wifiOnly
    }

    // Every field optional on decode, so adding a setting never resets the others.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled
        serverURL = (try? c.decode(String.self, forKey: .serverURL)) ?? d.serverURL
        quality = (try? c.decode(UnstreamQuality.self, forKey: .quality)) ?? d.quality
        embedLyrics = (try? c.decode(Bool.self, forKey: .embedLyrics)) ?? d.embedLyrics
        autoWithSpotifyDownloads = (try? c.decode(Bool.self, forKey: .autoWithSpotifyDownloads)) ?? d.autoWithSpotifyDownloads
        autoOnPlay = (try? c.decode(Bool.self, forKey: .autoOnPlay)) ?? d.autoOnPlay
        autoOnPlayDelay = (try? c.decode(Double.self, forKey: .autoOnPlayDelay)) ?? d.autoOnPlayDelay
        wifiOnly = (try? c.decode(Bool.self, forKey: .wifiOnly)) ?? d.wifiOnly
    }

    var baseURL: URL? { UnstreamAPI.normalizedBaseURL(serverURL) }
    var isUsable: Bool { enabled && baseURL != nil }
}
