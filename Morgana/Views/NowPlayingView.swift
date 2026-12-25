import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var userData: PlaylistStore
    @EnvironmentObject var servers: ServerStore

    /// Whether there are lyrics to offer. It only changes once the answer for the new track is
    /// known: meanwhile it keeps the previous value, so the button doesn't blink on every skip.
    @State private var lyricsAvailable = false
    @State private var palette = ArtworkPalette.fallback
    @State private var showLyrics = false
    /// The lyrics appear a little after everything else has moved.
    @State private var lyricsVisible = false

    var body: some View {
        // The background goes in `.background` and not as a sibling in a ZStack: the blurred cover
        // (scaledToFill) is wider than the screen and, inside a ZStack, it widened all the
        // content and clipped it at the sides.
        GeometryReader { geo in
            if let track = player.currentTrack {
                content(track: track, size: geo.size)
            } else {
                Text("Nothing is playing")
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background {
            NowPlayingBackground(palette: palette, artworkKey: player.currentTrack?.artworkKey)
        }
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .task(id: player.currentTrack?.id) { @MainActor in
            guard let track = player.currentTrack else {
                lyricsAvailable = false
                return
            }
            if track.hasLyrics == true {
                lyricsAvailable = true
                return
            }
            // For server tracks there's no way to know if there are lyrics until they're requested.
            guard let serverID = track.serverID else {
                lyricsAvailable = false
                return
            }
            let client = servers.client(for: serverID)
            let content = await LyricsService.load(track: track, localURL: nil, client: client)
            if !Task.isCancelled { lyricsAvailable = content != nil }
        }
        .task(id: player.currentTrack?.artworkKey) { @MainActor in
            guard let key = player.currentTrack?.artworkKey else { return }
            if key.hasPrefix("r-") { await RemoteArtwork.shared.ensure(key: key) }
            let result = await Task.detached(priority: .utility) {
                PaletteExtractor.palette(key: key)
            }.value
            withAnimation(.easeInOut(duration: 0.8)) {
                palette = result ?? .fallback
            }
        }
    }

    // MARK: - Layout
    //
    // No scrolling and fixed-height blocks, so nothing moves when the song changes.
    // A single layout (`NowPlayingGeometry` + `LerpFrame`) places all the pieces, with and without lyrics, and
    // computes each position from a value `t` (0 = normal, 1 = lyrics) that is animated:
    // so the cover, titles, buttons, bar and controls move to their
    // places without crossfades. The cards shrink with a blur and the lyrics come in last.

    /// Transition curve.
    private let moveAnimation = Animation.timingCurve(0.45, 0, 0.15, 1, duration: 0.6)

    private func content(track: Track, size: CGSize) -> some View {
        // Lyrics mode stays open across skips; only the button closes it.
        let lyrics = showLyrics
        let t: CGFloat = lyrics ? 1 : 0

        let geometry = NowPlayingGeometry(landscape: size.width > size.height)
        let normal = geometry.rects(compact: false, size: size)
        let compact = geometry.rects(compact: true, size: size)

        // Each piece is placed with an animatable modifier: when `t` changes inside a
        // `withAnimation`, SwiftUI recalculates its position and size on every frame.
        func piece<V: View>(_ index: Int, _ view: V) -> some View {
            view.modifier(LerpFrame(t: t, from: normal[index], to: compact[index]))
        }

        return ZStack(alignment: .topLeading) {
            piece(0, artwork(track: track, lyrics: lyrics))
            piece(1, lyricsToggle)
            piece(2, titles(track: track, lyrics: lyrics))
            piece(3, starButton(track: track))
            piece(4, lyricsSlot(track: track, lyrics: lyrics))
            piece(5, ProgressSection(clock: player.clock))
            piece(6, controls)
            piece(7, badges(track: track, collapsed: lyrics))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: - Pieces

    private func artwork(track: Track, lyrics: Bool) -> some View {
        ArtworkView(key: track.artworkKey, pixels: 900)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: lyrics ? 8 : 10, style: .continuous))
            .shadow(color: Color.black.opacity(lyrics ? 0 : 0.35), radius: lyrics ? 0 : 18, y: lyrics ? 0 : 10)
            .trackActions(track, swipe: false)
    }

    private func starButton(track: Track) -> some View {
        let isFavorite = userData.isFavorite(track.id)

        return Button {
            userData.toggleFavorite(track.id)
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(isFavorite ? Color.yellow : Color.white.opacity(0.8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorite ? "Remove from favorites" : "Add to favorites")
    }

    /// Lyrics button, above the progress bar. It always takes up its place; if the track has
    /// no lyrics it's hidden but moves nothing. With lyrics open it stays, to be able to close them.
    private var lyricsToggle: some View {
        let available = lyricsAvailable || showLyrics

        return Button {
            toggleLyrics()
        } label: {
            HStack(spacing: 6) {
                // Both icons are always there and only their opacity changes: swapping the symbol
                // could leave the old one floating on screen for a few seconds.
                ZStack {
                    Image(systemName: "quote.bubble")
                        .opacity(showLyrics ? 0 : 1)
                    Image(systemName: "quote.bubble.fill")
                        .opacity(showLyrics ? 1 : 0)
                }
                Text("Lyrics")
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.white.opacity(showLyrics ? 0.32 : 0.16)))
            // Icon, text and capsule move and fade as a single image.
            .compositingGroup()
        }
        .buttonStyle(.plain)
        .opacity(available ? 1 : 0)
        .disabled(!available)
        .accessibilityHidden(!available)
    }

    /// Title and artist: centered in the normal view, left-aligned with lyrics open.
    private func titles(track: Track, lyrics: Bool) -> some View {
        VStack(alignment: lyrics ? .leading : .center, spacing: lyrics ? 2 : 4) {
            MarqueeText(
                text: track.title,
                font: lyrics ? .headline : .title3.bold(),
                color: .white,
                alignment: lyrics ? .leading : .center,
                fps: 60
            )
            MarqueeText(
                text: track.artist,
                font: lyrics ? .subheadline : .body,
                color: Color.white.opacity(0.75),
                alignment: lyrics ? .leading : .center,
                fps: 60
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Lyrics with fade and blur; they come in once everything else is in place and leave right away.
    /// Only created with lyrics open, to avoid reading the file unless needed.
    @ViewBuilder
    private func lyricsSlot(track: Track, lyrics: Bool) -> some View {
        if lyrics {
            LyricsPanel(track: track)
                // A new panel per song, so the previous lyrics and scroll position don't carry over.
                .id(track.id)
                .transition(.identity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(lyricsVisible ? 1 : 0)
                .blur(radius: lyricsVisible ? 0 : 14)
                .animation(
                    lyricsVisible ? .easeOut(duration: 0.7) : .easeIn(duration: 0.2),
                    value: lyricsVisible
                )
        } else {
            Color.clear
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            toggleButton(systemImage: "shuffle", isOn: player.isShuffleOn) {
                player.toggleShuffle()
            }

            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 30))
            }
            .frame(maxWidth: .infinity)

            Button { player.togglePlayPause() } label: {
                PlayPauseIcon(isPlaying: player.isPlaying, size: 46)
                    .frame(width: 64, height: 64)
                    .overlay {
                        // Waiting ring while the converted song downloads.
                        if player.isPreparing {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(2.4)
                                .opacity(0.5)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .frame(maxWidth: .infinity)

            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 30))
            }
            .frame(maxWidth: .infinity)

            toggleButton(
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: player.repeatMode != .off
            ) {
                player.repeatMode = player.repeatMode.next
            }
        }
        .buttonStyle(PressableButtonStyle())
        .foregroundStyle(Color.white)
    }

    private func toggleButton(systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(isOn ? 1 : 0.5))
                Circle()
                    .fill(Color.white)
                    .frame(width: 4, height: 4)
                    .opacity(isOn ? 1 : 0)
            }
            .frame(width: 44, height: 44)
        }
        .frame(maxWidth: .infinity)
    }

    private func toggleLyrics() {
        if showLyrics {
            lyricsVisible = false
            withAnimation(moveAnimation) { showLyrics = false }
        } else {
            withAnimation(moveAnimation) { showLyrics = true }
            // The lyrics come in once everything else is in place.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                if showLyrics { lyricsVisible = true }
            }
        }
    }

    /// Info cards. When lyrics open they shrink and blur until they disappear.
    private func badges(track: Track, collapsed: Bool) -> some View {
        HStack(spacing: 6) {
            if let info = player.streamInfo, info.transcoded {
                // What's playing is a version converted by the server.
                InfoCard(title: "Codec", value: info.codec)
                if let kbps = info.bitrateKbps { InfoCard(title: "Bitrate", value: "\(kbps) kbps") }
                InfoCard(title: "Original", value: track.codecText)
            } else {
                InfoCard(title: "Codec", value: track.codecText)
                if let value = track.sampleRateText { InfoCard(title: "Sample rate", value: value) }
                if let value = track.bitDepthText { InfoCard(title: "Bit depth", value: value) }
                if let value = track.bitrateText { InfoCard(title: "Bitrate", value: value) }
            }
        }
        .scaleEffect(collapsed ? 0.6 : 1)
        .blur(radius: collapsed ? 14 : 0)
        .opacity(collapsed ? 0 : 1)
        .allowsHitTesting(!collapsed)
    }
}

