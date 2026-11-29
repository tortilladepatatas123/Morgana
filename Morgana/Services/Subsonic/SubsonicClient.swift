import Foundation
import CryptoKit

/// How to authenticate with the server.
enum SubsonicAuthMode: String, Codable, CaseIterable, Identifiable {
    /// Token = md5(password + salt). The recommended one (API 1.13 or later).
    case token
    /// API key (OpenSubsonic extension).
    case apiKey
    /// Hex-encoded password, for servers that don't support tokens (e.g. with LDAP).
    case password

    var id: String { rawValue }

    var title: String {
        switch self {
        case .token: return "Username and password"
        case .apiKey: return "API key"
        case .password: return "Compatibility (LDAP)"
        }
    }
}

enum SubsonicError: LocalizedError {
    case badURL
    case http(Int)
    case server(code: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .badURL: return "The server address is not valid."
        case .http(let code): return "The server responded with HTTP error \(code)."
        case .server(let code, let message): return "The server returned error \(code): \(message)"
        case .invalidResponse: return "The server's response isn't from a Subsonic API."
        }
    }
}

/// Subsonic / OpenSubsonic API client for a specific server address.
struct SubsonicClient: Sendable {
    let baseURL: URL
    let username: String
    let secret: String
    let authMode: SubsonicAuthMode

    private static let apiVersion = "1.16.1"
    private static let clientName = "Morgana"

    // MARK: - Addresses

    private func authItems() -> [(String, String)] {
        var items: [(String, String)] = [("v", Self.apiVersion), ("c", Self.clientName), ("f", "json")]
        switch authMode {
        case .apiKey:
            // With an API key the username must not be sent.
            items.append(("apiKey", secret))
        case .token:
            let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let digest = Insecure.MD5.hash(data: Data((secret + salt).utf8))
            let token = digest.map { String(format: "%02x", $0) }.joined()
            items += [("u", username), ("t", token), ("s", salt)]
        case .password:
            let hex = Data(secret.utf8).map { String(format: "%02x", $0) }.joined()
            items += [("u", username), ("p", "enc:" + hex)]
        }
        return items
    }

    /// `URLComponents` doesn't encode "+", so the query is encoded by hand.
    private static func encode(_ items: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return items.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        .joined(separator: "&")
    }

    private func endpoint(_ name: String) -> String {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return "\(base)/rest/\(name).view"
    }

    func url(_ name: String, _ params: [(String, String)] = []) -> URL? {
        URL(string: endpoint(name) + "?" + Self.encode(authItems() + params))
    }

    /// A song's audio. A nil `maxBitRate` requests the original file; with a value, MP3 at that maximum.
    func streamURL(songID: String, maxBitRate: Int?) -> URL? {
        if let maxBitRate {
            return url("stream", [("id", songID), ("format", "mp3"), ("maxBitRate", String(maxBitRate))])
        }
        return url("stream", [("id", songID), ("format", "raw")])
    }

    func downloadURL(songID: String) -> URL? {
        url("download", [("id", songID)])
    }

    func coverArtURL(id: String, size: Int) -> URL? {
        url("getCoverArt", [("id", id), ("size", String(size))])
    }

    // MARK: - Requests

