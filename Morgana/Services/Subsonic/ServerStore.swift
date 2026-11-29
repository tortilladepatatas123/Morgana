import Foundation
import SwiftUI

struct SubsonicServer: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    /// Dirección principal (p. ej. el dominio con HTTPS).
    var primaryURL: String
    /// Dirección alternativa (red local o Tailscale). Puede estar vacía.
    var alternateURL: String
    var username: String
    var authMode: SubsonicAuthMode
    var lastSync: Date?
}

/// Servidores configurados, elección de la dirección que responde, sincronización y escuchas.
@MainActor
final class ServerStore: ObservableObject {
    @Published private(set) var servers: [SubsonicServer] = []
    /// Dirección que respondió la última vez, por servidor.
    @Published private(set) var activeURLs: [UUID: URL] = [:]
    /// Texto de progreso de los servidores que se están sincronizando.
    @Published private(set) var syncStatus: [UUID: String] = [:]
    @Published var errorMessage: String?

    private weak var library: LibraryStore?
    private weak var userData: PlaylistStore?
    private var resolving: [UUID: Task<Bool, Never>] = [:]
    private var flushingScrobbles = false

    private struct PendingScrobble: Codable {
        let serverID: UUID
        let songID: String
        let date: Date
    }

    private var pendingScrobbles: [PendingScrobble] = []

