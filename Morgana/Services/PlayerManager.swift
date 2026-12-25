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

    /// Stable name for saving it.
    var name: String {
        switch self {
        case .off: return "off"
        case .all: return "all"
        case .one: return "one"
        }
    }

    init(name: String) {
        switch name {
        case "all": self = .all
        case "one": self = .one
        default: self = .off
        }
    }
}

/// Created outside the class so the closure doesn't inherit MainActor isolation
/// (the system calls it from another thread).
private func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
}

/// Info about the audio that's playing when it may differ from the original file (server).
struct StreamInfo: Sendable {
    let codec: String
    let bitrateKbps: Int?
    let transcoded: Bool
}

/// Where a track's audio comes from.
enum PlaybackSource {
    /// Can be played right away (local file or direct streaming).
    case ready(URL, StreamInfo?)
    /// Has to be prepared first (download the converted version).
    case prepare(StreamInfo, @Sendable () async throws -> URL)
}

/// Playback position, deliberately in an object separate from `PlayerManager`: it changes several
/// times a second and, if it lived in `PlayerManager`, it would redraw every screen that
/// observes it (lists with thousands of rows included). Only the progress bar observes this clock.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var currentTime: Double = 0 {
        didSet { updatedAt = Date() }
    }
    private(set) var updatedAt = Date()

    /// Estimated position between two player updates, to animate at 60 fps or more.
    /// The advance is capped in case the audio stalls while loading.
    func time(at date: Date, playing: Bool) -> Double {
        guard playing else { return currentTime }
        return currentTime + min(max(date.timeIntervalSince(updatedAt), 0), 0.35)
    }
}

@MainActor
final class PlayerManager: ObservableObject {
    let clock = PlaybackClock()
    @Published private(set) var queue: [Track] = [] {
        didSet { queueNeedsSaving = true }
    }
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    /// Shortcut to the clock. Not @Published: whoever needs to watch it advance observes `clock`.
    private var currentTime: Double {
        get { clock.currentTime }
        set { clock.currentTime = newValue }
    }
    @Published private(set) var duration: Double = 0
    @Published var repeatMode: RepeatMode = .off {
        didSet { saveState() }
    }
    /// Whether the large playback screen is open (the mini player opens it).
    @Published var showNowPlaying = false
    @Published private(set) var isShuffleOn = false
    /// True while the user is dragging the bar or a seek hasn't completed.
    /// While it is, the time observer doesn't update `currentTime`.
    @Published private(set) var isSeeking = false

    /// True while the song is downloading before it can play.
    @Published private(set) var isPreparing = false
    @Published private(set) var streamInfo: StreamInfo?
    @Published var errorMessage: String?

    var sourceProvider: (@MainActor (Track) -> PlaybackSource?)?
    /// Called when a server track fails; if it returns true, it's retried.
    var recover: (@MainActor (Track) async -> Bool)?
    var onTrackStarted: (@MainActor (Track) -> Void)?
    var onTrackListened: (@MainActor (Track, Date) -> Void)?

    /// Changes with every load, to discard work from previous tracks.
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
    /// Position to jump to when the current track gets loaded (restored session or retry).
    private var startPosition: Double = 0
    private var queueNeedsSaving = false
    private var lastSavedPosition: Double = 0

    var currentTrack: Track? {
        guard let index = currentIndex, queue.indices.contains(index) else { return nil }
        return queue[index]
    }