    /// API call. Sent via POST so long lists don't blow up the URL.
    private func call<T: Decodable>(
        _ name: String,
        _ params: [(String, String)] = [],
        as type: T.Type,
        timeout: TimeInterval = 60
    ) async throws -> T {
        guard let url = URL(string: endpoint(name)) else { throw SubsonicError.badURL }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.encode(authItems() + params).utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SubsonicError.http(http.statusCode)
        }
        let decoder = JSONDecoder()
        guard let status = try? decoder.decode(Envelope<StatusBody>.self, from: data) else {
            throw SubsonicError.invalidResponse
        }
        if status.response.status != "ok" {
            let error = status.response.error
            throw SubsonicError.server(code: error?.code ?? 0, message: error?.message ?? "Unknown error")
        }
        return try decoder.decode(Envelope<T>.self, from: data).response
    }

    private func send(_ name: String, _ params: [(String, String)] = []) async throws {
        _ = try await call(name, params, as: StatusBody.self)
    }

    func ping(timeout: TimeInterval = 8) async throws {
        _ = try await call("ping", as: StatusBody.self, timeout: timeout)
    }

    // MARK: - Library

    /// All the server's songs. First tries `search3` with an empty search (fast,
    /// supported by Navidrome and OpenSubsonic servers); if it returns nothing, goes through the albums.
    func allSongs(progress: @escaping @Sendable (String) -> Void) async throws -> [SubsonicSong] {
        var songs: [SubsonicSong] = []
        var seen = Set<String>()
        var offset = 0
        do {
            while true {
                try Task.checkCancellation()
                let body = try await call("search3", [
                    ("query", ""), ("artistCount", "0"), ("albumCount", "0"),
                    ("songCount", "500"), ("songOffset", String(offset))
                ], as: Search3Body.self)
                let page = body.searchResult3?.song ?? []
                let fresh = page.filter { seen.insert($0.id).inserted }
                if fresh.isEmpty { break }
                songs += fresh
                offset += page.count
                progress("Syncing… \(songs.count) songs")
            }
        } catch let error as SubsonicError {
            // An error halfway through pagination must not leave the library incomplete.
            if !songs.isEmpty { throw error }
        }
        if !songs.isEmpty { return songs }
        return try await songsByAlbum(progress: progress)
    }

    private func songsByAlbum(progress: @escaping @Sendable (String) -> Void) async throws -> [SubsonicSong] {
        var albumIDs: [String] = []
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let body = try await call("getAlbumList2", [
                ("type", "alphabeticalByName"), ("size", "500"), ("offset", String(offset))
            ], as: AlbumListBody.self)
            let page = body.albumList2?.album ?? []
            let fresh = page.map { $0.id }.filter { seen.insert($0).inserted }
            if fresh.isEmpty { break }
            albumIDs += fresh
            offset += page.count
        }

        var songs: [SubsonicSong] = []
        var done = 0
        // Four at a time, so as not to overload the server.
        for start in stride(from: 0, to: albumIDs.count, by: 4) {
            let chunk = Array(albumIDs[start..<min(start + 4, albumIDs.count)])
            let results = try await withThrowingTaskGroup(of: [SubsonicSong].self) { group -> [[SubsonicSong]] in
                for id in chunk {
                    group.addTask { try await self.albumSongs(id: id) }
                }
                var collected: [[SubsonicSong]] = []
                for try await list in group { collected.append(list) }
                return collected
            }
            songs += results.flatMap { $0 }
            done += chunk.count
            progress("Syncing… \(done) of \(albumIDs.count) albums")
        }
        return songs
    }

    private func albumSongs(id: String) async throws -> [SubsonicSong] {
        try await call("getAlbum", [("id", id)], as: AlbumBody.self).album?.song ?? []
    }

    // MARK: - Favorites and playlists

    func starredSongs() async throws -> [SubsonicSong] {
        try await call("getStarred2", as: StarredBody.self).starred2?.song ?? []
    }

    func setStarred(_ starred: Bool, songIDs: [String]) async throws {
        // In batches, to avoid sending huge requests.
        for start in stride(from: 0, to: songIDs.count, by: 100) {
            let chunk = songIDs[start..<min(start + 100, songIDs.count)]
            try await send(starred ? "star" : "unstar", chunk.map { ("id", $0) })
        }
    }

    func playlists() async throws -> [SubsonicPlaylist] {
        try await call("getPlaylists", as: PlaylistsBody.self).playlists?.playlist ?? []
    }

    func playlist(id: String) async throws -> SubsonicPlaylist {
        guard let playlist = try await call("getPlaylist", [("id", id)], as: PlaylistBody.self).playlist else {
            throw SubsonicError.invalidResponse
        }
        return playlist
    }

    func createPlaylist(name: String, songIDs: [String]) async throws {
        try await send("createPlaylist", [("name", name)] + songIDs.map { ("songId", $0) })
    }

    /// Replaces the whole contents of a playlist (used to remove and reorder).
    func replacePlaylist(id: String, songIDs: [String], previousCount: Int) async throws {
        if songIDs.isEmpty {
            let indexes = (0..<previousCount).map { ("songIndexToRemove", String($0)) }
            try await send("updatePlaylist", [("playlistId", id)] + indexes)
        } else {
            try await send("createPlaylist", [("playlistId", id)] + songIDs.map { ("songId", $0) })
        }
    }

    func addToPlaylist(id: String, songIDs: [String]) async throws {
        try await send("updatePlaylist", [("playlistId", id)] + songIDs.map { ("songIdToAdd", $0) })
    }

    func renamePlaylist(id: String, name: String) async throws {
        try await send("updatePlaylist", [("playlistId", id), ("name", name)])
    }

    func deletePlaylist(id: String) async throws {
        try await send("deletePlaylist", [("id", id)])
    }

    // MARK: - Lyrics and plays

    /// Lyrics in LRC format (if synced) or plain text.
    func lyrics(songID: String, artist: String, title: String) async throws -> String? {
        // OpenSubsonic "songLyrics" extension. If the server lacks it, the old method is tried.
        if let body = try? await call("getLyricsBySongId", [("id", songID), ("enhanced", "true")], as: StructuredLyricsBody.self),
           let list = body.lyricsList?.structuredLyrics,
           // With `enhanced`, translations and transliterations may come: the main one is preferred.
           case let main = list.filter({ ($0.kind ?? "main") == "main" }),
           let best = main.first(where: { $0.synced == true }) ?? main.first ?? list.first,
           let lines = best.line, !lines.isEmpty {
            return Self.lrc(from: best, lines: lines)
        }
        let body = try await call("getLyrics", [("artist", artist), ("title", title)], as: LyricsBody.self)
        guard let value = body.lyrics?.value, !value.isEmpty else { return nil }
        return value
    }

    /// Converts structured lyrics to LRC; if there are per-word timings, to "enhanced" LRC.
    private static func lrc(from lyrics: StructuredLyricsBody.Lyrics, lines: [StructuredLyricsBody.Line]) -> String {
        guard lyrics.synced == true else {
            return lines.map { $0.value ?? "" }.joined(separator: "\n")
        }
        let offset = Double(lyrics.offset ?? 0)
        func stamp(_ milliseconds: Int) -> String {
            let hundredths = Int((max(Double(milliseconds) - offset, 0) / 10).rounded())
            return String(format: "%02d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
        }

        var cueLines: [Int: StructuredLyricsBody.CueLine] = [:]
        for cueLine in lyrics.cueLine ?? [] where cueLines[cueLine.index] == nil {
            cueLines[cueLine.index] = cueLine
        }

        return lines.enumerated().map { index, line -> String in
            var text = line.value ?? ""
            guard let start = line.start else { return text }

            if let cueLine = cueLines[index], let value = cueLine.value, let cues = cueLine.cue, !cues.isEmpty {
                // `byteStart` values are positions in the text's UTF-8 bytes.
                let bytes = Array(value.utf8)
                var marked = ""
                var previous = 0
                for cue in cues {
                    guard let time = cue.start, let at = cue.byteStart, at >= previous, at < bytes.count else { continue }
                    marked += String(decoding: bytes[previous..<at], as: UTF8.self) + "<\(stamp(time))>"
                    previous = at
                }
                marked += String(decoding: bytes[previous...], as: UTF8.self)
                if let last = cues.last?.end { marked += "<\(stamp(last))>" }
                text = marked
            }
            return "[\(stamp(start))]" + text
        }
        .joined(separator: "\n")
    }

    /// `submission` false reports "now listening"; true records the play.
    func scrobble(songID: String, date: Date, submission: Bool) async throws {
        try await send("scrobble", [
            ("id", songID),
            ("time", String(Int64(date.timeIntervalSince1970 * 1000))),
            ("submission", submission ? "true" : "false")
        ])
    }
}
