import Foundation

/// Respuestas JSON de la API Subsonic (solo los campos que usa la app).

struct Envelope<Body: Decodable>: Decodable {
    let response: Body

    private enum CodingKeys: String, CodingKey {
        case response = "subsonic-response"
    }
}

struct StatusBody: Decodable {
    struct APIError: Decodable {
        let code: Int?
        let message: String?
    }

    let status: String
    let error: APIError?
}

/// Algunos servidores antiguos mandan los ids como números en vez de texto.
struct FlexibleID: Decodable, Hashable {
    let value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            value = text
        } else {
            value = String(try container.decode(Int64.self))
        }
    }
}

struct SubsonicName: Decodable {
    let name: String?
}

struct SubsonicSong: Decodable {
    let id: String
    let title: String
    let album: String?
    let albumID: String?
    let artist: String?
    let coverArt: String?
    let duration: Int?
    let bitRate: Int?
    let bitDepth: Int?
    let samplingRate: Int?
    let track: Int?
    let discNumber: Int?
    let year: Int?
    let genre: String?
    let genres: [SubsonicName]?
    let artists: [SubsonicName]?
    let albumArtists: [SubsonicName]?
    let displayAlbumArtist: String?
    let suffix: String?
    let starred: String?
    let isVideo: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, title, album, albumId, artist, coverArt, duration, bitRate, bitDepth, samplingRate
        case track, discNumber, year, genre, genres, artists, albumArtists, displayAlbumArtist
        case suffix, starred, isVideo
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(FlexibleID.self, forKey: .id).value
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        album = try? c.decode(String.self, forKey: .album)
        albumID = (try? c.decode(FlexibleID.self, forKey: .albumId))?.value
        artist = try? c.decode(String.self, forKey: .artist)
        coverArt = (try? c.decode(FlexibleID.self, forKey: .coverArt))?.value
        duration = try? c.decode(Int.self, forKey: .duration)
        bitRate = try? c.decode(Int.self, forKey: .bitRate)
        bitDepth = try? c.decode(Int.self, forKey: .bitDepth)
        samplingRate = try? c.decode(Int.self, forKey: .samplingRate)
        track = try? c.decode(Int.self, forKey: .track)
        discNumber = try? c.decode(Int.self, forKey: .discNumber)
        year = try? c.decode(Int.self, forKey: .year)
        genre = try? c.decode(String.self, forKey: .genre)
        genres = try? c.decode([SubsonicName].self, forKey: .genres)
        artists = try? c.decode([SubsonicName].self, forKey: .artists)
        albumArtists = try? c.decode([SubsonicName].self, forKey: .albumArtists)
        displayAlbumArtist = try? c.decode(String.self, forKey: .displayAlbumArtist)
        suffix = try? c.decode(String.self, forKey: .suffix)
        starred = try? c.decode(String.self, forKey: .starred)
        isVideo = try? c.decode(Bool.self, forKey: .isVideo)
    }
}

struct SubsonicPlaylist: Decodable {
    let id: String
    let name: String
    let entry: [SubsonicSong]?

    private enum CodingKeys: String, CodingKey {
        case id, name, entry
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(FlexibleID.self, forKey: .id).value
        name = (try? c.decode(String.self, forKey: .name)) ?? "Lista"
        entry = try c.decodeIfPresent([SubsonicSong].self, forKey: .entry)
    }
}

struct SubsonicAlbumRef: Decodable {
    let id: String

    private enum CodingKeys: String, CodingKey { case id }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(FlexibleID.self, forKey: .id).value
    }
}

struct Search3Body: Decodable {
    struct Result: Decodable { let song: [SubsonicSong]? }
    let searchResult3: Result?
}

struct AlbumListBody: Decodable {
    struct List: Decodable { let album: [SubsonicAlbumRef]? }
    let albumList2: List?
}

struct AlbumBody: Decodable {
    struct Detail: Decodable { let song: [SubsonicSong]? }
    let album: Detail?
}

struct StarredBody: Decodable {
    struct Starred: Decodable { let song: [SubsonicSong]? }
    let starred2: Starred?
}

struct PlaylistsBody: Decodable {
    struct List: Decodable { let playlist: [SubsonicPlaylist]? }
    let playlists: List?
}

struct PlaylistBody: Decodable {
    let playlist: SubsonicPlaylist?
}

struct StructuredLyricsBody: Decodable {
    struct Line: Decodable {
        let start: Int?
        let value: String?
    }
    struct Cue: Decodable {
        let start: Int?
        let end: Int?
        let byteStart: Int?
    }
    struct CueLine: Decodable {
        let index: Int
        let value: String?
        let cue: [Cue]?
    }
    struct Lyrics: Decodable {
        let kind: String?
        let synced: Bool?
        let offset: Int?
        let line: [Line]?
        let cueLine: [CueLine]?
    }
    struct List: Decodable { let structuredLyrics: [Lyrics]? }
    let lyricsList: List?
}

struct LyricsBody: Decodable {
    struct Lyrics: Decodable { let value: String? }
    let lyrics: Lyrics?
}