/// Places a piece between its normal position (`t` = 0) and its lyrics-open position (`t` = 1).
private struct LerpFrame: ViewModifier, Animatable {
    var t: CGFloat
    let from: CGRect
    let to: CGRect

    var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }

    func body(content: Content) -> some View {
        let x = from.minX + (to.minX - from.minX) * t
        let y = from.minY + (to.minY - from.minY) * t
        let w = max(from.width + (to.width - from.width) * t, 0)
        let h = max(from.height + (to.height - from.height) * t, 0)

        content
            .frame(width: w, height: h)
            .position(x: x + w / 2, y: y + h / 2)
    }
}

/// Where each piece of the playback screen goes in each of its two views. Order:
/// cover, lyrics button, titles, star, lyrics, progress bar, controls and cards.
private struct NowPlayingGeometry {
    var landscape: Bool

    private let rowH: CGFloat = 48
    private let progressH: CGFloat = 40
    private let controlsH: CGFloat = 64
    private let badgesH: CGFloat = 54
    private let headerH: CGFloat = 56
    private let button: CGFloat = 36
    private let toggleH: CGFloat = 34
    private let toggleW: CGFloat = 112

    /// Position of each piece in one of the two views.
    func rects(compact: Bool, size: CGSize) -> [CGRect] {
        landscape ? landscapeRects(compact: compact, size: size) : portraitRects(compact: compact, size: size)
    }

