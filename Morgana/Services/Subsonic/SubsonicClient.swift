import Foundation
import CryptoKit

/// Forma de identificarse en el servidor.
enum SubsonicAuthMode: String, Codable, CaseIterable, Identifiable {
    /// Token = md5(contraseña + sal). Es la recomendada (API 1.13 o superior).
    case token
    /// Clave de API (extensión de OpenSubsonic).
    case apiKey
    /// Contraseña codificada en hexadecimal, para servidores que no admiten token (p. ej. con LDAP).
    case password

    var id: String { rawValue }

    var title: String {
        switch self {
        case .token: return "Usuario y contraseña"
        case .apiKey: return "Clave de API"
        case .password: return "Compatibilidad (LDAP)"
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
        case .badURL: return "La dirección del servidor no es válida."
        case .http(let code): return "El servidor respondió con el error HTTP \(code)."
        case .server(let code, let message): return "El servidor devolvió el error \(code): \(message)"
        case .invalidResponse: return "La respuesta del servidor no es de una API Subsonic."
        }
    }
}

/// Cliente de la API Subsonic / OpenSubsonic para una dirección concreta del servidor.
struct SubsonicClient: Sendable {
    let baseURL: URL
    let username: String
    let secret: String
    let authMode: SubsonicAuthMode

    private static let apiVersion = "1.16.1"
    private static let clientName = "Morgana"

    // MARK: - Direcciones

    private func authItems() -> [(String, String)] {
        var items: [(String, String)] = [("v", Self.apiVersion), ("c", Self.clientName), ("f", "json")]
        switch authMode {
        case .apiKey:
            // Con clave de API no se debe enviar el usuario.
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

    /// `URLComponents` no codifica el «+», así que la consulta se codifica a mano.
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

    /// Audio de una canción. `transcode` nil pide el archivo original.
    func streamURL(songID: String, transcode: AudioQuality.Transcode?) -> URL? {
        if let transcode {
            return url("stream", [("id", songID), ("format", transcode.format), ("maxBitRate", String(transcode.kbps))])
        }
        return url("stream", [("id", songID), ("format", "raw")])
    }

    func downloadURL(songID: String) -> URL? {
        url("download", [("id", songID)])
    }

    func coverArtURL(id: String, size: Int) -> URL? {
        url("getCoverArt", [("id", id), ("size", String(size))])
    }

    // MARK: - Peticiones

    /// Llamada a la API. Se envía por POST para que las listas largas no revienten la URL.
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
            throw SubsonicError.server(code: error?.code ?? 0, message: error?.message ?? "Error desconocido")
        }
        return try decoder.decode(Envelope<T>.self, from: data).response
    }

    private func send(_ name: String, _ params: [(String, String)] = []) async throws {
        _ = try await call(name, params, as: StatusBody.self)
    }

    func ping(timeout: TimeInterval = 8) async throws {
        _ = try await call("ping", as: StatusBody.self, timeout: timeout)
    }

    // MARK: - Biblioteca

    /// Todas las canciones del servidor. Primero prueba `search3` con la búsqueda vacía (rápido,
    /// lo admiten Navidrome y los servidores OpenSubsonic); si no devuelve nada, recorre los álbumes.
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
                progress("Sincronizando… \(songs.count) canciones")
            }
        } catch let error as SubsonicError {
            // Un error a mitad de la paginación no debe dejar la biblioteca incompleta.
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
        // De cuatro en cuatro, para no saturar el servidor.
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
            progress("Sincronizando… \(done) de \(albumIDs.count) álbumes")
        }
        return songs
    }

    private func albumSongs(id: String) async throws -> [SubsonicSong] {
        try await call("getAlbum", [("id", id)], as: AlbumBody.self).album?.song ?? []
    }

    // MARK: - Favoritos y listas

    func starredSongs() async throws -> [SubsonicSong] {
        try await call("getStarred2", as: StarredBody.self).starred2?.song ?? []
    }

    func setStarred(_ starred: Bool, songIDs: [String]) async throws {
        // Por tandas, para no mandar peticiones enormes.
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

    /// Sustituye el contenido completo de una lista (sirve para quitar y reordenar).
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

    // MARK: - Letras y escuchas

    /// Letra en formato LRC (si está sincronizada) o texto plano.
    func lyrics(songID: String, artist: String, title: String) async throws -> String? {
        // Extensión «songLyrics» de OpenSubsonic. Si el servidor no la tiene, se prueba el método antiguo.
        if let body = try? await call("getLyricsBySongId", [("id", songID), ("enhanced", "true")], as: StructuredLyricsBody.self),
           let list = body.lyricsList?.structuredLyrics,
           // Con `enhanced` pueden venir traducciones y transliteraciones: se prefiere la principal.
           case let main = list.filter({ ($0.kind ?? "main") == "main" }),
           let best = main.first(where: { $0.synced == true }) ?? main.first ?? list.first,
           let lines = best.line, !lines.isEmpty {
            return Self.lrc(from: best, lines: lines)
        }
        let body = try await call("getLyrics", [("artist", artist), ("title", title)], as: LyricsBody.self)
        guard let value = body.lyrics?.value, !value.isEmpty else { return nil }
        return value
    }

    /// Pasa la letra estructurada a LRC; si hay tiempos por palabra, a LRC «mejorado».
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
                // `byteStart` son posiciones en los bytes UTF-8 del texto.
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

    /// `submission` false avisa de «escuchando ahora»; true registra la escucha.
    func scrobble(songID: String, date: Date, submission: Bool) async throws {
        try await send("scrobble", [
            ("id", songID),
            ("time", String(Int64(date.timeIntervalSince1970 * 1000))),
            ("submission", submission ? "true" : "false")
        ])
    }
}