    init() {
        configureSession()
        observePlayer()
        configureRemoteCommands()
        observeSessionEvents()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.saveState() }
        }
    }

    // MARK: - Last session

    /// Brings back the queue, song and position of the last session, paused.
    /// Nothing is loaded until the user presses play.
    func restore(using lookup: (UUID) -> Track?) {
        guard queue.isEmpty, let saved = PlaybackStore.load() else { return }
        let tracks = saved.queue.compactMap(lookup)
        guard !tracks.isEmpty else { return }

        let index = tracks.firstIndex { $0.id == saved.currentID }
        let original = saved.original.compactMap(lookup)

        repeatMode = RepeatMode(name: saved.repeatName)
        isShuffleOn = saved.shuffle
        originalQueue = original.isEmpty ? tracks : original
        queue = tracks
        currentIndex = index ?? 0
        duration = tracks[index ?? 0].duration
        currentTime = index == nil ? 0 : min(saved.position, duration)
        startPosition = currentTime
        lastSavedPosition = currentTime
    }

    private func saveState() {
        guard let track = currentTrack else { return }
        if queueNeedsSaving {
            PlaybackStore.saveQueue(queue.map(\.id), original: originalQueue.map(\.id))
            queueNeedsSaving = false
        }
        lastSavedPosition = currentTime
        PlaybackStore.saveState(
            currentID: track.id, position: currentTime,
            shuffle: isShuffleOn, repeatName: repeatMode.name
        )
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
            // With shuffle on, the chosen song goes first and the rest are shuffled.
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
        saveState()
    }

    func resume() {
        if isPreparing {
            wantsPlay = true
            isPlaying = true
            return
        }
        guard player.currentItem != nil else {
            // Restored session, or the track never loaded (network failure): load it where it was.
            if let index = currentIndex { load(index, startAt: currentTime) }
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
        saveState()
    }

    /// Stops everything and empties the queue (e.g. when removing the server that's playing).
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
        startPosition = 0
        PlaybackStore.clear()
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

    /// The user starts dragging the bar: automatic updates stop.
    func beginScrubbing() {
        isDragging = true
        refreshSeeking()
    }

    /// The user releases the bar: playback jumps to that position and automatic updates
    /// don't resume until the seek finishes, so the indicator doesn't "bounce".
    func endScrubbing(at seconds: Double) {
        seek(to: seconds)
        isDragging = false
        refreshSeeking()
    }

    func seek(to seconds: Double) {
        let position = max(seconds, 0)
        // Nothing loaded yet: remember the position for when it is.
        guard player.currentItem != nil else {
            currentTime = position
            startPosition = position
            saveState()
            return
        }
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

    // MARK: - Track loading

    private func load(_ index: Int, isRetry: Bool = false, startAt: Double = 0) {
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
        currentTime = startAt
        startPosition = startAt
        pendingSeeks = 0
        isDragging = false
        refreshSeeking()
        resetListening()
        lastTick = startAt
        wantsPlay = true
        saveState()

        switch source {
        case .ready(let url, let info):
            isPreparing = false
            streamInfo = info
            start(url: url, track: track, index: index, isRetry: isRetry)

        case .prepare(let info, let work):
            streamInfo = info
            isPreparing = true
            // Time to finish the download with the screen off.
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
        if startPosition > 0 {
            seek(to: startPosition)
            startPosition = 0
        }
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

    /// A local file that fails is skipped. A server one is retried once and, if it keeps
    /// failing, playback stops (without going through the whole queue while offline).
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
                    self.load(index, isRetry: true, startAt: self.currentTime)
                } else {
                    self.fail("Can't connect to the server.")
                }
            }
        } else {
            fail("Couldn't play “\(track.title)”.")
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
            fail("Offline: there are no downloaded songs left in the queue.")
        } else {
            player.pause()
        }
    }

    /// Downloads the next song ahead of time if it needs preparation.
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

    // MARK: - Plays

    private func resetListening() {
        listenedSeconds = 0
        lastTick = 0
        startedAt = Date()
        listenReported = false
    }

    /// Counts the time actually listened (skips don't count). A song longer than 30 s
    /// is recorded after hearing half of it or four minutes.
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

    // MARK: - Audio session and events

    private func configureSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    private func observePlayer() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isPlaying = self.isPreparing ? self.wantsPlay : (status != .paused)
                // On pause the exact position is pinned, so the karaoke doesn't jump back.
                if status == .paused, !self.isSeeking, !self.isPreparing, self.player.currentItem != nil {
                    let seconds = self.player.currentTime().seconds
                    if seconds.isFinite { self.currentTime = seconds }
                    // Also covers pauses made by the system (calls, other apps).
                    self.saveState()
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
                guard let self, seconds.isFinite, !self.isSeeking, !self.isPreparing,
                      self.player.currentItem != nil else { return }
                self.currentTime = seconds
                if abs(seconds - self.lastSavedPosition) >= 5 { self.saveState() }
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
                self?.pause()  // for example, when headphones are disconnected
            }
        }
    }

    // MARK: - Lock screen and Control Center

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

        let elapsed = isPreparing ? 0 : (player.currentItem == nil ? currentTime : player.currentTime().seconds)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? elapsed : 0,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? 1.0 : 0.0
        ]
        // The system artwork is decoded once per album, not on every play/pause or seek.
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