    private static func fileURL(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(name)
    }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL("servers.json")),
           let saved = try? JSONDecoder().decode([SubsonicServer].self, from: data) {
            servers = saved
        }
        if let data = try? Data(contentsOf: Self.fileURL("scrobbles.json")),
           let saved = try? JSONDecoder().decode([PendingScrobble].self, from: data) {
            pendingScrobbles = saved
        }
    }

    func attach(library: LibraryStore, userData: PlaylistStore) {
        self.library = library
        self.userData = userData
    }

    func server(_ id: UUID) -> SubsonicServer? {
        servers.first { $0.id == id }
    }

    // MARK: - Direcciones y clientes

    /// Completa y limpia una dirección escrita a mano. Sin esquema, las IP usan HTTP y los nombres HTTPS.
    static func normalize(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") {
            let isIP = value.range(of: #"^\d{1,3}(\.\d{1,3}){3}([:/]|$)"#, options: .regularExpression) != nil
            value = (isIP ? "http://" : "https://") + value
        }
        while value.hasSuffix("/") { value.removeLast() }
        if value.lowercased().hasSuffix("/rest") { value.removeLast(5) }
        guard let url = URL(string: value), url.host != nil,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private static func candidates(_ server: SubsonicServer) -> [URL] {
        [server.primaryURL, server.alternateURL].compactMap { normalize($0) }
    }

    func secret(for id: UUID) -> String {
        Keychain.get(account: id.uuidString) ?? ""
    }

    private func client(_ server: SubsonicServer, url: URL) -> SubsonicClient {
        SubsonicClient(baseURL: url, username: server.username, secret: secret(for: server.id), authMode: server.authMode)
    }

    /// Cliente con la última dirección válida conocida (o la principal).
    func client(for id: UUID) -> SubsonicClient? {
        guard let server = server(id), let url = activeURLs[id] ?? Self.candidates(server).first else { return nil }
        return client(server, url: url)
    }

    /// Comprueba qué dirección responde. La principal tiene preferencia.
    @discardableResult
    func resolve(_ id: UUID) async -> Bool {
        if let task = resolving[id] { return await task.value }
        guard let server = server(id) else { return false }
        let clients = Self.candidates(server).map { client(server, url: $0) }
        let task = Task { () -> Bool in
            for candidate in clients {
                if (try? await candidate.ping(timeout: 5)) != nil {
                    activeURLs[id] = candidate.baseURL
                    return true
                }
            }
            return false
        }
        resolving[id] = task
        let result = await task.value
        resolving[id] = nil
        return result
    }

    /// Tras un cambio de red: elige de nuevo las direcciones y envía lo que quedó pendiente.
    func networkChanged() {
        Task {
            for server in servers {
                if await resolve(server.id) { userData?.flushPending(serverID: server.id) }
            }
            await flushScrobbles()
        }
    }

    // MARK: - Alta, cambios y baja

    /// Prueba la conexión con los datos del formulario. Devuelve la dirección que respondió.
    func test(_ server: SubsonicServer, secret: String) async throws -> URL {
        let urls = Self.candidates(server)
        guard !urls.isEmpty else { throw SubsonicError.badURL }
        var lastError: Error = SubsonicError.badURL
        for url in urls {
            let candidate = SubsonicClient(baseURL: url, username: server.username, secret: secret, authMode: server.authMode)
            do {
                try await candidate.ping(timeout: 8)
                return url
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Guarda un servidor ya comprobado (nuevo o editado) y lo sincroniza.
    func save(_ server: SubsonicServer, secret: String, workingURL: URL) {
        guard Keychain.set(secret, account: server.id.uuidString) else {
            errorMessage = "No se pudo guardar la contraseña en el llavero."
            return
        }
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        activeURLs[server.id] = workingURL
        persist()
        sync(server.id)
    }

    func remove(_ id: UUID) {
        servers.removeAll { $0.id == id }
        activeURLs[id] = nil
        pendingScrobbles.removeAll { $0.serverID == id }
        Keychain.delete(account: id.uuidString)
        persist()
        persistScrobbles()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        try? data.write(to: Self.fileURL("servers.json"), options: .atomic)
    }

    // MARK: - Sincronización

    func syncIfStale(_ id: UUID) {
        guard let server = server(id) else { return }
        if let last = server.lastSync, Date().timeIntervalSince(last) < 6 * 3600 {
            // La biblioteca es reciente: solo se refrescan favoritos y listas.
            Task {
                guard await resolve(id) else { return }
                await userData?.refresh(serverID: id)
            }
        } else {
            sync(id, silent: true)
        }
    }

    /// Descarga la lista de canciones, favoritos y listas del servidor.
    /// - Parameter silent: no muestra aviso si falla (sincronizaciones automáticas).
    func sync(_ id: UUID, silent: Bool = false) {
        guard syncStatus[id] == nil, server(id) != nil else { return }
        syncStatus[id] = "Conectando…"
        Task {
            defer { syncStatus[id] = nil }
            guard await resolve(id), let client = self.client(for: id) else {
                if !silent { errorMessage = "No se puede conectar con el servidor." }
                return
            }
            do {
                let songs = try await client.allSongs { text in
                    Task { @MainActor [weak self] in
                        if self?.syncStatus[id] != nil { self?.syncStatus[id] = text }
                    }
                }
                let tracks = await Task.detached(priority: .utility) {
                    SubsonicMapping.tracks(from: songs, serverID: id)
                }.value
                // El servidor puede haberse eliminado mientras se sincronizaba.
                guard server(id) != nil else { return }
                library?.replaceRemoteTracks(tracks, serverID: id)
                syncStatus[id] = "Favoritos y listas…"
                await userData?.refresh(serverID: id)
                if let index = servers.firstIndex(where: { $0.id == id }) {
                    servers[index].lastSync = Date()
                    persist()
                }
            } catch {
                if !silent { errorMessage = error.localizedDescription }
            }
        }
    }

    // MARK: - Escuchas (scrobble)

    func nowPlaying(_ track: Track) {
        guard Preferences.scrobbleEnabled, let id = track.serverID, let songID = track.remoteID,
              let client = self.client(for: id) else { return }
        Task { try? await client.scrobble(songID: songID, date: Date(), submission: false) }
    }

    /// Registra una escucha. Si no hay conexión queda guardada para más tarde.
    func listened(_ track: Track, startedAt date: Date) {
        guard Preferences.scrobbleEnabled, let id = track.serverID, let songID = track.remoteID else { return }
        pendingScrobbles.append(PendingScrobble(serverID: id, songID: songID, date: date))
        persistScrobbles()
        Task { await flushScrobbles() }
    }

    private func flushScrobbles() async {
        guard !flushingScrobbles else { return }
        flushingScrobbles = true
        defer { flushingScrobbles = false }

        var unreachable = Set<UUID>()
        var index = 0
        while index < pendingScrobbles.count {
            let item = pendingScrobbles[index]
            guard !unreachable.contains(item.serverID), let client = self.client(for: item.serverID) else {
                index += 1
                continue
            }
            do {
                try await client.scrobble(songID: item.songID, date: item.date, submission: true)
                removeScrobble(item)
            } catch SubsonicError.server {
                // El servidor la rechaza (p. ej. la canción ya no existe): no tiene sentido repetirla.
                removeScrobble(item)
            } catch {
                unreachable.insert(item.serverID)
                index += 1
            }
        }
    }

    private func removeScrobble(_ item: PendingScrobble) {
        if let index = pendingScrobbles.firstIndex(where: {
            $0.serverID == item.serverID && $0.songID == item.songID && $0.date == item.date
        }) {
            pendingScrobbles.remove(at: index)
            persistScrobbles()
        }
    }

    private func persistScrobbles() {
        guard let data = try? JSONEncoder().encode(pendingScrobbles) else { return }
        try? data.write(to: Self.fileURL("scrobbles.json"), options: .atomic)
    }
}
