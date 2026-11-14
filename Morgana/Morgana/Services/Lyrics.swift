import Foundation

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
