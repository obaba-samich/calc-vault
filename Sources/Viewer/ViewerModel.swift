import SwiftUI

@MainActor @Observable
final class ViewerModel: Identifiable {
    let id = UUID()
    let place: GridPlace
    let anchor: UnitPoint
    private(set) var ids: [UUID]
    private(set) var currentID: UUID
    /// How far the current page has been pulled down to close.
    var pull: CGSize = .zero
    var showsControls = true
    var showsInfo = false
    var showsSettings = false
    var editing: MediaItem?
    /// Bottom of the top bar and top of the bottom bar, in screen coordinates.
    var topEdge: CGFloat = 0
    var bottomEdge: CGFloat = 0
    var playback: VideoPlayback?
    private(set) var slideshow = false

    @ObservationIgnored let gallery: GalleryModel
    /// Set by the pager: animate to the next page. Returns false at the end.
    @ObservationIgnored var goForward: (() -> Bool)?
    /// Set by the pager: stop whatever is playing.
    @ObservationIgnored var stopPlayback: (() -> Void)?
    /// True while the filmstrip is being dragged, so videos don't start for every item passed.
    @ObservationIgnored var isSkimming = false
    @ObservationIgnored private var slideTimer: Task<Void, Never>?

    init(gallery: GalleryModel, ids: [UUID], current: UUID, place: GridPlace, anchor: UnitPoint) {
        self.gallery = gallery
        self.ids = ids
        currentID = current
        self.place = place
        self.anchor = anchor
    }

    var store: VaultStore { gallery.store }
    var item: MediaItem? { store.item(currentID) }
    var position: Int { (ids.firstIndex(of: currentID) ?? 0) + 1 }

    func show(_ id: UUID) {
        guard id != currentID, ids.contains(id) else { return }
        currentID = id
    }

    /// Drops items that were deleted or restored; moves on to the neighbour, or closes when empty.
    func sync() {
        let left = ids.filter { id in
            guard let item = store.item(id) else { return false }
            return (item.deletedAt != nil) == (place == .trash)
        }
        guard left.count != ids.count else { return }
        guard !left.isEmpty else { return close() }
        if !left.contains(currentID) {
            let old = ids.firstIndex(of: currentID) ?? 0
            let next = ids[old...].first(where: left.contains) ?? left[left.count - 1]
            ids = left
            currentID = next
        } else {
            ids = left
        }
    }

    func close() {
        stop()
        withAnimation(.snappy(duration: 0.28)) { gallery.viewer = nil }
    }

    func stop() {
        stopSlideshow()
        stopPlayback?()
    }

    func toggleControls() {
        if slideshow { stopSlideshow() }
        withAnimation(.easeInOut(duration: 0.2)) { showsControls.toggle() }
    }

    // MARK: Slideshow

    func startSlideshow() {
        slideshow = true
        if Prefs.bool(Prefs.slideShuffle) { ids = [currentID] + ids.filter { $0 != currentID }.shuffled() }
        UIApplication.shared.isIdleTimerDisabled = true
        withAnimation { showsControls = false }
        pageSettled()
        if let playback, !playback.isPlaying { playback.play() }
    }

    func stopSlideshow() {
        guard slideshow else { return }
        slideshow = false
        slideTimer?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Photos stay up for a few seconds; videos move on when they end.
    func pageSettled() {
        slideTimer?.cancel()
        guard slideshow, item?.isVideo == false else { return }
        slideTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, Prefs.int(Prefs.slideSeconds))))
            if !Task.isCancelled { self?.advance() }
        }
    }

    private func advance() {
        if goForward?() != true {
            if Prefs.bool(Prefs.slideRepeat), let first = ids.first, first != currentID { return show(first) }
            stopSlideshow()
            withAnimation { showsControls = true }
        }
    }

    /// Returns true if the video should start over.
    func videoEnded() -> Bool {
        if slideshow { advance(); return false }
        return Prefs.bool(Prefs.loop)
    }

    // MARK: Actions

    func saveFrame() {
        guard let playback, let item else { return }
        let store = store, gallery = gallery
        Task {
            do {
                let image = try await playback.currentFrame()
                guard let data = image.jpegData(compressionQuality: 0.95) else { throw VaultError.unsupported }
                let url = try ImportFetch.write(data, name: "\(item.name) frame", ext: "jpg")
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                try await store.add(ImportSource(main: url, created: item.created), to: nil)
                gallery.show("Frame saved to your library")
            } catch { store.message = error.localizedDescription }
        }
    }
}
