import SwiftUI

/// Settings row that shows the chosen quality and opens the transcode selector.
struct QualitySelectorRow: View {
    @Environment(\.appAccent) var appAccent
    let title: String
    let systemImage: String
    @Binding var selection: Int

    @State private var isOpen = false

    private var quality: AudioQuality { AudioQuality(rawValue: selection) ?? .original }

    var body: some View {
        Button {
            isOpen = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(appAccent)
                    .frame(width: 26)
                Text(title)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                // Only the codec here; the bitrate is chosen and shown inside the sheet.
                Text(TranscodeFormat(quality: quality).title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(appAccent.opacity(0.14)))
            }
            .contentShape(Rectangle())
        }
        .sheet(isPresented: $isOpen) {
            QualitySelectorSheet(title: title, selection: $selection)
        }
    }
}

private enum TranscodeFormat: String, CaseIterable, Identifiable {
    case original, opus, aac, mp3

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "Original"
        case .opus: return "OPUS"
        case .aac: return "AAC"
        case .mp3: return "MP3"
        }
    }

    var detail: String {
        switch self {
        case .original: return "No conversion"
        case .opus: return "Most efficient"
        case .aac: return "Native on Apple"
        case .mp3: return "Most compatible"
        }
    }

    var systemImage: String {
        switch self {
        case .original: return "waveform"
        case .opus: return "leaf"
        case .aac: return "applelogo"
        case .mp3: return "music.note"
        }
    }

    /// Available qualities, from lowest to highest bitrate.
    var qualities: [AudioQuality] {
        AudioQuality.allCases
            .filter { TranscodeFormat(quality: $0) == self }
            .sorted { $0.kbps < $1.kbps }
    }

    init(quality: AudioQuality) {
        if quality == .original {
            self = .original
        } else {
            self = TranscodeFormat(rawValue: quality.format) ?? .mp3
        }
    }
}

private struct QualitySelectorSheet: View {
    @Environment(\.appAccent) var appAccent
    let title: String
    @Binding var selection: Int

    @Environment(\.dismiss) private var dismiss

    private var quality: AudioQuality { AudioQuality(rawValue: selection) ?? .original }
    private var format: TranscodeFormat { TranscodeFormat(quality: quality) }

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(TranscodeFormat.allCases) { item in
                            formatCard(item)
                        }
                    }

                    if format != .original {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Bitrate")
                                .font(.headline)
                            HStack(spacing: 8) {
                                ForEach(format.qualities) { item in
                                    bitrateChip(item)
                                }
                            }
                        }
                    }

                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: selection)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var summary: String {
        if format == .original { return "The file as it is on the server. Best quality and the most data." }
        // A 4-minute song: kbps × 240 s / 8 / 1000 = MB.
        let megabytes = Int((Double(quality.kbps) * 0.03).rounded())
        return "About \(megabytes) MB for a 4-minute song."
    }

    private func formatCard(_ item: TranscodeFormat) -> some View {
        let isSelected = item == format

        return Button {
            select(item)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: item.systemImage)
                        .font(.title3)
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .opacity(isSelected ? 1 : 0)
                }
                .foregroundStyle(isSelected ? appAccent : Color.secondary)
                Text(item.title)
                    .font(.headline)
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isSelected ? appAccent.opacity(0.14) : Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(appAccent, lineWidth: isSelected ? 2 : 0)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func bitrateChip(_ item: AudioQuality) -> some View {
        let isSelected = item == quality

        return Button {
            selection = item.rawValue
        } label: {
            VStack(spacing: 1) {
                Text("\(item.kbps)")
                    .font(.body.weight(.semibold).monospacedDigit())
                Text("kbps")
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .foregroundStyle(isSelected ? appAccent.readableForeground : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? appAccent : Color(.secondarySystemBackground))
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Changing format keeps the bitrate as close as possible to the previous one.
    private func select(_ item: TranscodeFormat) {
        guard item != format else { return }
        let target = quality == .original ? 192 : quality.kbps
        let best = item.qualities.min { abs($0.kbps - target) < abs($1.kbps - target) }
        selection = best?.rawValue ?? AudioQuality.original.rawValue
    }
}
