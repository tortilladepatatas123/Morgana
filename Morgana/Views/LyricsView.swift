import SwiftUI

/// Letra de la canción para mostrar dentro de la pantalla de reproducción.
/// Si está sincronizada, resalta la línea actual y la mantiene centrada; tocar una línea salta a ella.
struct LyricsPanel: View {
    let track: Track

    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var player: PlayerManager
    @EnvironmentObject var servers: ServerStore

    private enum LoadState {
        case loading
        case content(LyricsContent)
        case missing
    }

    @State private var state: LoadState = .loading

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missing:
                Text("Esta canción no tiene letra.")
                    .foregroundStyle(Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .content(let content):
                if content.isSynced {
                    SyncedLyrics(lines: content.lines, clock: player.clock) { time in
                        player.seek(to: time)
                    }
                } else {
                    PlainLyrics(lines: content.lines)
                }
            }
        }
        .task(id: track.id) { @MainActor in
            state = .loading
            let client = track.serverID.flatMap { servers.client(for: $0) }
            guard let content = await LyricsService.load(track: track, localURL: store.url(for: track), client: client) else {
                state = .missing
                return
            }
            state = .content(content)
        }
    }
}

/// Difumina los bordes superior e inferior de la zona de letra.
private struct LyricsEdgeFade: ViewModifier {
    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [Color.clear, Color.black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 28)
                Rectangle().fill(Color.black)
                LinearGradient(colors: [Color.black, Color.clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 28)
            }
        }
    }
}

private struct PlainLyrics: View {
    let lines: [LyricLine]

    @ScaledMetric(relativeTo: .title2) private var fontSize: CGFloat = 22

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(lines) { line in
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 32)
        }
        .modifier(LyricsEdgeFade())
    }
}

/// Una sola curva para el desplazamiento y el cambio de tamaño, para que vayan a la par.
private let lyricMotion = Animation.timingCurve(0.35, 0.05, 0.2, 1, duration: 0.75)

/// Observa el reloj y solo pasa a la vista de líneas el índice actual, para no redibujarla en cada tic.
private struct SyncedLyrics: View {
    let lines: [LyricLine]
    @ObservedObject var clock: PlaybackClock
    let onSeek: (Double) -> Void

    private var currentIndex: Int {
        // Un poco por delante, para que la línea ya esté en su sitio cuando se canta.
        let t = clock.currentTime + 0.25
        var low = 0
        var high = lines.count
        // Última línea cuyo tiempo es <= t (búsqueda binaria; las líneas están ordenadas).
        while low < high {
            let mid = (low + high) / 2
            if (lines[mid].time ?? 0) <= t { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }

    var body: some View {
        SyncedLines(lines: lines, current: currentIndex, clock: clock, onSeek: onSeek)
            .equatable()
    }
}

private struct SyncedLines: View, Equatable {
    let lines: [LyricLine]
    let current: Int
    /// No se observa aquí: solo la línea actual se redibuja con él.
    let clock: PlaybackClock
    let onSeek: (Double) -> Void

    @ScaledMetric(relativeTo: .title) private var fontSize: CGFloat = 29
    /// Verdadero mientras el usuario recorre la letra a mano: sin desenfoque ni desplazamiento automático.
    @State private var isBrowsing = false
    @State private var browsingTask: Task<Void, Never>?

    /// Altura a la que queda la línea actual.
    private let focus = UnitPoint(x: 0, y: 0.3)
    /// Aire a los lados para que el desenfoque y el brillo no se corten en el borde del scroll.
    private let bleed: CGFloat = 20

    static func == (a: SyncedLines, b: SyncedLines) -> Bool {
        a.current == b.current && a.lines == b.lines
    }

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(lines) { line in
                            LyricRow(
                                line: line,
                                distance: line.id - current,
                                isBrowsing: isBrowsing,
                                fontSize: fontSize,
                                clock: clock
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard let time = line.time else { return }
                                browsingTask?.cancel()
                                isBrowsing = false
                                onSeek(time)
                            }
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, bleed)
                    // Margen para que la primera y la última línea puedan llegar al punto de enfoque.
                    .padding(.top, geo.size.height * focus.y)
                    .padding(.bottom, geo.size.height * (1 - focus.y))
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { _ in startBrowsing() }
                        .onEnded { _ in endBrowsing(proxy) }
                )
                .modifier(LyricsEdgeFade())
                .onAppear {
                    proxy.scrollTo(max(current, 0), anchor: focus)
                }
                .onChange(of: current) { value in
                    guard !isBrowsing else { return }
                    follow(value, proxy)
                }
                .onDisappear { browsingTask?.cancel() }
            }
        }
        // El scroll se ensancha lo mismo, así el texto queda alineado como antes.
        .padding(.horizontal, -bleed)
    }

    private func follow(_ index: Int, _ proxy: ScrollViewProxy) {
        withAnimation(lyricMotion) {
            proxy.scrollTo(max(index, 0), anchor: focus)
        }
    }

    private func startBrowsing() {
        browsingTask?.cancel()
        if !isBrowsing { isBrowsing = true }
    }

    /// Tres segundos después de soltar se vuelve a la línea actual.
    private func endBrowsing(_ proxy: ScrollViewProxy) {
        browsingTask?.cancel()
        browsingTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            isBrowsing = false
            // `current` de esta copia puede estar anticuado: se calcula con el reloj.
            let now = clock.currentTime + 0.25
            follow(lines.last(where: { ($0.time ?? 0) <= now })?.id ?? 0, proxy)
        }
    }
}