    private func portraitRects(compact: Bool, size: CGSize) -> [CGRect] {
        let w = size.width, h = size.height
        let px: CGFloat = 24, top: CGFloat = 24, bottom: CGFloat = 12
        let cw = w - 2 * px
        let gap: CGFloat = 20
        let small: CGFloat = 12

        // The lyrics button always goes above the progress bar, centered.
        func toggle(progY: CGFloat) -> CGRect {
            CGRect(x: px + (cw - toggleW) / 2, y: progY - small - toggleH, width: toggleW, height: toggleH)
        }

        // Positions in the lyrics view (the lyrics are only visible there).
        let ctrlYLyrics = h - bottom - controlsH
        let progYLyrics = ctrlYLyrics - 16 - progressH
        let toggleLyrics = toggle(progY: progYLyrics)
        let panelY = top + headerH + 16
        let panel = CGRect(x: px, y: panelY, width: cw, height: max(toggleLyrics.minY - 16 - panelY, 0))

        if compact {
            return [
                CGRect(x: px, y: top, width: headerH, height: headerH),
                toggleLyrics,
                CGRect(x: px + headerH + 10, y: top, width: cw - headerH - 10 - button - 8, height: headerH),
                CGRect(x: px + cw - button, y: top + (headerH - button) / 2, width: button, height: button),
                panel,
                CGRect(x: px, y: progYLyrics, width: cw, height: progressH),
                CGRect(x: px, y: ctrlYLyrics, width: cw, height: controlsH),
                CGRect(x: px, y: h - bottom, width: cw, height: 0)
            ]
        }

        let others = gap + rowH + gap + toggleH + small + progressH + gap + controlsH + gap + badgesH
        let side = max(120, min(cw, h - top - bottom - others))
        let total = side + others
        let y0 = top + max(0, (h - top - bottom - total) / 2)
        let rowY = y0 + side + gap
        let toggleY = rowY + rowH + gap
        let progY = toggleY + toggleH + small
        let ctrlY = progY + progressH + gap
        let badY = ctrlY + controlsH + gap

        return [
            CGRect(x: px + (cw - side) / 2, y: y0, width: side, height: side),
            toggle(progY: progY),
            CGRect(x: px + button + 8, y: rowY, width: cw - 2 * button - 16, height: rowH),
            CGRect(x: px + cw - button, y: rowY + (rowH - button) / 2, width: button, height: button),
            panel,
            CGRect(x: px, y: progY, width: cw, height: progressH),
            CGRect(x: px, y: ctrlY, width: cw, height: controlsH),
            CGRect(x: px, y: badY, width: cw, height: badgesH)
        ]
    }

