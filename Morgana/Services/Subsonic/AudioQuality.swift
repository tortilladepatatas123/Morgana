import Foundation

/// Calidad pedida al servidor. El valor es el máximo en kbps; 0 es el archivo original.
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

    /// Formatos que iOS reproduce tal cual; el resto se pide convertido al servidor.
    private static let playable: Set<String> = ["flac", "mp3", "m4a", "m4b", "mp4", "aac", "alac", "opus", "wav", "aif", "aiff", "caf"]

    /// Máximo en kbps que hay que pedir para una pista, o nil si vale el archivo original.
    func transcodeBitRate(for track: Track) -> Int? {
        let suffix = (track.suffix ?? "flac").lowercased()
        guard Self.playable.contains(suffix) else {
            return self == .original ? 320 : rawValue
        }
        if self == .original { return nil }
        // Un archivo con pérdida que ya está por debajo del límite no se vuelve a convertir.
        let lossless: Set<String> = ["flac", "alac", "wav", "aif", "aiff", "caf"]
        if !lossless.contains(suffix), let kbps = track.bitrateKbps, kbps > 0, kbps <= rawValue { return nil }
        return rawValue
    }
}

/// Claves de las preferencias relacionadas con los servidores.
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
