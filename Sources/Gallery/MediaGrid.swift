import SwiftUI

@MainActor @Observable
final class GridSelection {
    var active = false
    var ids: Set<UUID> = []

    func start(with id: UUID? = nil) {
        active = true
        if let id { ids.insert(id) }
    }

    func stop() {
        active = false
        ids = []
    }

    func toggle(_ id: UUID) { if ids.remove(id) == nil { ids.insert(id) } }
}

/// The photo grid used everywhere: month headers, pinch to resize, tap to open, long-press menu,
/// and tap or sideways-drag to select.
struct MediaGrid: View {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    let items: [MediaItem]
    let place: GridPlace
    var grouped = true
    let selection: GridSelection

    @AppStorage(Prefs.columns) private var columns = 3
    @AppStorage(Prefs.wholeThumbs) private var wholeThumbs = false
    @State private var sections: [Section] = []
    @State private var pinchBase: Int?
    @State private var frames = Frames()
    @State private var drag: SelectDrag?

    private static let steps = [2, 3, 4, 5, 7]

    struct Section: Identifiable, Equatable {
        let id: Int
        let title: String
        var items: [MediaItem]
    }

    /// Where the visible cells are. A plain class: moving cells must not redraw the grid.
    private final class Frames { var byID: [UUID: CGRect] = [:] }

    private struct SelectDrag {
        var sideways: Bool
        var turnsOn: Bool
        var start: Int
        var original: Set<UUID>
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                ForEach(sections) { section in
                    if !section.title.isEmpty { header(section) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2) {
                        ForEach(section.items) { cell($0) }
                    }
                }
            }
            Text(summary).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 24)
        }
        .scrollDisabled(drag?.sideways == true)
        .simultaneousGesture(pinch)
        .simultaneousGesture(dragSelect, including: selection.active ? .all : .subviews)
        .onChange(of: items, initial: true) { sections = makeSections() }
        .onChange(of: grouped) { sections = makeSections() }
        .sensoryFeedback(.selection, trigger: selection.ids.count)
        .sensoryFeedback(.selection, trigger: columns)
    }

    private func header(_ section: Section) -> some View {
        HStack {
            Text(section.title).font(.title3.bold())
            Spacer()
            if selection.active {
                let ids = Set(section.items.map(\.id))
                let all = ids.isSubset(of: selection.ids)
                Button(all ? "Deselect" : "Select All") {
                    if all { selection.ids.subtract(ids) } else { selection.ids.formUnion(ids) }
                }
                .font(.subheadline)
            }
        }
        .padding(.horizontal, 14).padding(.top, 18).padding(.bottom, 8)
    }

    private func cell(_ item: MediaItem) -> some View {
        GridCell(item: item, compact: columns > 4, whole: wholeThumbs, selecting: selection.active,
                 selected: selection.ids.contains(item.id),
                 daysLeft: place == .trash ? store.daysLeft(item) : nil)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.byID[item.id] = $0 }
            .onDisappear { frames.byID[item.id] = nil }
            .onTapGesture { tap(item) }
            .contextMenu { if !selection.active { ItemMenu(item: item, place: place, selection: selection) } } preview: {
                ThumbView(id: item.id)
                    .frame(width: 320, height: min(460, 320 / max(item.aspect, 0.4)))
                    .environment(store)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.isVideo ? "Video" : "Photo") \(item.name)")
            .accessibilityAddTraits(selection.ids.contains(item.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("cell")
    }

    private func tap(_ item: MediaItem) {
        if selection.active { return selection.toggle(item.id) }
        let screen = UIApplication.shared.keyRoot?.view.bounds.size ?? CGSize(width: 1, height: 1)
        let frame = frames.byID[item.id] ?? CGRect(origin: .zero, size: screen)
        gallery.open(item, in: sections.flatMap(\.items), place: place,
                     from: UnitPoint(x: frame.midX / screen.width, y: frame.midY / screen.height))
    }

    // MARK: Gestures

    private var pinch: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.05)
            .onChanged { value in
                if pinchBase == nil { pinchBase = Self.steps.firstIndex(of: columns) ?? 1 }
                let moved = Int((log2(value.magnification) * 2).rounded())
                let step = min(max((pinchBase ?? 1) - moved, 0), Self.steps.count - 1)
                if Self.steps[step] != columns { withAnimation(.snappy) { columns = Self.steps[step] } }
            }
            .onEnded { _ in pinchBase = nil }
    }

    /// Starting sideways selects a run of items; starting up or down scrolls as usual.
    private var dragSelect: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { value in
                guard selection.active else { return }
                let order = sections.flatMap(\.items).map(\.id)
                func index(at point: CGPoint) -> Int? {
                    frames.byID.first { $0.value.contains(point) }.flatMap { order.firstIndex(of: $0.key) }
                }
                if drag == nil {
                    let sideways = abs(value.translation.width) > abs(value.translation.height)
                    guard let start = index(at: value.startLocation) else { return }
                    drag = SelectDrag(sideways: sideways, turnsOn: !selection.ids.contains(order[start]),
                                      start: start, original: selection.ids)
                }
                guard let drag, drag.sideways, drag.start < order.count, let end = index(at: value.location) else { return }
                let run = Set(order[min(drag.start, end)...max(drag.start, end)])
                let wanted = drag.turnsOn ? drag.original.union(run) : drag.original.subtracting(run)
                if wanted != selection.ids { selection.ids = wanted }
            }
            .onEnded { _ in drag = nil }
    }

    // MARK: Data

    private func makeSections() -> [Section] {
        guard grouped, !items.isEmpty else { return items.isEmpty ? [] : [Section(id: 0, title: "", items: items)] }
        let calendar = Calendar.current
        var out: [Section] = []
        for item in items {
            let parts = calendar.dateComponents([.year, .month], from: item.created)
            let key = (parts.year ?? 0) * 12 + (parts.month ?? 0)
            if out.last?.id == key {
                out[out.count - 1].items.append(item)
            } else {
                out.append(Section(id: key, title: item.created.formatted(.dateTime.month(.wide).year()), items: [item]))
            }
        }
        return out
    }

    private var summary: String {
        let videos = items.filter(\.isVideo).count, photos = items.count - videos
        var parts: [String] = []
        if photos > 0 { parts.append(photos == 1 ? "1 Photo" : "\(photos) Photos") }
        if videos > 0 { parts.append(videos == 1 ? "1 Video" : "\(videos) Videos") }
        return parts.joined(separator: ", ")
    }
}