    private func landscapeRects(compact: Bool, size: CGSize) -> [CGRect] {
        let w = size.width, h = size.height
        let px: CGFloat = 28, top: CGFloat = 28, bottom: CGFloat = 12
        let gap: CGFloat = 12
        let leftW = w * 0.42

        let panelX = px + leftW + 28
        let panelW = max(w - px - panelX, 0)

        if compact {
            let ctrlY = h - bottom - controlsH
            let progY = ctrlY - gap - progressH
            let toggleY = progY - gap - toggleH
            return [
                CGRect(x: px, y: top, width: headerH, height: headerH),
                CGRect(x: px + (leftW - toggleW) / 2, y: toggleY, width: toggleW, height: toggleH),
                CGRect(x: px + headerH + 10, y: top, width: leftW - headerH - 10 - button - 8, height: headerH),
                CGRect(x: px + leftW - button, y: top + (headerH - button) / 2, width: button, height: button),
                CGRect(x: panelX, y: top, width: panelW, height: h - top - bottom),
                CGRect(x: px, y: progY, width: leftW, height: progressH),
                CGRect(x: px, y: ctrlY, width: leftW, height: controlsH),
                CGRect(x: px, y: h - bottom, width: leftW, height: 0)
            ]
        }

        let side = max(120, min(h - 52, w * 0.42))
        let colX = px + side + 28
        let colW = max(w - px - colX, 0)
        let colTotal = rowH + gap + toggleH + gap + progressH + gap + controlsH + gap + badgesH
        let y0 = top + max(0, (h - top - bottom - colTotal) / 2)
        let toggleY = y0 + rowH + gap
        let progY = toggleY + toggleH + gap
        let ctrlY = progY + progressH + gap
        let badY = ctrlY + controlsH + gap

        return [
            CGRect(x: px, y: (h - side) / 2, width: side, height: side),
            CGRect(x: colX + (colW - toggleW) / 2, y: toggleY, width: toggleW, height: toggleH),
            CGRect(x: colX + button + 8, y: y0, width: max(colW - 2 * button - 16, 0), height: rowH),
            CGRect(x: colX + colW - button, y: y0 + (rowH - button) / 2, width: button, height: button),
            CGRect(x: panelX, y: top, width: panelW, height: h - top - bottom),
            CGRect(x: colX, y: progY, width: colW, height: progressH),
            CGRect(x: colX, y: ctrlY, width: colW, height: controlsH),
            CGRect(x: colX, y: badY, width: colW, height: badgesH)
        ]
    }
}

