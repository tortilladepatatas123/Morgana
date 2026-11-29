import Foundation
import SwiftUI

struct DownloadRecord: Codable {
    let serverID: UUID
    let fileName: String
    let codec: String
    let bitrateKbps: Int?
    let size: Int
}

enum DownloadState {
    case missing, queued, downloading, done
}

/// Canciones del servidor guardadas en el iPhone para escucharlas sin conexión.
/// Las descargas avanzan mientras la app está abierta (o sonando); si iOS la cierra,
/// la cola continúa la próxima vez.
@MainActor
final class DownloadStore: ObservableObject {
    @Published private(set) var records: [UUID: DownloadRecord] = [:]
    @Published private(set) var pending: [Track] = []
    @Published private(set) var active: Set<UUID> = []
    @Published var errorMessage: String?

    private weak var servers: ServerStore?
    private weak var network: NetworkMonitor?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let maxConcurrent = 2

    private struct Snapshot: Codable {
        var records: [UUID: DownloadRecord]
        var pending: [Track]
    }

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // La música descargada se puede volver a bajar: no ocupa sitio en la copia de seguridad.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    private static var storeURL: URL { directory.appendingPathComponent("index.json") }

    init() {
        if let data = try? Data(contentsOf: Self.storeURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            records = snapshot.records
            pending = snapshot.pending
        }
    }

    func attach(servers: ServerStore, network: NetworkMonitor) {
        self.servers = servers
        self.network = network
    }

    // MARK: - Consultas

    func state(_ id: UUID) -> DownloadState {
        if records[id] != nil { return .done }
        if active.contains(id) { return .downloading }
        if pending.contains(where: { $0.id == id }) { return .queued }
        return .missing
    }

    func fileURL(for id: UUID) -> URL? {
        guard let record = records[id] else { return nil }
        let url = Self.directory.appendingPathComponent(record.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var totalSize: Int { records.values.reduce(0) { $0 + $1.size } }

    var isWaitingForWiFi: Bool {
        !pending.isEmpty && network?.isCellular == true && !Preferences.allowsCellularDownloads
    }

    // MARK: - Acciones

    func download(_ tracks: [Track]) {
        var known = Set(pending.map { $0.id }).union(records.keys)
        let new = tracks.filter { $0.serverID != nil && known.insert($0.id).inserted }
        guard !new.isEmpty else { return }
        pending += new
        save()
        pump()
    }

    /// Borra las descargas (o las quita de la cola).
    func remove(_ ids: [UUID]) {
        let set = Set(ids)
        for id in set {
            tasks[id]?.cancel()
            tasks[id] = nil
            active.remove(id)
            if let url = fileURL(for: id) { try? FileManager.default.removeItem(at: url) }
            records[id] = nil
        }
        pending.removeAll { set.contains($0.id) }
        save()
        pump()
    }

    func removeAll() {
        remove(Array(records.keys) + pending.map { $0.id })
    }

    func removeServer(_ serverID: UUID) {
        let ids = records.filter { $0.value.serverID == serverID }.map { $0.key }
            + pending.filter { $0.serverID == serverID }.map { $0.id }
        remove(ids)
    }

    // MARK: - Cola

    /// Arranca las siguientes descargas de la cola si la red lo permite.
    func pump() {
        guard network?.isOnline != false, !isWaitingForWiFi else { return }
        for track in pending {
            guard active.count < maxConcurrent else { break }
            guard !active.contains(track.id) else { continue }
            active.insert(track.id)
            tasks[track.id] = Task { await run(track) }
        }
    }

    private func run(_ track: Track) async {
        guard let serverID = track.serverID, let songID = track.remoteID,
              let client = servers?.client(for: serverID) else {
            finish(track.id, failed: nil)
            return
        }
        let transcode = Preferences.quality(Preferences.downloadQuality).transcode(for: track)
        let codec = transcode?.format ?? (track.suffix ?? "flac").lowercased()
        let remote = transcode == nil
            ? client.downloadURL(songID: songID)
            : client.streamURL(songID: songID, transcode: transcode)
        guard let remote else {
            finish(track.id, failed: SubsonicError.badURL)
            return
        }

        var request = URLRequest(url: remote, timeoutInterval: 120)
        let cellular = Preferences.allowsCellularDownloads
        request.allowsCellularAccess = cellular
        request.allowsExpensiveNetworkAccess = cellular

        let fileName = "\(track.id.uuidString).\(codec)"
        let destination = Self.directory.appendingPathComponent(fileName)
        do {
            try await RemoteFiles.download(request, to: destination)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: destination)
                return
            }
            let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            records[track.id] = DownloadRecord(
                serverID: serverID,
                fileName: fileName,
                codec: codec.uppercased(),
                bitrateKbps: transcode?.kbps ?? track.bitrateKbps,
                size: size
            )
            // Carátula y letra, para que también estén sin conexión.
            await RemoteArtwork.shared.ensure(key: track.artworkKey)
            _ = await LyricsService.load(track: track, localURL: nil, client: client)
            finish(track.id, failed: nil)
        } catch {
            if !Task.isCancelled { finish(track.id, failed: error) }
        }
    }

    private func finish(_ id: UUID, failed error: Error?) {
        guard active.contains(id) else { return }
        active.remove(id)
        tasks[id] = nil

        if let urlError = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut,
            .cannotFindHost, .dataNotAllowed].contains(urlError.code) {
            // Fallo de red: se queda en la cola hasta que cambie la conexión.
            save()
            return
        }
        pending.removeAll { $0.id == id }
        if let error { errorMessage = "No se pudo descargar una canción: \(error.localizedDescription)" }
        save()
        pump()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Snapshot(records: records, pending: pending)) else { return }
        try? data.write(to: Self.storeURL, options: .atomic)
    }
}