/// Long-press menu for one item.
struct ItemMenu: View {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    let item: MediaItem
    let place: GridPlace
    let selection: GridSelection

    var body: some View {
        if place == .trash {
            Button("Recover", systemImage: "arrow.uturn.backward") { withAnimation { store.restore([item.id]) } }
            Button("Delete for Good", systemImage: "trash", role: .destructive) { gallery.toDelete = .init(ids: [item.id]) }
        } else {
            Button(item.favorite ? "Unfavorite" : "Favorite", systemImage: item.favorite ? "heart.slash" : "heart") {
                store.setFavorite([item.id], !item.favorite)
            }
            Button("Share", systemImage: "square.and.arrow.up") { gallery.share([item.id]) }
            Button("Save to Photos", systemImage: "square.and.arrow.down") { gallery.saveToPhotos([item.id]) }
            Button("Add to Album", systemImage: "rectangle.stack.badge.plus") { gallery.albumPicker = .init(ids: [item.id]) }
            if case .album(let id) = place {
                Button("Make Album Cover", systemImage: "photo") { store.setCover(item.id, of: id) }
                Button("Remove from Album", systemImage: "rectangle.stack.badge.minus") {
                    withAnimation { store.remove([item.id], from: id) }
                }
            }
            Button("Select", systemImage: "checkmark.circle") { withAnimation { selection.start(with: item.id) } }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { withAnimation { store.moveToTrash([item.id]) } }
        }
    }
}

/// Adds the Select button, the title count and the bottom action bar to a screen with a grid.
struct SelectionChrome: ViewModifier {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    let selection: GridSelection
    let place: GridPlace
    let items: [MediaItem]

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: selection.active ? .topBarLeading : .topBarTrailing) {
                    if selection.active {
                        Button(selection.ids.count == items.count ? "Deselect All" : "Select All") {
                            selection.ids = selection.ids.count == items.count ? [] : Set(items.map(\.id))
                        }
                    } else if !items.isEmpty {
                        Button("Select") { withAnimation { selection.start() } }
                    }
                }
                if selection.active {
                    ToolbarItem(placement: .principal) {
                        Text(selection.ids.isEmpty ? "Select Items" : "\(selection.ids.count) Selected").font(.headline)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { withAnimation { selection.stop() } }.fontWeight(.semibold)
                    }
                }
            }
            .toolbar(selection.active ? .hidden : .visible, for: .tabBar)
            .safeAreaInset(edge: .bottom) {
                if selection.active { bar.transition(.move(edge: .bottom)) }
            }
            .onChange(of: items) { selection.ids.formIntersection(items.map(\.id)) }
    }

    private var ordered: [UUID] { items.map(\.id).filter(selection.ids.contains) }

    private var bar: some View {
        HStack {
            if place == .trash {
                action("Recover", "arrow.uturn.backward") { store.restore(selection.ids); selection.stop() }
                Spacer()
                action("Delete", "trash") { gallery.toDelete = .init(ids: ordered); selection.stop() }
            } else {
                action("Share", "square.and.arrow.up") { gallery.share(ordered) }
                Spacer()
                action("Save to Photos", "square.and.arrow.down") { gallery.saveToPhotos(ordered) }
                Spacer()
                action("Add to Album", "rectangle.stack.badge.plus") { gallery.albumPicker = .init(ids: ordered) }
                Spacer()
                let allLoved = selection.ids.allSatisfy { store.item($0)?.favorite ?? false }
                action("Favorite", allLoved && !selection.ids.isEmpty ? "heart.fill" : "heart") { store.setFavorite(selection.ids, !allLoved) }
                if case .album(let id) = place {
                    Spacer()
                    action("Remove from Album", "rectangle.stack.badge.minus") { store.remove(selection.ids, from: id); selection.stop() }
                }
                Spacer()
                action("Delete", "trash") { store.moveToTrash(selection.ids); selection.stop() }
            }
        }
        .font(.title3)
        .padding(.horizontal, 26).padding(.vertical, 14)
        .background(.bar)
        .disabled(selection.ids.isEmpty)
    }

    private func action(_ name: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button { withAnimation { run() } } label: { Image(systemName: icon).frame(width: 34, height: 30) }
            .accessibilityLabel(name)
    }
}
