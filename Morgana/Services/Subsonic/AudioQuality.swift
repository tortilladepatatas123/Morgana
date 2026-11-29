import Foundation

/// Quality requested from the server. The value is the maximum in kbps; 0 is the original file.
enum AudioQuality: Int, CaseIterable, Identifiable {
    case original = 0
    case mp3320 = 320
    case mp3256 = 256
    case mp3192 = 192
    case mp3128 = 128
    case mp396 = 96

    var id: Int { rawValue }

    var title: String {
        self == .original ? "Original" : "MP3 \(rawValue) kbps"
    }

    /// Formats that iOS plays as is; the rest are requested converted from the server.
    private static let playable: Set<String> = ["flac", "mp3", "m4a", "m4b", "mp4", "aac", "alac", "opus", "wav", "aif", "aiff", "caf"]

    /// Maximum kbps to request for a track, or nil if the original file works.
    func transcodeBitRate(for track: Track) -> Int? {
        let suffix = (track.suffix ?? "flac").lowercased()
        guard Self.playable.contains(suffix) else {
            return self == .original ? 320 : rawValue
        }
        if self == .original { return nil }
        // A lossy file that is already under the limit isn't converted again.
        let lossless: Set<String> = ["flac", "alac", "wav", "aif", "aiff", "caf"]
        if !lossless.contains(suffix), let kbps = track.bitrateKbps, kbps > 0, kbps <= rawValue { return nil }
        return rawValue
    }
}

/// Preference keys related to servers.
enum Preferences {
    static let wifiQuality = "quality.wifi"
    static let cellularQuality = "quality.cellular"
    static let downloadQuality = "quality.download"
    static let cellularDownloads = "download.cellular"
    static let scrobble = "scrobble.enabled"

    static func quality(_ key: String) -> AudioQuality {
        AudioQuality(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .original
    }

    static var allowsCellularDownloads: Bool {
        UserDefaults.standard.bool(forKey: cellularDownloads)
    }

    static var scrobbleEnabled: Bool {
        UserDefaults.standard.object(forKey: scrobble) as? Bool ?? true
    }
}
