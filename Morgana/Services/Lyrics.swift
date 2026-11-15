import Foundation

/// One line of the lyrics. `time` is nil in unsynced lyrics.
struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double?
    let text: String
}

/// Lyrics ready to display. If they have timestamps (LRC), `isSynced` is true and the lines
/// are sorted by time.
struct LyricsContent: Equatable {
    var lines: [LyricLine]
    var isSynced: Bool
}

enum Lyrics {
    /// Reads the lyrics embedded in the file (off the main thread) and gets them ready to display.
    /// Returns nil if the track has no lyrics.
    static func load(from url: URL) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let raw = FLACParser.lyrics(url: url) else { return nil }
            let text = displayText(from: raw)
            return text.isEmpty ? nil : text
        }.value
    }

    /// `.lrc` file with the same name as the track, in the same folder (if it exists).
    static func siblingLRC(for audioURL: URL) -> URL? {
        let base = audioURL.deletingPathExtension()
        for ext in ["lrc", "LRC", "Lrc"] {
            let candidate = base.appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Reads a `.lrc` trying the usual encodings.
    private static func readText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")) }
        if let text = String(data: data, encoding: .utf16) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    /// Reads the lyrics and returns them line by line, with timings if synced.
    /// First looks for those embedded in the metadata; if none, a `.lrc` with the same name
    /// next to the audio file.
    static func loadContent(from url: URL) async -> LyricsContent? {
        await Task.detached(priority: .userInitiated) { () -> LyricsContent? in
            if let raw = FLACParser.lyrics(url: url) {
                let content = parse(raw)
                if !content.lines.isEmpty { return content }
            }
            if let lrc = siblingLRC(for: url), let raw = readText(at: lrc) {
                let content = parse(raw)
                if !content.lines.isEmpty { return content }
            }
            return nil
        }.value
    }

    /// Parses the lyrics: LRC (`[mm:ss.xx] text`, with several marks per line and `[offset:ms]`)
    /// or plain text.
    static func parse(_ raw: String) -> LyricsContent {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let stampRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
        let offsetRegex = try? NSRegularExpression(pattern: #"^\[offset:\s*(-?\d+)\s*\]"#, options: [.caseInsensitive])

        var offset = 0.0
        var timed: [(time: Double, text: String)] = []

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let ns = line as NSString

            if let m = offsetRegex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
               let value = Double(ns.substring(with: m.range(at: 1))) {
                offset = value / 1000
                continue
            }

            guard let regex = stampRegex else { continue }
            // Only the marks at the start of the line count.
            var stamps: [Double] = []
            var cursor = 0
            while let m = regex.firstMatch(
                in: line, options: .anchored,
                range: NSRange(location: cursor, length: ns.length - cursor)
            ) {
                let minutes = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var fraction = 0.0
                if m.range(at: 3).location != NSNotFound {
                    fraction = Double("0." + ns.substring(with: m.range(at: 3))) ?? 0
                }
                stamps.append(minutes * 60 + seconds + fraction)
                cursor = m.range.location + m.range.length
            }
            guard !stamps.isEmpty else { continue }

            var text = ns.substring(from: cursor)
            text = text.replacingOccurrences(
                of: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#, with: "", options: .regularExpression
            )
            text = text.trimmingCharacters(in: .whitespaces)
            for stamp in stamps { timed.append((max(stamp - offset, 0), text)) }
        }

        if timed.count >= 2 {
            let sorted = timed.enumerated()
                .sorted { a, b in a.element.time != b.element.time ? a.element.time < b.element.time : a.offset < b.offset }
                .map { $0.element }
            let lines = sorted.enumerated().map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
            return LyricsContent(lines: lines, isSynced: true)
        }

        let plain = displayText(from: raw)
        guard !plain.isEmpty else { return LyricsContent(lines: [], isSynced: false) }
        let lines = plain.components(separatedBy: "\n").enumerated().map {
            LyricLine(id: $0.offset, time: nil, text: $0.element)
        }
        return LyricsContent(lines: lines, isSynced: false)
    }

    /// Normalizes line breaks and strips what isn't needed from synced lyrics (LRC format):
    /// timestamps [01:23.45], per-word marks <01:23.45> and tag lines [ar:...].
    /// Unsynced lyrics are left untouched.
    static func displayText(from raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        text = text.replacingOccurrences(
            of: #"(?m)^\[[A-Za-z]{2,}:[^\]]*\][ \t]*\n?"#,
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]"#,
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#,
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"[ \t]+\n"#,
            with: "\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"\n{3,}"#,
            with: "\n\n",
            options: .regularExpression
        )

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
