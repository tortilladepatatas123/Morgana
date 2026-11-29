import Foundation
import UIKit

/// Downloads a file from the server and checks that it really is what was requested
/// (on error, Subsonic replies with JSON or XML and code 200).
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

/// Temporary cache of converted songs (and original Opus files). With reduced quality, each song is downloaded whole
/// before playing: on-the-fly conversion doesn't support seeking and often fails in `AVPlayer`.
actor StreamCache {
    static let shared = StreamCache()

    private let directory: URL
    private var running: [String: Task<URL, Error>] = [:]
    private let limit = 10

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("stream", isDirectory: true)
    }

    /// `bitRate` 0 is the original file.
    func file(trackID: UUID, bitRate: Int, fileExtension: String = "mp3", remote: URL) async throws -> URL {
        let name = "\(trackID.uuidString)-\(bitRate).\(fileExtension)"
        let destination = directory.appendingPathComponent(name)

        if FileManager.default.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        // If it's already being preloaded, wait for that same download.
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

    /// Keeps only the most recently used songs.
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

/// Server covers: requested the first time they're needed and saved in `ArtworkStore`.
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

    /// Returns true if the cover is (or has ended up) saved on disk.
    @discardableResult
    func ensure(key: String) async -> Bool {
        if ArtworkStore.exists(key: key) { return true }
        guard key.hasPrefix("r-") else { return false }
        if let task = running[key] { return await task.value }
        if references[key] == nil || clientProvider == nil {
            // Right after the app opens, it may still be configuring.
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
