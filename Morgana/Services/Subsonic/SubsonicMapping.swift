import Foundation
import CryptoKit

/// Convierte las canciones del servidor en las `Track` de la app.
enum SubsonicMapping {
    /// UUID estable a partir del servidor y el id remoto: así favoritos, listas y descargas
    /// siguen apuntando a la misma pista después de sincronizar.
    static func uuid(server: UUID, kind: String, remoteID: String) -> UUID {
        let raw = "\(server.uuidString)|\(kind)|\(remoteID)"
        let b = Array(SHA256.hash(data: Data(raw.utf8)))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    static func trackID(server: UUID, songID: String) -> UUID {
        uuid(server: server, kind: "song", remoteID: songID)
    }

    static func tracks(from songs: [SubsonicSong], serverID: UUID) -> [Track] {
        let audio = songs.filter { $0.isVideo != true }

        // Servidores sin «albumArtists»: si un álbum mezcla artistas, se marca como recopilatorio.
        var artistsByAlbum: [String: Set<String>] = [:]
        for song in audio {
            artistsByAlbum[albumGroup(song), default: []].insert(song.artist ?? Unknown.artist)
        }

        return audio.map { song in
            let artistList = names(song.artists) ?? [nonEmpty(song.artist) ?? Unknown.artist]
            let artist = nonEmpty(song.artist) ?? artistList.joined(separator: ", ")

            let albumArtistList: [String]
            if let list = names(song.albumArtists) {
                albumArtistList = list
            } else if let display = nonEmpty(song.displayAlbumArtist) {
                albumArtistList = [display]
            } else if (artistsByAlbum[albumGroup(song)]?.count ?? 0) > 1 {
                albumArtistList = ["Varios artistas"]
            } else {
                albumArtistList = artistList
            }

            let genreList = names(song.genres) ?? nonEmpty(song.genre).map { [$0] }

            return Track(
                id: trackID(server: serverID, songID: song.id),
                folderID: serverID,
                relativePath: "",
                title: nonEmpty(song.title) ?? "Sin título",
                artist: artist,
                albumArtist: nonEmpty(song.displayAlbumArtist) ?? albumArtistList.joined(separator: ", "),
                album: nonEmpty(song.album) ?? Unknown.album,
                year: song.year.map { $0 > 0 ? String($0) : "" } ?? "",
                trackNumber: song.track ?? 0,
                discNumber: song.discNumber ?? 1,
                duration: Double(song.duration ?? 0),
                sampleRate: song.samplingRate ?? 0,
                bitsPerSample: song.bitDepth ?? 0,
                artworkKey: "r-" + ArtworkStore.key(albumArtist: serverID.uuidString, album: albumGroup(song)),
                bitrateKbps: song.bitRate,
                genres: genreList,
                artists: artistList,
                albumArtists: albumArtistList,
                hasLyrics: nil,
                serverID: serverID,
                remoteID: song.id,
                suffix: song.suffix,
                coverID: song.coverArt
            )
        }
    }

    private static func albumGroup(_ song: SubsonicSong) -> String {
        song.albumID ?? "\(song.displayAlbumArtist ?? "")|\(song.album ?? Unknown.album)"
    }

    private static func names(_ list: [SubsonicName]?) -> [String]? {
        let result = (list ?? []).compactMap { nonEmpty($0.name) }
        return result.isEmpty ? nil : result
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
