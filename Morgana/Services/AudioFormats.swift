import AVFoundation

/// Formatos que se escanean en las carpetas locales.
enum AudioFormat {
    case flac
    case opus
    /// AAC (.m4a o .aac) y ALAC (.m4a).
    case mpeg4

    init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "flac": self = .flac
        case "opus": self = .opus
        case "m4a", "aac": self = .mpeg4
        default: return nil
        }
    }

    /// Nombre del códec que se guarda en la pista.
    func suffix(for url: URL, bitsPerSample: Int) -> String {
        switch self {
        case .flac: return "flac"
        case .opus: return "opus"
        // Solo ALAC (sin pérdida) tiene profundidad de bits.
        case .mpeg4: return bitsPerSample > 0 ? "alac" : "aac"
        }
    }
}

/// Metadatos de AAC y ALAC, leídos con AVFoundation (etiquetas de iTunes o ID3).
enum MPEG4Metadata {
    static func read(url: URL) async -> FLACMetadata? {
        // La duración precisa importa en los .aac sin contenedor.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let duration = try? await asset.load(.duration),
              let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let formats = try? await track.load(.formatDescriptions),
              let format = formats.first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return nil }

        var meta = FLACMetadata()
        meta.duration = duration.seconds.isFinite ? duration.seconds : 0
        meta.sampleRate = Int(basic.mSampleRate)
        if basic.mFormatID == kAudioFormatAppleLossless {
            switch basic.mFormatFlags {
            case 1: meta.bitsPerSample = 16
            case 2: meta.bitsPerSample = 20
            case 3: meta.bitsPerSample = 24
            case 4: meta.bitsPerSample = 32
            default: meta.bitsPerSample = 16
            }
        }

        let items = (try? await asset.load(.metadata)) ?? []

        func strings(_ identifiers: [AVMetadataIdentifier]) async -> [String] {
            for identifier in identifiers {
                var values: [String] = []
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                    guard let value = try? await item.load(.stringValue) else { continue }
                    for part in value.split(whereSeparator: { $0 == ";" || $0 == "\u{0}" }) {
                        let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty, !values.contains(text) { values.append(text) }
                    }
                }
                if !values.isEmpty { return values }
            }
            return []
        }

        /// Número de pista o disco: texto «3/12» (ID3) o binario (iTunes).
        func number(_ identifiers: [AVMetadataIdentifier]) async -> Int {
            for identifier in identifiers {
                guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first else { continue }
                if let text = try? await item.load(.stringValue),
                   let value = Int(text.split(separator: "/").first ?? "") { return value }
                if let data = try? await item.load(.dataValue), data.count >= 4 {
                    let b = [UInt8](data)
                    return Int(b[2]) << 8 | Int(b[3])
                }
            }
            return 0
        }

        meta.title = await strings([.commonIdentifierTitle]).first ?? ""
        meta.artists = await strings([.commonIdentifierArtist])
        meta.albumArtists = await strings([.iTunesMetadataAlbumArtist, .id3MetadataBand])
        meta.album = await strings([.commonIdentifierAlbumName]).first ?? ""
        meta.date = await strings([
            .iTunesMetadataReleaseDate, .id3MetadataRecordingTime, .id3MetadataYear, .commonIdentifierCreationDate
        ]).first ?? ""
        meta.genres = await strings([.iTunesMetadataUserGenre, .id3MetadataContentType])
        meta.trackNumber = await number([.iTunesMetadataTrackNumber, .id3MetadataTrackNumber])
        meta.discNumber = await number([.iTunesMetadataDiscNumber, .id3MetadataPartOfASet])
        meta.hasLyrics = await lyrics(url: url) != nil
        if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first {
            meta.pictureData = try? await item.load(.dataValue)
        }
        return meta
    }

    static func lyrics(url: URL) async -> String? {
        guard let text = try? await AVURLAsset(url: url).load(.lyrics),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