/// Una línea: la actual a tamaño completo y nítida; las demás, más pequeñas y desenfocadas
/// según lo lejos que estén.
private struct LyricRow: View {
    let line: LyricLine
    /// Líneas de distancia a la actual (negativo: ya cantada).
    let distance: Int
    let isBrowsing: Bool
    let fontSize: CGFloat
    let clock: PlaybackClock

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCurrent: Bool { distance == 0 }

    private var blurRadius: CGFloat {
        // Muy lejos de la actual no se ven: no hace falta desenfocarlas.
        if isCurrent || isBrowsing || abs(distance) > 10 { return 0 }
        return min(0.6 + CGFloat(abs(distance)) * 0.9, 5)
    }

    private var dimming: Double {
        if isCurrent { return 1 }
        if isBrowsing { return 0.55 }
        return max(0.8 - Double(abs(distance)) * 0.12, 0.35)
    }

    var body: some View {
        // La vista es siempre la misma, suene o no: solo cambian sus valores, y así se animan.
        Group {
            if line.isGap {
                LyricGap(start: line.time ?? 0, end: line.end ?? 0, isCurrent: isCurrent, clock: clock)
                    .scaleEffect(isCurrent ? 1 : 0.3, anchor: .leading)
                    .opacity(isCurrent ? 1 : 0)
                    // Las pausas solo ocupan sitio mientras suenan.
                    .frame(height: isCurrent ? 40 : 1)
            } else {
                KaraokeLine(
                    activation: isCurrent ? 1 : 0,
                    line: line,
                    isCurrent: isCurrent,
                    isPast: distance < 0,
                    fontSize: fontSize,
                    clock: clock
                )
            }
        }
        .padding(.vertical, line.isGap ? 0 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(isCurrent || reduceMotion ? 1 : 0.88, anchor: .leading)
        .blur(radius: blurRadius)
        .opacity(dimming)
        .animation(reduceMotion ? .easeInOut(duration: 0.3) : lyricMotion, value: distance)
        .animation(.easeInOut(duration: 0.25), value: isBrowsing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.isGap ? "Instrumental" : line.text)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

/// Redibuja la línea actual en cada fotograma. `activation` pasa poco a poco de 0 a 1 al empezar
/// a sonar (y al revés al terminar), de modo que el color y la altura no cambian de golpe.
private struct KaraokeLine: View, Animatable {
    var activation: Double
    let line: LyricLine
    let isCurrent: Bool
    let isPast: Bool
    let fontSize: CGFloat
    let clock: PlaybackClock

    @EnvironmentObject var player: PlayerManager

    var animatableData: Double {
        get { activation }
        set { activation = newValue }
    }

    var body: some View {
        let playing = player.isPlaying && !player.isPreparing && !player.isSeeking
        // En pausa se sigue mirando el reloj de vez en cuando, por si se salta dentro de la línea.
        TimelineView(.animation(minimumInterval: playing ? nil : 0.25, paused: !isCurrent)) { context in
            LyricText(
                line: line,
                fontSize: fontSize,
                time: isCurrent ? clock.time(at: context.date, playing: playing) : (isPast ? 1e9 : -1e9),
                activation: activation
            )
        }
    }
}

/// Texto de una línea, palabra a palabra. Se usa la misma disposición en todas las líneas para
/// que el texto no cambie de saltos de línea al activarse.
private struct LyricText: View {
    let line: LyricLine
    let fontSize: CGFloat
    let time: Double
    let activation: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WordFlow(spacing: fontSize * 0.26, lineSpacing: fontSize * 0.12) {
            ForEach(line.words) { word in
                wordView(word)
                    .layoutValue(key: SpaceAfter.self, value: word.spaceAfter)
            }
        }
    }

    private func wordView(_ word: LyricWord) -> some View {
        let progress = word.progress(at: time)
        // La palabra sube un poco al empezar a cantarse y se queda arriba.
        let rise: Double = min(max((time - word.start) / 0.35, 0), 1)
        // Las palabras sostenidas brillan mientras duran.
        let glowing = word.end - word.start > 0.7 && progress > 0 && progress < 1
        let glow: Double = glowing ? sin(progress * Double.pi) * activation : 0
        // Borde suave del relleno.
        let edge = progress * 1.4 - 0.2
        // Sin sonar, toda la palabra va en blanco (la línea entera ya se atenúa).
        let pending = 1 - 0.68 * activation
        let lift: CGFloat = reduceMotion ? 0 : -fontSize * 0.07 * CGFloat(rise * (2 - rise) * activation)

        return Text(word.text)
            .font(.system(size: fontSize, weight: .heavy))
            .foregroundStyle(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: min(max(edge - 0.2, 0), 1)),
                        .init(color: .white.opacity(pending), location: min(max(edge + 0.2, 0), 1))
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .shadow(color: .white.opacity(glow * 0.55), radius: glow * 8)
            .offset(y: lift)
    }
}

private struct SpaceAfter: LayoutValueKey {
    static let defaultValue = true
}

/// Coloca las palabras en filas, como un párrafo.
private struct WordFlow: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let result = arrange(width: width, subviews: subviews)
        return CGSize(width: proposal.width ?? result.size.width, height: result.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            // Una palabra más ancha que la fila se parte.
            if size.width > width {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            widest = max(widest, x + size.width)
            x += size.width + (subview[SpaceAfter.self] ? spacing : 0)
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, CGSize(width: widest, height: y + rowHeight))
    }
}

/// Tres puntos que se van llenando durante una pausa instrumental.
private struct LyricGap: View {
    let start: Double
    let end: Double
    let isCurrent: Bool
    let clock: PlaybackClock

    @EnvironmentObject var player: PlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playing = player.isPlaying && !player.isPreparing && !player.isSeeking
        TimelineView(.animation(minimumInterval: playing ? nil : 0.25, paused: !isCurrent)) { context in
            let time = clock.time(at: context.date, playing: playing)
            let progress = min(max((time - start) / max(end - start, 0.1), 0), 1)
            let breath = reduceMotion ? 1 : 1 + 0.12 * sin(time * 2.4)

            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { dot in
                    Circle()
                        .fill(Color.white.opacity(0.25 + 0.75 * min(max(progress * 3 - Double(dot), 0), 1)))
                        .frame(width: 12, height: 12)
                }
            }
            .scaleEffect(breath, anchor: .leading)
            .padding(.vertical, 14)
        }
    }
}
