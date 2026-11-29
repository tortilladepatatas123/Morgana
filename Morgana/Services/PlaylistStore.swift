import Foundation
import SwiftUI

struct Playlist: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var trackIDs: [UUID]
    var createdAt: Date
    // Solo en listas de un servidor.
    var serverID: UUID? = nil
    var remoteID: String? = nil
}

/// Favoritos y listas de reproducción. Guardan ids de pista (que se conservan entre escaneos),
/// no copias de las pistas.
///
/// Los locales viven en `userdata.json`. Los de cada servidor son una copia de lo que hay en él
/// (`userdata-<id>.json`): los cambios se aplican al momento y se envían al servidor.
@MainActor
final class PlaylistStore: ObservableObject {
    /// Origen que se está viendo (lo fija la app cuando cambia en `LibraryStore`).
    @Published var activeSource: UUID?
    @Published var errorMessage: String?
    @Published private var local = Snapshot()
    @Published private var remote: [UUID: ServerData] = [:]

    /// Para saber de qué origen es una pista.
    var trackLookup: (@MainActor (UUID) -> Track?)?
    var clientProvider: (@MainActor (UUID) -> SubsonicClient?)?

    private var favoriteSet: Set<UUID> = []
    /// Última operación enviada; se encadenan para que lleguen al servidor en orden.
    private var lastOperation: Task<Void, Never>?
    private var flushing: Set<UUID> = []

    private struct Snapshot: Codable {
        var favorites: [UUID] = []
        var playlists: [Playlist] = []
    }

    private struct ServerData: Codable {
        var favorites: [UUID] = []
        var playlists: [Playlist] = []
        /// Id remoto de cada pista que aparece en favoritos o listas.
        var songIDs: [UUID: String] = [:]
        /// Estrellas cambiadas que aún no han llegado al servidor (id remoto → marcada).
        var pendingStars: [String: Bool] = [:]
    }

    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private static func storeURL(_ server: UUID?) -> URL {
        directory.appendingPathComponent(server.map { "userdata-\($0.uuidString).json" } ?? "userdata.json")
    }

    init() {
        load()
    }

    // MARK: - Consultas

    /// Ids favoritos del origen activo, el más reciente primero.
    var favorites: [UUID] {
        guard let source = activeSource else { return local.favorites }
        return remote[source]?.favorites ?? []
    }

    /// Listas del origen activo.
    var playlists: [Playlist] {
        guard let source = activeSource else { return local.playlists }
        return remote[source]?.playlists ?? []
    }

    /// Listas a las que se pueden añadir esas pistas (las de su mismo origen).
    func playlists(for trackIDs: [UUID]) -> [Playlist] {
        guard let source = source(of: trackIDs) else { return local.playlists }
        return remote[source]?.playlists ?? []
    }

    private func source(of ids: [UUID]) -> UUID? {
        guard let first = ids.first else { return activeSource }
        return trackLookup?(first)?.serverID
    }

    func isFavorite(_ id: UUID) -> Bool {
        favoriteSet.contains(id)
    }

    func playlist(_ id: UUID) -> Playlist? {
        local.playlists.first { $0.id == id }
            ?? remote.values.lazy.flatMap { $0.playlists }.first { $0.id == id }
    }

    // MARK: - Favoritos

    func toggleFavorite(_ id: UUID) {
        let starred = !favoriteSet.contains(id)
        if let track = trackLookup?(id), let server = track.serverID, let songID = track.remoteID {
            var data = remote[server] ?? ServerData()
            data.favorites.removeAll { $0 == id }
            if starred { data.favorites.insert(id, at: 0) }
            data.songIDs[id] = songID
            data.pendingStars[songID] = starred
            update(server, data)
            flushPending(serverID: server)
        } else {
            local.favorites.removeAll { $0 == id }
            if starred { local.favorites.insert(id, at: 0) }
            saveLocal()
        }
    }

    /// Añade varias pistas a favoritos de una vez (las que ya lo eran se ignoran).
    /// Devuelve cuántas se añadieron de verdad.
    @discardableResult
    func addFavorites(_ ids: [UUID]) -> Int {
        var added: [UUID] = []
        var seen = Set<UUID>()
        for id in ids where !favoriteSet.contains(id) && seen.insert(id).inserted {
            added.append(id)
        }
        guard !added.isEmpty else { return 0 }

        if let server = source(of: added) {
            var data = remote[server] ?? ServerData()
            data.favorites.insert(contentsOf: added, at: 0)
            for id in added {
                guard let songID = trackLookup?(id)?.remoteID else { continue }
                data.songIDs[id] = songID
                data.pendingStars[songID] = true
            }
            update(server, data)
            flushPending(serverID: server)
        } else {
            local.favorites.insert(contentsOf: added, at: 0)
            saveLocal()
        }
        return added.count
    }

