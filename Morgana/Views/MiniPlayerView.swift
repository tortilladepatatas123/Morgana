import SwiftUI

/// Gap between the floating mini player and the tab bar (only without the system accessory).
private let miniPlayerGap: CGFloat = 8
/// Height of the mini player capsule (only without the system accessory).
private let miniPlayerCapsuleHeight: CGFloat = 48
/// Space to leave at the end of lists when the mini player is our own.
private let miniPlayerHeight: CGFloat = miniPlayerCapsuleHeight + miniPlayerGap + 8

enum MiniPlayerStyle {
    /// From iOS 26 the mini player is the tab bar's bottom accessory
    /// (`tabViewBottomAccessory`), the same one Apple Music uses: the system's glass capsule.
    /// On earlier versions, or if built with an older Xcode, a custom capsule is drawn.
    static var usesSystemAccessory: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }
}

/// Mini player contents, without background: cover, title, artist, play/pause and next.
struct MiniPlayerContent: View {
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        let track = player.currentTrack

        HStack(spacing: 12) {
            Group {
                if let track {
                    ArtworkView(key: track.artworkKey, pixels: 150)
                } else {
                    Color(.tertiarySystemFill)
                        .overlay(Image(systemName: "music.note").foregroundStyle(Color.secondary))
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(
                    text: track?.title ?? "Not playing",
                    font: .subheadline.weight(.semibold),
                    color: track == nil ? Color.secondary : Color.primary
                )
                if let track {
                    MarqueeText(text: track.artist, font: .caption, color: Color.secondary)
                }
            }

            Button {
                player.togglePlayPause()
            } label: {
                PlayPauseIcon(isPlaying: player.isPlaying, size: 22)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(PressableButtonStyle())

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 22))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(PressableButtonStyle())
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 12)
        .disabled(track == nil)
        .contentShape(Rectangle())
        .onTapGesture {
            if track != nil { player.showNowPlaying = true }
        }
    }
}

/// Custom capsule (only when there's no system accessory): translucent material, no other effects.
struct MiniPlayerView: View {
    @EnvironmentObject var player: PlayerManager

    var body: some View {
        if player.currentTrack != nil {
            MiniPlayerContent()
                .frame(height: miniPlayerCapsuleHeight)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal, 12)
                .padding(.bottom, miniPlayerGap)
        }
    }
}

/// Places the mini player as the tab bar's bottom accessory (iOS 26 or later).
struct MiniPlayerAccessory: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.tabViewBottomAccessory {
                MiniPlayerContent()
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Only with our own mini player: draws it floating over the screen.
struct MiniPlayerInset: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if MiniPlayerStyle.usesSystemAccessory {
            content
        } else {
            // Overlay: it doesn't reserve space by itself. Each scrolling screen reserves it with
            // `miniPlayerBottomSpacing()`.
            content.overlay(alignment: .bottom) { MiniPlayerView() }
        }
    }
}

/// Leaves space at the end of a scrolling screen so our own mini player doesn't cover the
/// last rows. Not needed with the system accessory: iOS already adjusts the margin.
struct MiniPlayerBottomSpacing: ViewModifier {
    @EnvironmentObject var player: PlayerManager

    @ViewBuilder
    func body(content: Content) -> some View {
        if MiniPlayerStyle.usesSystemAccessory {
            content
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: player.currentTrack == nil ? 0 : miniPlayerHeight)
            }
        }
    }
}

extension View {
    func miniPlayerInset() -> some View {
        modifier(MiniPlayerInset())
    }

    func miniPlayerBottomSpacing() -> some View {
        modifier(MiniPlayerBottomSpacing())
    }

    func miniPlayerAccessory() -> some View {
        modifier(MiniPlayerAccessory())
    }
}