// MARK: - Progress bar

/// Progress bar with its own clock: it's the only part of the screen that redraws
/// as the song advances.
private struct ProgressSection: View {
    @EnvironmentObject var player: PlayerManager
    @ObservedObject var clock: PlaybackClock

    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    private var displayedTime: Double {
        isScrubbing ? scrubValue : clock.currentTime
    }

    var body: some View {
        VStack(spacing: 2) {
            SeekBar(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubValue = $0 }
                ),
                range: 0...max(player.duration, 1)
            ) { editing in
                if editing {
                    scrubValue = clock.currentTime
                    isScrubbing = true
                    player.beginScrubbing()
                } else {
                    player.endScrubbing(at: scrubValue)
                    isScrubbing = false
                }
            }

            HStack {
                Text(formatTime(displayedTime))
                Spacer()
                // Mathematical minus sign (U+2212), not the hyphen.
                Text("\u{2212}" + formatTime(max(player.duration - displayedTime, 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.7))
        }
    }
}

/// Custom bar (the system `Slider` doesn't allow changing the track's background color):
/// white track at 15% opacity, white fill and no thumb; it thickens while dragging.
private struct SeekBar: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging = false

    private var span: Double { max(range.upperBound - range.lowerBound, 0.0001) }
    private var fraction: Double { min(max((value - range.lowerBound) / span, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)

            // Track and fill are rectangles clipped together with a capsule: the leading edge
            // of the fill stays straight and only the ends of the bar are rounded.
            ZStack(alignment: .leading) {
                Color.white.opacity(0.15)
                Color.white.frame(width: width * fraction)
            }
            .frame(height: isDragging ? 10 : 6)
            .clipShape(Capsule())
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        value = position(for: drag.location.x, width: width)
                    }
                    .onEnded { drag in
                        value = position(for: drag.location.x, width: width)
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .animation(.easeOut(duration: 0.15), value: isDragging)
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(Text("\(Int(fraction * 100)) %"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(by: 5)
            case .decrement: nudge(by: -5)
            @unknown default: break
            }
        }
    }

    private func position(for x: CGFloat, width: CGFloat) -> Double {
        range.lowerBound + min(max(Double(x / width), 0), 1) * span
    }

    private func nudge(by seconds: Double) {
        onEditingChanged(true)
        value = min(max(value + seconds, range.lowerBound), range.upperBound)
        onEditingChanged(false)
    }
}

/// Small card with a technical detail of the audio.
private struct InfoCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            // Fixed font size, without shrinking it to fit the content: that way "320 kbps" and "1411 kbps"
            // look the same and all cards are the same size (they split the width equally).
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 2)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.12))
        )
    }
}

/// Background with a soft gradient from the cover's dominant colors,
/// plus the cover itself, heavily blurred, underneath.
private struct NowPlayingBackground: View {
    let palette: ArtworkPalette
    let artworkKey: String?

    @State private var blurred: UIImage?

    var body: some View {
        ZStack {
            Color.black

            LinearGradient(
                colors: [palette.primary, palette.secondary, palette.tertiary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // The image goes in an overlay of a Color.clear and is clipped: that way it never affects the size.
            Color.clear
                .overlay {
                    if let blurred {
                        Image(uiImage: blurred)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 60)
                            .opacity(0.35)
                            .transition(.opacity)
                    }
                }
                .clipped()

            Color.black.opacity(0.15)
        }
        .ignoresSafeArea()
        .task(id: artworkKey) { @MainActor in
            guard let artworkKey else { blurred = nil; return }
            if artworkKey.hasPrefix("r-") { await RemoteArtwork.shared.ensure(key: artworkKey) }
            let image = await Task.detached(priority: .utility) {
                ArtworkStore.image(key: artworkKey, maxPixel: 120)
            }.value
            withAnimation(.easeInOut(duration: 0.6)) { blurred = image }
        }
    }
}