    /// Envía las estrellas pendientes. Si no hay conexión se quedan guardadas.
    func flushPending(serverID: UUID) {
        guard !flushing.contains(serverID), let client = clientProvider?(serverID),
              !(remote[serverID]?.pendingStars.isEmpty ?? true) else { return }
        flushing.insert(serverID)
        enqueue { [weak self] in
            defer { self?.flushing.remove(serverID) }
            while let pending = self?.remote[serverID]?.pendingStars, let value = pending.values.first {
                let batch = pending.filter { $0.value == value }.map { $0.key }
                do {
                    try await client.setStarred(value, songIDs: batch)
                } catch SubsonicError.server(_, let message) {
                    self?.errorMessage = "El servidor no aceptó el cambio de favoritos: \(message)"
                } catch {
                    return
                }
                guard var data = self?.remote[serverID] else { return }
                // Si mientras tanto se cambió otra vez, ese cambio sigue pendiente.
                for id in batch where data.pendingStars[id] == value { data.pendingStars[id] = nil }
                self?.update(serverID, data)
            }
        }
    }

    // MARK: - Sincronización

    /// Trae favoritos y listas del servidor.
    func refresh(serverID: UUID) async {
        flushPending(serverID: serverID)
        await lastOperation?.value
        guard let client = clientProvider?(serverID) else { return }
        do {
            try await pull(serverID: serverID, client: client)
        } catch {
            errorMessage = "No se pudieron sincronizar favoritos y listas: \(error.localizedDescription)"
        }
    }

    private func pull(serverID: UUID, client: SubsonicClient) async throws {
        let starred = try await client.starredSongs()
        var playlists: [SubsonicPlaylist] = []
        for summary in try await client.playlists() {
            playlists.append(try await client.playlist(id: summary.id))
        }

        var data = ServerData()
        data.pendingStars = remote[serverID]?.pendingStars ?? [:]

        func register(_ songID: String) -> UUID {
            let id = SubsonicMapping.trackID(server: serverID, songID: songID)
            data.songIDs[id] = songID
            return id
        }

        data.favorites = starred
            .sorted { ($0.starred ?? "") > ($1.starred ?? "") }
            .map { register($0.id) }
        // Lo que aún no se ha podido enviar manda sobre lo que dice el servidor.
        for (songID, value) in data.pendingStars {
            let id = register(songID)
            data.favorites.removeAll { $0 == id }
            if value { data.favorites.insert(id, at: 0) }
        }

        data.playlists = playlists.map { remotePlaylist in
            var seen = Set<UUID>()
            let ids = (remotePlaylist.entry ?? []).map { register($0.id) }.filter { seen.insert($0).inserted }
            return Playlist(
                id: SubsonicMapping.uuid(server: serverID, kind: "playlist", remoteID: remotePlaylist.id),
                name: remotePlaylist.name,
                trackIDs: ids,
                createdAt: Date(),
                serverID: serverID,
                remoteID: remotePlaylist.id
            )
        }
        update(serverID, data)
    }

    func removeServer(_ id: UUID) {
        remote[id] = nil
        try? FileManager.default.removeItem(at: Self.storeURL(id))
        rebuildFavoriteSet()
    }

    // MARK: - Listas

    func createPlaylist(name: String, trackIDs: [UUID] = []) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = trimmed.isEmpty ? "Lista nueva" : trimmed
        var unique: [UUID] = []
        var seen = Set<UUID>()
        for id in trackIDs where seen.insert(id).inserted { unique.append(id) }

