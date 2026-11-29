import AVFoundation
import MediaPlayer
import Combine
import UIKit

enum RepeatMode {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Se crea fuera de la clase para que el cierre no herede el aislamiento a MainActor
/// (el sistema lo llama desde otro hilo).
private func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
}

/// Datos del audio que está sonando cuando puede diferir del archivo original (servidor).
struct StreamInfo: Sendable {
    let codec: String
    let bitrateKbps: Int?
    let transcoded: Bool
}

/// De dónde sale el audio de una pista.
enum PlaybackSource {
    /// Se puede reproducir ya (archivo local o streaming directo).
    case ready(URL, StreamInfo?)
    /// Hay que prepararlo antes (descargar la versión convertida).
    case prepare(StreamInfo, @Sendable () async throws -> URL)
}

/// Posición de reproducción, en un objeto aparte de `PlayerManager` a propósito: cambia varias
/// veces por segundo y, si viviera en `PlayerManager`, haría redibujarse a cada pantalla que lo
/// observa (listas de miles de filas incluidas). Solo la barra de progreso observa este reloj.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var currentTime: Double = 0 {
        didSet { updatedAt = Date() }
    }
    private(set) var updatedAt = Date()

    /// Posición estimada entre dos avisos del reproductor, para animar a 60 fps o más.
    /// El avance se limita por si el audio se queda cargando.
    func time(at date: Date, playing: Bool) -> Double {
        guard playing else { return currentTime }
        return currentTime + min(max(date.timeIntervalSince(updatedAt), 0), 0.35)
    }
}

@MainActor
final class PlayerManager: ObservableObject {
    let clock = PlaybackClock()
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    /// Atajo al reloj. No es @Published: quien necesite verlo avanzar observa `clock`.
    private var currentTime: Double {
        get { clock.currentTime }
        set { clock.currentTime = newValue }
    }
    @Published private(set) var duration: Double = 0
    @Published var repeatMode: RepeatMode = .off
    /// Indica si la pantalla de reproducción grande está abierta (la abre el mini reproductor).
    @Published var showNowPlaying = false
    @Published private(set) var isShuffleOn = false
    /// Verdadero mientras el usuario arrastra la barra o hay un seek sin completar.
    /// Mientras lo está, el observador de tiempo no actualiza `currentTime`.
    @Published private(set) var isSeeking = false

    /// Verdadero mientras se descarga la canción antes de poder sonar.
    @Published private(set) var isPreparing = false
    @Published private(set) var streamInfo: StreamInfo?
    @Published var errorMessage: String?

    var sourceProvider: (@MainActor (Track) -> PlaybackSource?)?
    /// Se llama cuando falla una pista del servidor; si devuelve true, se reintenta.
    var recover: (@MainActor (Track) async -> Bool)?
    var onTrackStarted: (@MainActor (Track) -> Void)?
    var onTrackListened: (@MainActor (Track, Date) -> Void)?

    /// Cambia con cada carga, para descartar el trabajo de pistas anteriores.
    private var generation = 0
    private var wantsPlay = true
    private var prepareTask: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var listenedSeconds: Double = 0
    private var lastTick: Double = 0
    private var startedAt = Date()
    private var listenReported = false

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()
    private var itemStatusCancellable: AnyCancellable?
    private var originalQueue: [Track] = []
    private var isDragging = false
    private var pendingSeeks = 0
    private var nowPlayingArtworkKey: String?
    private var nowPlayingArtwork: MPMediaItemArtwork?

    var currentTrack: Track? {
        guard let index = currentIndex, queue.indices.contains(index) else { return nil }
        return queue[index]
    }

    init() {
        configureSession()
        observePlayer()
        configureRemoteCommands()
        observeSessionEvents()
    }

    // MARK: - Control

    func play(tracks: [Track], startAt index: Int = 0, shuffle: Bool = false) {
        guard !tracks.isEmpty else { return }
        let start = min(max(index, 0), tracks.count - 1)
        originalQueue = tracks

        if shuffle {
            isShuffleOn = true
            queue = tracks.shuffled()
            load(0)
        } else if isShuffleOn {
            // Con el aleatorio activado, la canción elegida va primero y el resto se mezcla.
            var rest = tracks
            let first = rest.remove(at: start)
            queue = [first] + rest.shuffled()
            load(0)
        } else {
            queue = tracks
            load(start)
        }
    }

    func toggleShuffle() {
        if isShuffleOn {
            isShuffleOn = false
            guard !originalQueue.isEmpty else { return }
            let current = currentTrack
            queue = originalQueue
            if let current, let index = queue.firstIndex(where: { $0.id == current.id }) {
                currentIndex = index
            }
        } else {
            isShuffleOn = true
            originalQueue = queue
            if let current = currentTrack, let index = currentIndex {
                var rest = queue
                rest.remove(at: index)
                queue = [current] + rest.shuffled()
                currentIndex = 0
            } else {
                queue = queue.shuffled()
            }
        }
    }

