import Foundation

/// Lyrics of any track: from the files if local; from the server (with a copy on disk) if remote.
enum LyricsService {
    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func load(track: Track, localURL: URL?, client: SubsonicClient?) async -> LyricsContent? {
        guard track.serverID != nil else {
            guard let localURL else { return nil }
            return await Lyrics.loadContent(from: localURL)
        }

        let cache = directory.appendingPathComponent(track.id.uuidString + ".lrc")
        var raw: String?
        if let client, let songID = track.remoteID,
           let fresh = try? await client.lyrics(songID: songID, artist: track.artist, title: track.title) {
            raw = fresh
            try? Data(fresh.utf8).write(to: cache, options: .atomic)
        } else {
            raw = try? String(contentsOf: cache, encoding: .utf8)
        }
        guard let raw else { return nil }
        let content = Lyrics.parse(raw)
        return content.lines.isEmpty ? nil : content
    }
}
