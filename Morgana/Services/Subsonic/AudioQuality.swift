import Foundation

/// Quality requested from the server. The value is saved in preferences: 0 is the original file,
/// MP3 values are their kbps (as before), AAC adds 1000 and Opus 2000.
enum AudioQuality: Int, CaseIterable, Identifiable {
    case original = 0
    case opus192 = 2192
    case opus128 = 2128
    case opus96 = 2096
    case aac256 = 1256
    case aac192 = 1192
    case aac128 = 1128
    case mp3320 = 320
    case mp3256 = 256
    case mp3192 = 192
    case mp3128 = 128
    case mp396 = 96

    var id: Int { rawValue }

    var kbps: Int { rawValue % 1000 }

    /// Format name in the API (`format=`), which is also the file extension.
    var format: String {
        switch rawValue / 1000 {
        case 1: return "aac"
        case 2: return "opus"
        default: return "mp3"
        }
    }

    var title: String {
        self == .original ? "Original" : "\(format == "opus" ? "Opus" : format.uppercased()) \(kbps) kbps"
    }

    /// Conversion to request from the server.
    struct Transcode: Sendable {
        let format: String
        let kbps: Int
    }

    /// Formats that iOS plays as is; the rest are requested converted from the server.
    private static let playable: Set<String> = ["flac", "mp3", "m4a", "m4b", "mp4", "aac", "alac", "opus", "wav", "aif", "aiff", "caf"]

    /// Conversion needed for a track, or nil if the original file works.
    func transcode(for track: Track) -> Transcode? {
        let suffix = (track.suffix ?? "flac").lowercased()
        guard Self.playable.contains(suffix) else {
            return self == .original ? Transcode(format: "mp3", kbps: 320) : Transcode(format: format, kbps: kbps)
        }
        if self == .original { return nil }
        // A lossy file that is already under the limit isn't converted again.
        let lossless: Set<String> = ["flac", "alac", "wav", "aif", "aiff", "caf"]
        if !lossless.contains(suffix), let current = track.bitrateKbps, current > 0, current <= kbps { return nil }
        return Transcode(format: format, kbps: kbps)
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
