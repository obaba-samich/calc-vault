import SwiftUI

/// State shared by the gallery screens: the open viewer, and actions that work on any items.
@MainActor @Observable
final class GalleryModel {
    let store: VaultStore
    private(set) weak var app: AppState?
    var viewer: ViewerModel?
    var albumPicker: ItemSelection?
    var toDelete: ItemSelection?
    var busy: String?
    var notice: String?

    struct ItemSelection: Identifiable {
        let id = UUID()
        var ids: [UUID]
    }

    init(store: VaultStore, app: AppState) {
        self.store = store
        self.app = app
    }

    var isMain: Bool { store.vault.record.role == .main }

    func open(_ item: MediaItem, in items: [MediaItem], place: GridPlace, from anchor: UnitPoint) {
        guard viewer == nil else { return }
        withAnimation(.snappy(duration: 0.32)) {
            viewer = ViewerModel(gallery: self, ids: items.map(\.id), current: item.id, place: place, anchor: anchor)
        }
    }

    func share(_ ids: [UUID]) {
        let items = ids.compactMap(store.item), blobs = store.blobs
        guard !items.isEmpty, busy == nil else { return }
        Task {
            busy = "Preparing…"
            defer { busy = nil }
            do {
                let files = try await Task.detached { try items.map { try blobs.export($0).main } }.value
                guard app?.gallery === self else { return Temporary.wipe() } // locked meanwhile
                let sheet = UIActivityViewController(activityItems: files, applicationActivities: nil)
                sheet.completionWithItemsHandler = { _, _, _, _ in
                    files.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
                }
                UIApplication.shared.topController?.present(sheet, animated: true)
            } catch { store.message = error.localizedDescription }
        }
    }

    func saveToPhotos(_ ids: [UUID]) {
        let items = ids.compactMap(store.item)
        guard !items.isEmpty, busy == nil else { return }
        Task {
            busy = items.count == 1 ? "Saving…" : "Saving \(items.count) items…"
            defer { busy = nil }
            do {
                try await PhotosBridge.save(items, from: store.blobs)
                show(items.count == 1 ? "Saved to Photos" : "Saved \(items.count) items to Photos")
            } catch { store.message = error.localizedDescription }
        }
    }

    func show(_ text: String) {
        withAnimation { notice = text }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            if notice == text { withAnimation { notice = nil } }
        }
    }
}

/// Which list a grid or viewer is showing.
enum GridPlace: Hashable {
    case library, album(UUID), trash
}
