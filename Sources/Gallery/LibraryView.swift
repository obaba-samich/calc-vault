import SwiftUI

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All Items", favorites = "Favorites", photos = "Photos", videos = "Videos", live = "Live Photos", gifs = "GIFs"

    var id: Self { self }

    var icon: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .favorites: return "heart"
        case .photos: return "photo"
        case .videos: return "video"
        case .live: return "livephoto"
        case .gifs: return "square.stack.3d.forward.dottedline"
        }
    }

    func matches(_ item: MediaItem) -> Bool {
        switch self {
        case .all: return true
        case .favorites: return item.favorite
        case .photos: return !item.isVideo
        case .videos: return item.isVideo
        case .live: return item.kind == .live
        case .gifs: return item.kind == .gif
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest = "Newest First", oldest = "Oldest First", added = "Recently Added", largest = "Largest First", name = "Name"
    var id: Self { self }

    func sort(_ items: [MediaItem]) -> [MediaItem] {
        switch self {
        case .newest: return items
        case .oldest: return items.reversed()
        case .added: return items.sorted { $0.added > $1.added }
        case .name: return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .largest: return items.sorted { $0.bytes > $1.bytes }
        }
    }
}

struct LibraryView: View {
    @Environment(AppState.self) private var app
    @Environment(VaultStore.self) private var store
    @State private var filter = LibraryFilter.all
    @AppStorage("sort") private var sort = LibrarySort.newest
    @AppStorage(Prefs.wholeThumbs) private var wholeThumbs = false
    @State private var search = ""
    @State private var selection = GridSelection()

    private var items: [MediaItem] {
        let words = search.lowercased().split(separator: " ")
        return sort.sort(store.library.filter { item in
            guard filter.matches(item) else { return false }
            if words.isEmpty { return true }
            let text = "\(item.name) \(item.caption) \(item.text ?? "") \(item.created.formatted(date: .complete, time: .omitted))".lowercased()
            return words.allSatisfy { text.contains($0) }
        })
    }

    var body: some View {
        let items = items
        NavigationStack {
            Group {
                if store.library.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing Hidden Yet", systemImage: "lock.rectangle.stack")
                    } description: {
                        Text("Tap + to bring in photos and videos. They're encrypted and only open with your code.")
                    }
                } else {
                    MediaGrid(items: items, place: .library,
                              grouped: sort == .newest || sort == .oldest, selection: selection)
                        .overlay {
                            if items.isEmpty {
                                if search.isEmpty { ContentUnavailableView("No \(filter.rawValue)", systemImage: filter.icon) }
                                else { ContentUnavailableView.search(text: search) }
                            }
                        }
                        .searchable(text: $search, prompt: "Name, caption, date or text in photos")
                }
            }
            .navigationTitle(filter == .all ? "Library" : filter.rawValue)
            .navigationBarTitleDisplayMode(selection.active ? .inline : .large)
            .toolbar {
                if !selection.active {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Lock", systemImage: "lock.fill") { app.lock() }.accessibilityIdentifier("lock")
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Menu {
                            Picker("Show", selection: $filter) {
                                ForEach(LibraryFilter.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                            }
                            Picker("Sort", selection: $sort) {
                                ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                            }
                            Toggle("Show Whole Pictures", systemImage: "aspectratio", isOn: $wholeThumbs)
                        } label: {
                            Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        }
                        .accessibilityLabel("Filter and sort")
                        AddMenu()
                    }
                }
            }
            .modifier(SelectionChrome(selection: selection, place: .library, items: items))
        }
    }
}
