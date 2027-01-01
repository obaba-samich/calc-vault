import AVFoundation
import SwiftUI

/// One video's player plus the state its controls show. Used from the main thread only.
@Observable
final class VideoPlayback {
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var duration: Double
    private(set) var speed: Float = 1
    private(set) var failed = false
    private(set) var isMuted: Bool

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored let asset: AVAsset
    /// Called when the video reaches its end. Return true to start over.
    @ObservationIgnored var onEnd: () -> Bool = { false }

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var stateObserver: NSKeyValueObservation?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var nextSeek: Double?
    @ObservationIgnored private var resumeAfterScrub = false

    init(asset: AVAsset, duration: Double) {
        self.asset = asset
        self.duration = duration
        isMuted = Prefs.bool(Prefs.muted)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        player.isMuted = isMuted
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            guard let self, !self.seeking, self.nextSeek == nil else { return }
            self.time = time.seconds
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.onEnd() {
                self.player.seek(to: .zero)
                self.play()
            }
        }
        stateObserver = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            DispatchQueue.main.async { self?.isPlaying = playing }
        }
        statusObserver = item.observe(\.status) { [weak self] item, _ in
            let failed = item.status == .failed, length = item.duration.seconds
            DispatchQueue.main.async {
                self?.failed = failed
                if length.isFinite, length > 0 { self?.duration = length }
            }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.replaceCurrentItem(with: nil)
    }

    /// The choice sticks for every video after this one.
    func setMuted(_ muted: Bool) {
        UserDefaults.standard.set(muted, forKey: Prefs.muted)
        applyMute()
    }

    private func applyMute() {
        isMuted = Prefs.bool(Prefs.muted)
        player.isMuted = isMuted
        Self.prepareAudio(muted: isMuted)
    }

    func play() {
        applyMute()
        if duration > 0, player.currentTime().seconds >= duration - 0.05 { player.seek(to: .zero) }
        player.defaultRate = speed
        player.play()
    }

    func pause() { player.pause() }
    func toggle() { isPlaying ? pause() : play() }

    func rewind() {
        pause()
        player.seek(to: .zero)
        time = 0
    }

    // Setting a rate starts a paused player, and `isPlaying` lags a moment behind, so these ask the player itself.
    func setSpeed(_ value: Float) {
        speed = value
        player.defaultRate = value
        if player.rate != 0 { player.rate = value }
    }

    /// Temporary speed while a finger is held down.
    func boost(_ on: Bool) { if player.rate != 0 { player.rate = on ? 2 : speed } }

    func skip(_ seconds: Double) { seek(to: time + seconds, exact: true) }

    // MARK: Scrubbing

    func beginScrub() {
        resumeAfterScrub = isPlaying
        pause()
    }

    func endScrub() {
        seek(to: time, exact: true)
        if resumeAfterScrub { play() }
    }

    /// Only one seek runs at a time; the newest target wins, so fast scrubbing stays smooth.
    func seek(to seconds: Double, exact: Bool = false) {
        let target = min(max(0, seconds), max(duration, 0))
        time = target
        nextSeek = target
        if !seeking { runSeek(exact: exact) }
    }

    private func runSeek(exact: Bool) {
        guard let target = nextSeek else { return }
        nextSeek = nil
        seeking = true
        let slack = exact ? CMTime.zero : CMTime(value: 1, timescale: 10)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.seeking = false
                if self.nextSeek != nil { self.runSeek(exact: exact) }
            }
        }
    }

    func currentFrame() async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return UIImage(cgImage: try await generator.image(at: player.currentTime()).image)
    }

    /// Muted videos leave other apps' music alone; with sound on, the silent switch is ignored like in Photos.
    private static func prepareAudio(muted: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let session = AVAudioSession.sharedInstance()
            if muted { try? session.setCategory(.ambient, options: .mixWithOthers) } else { try? session.setCategory(.playback, mode: .moviePlayback) }
        }
    }
}