    func resume() {
        if isPreparing {
            wantsPlay = true
            isPlaying = true
            return
        }
        guard player.currentItem != nil else {
            // La pista no llegó a cargarse (fallo de red): se vuelve a intentar.
            if let index = currentIndex { load(index) }
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    func pause() {
        if isPreparing {
            wantsPlay = false
            isPlaying = false
        }
        player.pause()
    }

    /// Detiene todo y vacía la cola (p. ej. al eliminar el servidor que está sonando).
    func stop() {
        generation += 1
        prepareTask?.cancel()
        isPreparing = false
        endBackgroundTask()
        itemStatusCancellable = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        originalQueue = []
        currentIndex = nil
        streamInfo = nil
        duration = 0
        currentTime = 0
        showNowPlaying = false
        updateNowPlayingInfo()
    }

    func usesServer(_ id: UUID) -> Bool {
        queue.contains { $0.serverID == id }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func next() {
        guard let index = currentIndex else { return }
        if index + 1 < queue.count {
            load(index + 1)
        } else if repeatMode == .all {
            load(0)
        }
    }

    func previous() {
        guard let index = currentIndex else { return }
        if currentTime > 3 || index == 0 {
            seek(to: 0)
        } else {
            load(index - 1)
        }
    }

    /// El usuario empieza a arrastrar la barra: se detienen las actualizaciones automáticas.
    func beginScrubbing() {
        isDragging = true
        refreshSeeking()
    }

    /// El usuario suelta la barra: se salta a esa posición y las actualizaciones automáticas
    /// no se reanudan hasta que el seek termina, para que el indicador no "rebote".
    func endScrubbing(at seconds: Double) {
        seek(to: seconds)
        isDragging = false
        refreshSeeking()
    }

    func seek(to seconds: Double) {
        let position = max(seconds, 0)
        let target = CMTime(seconds: position, preferredTimescale: 600)
        currentTime = position
        pendingSeeks += 1
        refreshSeeking()
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.pendingSeeks = max(0, self.pendingSeeks - 1)
                self.refreshSeeking()
                self.updateNowPlayingInfo()
            }
        }
    }

    private func refreshSeeking() {
        let value = isDragging || pendingSeeks > 0
        if isSeeking != value { isSeeking = value }
    }

    // MARK: - Carga de pistas

    private func load(_ index: Int, isRetry: Bool = false) {
        guard queue.indices.contains(index) else { return }
        let track = queue[index]

        guard let source = sourceProvider?(track) else {
            skipUnplayable(from: index)
            return
        }

        generation += 1
        let current = generation
        prepareTask?.cancel()
        itemStatusCancellable = nil

        currentIndex = index
        duration = track.duration
        currentTime = 0
        pendingSeeks = 0
        isDragging = false
        refreshSeeking()
        resetListening()
        wantsPlay = true

        switch source {
        case .ready(let url, let info):
            isPreparing = false
            streamInfo = info
            start(url: url, track: track, index: index, isRetry: isRetry)

        case .prepare(let info, let work):
            streamInfo = info
            isPreparing = true
            // Margen para terminar la descarga con la pantalla apagada.
            beginBackgroundTask()
            player.pause()
            player.replaceCurrentItem(with: nil)
            isPlaying = true
            updateNowPlayingInfo()
            prepareTask = Task { [weak self] in
                do {
                    let url = try await work()
                    guard let self, self.generation == current else { return }
                    self.isPreparing = false
                    self.start(url: url, track: track, index: index, isRetry: isRetry)
                } catch {
                    guard let self, self.generation == current else { return }
                    self.isPreparing = false
                    self.handleFailure(track: track, index: index, isRetry: isRetry)
                }
            }
        }
    }

    private func start(url: URL, track: Track, index: Int, isRetry: Bool) {
        let current = generation
        let item = AVPlayerItem(url: url)

        if let old = endObserver { NotificationCenter.default.removeObserver(old) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.trackDidFinish() }
        }

        itemStatusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, status == .failed, self.generation == current else { return }
                self.handleFailure(track: track, index: index, isRetry: isRetry)
            }

