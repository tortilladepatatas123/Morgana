import Foundation

/// One line of the lyrics. `time` is nil in unsynced lyrics.
struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double?
    let text: String
    /// End of the singing on this line (synced lyrics only).
    var end: Double? = nil
    var words: [LyricWord] = []

    /// Instrumental break: synced line with no text.
    var isGap: Bool { time != nil && text.isEmpty }
}

/// A word with its timings. `segments` has more than one when the lyrics mark syllables.
struct LyricWord: Identifiable, Equatable {
    struct Segment: Equatable {
        var length: Int
        var start: Double
        var end: Double
    }

    let id: Int
    let text: String
    /// False in scripts without spaces (Chinese, Japanese).
    let spaceAfter: Bool
    let segments: [Segment]

    var start: Double { segments.first?.start ?? 0 }
    var end: Double { segments.last?.end ?? 0 }

    /// Portion of the word already sung, from 0 to 1.
    func progress(at time: Double) -> Double {
        let total = segments.reduce(0) { $0 + $1.length }
        guard total > 0 else { return time >= start ? 1 : 0 }
        var done = 0.0
        for segment in segments {
            let span = max(segment.end - segment.start, 0.001)
            done += Double(segment.length) * min(max((time - segment.start) / span, 0), 1)
        }
        return done / Double(total)
    }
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
        await Task.detached(priority: .userInitiated) { () async -> String? in
            guard let raw = await embeddedLyrics(url: url) else { return nil }
            let text = displayText(from: raw)
            return text.isEmpty ? nil : text
        }.value
    }

    private static func embeddedLyrics(url: URL) async -> String? {
        switch AudioFormat(url: url) {
        case .opus?: return OpusParser.lyrics(url: url)
        case .mpeg4?: return await MPEG4Metadata.lyrics(url: url)
        default: return FLACParser.lyrics(url: url)
        }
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
        await Task.detached(priority: .userInitiated) { () async -> LyricsContent? in
            if let raw = await embeddedLyrics(url: url) {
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
        var timed: [TimedLine] = []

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

            let body = ns.substring(from: cursor)
            // If the line repeats, the per-word marks shift along with it.
            let first = stamps[0]
            for stamp in stamps {
                let (text, marks) = splitWordMarks(body, shift: stamp - first - offset)
                timed.append((max(stamp - offset, 0), text, marks))
            }
        }

        if timed.count >= 2 {
            let sorted = timed.enumerated()
                .sorted { a, b in a.element.time != b.element.time ? a.element.time < b.element.time : a.offset < b.offset }
                .map { $0.element }
            return LyricsContent(lines: syncedLines(sorted), isSynced: true)
        }

        let plain = displayText(from: raw)
        guard !plain.isEmpty else { return LyricsContent(lines: [], isSynced: false) }
        let lines = plain.components(separatedBy: "\n").enumerated().map {
            LyricLine(id: $0.offset, time: nil, text: $0.element)
        }
        return LyricsContent(lines: lines, isSynced: false)
    }

    // MARK: - Word by word

    private typealias TimedLine = (time: Double, text: String, marks: [WordMark])

    /// `<mm:ss.xx>` mark: from character `index` of the text, it is sung starting at `time`.
    private struct WordMark {
        var index: Int
        var time: Double
    }

    /// Separates the text from its per-word marks ("enhanced" LRC).
    private static func splitWordMarks(_ body: String, shift: Double) -> (String, [WordMark]) {
        guard let regex = try? NSRegularExpression(pattern: #"<(\d{1,3}):(\d{2}(?:[.:]\d{1,3})?)>"#) else {
            return (body.trimmingCharacters(in: .whitespaces), [])
        }
        let ns = body as NSString
        var text = ""
        var marks: [WordMark] = []
        var cursor = 0
        for match in regex.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            text += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let seconds = Double(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
            marks.append(WordMark(index: text.count, time: max(minutes * 60 + seconds + shift, 0)))
            cursor = match.range.location + match.range.length
        }
        text += ns.substring(from: cursor)

        // When trimming leading spaces, the marks have to be moved.
        let leading = text.prefix { $0.isWhitespace }.count
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        marks = marks.map { WordMark(index: min(max($0.index - leading, 0), trimmed.count), time: $0.time) }
        return (trimmed, marks)
    }

    /// Builds the final lines: end of each one, words and instrumental breaks.
    private static func syncedLines(_ timed: [TimedLine]) -> [LyricLine] {
        var lines: [LyricLine] = []

        // Long intro: shown as a break.
        if let first = timed.first, first.time > 5, !first.text.isEmpty {
            lines.append(LyricLine(id: 0, time: 0, text: "", end: first.time))
        }

        for (i, item) in timed.enumerated() {
            let next = i + 1 < timed.count ? timed[i + 1].time : nil
            if item.text.isEmpty {
                lines.append(LyricLine(id: lines.count, time: item.time, text: "", end: next ?? item.time + 5))
                continue
            }

            let end: Double
            if let last = item.marks.last, last.index >= item.text.count {
                // Mark at the end of the text: exact end of the line.
                end = max(last.time, item.time)
            } else {
                // Without that data it's estimated from the length, without going past the next line.
                let from = item.marks.last?.time ?? item.time
                let rest = item.text.count - (item.marks.last?.index ?? 0)
                let estimate = from + max(Double(rest) * 0.09, item.marks.isEmpty ? 1.2 : 0.5)
                let limit = next.map { item.time + ($0 - item.time) * 0.95 } ?? estimate
                end = max(min(estimate, limit), from + 0.05)
            }
            let words = makeWords(item.text, marks: item.marks, start: item.time, end: end)
            lines.append(LyricLine(id: lines.count, time: item.time, text: item.text, end: end, words: words))
        }
        return lines
    }

    /// Splits the line into words and distributes the time. Marks are respected; between two
    /// marks (or with none) time is distributed by number of characters.
    private static func makeWords(_ text: String, marks: [WordMark], start: Double, end: Double) -> [LyricWord] {
        let characters = Array(text)

        // Known time points (character index → second).
        var anchors = [WordMark(index: 0, time: marks.first?.index == 0 ? marks[0].time : start)]
        for mark in marks where mark.index > anchors[anchors.count - 1].index && mark.index < characters.count {
            anchors.append(WordMark(index: mark.index, time: max(mark.time, anchors[anchors.count - 1].time)))
        }
        anchors.append(WordMark(index: characters.count, time: max(end, anchors[anchors.count - 1].time)))

        func time(at index: Int, from anchor: Int) -> Double {
            let a = anchors[anchor], b = anchors[anchor + 1]
            return a.time + (b.time - a.time) * Double(index - a.index) / Double(max(b.index - a.index, 1))
        }

        func isIdeograph(_ c: Character) -> Bool {
            guard let v = c.unicodeScalars.first?.value else { return false }
            return (0x3040...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
        }

        var words: [LyricWord] = []
        var i = 0
        while i < characters.count {
            if characters[i].isWhitespace {
                i += 1
                continue
            }
            var j = i + 1
            if !isIdeograph(characters[i]) {
                while j < characters.count, !characters[j].isWhitespace, !isIdeograph(characters[j]) { j += 1 }
            }

            var segments: [LyricWord.Segment] = []
            for k in 0..<(anchors.count - 1) {
                let low = max(i, anchors[k].index)
                let high = min(j, anchors[k + 1].index)
                guard low < high else { continue }
                segments.append(LyricWord.Segment(length: high - low, start: time(at: low, from: k), end: time(at: high, from: k)))
            }

            words.append(LyricWord(
                id: words.count,
                text: String(characters[i..<j]),
                spaceAfter: j < characters.count && characters[j].isWhitespace,
                segments: segments
            ))
            i = j
        }
        return words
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
