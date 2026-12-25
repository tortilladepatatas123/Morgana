import Foundation

/// Last playback session on disk. Only ids are saved; the tracks are looked up in the library.
/// The queue (which can be long) goes to a file and is written only when it changes; the
/// position, which changes all the time, goes to preferences.
enum PlaybackStore {
    struct Session {
        let queue: [UUID]
        let original: [UUID]
        let currentID: UUID?
        let position: Double
        let shuffle: Bool
        let repeatName: String
    }

    private struct Queue: Codable {
        let queue: [UUID]
        let original: [UUID]
    }

    private static let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("playback.json")
    }()

    static func saveQueue(_ queue: [UUID], original: [UUID]) {
        guard let data = try? JSONEncoder().encode(Queue(queue: queue, original: original)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func saveState(currentID: UUID, position: Double, shuffle: Bool, repeatName: String) {
        let defaults = UserDefaults.standard
        defaults.set(currentID.uuidString, forKey: "playback.track")
        defaults.set(position, forKey: "playback.position")
        defaults.set(shuffle, forKey: "playback.shuffle")
        defaults.set(repeatName, forKey: "playback.repeat")
    }

    static func load() -> Session? {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(Queue.self, from: data) else { return nil }
        let defaults = UserDefaults.standard
        return Session(
            queue: saved.queue,
            original: saved.original,
            currentID: defaults.string(forKey: "playback.track").flatMap { UUID(uuidString: $0) },
            position: defaults.double(forKey: "playback.position"),
            shuffle: defaults.bool(forKey: "playback.shuffle"),
            repeatName: defaults.string(forKey: "playback.repeat") ?? "off"
        )
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
