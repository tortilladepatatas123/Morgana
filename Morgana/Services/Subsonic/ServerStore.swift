import Foundation
import SwiftUI

struct SubsonicServer: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    /// Primary address (e.g. the domain with HTTPS).
    var primaryURL: String
    /// Alternative address (local network or Tailscale). May be empty.
    var alternateURL: String
    var username: String
    var authMode: SubsonicAuthMode
    var lastSync: Date?
}

/// Configured servers, choice of the address that responds, syncing and plays.
@MainActor
final class ServerStore: ObservableObject {
    @Published private(set) var servers: [SubsonicServer] = []
    /// Address that responded last time, per server.
    @Published private(set) var activeURLs: [UUID: URL] = [:]
    /// Progress text of the servers being synced.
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

    // MARK: - Addresses and clients

    /// Completes and cleans a hand-typed address. Without a scheme, IPs use HTTP and names use HTTPS.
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

    /// Client with the last known valid address (or the primary one).
    func client(for id: UUID) -> SubsonicClient? {
        guard let server = server(id), let url = activeURLs[id] ?? Self.candidates(server).first else { return nil }
        return client(server, url: url)
    }

    /// Checks which address responds. The primary one has preference.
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

    /// After a network change: picks the addresses again and sends what was pending.
    func networkChanged() {
        Task {
            for server in servers {
                if await resolve(server.id) { userData?.flushPending(serverID: server.id) }
            }
            await flushScrobbles()
        }
    }

    // MARK: - Adding, editing and removing

    /// Tests the connection with the form data. Returns the address that responded.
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

    /// Saves an already verified server (new or edited) and syncs it.
    func save(_ server: SubsonicServer, secret: String, workingURL: URL) {
        guard Keychain.set(secret, account: server.id.uuidString) else {
            errorMessage = "Couldn't save the password to the keychain."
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

    // MARK: - Sync

    func syncIfStale(_ id: UUID) {
        guard let server = server(id) else { return }
        if let last = server.lastSync, Date().timeIntervalSince(last) < 6 * 3600 {
            // The library is recent: only favorites and playlists are refreshed.
            Task {
                guard await resolve(id) else { return }
                await userData?.refresh(serverID: id)
            }
        } else {
            sync(id, silent: true)
        }
    }

    /// Downloads the server's song list, favorites and playlists.
    /// - Parameter silent: shows no alert on failure (automatic syncs).
    func sync(_ id: UUID, silent: Bool = false) {
        guard syncStatus[id] == nil, server(id) != nil else { return }
        syncStatus[id] = "Connecting…"
        Task {
            defer { syncStatus[id] = nil }
            guard await resolve(id), let client = self.client(for: id) else {
                if !silent { errorMessage = "Can't connect to the server." }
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
                // The server may have been removed while syncing.
                guard server(id) != nil else { return }
                library?.replaceRemoteTracks(tracks, serverID: id)
                syncStatus[id] = "Favorites and playlists…"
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

    // MARK: - Plays (scrobble)

    func nowPlaying(_ track: Track) {
        guard Preferences.scrobbleEnabled, let id = track.serverID, let songID = track.remoteID,
              let client = self.client(for: id) else { return }
        Task { try? await client.scrobble(songID: songID, date: Date(), submission: false) }
    }

    /// Records a play. If there's no connection it's saved for later.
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
                // The server rejects it (e.g. the song no longer exists): no point in retrying.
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
