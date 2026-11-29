import Foundation
import UIKit

/// Descarga un archivo del servidor y comprueba que sea de verdad lo pedido
/// (ante un error, Subsonic responde con JSON o XML y código 200).
enum RemoteFiles {
    static func download(_ request: URLRequest, to destination: URL) async throws {
        let (temporary, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }

        guard let http = response as? HTTPURLResponse else { throw SubsonicError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw SubsonicError.http(http.statusCode) }
        let type = (http.mimeType ?? "").lowercased()
        if type.contains("json") || type.contains("xml") || type.contains("html") {
            throw SubsonicError.invalidResponse
        }
        let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0 else { throw SubsonicError.invalidResponse }

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}

/// Caché temporal de canciones convertidas (y de los Opus originales). Con calidad reducida, cada canción se descarga entera
/// antes de sonar: la conversión al vuelo no admite saltos y suele fallar en `AVPlayer`.
actor StreamCache {
    static let shared = StreamCache()

    private let directory: URL
    private var running: [String: Task<URL, Error>] = [:]
    private let limit = 10

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("stream", isDirectory: true)
    }

    /// `bitRate` 0 es el archivo original.
    func file(trackID: UUID, bitRate: Int, fileExtension: String = "mp3", remote: URL) async throws -> URL {
        let name = "\(trackID.uuidString)-\(bitRate).\(fileExtension)"
        let destination = directory.appendingPathComponent(name)

        if FileManager.default.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        // Si ya se está precargando, se espera a esa misma descarga.
        if let task = running[name] { return try await task.value }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let task = Task { () throws -> URL in
            try await RemoteFiles.download(URLRequest(url: remote, timeoutInterval: 60), to: destination)
            return destination
        }
        running[name] = task
        defer { running[name] = nil }
        let url = try await task.value
        trim()
        return url
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Conserva solo las canciones usadas más recientemente.
    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys),
              files.count > limit else { return }
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
        }
        for url in files.sorted(by: { date($0) > date($1) }).dropFirst(limit) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Carátulas del servidor: se piden la primera vez que hacen falta y se guardan en `ArtworkStore`.
actor RemoteArtwork {
    static let shared = RemoteArtwork()

    struct Reference: Sendable {
        let serverID: UUID
        let coverID: String
    }

    private var references: [String: Reference] = [:]
    private var running: [String: Task<Bool, Never>] = [:]
    private var clientProvider: (@Sendable (UUID) async -> SubsonicClient?)?

    func configure(_ provider: @escaping @Sendable (UUID) async -> SubsonicClient?) {
        clientProvider = provider
    }

    func register(_ new: [String: Reference]) {
        references.merge(new) { _, latest in latest }
    }

    /// Devuelve true si la carátula está (o ha quedado) guardada en disco.
    @discardableResult
    func ensure(key: String) async -> Bool {
        if ArtworkStore.exists(key: key) { return true }
        guard key.hasPrefix("r-") else { return false }
        if let task = running[key] { return await task.value }
        if references[key] == nil || clientProvider == nil {
            // Recién abierta la app, puede que aún se esté configurando.
            try? await Task.sleep(nanoseconds: 700_000_000)
            if ArtworkStore.exists(key: key) { return true }
            if let task = running[key] { return await task.value }
        }
        guard let reference = references[key], let provider = clientProvider else { return false }

        let task = Task { () -> Bool in
            guard let client = await provider(reference.serverID),
                  let url = client.coverArtURL(id: reference.coverID, size: 1200),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  UIImage(data: data) != nil else { return false }
            ArtworkStore.save(data, key: key)
            return true
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        return result
    }
}