        if let server = source(of: trackIDs) {
            let songIDs = unique.compactMap { trackLookup?($0)?.remoteID }
            send(server, reload: true) { try await $0.createPlaylist(name: clean, songIDs: songIDs) }
        } else {
            local.playlists.append(Playlist(id: UUID(), name: clean, trackIDs: unique, createdAt: Date()))
            saveLocal()
        }
    }

    func rename(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        modify(id) { $0.name = clean }
        if let playlist = playlist(id), let server = playlist.serverID, let remoteID = playlist.remoteID {
            send(server) { try await $0.renamePlaylist(id: remoteID, name: clean) }
        }
    }

    func deletePlaylist(_ id: UUID) {
        guard let playlist = playlist(id) else { return }
        if let server = playlist.serverID, let remoteID = playlist.remoteID {
            var data = remote[server] ?? ServerData()
            data.playlists.removeAll { $0.id == id }
            update(server, data)
            send(server) { try await $0.deletePlaylist(id: remoteID) }
        } else {
            local.playlists.removeAll { $0.id == id }
            saveLocal()
        }
    }

    func deletePlaylists(at offsets: IndexSet) {
        let current = playlists
        for id in offsets.map({ current[$0].id }) { deletePlaylist(id) }
    }

    /// Añade pistas al final de la lista, sin duplicarlas.
    func add(_ ids: [UUID], to playlistID: UUID) {
        guard let playlist = playlist(playlistID) else { return }
        var existing = Set(playlist.trackIDs)
        let new = ids.filter { existing.insert($0).inserted }
        guard !new.isEmpty else { return }
        modify(playlistID) { $0.trackIDs += new }

        if let server = playlist.serverID, let remoteID = playlist.remoteID {
            var data = remote[server] ?? ServerData()
            for id in new { data.songIDs[id] = trackLookup?(id)?.remoteID }
            let songIDs = new.compactMap { data.songIDs[$0] }
            update(server, data)
            send(server) { try await $0.addToPlaylist(id: remoteID, songIDs: songIDs) }
        }
    }

    func remove(_ ids: [UUID], from playlistID: UUID) {
        guard let playlist = playlist(playlistID) else { return }
        let set = Set(ids)
        replace(playlist, with: playlist.trackIDs.filter { !set.contains($0) })
    }

    /// Nuevo orden de las pistas visibles. Las que no están en la biblioteca (aún sin sincronizar)
    /// se conservan al final para no borrarlas.
    func setTrackIDs(_ ids: [UUID], for playlistID: UUID) {
        guard let playlist = playlist(playlistID) else { return }
        let visible = Set(ids)
        let hidden = playlist.trackIDs.filter { !visible.contains($0) && trackLookup?($0) == nil }
        replace(playlist, with: ids + hidden)
    }

    private func replace(_ playlist: Playlist, with ids: [UUID]) {
        modify(playlist.id) { $0.trackIDs = ids }
        if let server = playlist.serverID, let remoteID = playlist.remoteID {
            let known = remote[server]?.songIDs ?? [:]
            let songIDs = ids.compactMap { known[$0] ?? trackLookup?($0)?.remoteID }
            // Cota superior de entradas en el servidor, para poder vaciar la lista.
            let previous = playlist.trackIDs.count
            send(server) { try await $0.replacePlaylist(id: remoteID, songIDs: songIDs, previousCount: previous) }
        }
    }

    private func modify(_ id: UUID, _ change: (inout Playlist) -> Void) {
        if let index = local.playlists.firstIndex(where: { $0.id == id }) {
            change(&local.playlists[index])
            saveLocal()
            return
        }
        for (server, var data) in remote {
            if let index = data.playlists.firstIndex(where: { $0.id == id }) {
                change(&data.playlists[index])
                update(server, data)
                return
            }
        }
    }

    // MARK: - Envío al servidor

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = lastOperation
        lastOperation = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    /// Envía un cambio de una lista. Si falla, avisa y vuelve a lo que diga el servidor.
    private func send(_ server: UUID, reload: Bool = false, _ work: @escaping (SubsonicClient) async throws -> Void) {
        guard let client = clientProvider?(server) else { return }
        enqueue { [weak self] in
            do {
                try await work(client)
                if reload { try await self?.pull(serverID: server, client: client) }
            } catch {
                self?.errorMessage = "No se pudo guardar el cambio en el servidor: \(error.localizedDescription)"
                try? await self?.pull(serverID: server, client: client)
            }
        }
    }

    // MARK: - Persistencia

    private func update(_ server: UUID, _ data: ServerData) {
        remote[server] = data
        rebuildFavoriteSet()
        if let encoded = try? JSONEncoder().encode(data) {
            try? encoded.write(to: Self.storeURL(server), options: .atomic)
        }
    }

    private func rebuildFavoriteSet() {
        favoriteSet = Set(local.favorites).union(remote.values.flatMap { $0.favorites })
    }

    private func load() {
        if let data = try? Data(contentsOf: Self.storeURL(nil)),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            local = snapshot
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("userdata-"), let id = UUID(uuidString: String(name.dropFirst(9))),
                  let data = try? Data(contentsOf: file),
                  let saved = try? JSONDecoder().decode(ServerData.self, from: data) else { continue }
            remote[id] = saved
        }
        rebuildFavoriteSet()
    }

    private func saveLocal() {
        rebuildFavoriteSet()
        guard let data = try? JSONEncoder().encode(local) else { return }
        try? data.write(to: Self.storeURL(nil), options: .atomic)
    }
}
