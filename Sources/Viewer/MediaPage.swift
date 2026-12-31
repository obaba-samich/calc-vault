import AVFoundation
import ImageIO
import UIKit

/// Where the bars are, in screen coordinates, and whether items should stay clear of them.
struct Fit: Equatable {
    var isOn = false
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var videos = true
    var photos = true
}

/// One full-screen item: zoomable photo, GIF, Live Photo or video.
final class MediaPage: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let item: MediaItem
    private weak var model: ViewerModel?
    private(set) var playback: VideoPlayback?

    let scroll = UIScrollView()
    private let canvas = UIView()
    private let picture = UIImageView()
    private var video: PlayerView?
    private var live: (player: AVPlayer, view: PlayerView)?
    private var loading: Task<Void, Never>?
    private var gifRunning = false
    private var gifData: Data?
    private var readyObserver: NSKeyValueObservation?
    private var lastSize: CGSize = .zero
    private var isChangingZoom = false
    private(set) var fit = Fit()
    private(set) var isActive = false

    init(item: MediaItem, model: ViewerModel) {
        self.item = item
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit { loading?.cancel() }

    var isZoomed: Bool { scroll.zoomScale > scroll.minimumZoomScale + 0.01 }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scroll.delegate = self
        scroll.maximumZoomScale = 5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        view.addSubview(scroll)
        scroll.addSubview(canvas)
        picture.contentMode = .scaleToFill
        picture.frame = canvas.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.addSubview(picture)
        view.isAccessibilityElement = true
        view.accessibilityLabel = item.name
        view.accessibilityIdentifier = "page"

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
        single.require(toFail: double)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.3
        [double, single, hold].forEach(view.addGestureRecognizer)

        load()
    }

    // MARK: Loading

    private func load() {
        guard let store = model?.store else { return }
        let blobs = store.blobs, item = item
        picture.image = store.cachedThumb(item.id)
        if picture.image == nil {
            Task { [weak self] in
                let thumb = await store.thumb(item.id)
                if self?.picture.image == nil { self?.picture.image = thumb }
            }
        }
        if item.isVideo {
            guard let asset = try? SealedAssetLoader.asset(blobs: blobs, id: item.id, part: .main, ext: item.ext) else { return }
            let playback = VideoPlayback(asset: asset, duration: item.duration)
            playback.onEnd = { [weak self] in
                MainActor.assumeIsolated { self?.model?.videoEnded() ?? false }
            }
            let player = PlayerView(player: playback.player)
            player.frame = canvas.bounds
            player.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            canvas.addSubview(player)
            self.playback = playback
            video = player
            return
        }
        loading = Task { [weak self] in
            let gif = item.kind == .gif
            let result = await Task.detached(priority: .userInitiated) { () -> (UIImage?, Data?) in
                guard let data = try? blobs.data(item.id, .main) else { return (nil, nil) }
                return (Self.decode(data), gif ? data : nil)
            }.value
            guard let self, !Task.isCancelled else { return }
            if let image = result.0 { self.picture.image = image }
            self.gifData = result.1
            if self.isActive { self.startGIF() }
        }
    }

    /// Large enough to zoom into, small enough that three pages fit in memory.
    nonisolated private static func decode(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 4096,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    // MARK: Becoming the current page

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            startGIF()
            if let playback, let time = model?.store.item(item.id)?.resumeAt, Prefs.bool(Prefs.resumes) { playback.seek(to: time) }
            if let playback, Prefs.bool(Prefs.autoplay) || model?.slideshow == true { playback.play() }
        } else {
            gifRunning = false
            stopLive()
            rememberTime()
            playback?.rewind()
            playback?.setSpeed(1)
            isChangingZoom = false
            place()
        }
    }

    /// Long videos pick up where they were left.
    private func rememberTime() {
        guard let playback, item.duration >= 60, let store = model?.store else { return }
        let time = playback.time
        let keep = time > 5 && time < playback.duration - 5 && Prefs.bool(Prefs.resumes) ? time : nil
        let id = item.id
        // Never change the library while SwiftUI is still updating the viewer.
        DispatchQueue.main.async { store.setResume(id, keep) }
    }

    private func startGIF() {
        guard isActive, !gifRunning, let gifData else { return }
        gifRunning = true
        CGAnimateImageDataWithBlock(gifData as CFData, nil) { [weak self] _, frame, stop in
            guard let self, self.gifRunning else { return stop.pointee = true }
            self.picture.image = UIImage(cgImage: frame)
        }
    }

    // MARK: Gestures

    @objc private func singleTapped() { model?.toggleControls() }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        let x = tap.location(in: view).x / max(view.bounds.width, 1)
        if let playback, !isZoomed, x < 0.3 || x > 0.7 {
            let seconds = Double(Prefs.int(Prefs.skipSeconds))
            playback.skip(x < 0.5 ? -seconds : seconds)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        if isZoomed { return scroll.setZoomScale(1, animated: true) }
        // Zoom until the picture fills the screen, or 2.5x if it nearly does already.
        let fitted = canvas.bounds.size
        let fill = max(view.bounds.width / max(fitted.width, 1), view.bounds.height / max(fitted.height, 1))
        let scale = min(max(fill, 2.5), scroll.maximumZoomScale)
        let point = tap.location(in: canvas)
        let size = CGSize(width: view.bounds.width / scale, height: view.bounds.height / scale)
        scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    @objc private func held(_ press: UILongPressGestureRecognizer) {
        let began = press.state == .began, ended = [.ended, .cancelled, .failed].contains(press.state)
        guard began || ended else { return }
        if let playback { playback.boost(began) }
        if item.kind == .live { began ? playLive() : stopLive() }
    }

    private func playLive() {
        guard live == nil, let blobs = model?.store.blobs, let ext = item.liveExt,
              let asset = try? SealedAssetLoader.asset(blobs: blobs, id: item.id, part: .live, ext: ext) else { return }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.isMuted = Prefs.bool(Prefs.muted)
        let view = PlayerView(player: player)
        view.playerLayer.videoGravity = .resizeAspectFill
        view.frame = canvas.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.alpha = 0
        canvas.addSubview(view)
        live = (player, view)
        readyObserver = view.playerLayer.observe(\.isReadyForDisplay) { [weak view] layer, _ in
            let ready = layer.isReadyForDisplay
            DispatchQueue.main.async { if ready { UIView.animate(withDuration: 0.15) { view?.alpha = 1 } } }
        }
        player.play()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func stopLive() {
        guard let (player, view) = live else { return }
        live = nil
        readyObserver = nil
        player.pause()
        UIView.animate(withDuration: 0.2) { view.alpha = 0 } completion: { _ in view.removeFromSuperview() }
    }

    // MARK: Layout and zoom

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != lastSize, view.bounds.width > 0 else { return }
        lastSize = view.bounds.size
        scroll.zoomScale = 1
        scroll.frame = view.bounds
        place()
    }

    func setFit(_ new: Fit, animated: Bool) {
        guard new != fit else { return }
        fit = new
        guard lastSize != .zero, !isZoomed, !isChangingZoom else { return }
        guard animated else { return place() }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) { self.place() }
    }

    private var shape: CGSize { CGSize(width: max(item.width, 1), height: max(item.height, 1)) }

    /// The whole screen, or the space between the bars when they would cover part of the item.
    private var area: CGRect {
        let screen = CGRect(origin: .zero, size: lastSize)
        guard fit.isOn, item.isVideo ? fit.videos : fit.photos, fit.bottom - fit.top > 120 else { return screen }
        let full = AVMakeRect(aspectRatio: shape, insideRect: screen)
        guard full.minY < fit.top || full.maxY > fit.bottom else { return screen }
        return CGRect(x: 0, y: fit.top, width: screen.width, height: fit.bottom - fit.top)
    }

    private func place() {
        guard lastSize != .zero else { return }
        scroll.zoomScale = 1
        let fitted = AVMakeRect(aspectRatio: shape, insideRect: area).size
        canvas.frame = CGRect(origin: .zero, size: fitted)
        scroll.contentSize = fitted
        center()
        scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        isChangingZoom = true
        if model?.showsControls == true { model?.toggleControls() }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isChangingZoom = false
        if !isZoomed { UIView.animate(withDuration: 0.2) { self.place() } }
    }

    private func center() {
        let area = isZoomed ? CGRect(origin: .zero, size: lastSize) : area
        let x = max(0, (area.width - scroll.contentSize.width) / 2)
        let y = max(0, (area.height - scroll.contentSize.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: area.minY + y, left: x, bottom: lastSize.height - area.maxY + y, right: x)
    }
}

final class PlayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init(player: AVPlayer) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}
