import Foundation

/// Conecta entre sí los stores de la app.
@MainActor
enum AppWiring {
    static func connect(
        library: LibraryStore,
        player: PlayerManager,
        userData: PlaylistStore,
        servers: ServerStore,
        network: NetworkMonitor,
        downloads: DownloadStore
    ) {
        servers.attach(library: library, userData: userData)
        downloads.attach(servers: servers, network: network)

        userData.trackLookup = { [weak library] id in library?.trackIndex[id] }
        userData.clientProvider = { [weak servers] id in servers?.client(for: id) }
        userData.activeSource = library.activeSource

        player.sourceProvider = { [weak library, weak servers, weak network, weak downloads] track in
            guard let library, let servers, let network, let downloads else { return nil }
            return AppWiring.source(for: track, library: library, servers: servers, network: network, downloads: downloads)
        }
        player.recover = { [weak servers] track in
            guard let servers, let id = track.serverID else { return false }
            return await servers.resolve(id)
        }
        player.onTrackStarted = { [weak servers] track in servers?.nowPlaying(track) }
        player.onTrackListened = { [weak servers] track, date in servers?.listened(track, startedAt: date) }

        network.onChange = { [weak servers, weak downloads] in
            servers?.networkChanged()
            downloads?.pump()
        }

        Task {
            await RemoteArtwork.shared.configure { [weak servers] id in
                await servers?.client(for: id)
            }
        }

        if let id = library.activeSource { servers.syncIfStale(id) }
    }

    /// Orden de preferencia: archivo local, descarga, streaming (original o convertido).
    private static func source(
        for track: Track,
        library: LibraryStore,
        servers: ServerStore,
        network: NetworkMonitor,
        downloads: DownloadStore
    ) -> PlaybackSource? {
        guard let serverID = track.serverID else {
            guard let url = library.url(for: track) else { return nil }
            if AudioFormat(url: url) == .opus {
                return opusSource(for: track, info: nil) { url }
            }
            return .ready(url, nil)
        }

        if let file = downloads.fileURL(for: track.id), let record = downloads.records[track.id] {
            let converted = record.codec.lowercased() != (track.suffix ?? "flac").lowercased()
            let info = converted
                ? StreamInfo(codec: record.codec, bitrateKbps: record.bitrateKbps, transcoded: true)
                : nil
            if file.pathExtension.lowercased() == "opus" {
                return opusSource(for: track, info: info) { file }
            }
            return .ready(file, info)
        }

        guard network.isOnline, let songID = track.remoteID,
              let client = servers.client(for: serverID) else { return nil }

        // La calidad se decide en cada canción según la red del momento.
        let key = network.isCellular ? Preferences.cellularQuality : Preferences.wifiQuality
        if let transcode = Preferences.quality(key).transcode(for: track) {
            guard let url = client.streamURL(songID: songID, transcode: transcode) else { return nil }
            let id = track.id
            let info = StreamInfo(codec: transcode.format.uppercased(), bitrateKbps: transcode.kbps, transcoded: true)
            let work: @Sendable () async throws -> URL = {
                try await StreamCache.shared.file(
                    trackID: id, bitRate: transcode.kbps, fileExtension: transcode.format, remote: url
                )
            }
            // El Opus del servidor llega en Ogg: hay que reempaquetarlo igual que un .opus.
            if transcode.format == "opus" { return opusSource(for: track, info: info, file: work) }
            return .prepare(info, work)
        }
        // El Opus original no se puede reproducir en streaming: se baja entero y se reempaqueta.
        if track.suffix?.lowercased() == "opus" {
            guard let url = client.downloadURL(songID: songID) else { return nil }
            let id = track.id
            return opusSource(for: track, info: nil) {
                try await StreamCache.shared.file(trackID: id, bitRate: 0, fileExtension: "opus", remote: url)
            }
        }
        return client.streamURL(songID: songID, transcode: nil).map { PlaybackSource.ready($0, nil) }
    }

    /// iOS no abre archivos .opus (contenedor Ogg), pero sí Opus dentro de CAF.
    private static func opusSource(
        for track: Track,
        info: StreamInfo?,
        file: @escaping @Sendable () async throws -> URL
    ) -> PlaybackSource {
        let shown = info ?? StreamInfo(codec: "OPUS", bitrateKbps: track.bitrateKbps, transcoded: false)
        let id = track.id
        return .prepare(shown) {
            try await OpusRemuxCache.shared.caf(trackID: id, source: try await file())
        }
    }
}
