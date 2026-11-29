import Foundation

enum Unknown {
    static let artist = "Unknown Artist"
    static let album = "Unknown Album"
    static let genre = "No Genre"
}

struct Genre: Identifiable, Hashable {
    let name: String
    let tracks: [Track]

    var id: String { name }
}

struct LibraryFolder: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var bookmark: Data
}

struct Track: Codable, Identifiable, Hashable {
    let id: UUID
    var folderID: UUID
    var relativePath: String
    var title: String
    var artist: String
    var albumArtist: String
    var album: String
    var year: String
    var trackNumber: Int
    var discNumber: Int
    var duration: Double
    var sampleRate: Int
    var bitsPerSample: Int
    var artworkKey: String
    /// Optional so libraries saved without this data still load.
    var bitrateKbps: Int?
    var genres: [String]?
    /// All the track's artists (multiple tags). `artist` is the display version, joined with commas.
    var artists: [String]?
    var albumArtists: [String]?
    var hasLyrics: Bool?
    // Only for tracks from a Subsonic server (nil for local ones).
    var serverID: UUID? = nil
    var remoteID: String? = nil
    /// File format (flac, mp3, opus, aac, alac…). nil in old libraries: FLAC.
    var suffix: String? = nil
    var coverID: String? = nil

    var codecText: String {
        // A .m4a from a server can be AAC or ALAC; with no bit depth and a low bitrate it's AAC.
        if suffix?.lowercased() == "m4a", bitsPerSample == 0, (bitrateKbps ?? 0) <= 512 { return "AAC" }
        return suffix?.uppercased() ?? "FLAC"
    }

    var sampleRateText: String? {
        guard sampleRate > 0 else { return nil }
        let khz = Double(sampleRate) / 1000
        return khz.formatted(.number.precision(.fractionLength(0...1))) + " kHz"
    }

    var bitDepthText: String? {
        bitsPerSample > 0 ? "\(bitsPerSample) bit" : nil
    }

    var bitrateText: String? {
        guard let kbps = bitrateKbps, kbps > 0 else { return nil }
        return "\(kbps) kbps"
    }

    var formatDescription: String {
        [codecText, sampleRateText, bitDepthText, bitrateText]
            .compactMap { $0 }
            .joined(separator: " • ")
    }
}

struct Album: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    /// Album artists separately; the album appears under each one in the Artists tab.
    let artistNames: [String]
    let year: String
    let artworkKey: String
    let tracks: [Track]

    var totalDuration: Double { tracks.reduce(0) { $0 + $1.duration } }
}

struct Artist: Identifiable, Hashable {
    let name: String
    let albums: [Album]

    var id: String { name }
    var trackCount: Int { albums.reduce(0) { $0 + $1.tracks.count } }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded())
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%d:%02d", m, s)
}