        player.replaceCurrentItem(with: item)
        if wantsPlay {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        } else {
            isPlaying = false
        }
        updateNowPlayingInfo()
        endBackgroundTask()
        onTrackStarted?(track)
        prefetchNext(after: index)
    }

    /// Un archivo local que falla se salta. Uno del servidor se reintenta una vez y, si sigue
    /// fallando, se detiene la reproducción (sin recorrer toda la cola sin conexión).
    private func handleFailure(track: Track, index: Int, isRetry: Bool) {
        guard track.serverID != nil else {
            skipUnplayable(from: index)
            return
        }
        let current = generation
        if !isRetry, let recover {
            Task { [weak self] in
                let ok = await recover(track)
                guard let self, self.generation == current else { return }
                if ok {
                    self.load(index, isRetry: true)
                } else {
                    self.fail("No se puede conectar con el servidor.")
                }
            }
        } else {
            fail("No se pudo reproducir «\(track.title)».")
        }
    }

    private func fail(_ message: String) {
        generation += 1
        prepareTask?.cancel()
        isPreparing = false
        itemStatusCancellable = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        endBackgroundTask()
        errorMessage = message
        updateNowPlayingInfo()
    }

    private func skipUnplayable(from index: Int) {
        if index + 1 < queue.count {
            load(index + 1)
        } else if queue.indices.contains(index), queue[index].serverID != nil {
            currentIndex = index
            fail("Sin conexión: no quedan canciones descargadas en la cola.")
        } else {
            player.pause()
        }
    }

    /// Deja descargada de antemano la siguiente canción si necesita preparación.
    private func prefetchNext(after index: Int) {
        let next = index + 1 < queue.count ? index + 1 : (repeatMode == .all ? 0 : -1)
        guard queue.indices.contains(next), next != index,
              case .prepare(_, let work)? = sourceProvider?(queue[next]) else { return }
        Task { _ = try? await work() }
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "morgana.prepare") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Escuchas

    private func resetListening() {
        listenedSeconds = 0
        lastTick = 0
        startedAt = Date()
        listenReported = false
    }

    /// Cuenta el tiempo escuchado de verdad (los saltos no cuentan). Una canción de más de 30 s
    /// se registra al oír la mitad o cuatro minutos.
    private func countListening(at seconds: Double) {
        let delta = seconds - lastTick
        lastTick = seconds
        guard !listenReported, player.timeControlStatus == .playing, delta > 0, delta < 1.5,
              let track = currentTrack, duration > 30 else { return }
        listenedSeconds += delta
        if listenedSeconds >= min(duration / 2, 240) {
            listenReported = true
            onTrackListened?(track, startedAt)
        }
    }

    private func trackDidFinish() {
        guard let index = currentIndex else { return }
        switch repeatMode {
        case .one:
            seek(to: 0)
            player.play()
            resetListening()
            if let track = currentTrack { onTrackStarted?(track) }
        case .all:
            load((index + 1) % queue.count)
        case .off:
            if index + 1 < queue.count {
                load(index + 1)
            } else {
                player.pause()
                seek(to: 0)
            }
        }
    }

    // MARK: - Sesión de audio y eventos

    private func configureSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    private func observePlayer() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isPlaying = self.isPreparing ? self.wantsPlay : (status != .paused)
                // Al pausar se fija la posición exacta, para que el karaoke no retroceda.
                if status == .paused, !self.isSeeking, !self.isPreparing, self.player.currentItem != nil {
                    let seconds = self.player.currentTime().seconds
                    if seconds.isFinite { self.currentTime = seconds }
                }
                self.updateNowPlayingInfo()
            }
            .store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in
                guard let self, seconds.isFinite, !self.isSeeking, !self.isPreparing else { return }
                self.currentTime = seconds
                self.countListening(at: seconds)
            }
        }
    }

    private func observeSessionEvents() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            let typeRaw = info?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = info?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor in
                guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                if type == .ended, let optionsRaw,
                   AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                    self?.resume()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                guard let reasonRaw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
                      reason == .oldDeviceUnavailable else { return }
                self?.pause()  // por ejemplo, al desconectar los auriculares
            }
        }
    }

    // MARK: - Pantalla de bloqueo y centro de control

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        let elapsed = isPreparing ? 0 : player.currentTime().seconds
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? elapsed : 0,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? 1.0 : 0.0
        ]
        // La carátula del sistema se decodifica una vez por álbum, no en cada play/pause o seek.
        if nowPlayingArtworkKey != track.artworkKey {
            nowPlayingArtworkKey = track.artworkKey
            nowPlayingArtwork = ArtworkStore.image(key: track.artworkKey, maxPixel: 600).map(makeArtwork)
            if nowPlayingArtwork == nil, track.serverID != nil { fetchNowPlayingArtwork(key: track.artworkKey) }
        }
        if let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func fetchNowPlayingArtwork(key: String) {
        Task { [weak self] in
            guard await RemoteArtwork.shared.ensure(key: key), let self, self.nowPlayingArtworkKey == key else { return }
            self.nowPlayingArtwork = ArtworkStore.image(key: key, maxPixel: 600).map(makeArtwork)
            self.updateNowPlayingInfo()
        }
    }
}
