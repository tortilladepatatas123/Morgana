import SwiftUI

struct ArtworkView: View {
    let key: String
    var pixels: CGFloat = 300

    @State private var image: UIImage?

    init(key: String, pixels: CGFloat = 300) {
        self.key = key
        self.pixels = pixels
        // If it's already cached it's drawn on the first frame, with no icon flicker while scrolling.
        _image = State(initialValue: ArtworkStore.cachedImage(key: key, maxPixel: pixels))
    }

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.secondarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: key) {
            let key = key
            let pixels = pixels
            if let cached = ArtworkStore.cachedImage(key: key, maxPixel: pixels) {
                image = cached
                return
            }
            image = await Task.detached(priority: .utility) {
                ArtworkStore.image(key: key, maxPixel: pixels)
            }.value
            // Cover from a server that isn't on disk yet.
            if image == nil, key.hasPrefix("r-"), await RemoteArtwork.shared.ensure(key: key), !Task.isCancelled {
                image = await Task.detached(priority: .utility) {
                    ArtworkStore.image(key: key, maxPixel: pixels)
                }.value
            }
        }
    }
}

struct TrackRow: View {
    @Environment(\.appAccent) var appAccent
    let track: Track
    let isCurrent: Bool

    @EnvironmentObject var userData: PlaylistStore

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(key: track.artworkKey, pixels: 150)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(text: track.title, color: isCurrent ? appAccent : Color.primary)
                MarqueeText(text: track.artist, font: .caption, color: Color.secondary)
            }

            if userData.isFavorite(track.id) {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(.yellow)
            }

            if track.serverID != nil { DownloadBadge(trackID: track.id) }

            Text(formatTime(track.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

struct EmptyLibraryView: View {
    @Environment(\.appAccent) var appAccent
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var servers: ServerStore

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)

            if store.isScanning {
                ProgressView()
                Text(store.scanStatus)
                    .foregroundStyle(.secondary)
            } else if let id = store.activeSource {
                if let status = servers.syncStatus[id] {
                    ProgressView()
                    Text(status)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No music from the server")
                        .font(.title3.bold())
                    Button { servers.sync(id) } label: {
                        Text("Sync").foregroundStyle(appAccent.readableForeground)
                    }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Text("Your library is empty")
                    .font(.title3.bold())
                Text("Go to the Settings tab and add the folder where you keep your music files (FLAC, OPUS, AAC or ALAC).")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Animated play/pause icon: the two icons cross over with scale, rotation and fade.
/// (Works on iOS 16; `contentTransition(.symbolEffect)` only exists from iOS 17.)
struct PlayPauseIcon: View {
    let isPlaying: Bool
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            Image(systemName: "pause.fill")
                .scaleEffect(isPlaying ? 1 : 0.4)
                .rotationEffect(.degrees(isPlaying ? 0 : -90))
                .opacity(isPlaying ? 1 : 0)

            Image(systemName: "play.fill")
                .scaleEffect(isPlaying ? 0.4 : 1)
                .rotationEffect(.degrees(isPlaying ? 90 : 0))
                .opacity(isPlaying ? 0 : 1)
        }
        .font(.system(size: size))
        .animation(.spring(response: 0.32, dampingFraction: 0.7), value: isPlaying)
    }
}

/// Unstyled button that shrinks slightly when pressed.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
