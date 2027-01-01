import SwiftUI

struct AlbumsView: View {
    @Environment(VaultStore.self) private var store
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: Album?
    @State private var deleting: Album?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(store.albums) { album in
                        NavigationLink(value: GridPlace.album(album.id)) { card(album) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { name = album.name; renaming = album }
                                if let i = store.albums.firstIndex(of: album), i > 0 {
                                    Button("Move to Front", systemImage: "arrow.up.to.line") {
                                        withAnimation { store.moveAlbums(from: [i], to: 0) }
                                    }
                                }
                                Button("Delete Album", systemImage: "trash", role: .destructive) { deleting = album }
                            }
                    }
                    Button { name = ""; naming = true } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.5), style: .init(lineWidth: 1.5, dash: [6]))
                                .aspectRatio(1, contentMode: .fit)
                                .overlay { Image(systemName: "plus").font(.largeTitle) }
                            Text("New Album").font(.subheadline.weight(.medium))
                            Text(" ").font(.footnote)
                        }
                    }
                }
                .padding(16)

                VStack(spacing: 0) {
                    ForEach(LibraryFilter.allCases.filter { $0 != .all }) { filter in
                        NavigationLink(value: filter) {
                            row(filter.rawValue, filter.icon, store.library.filter(filter.matches).count)
                        }
                        Divider().padding(.leading, 52)
                    }
                    NavigationLink { CopiesView() } label: { row("Duplicates", "plus.square.on.square", nil) }
                    Divider().padding(.leading, 52)
                    NavigationLink(value: GridPlace.trash) { row("Recently Deleted", "trash", store.trash.count) }
                }
                .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .navigationTitle("Albums")
            .navigationDestination(for: GridPlace.self) { place in
                switch place {
                case .album(let id): AlbumDetailView(id: id)
                case .trash: TrashView()
                case .library: EmptyView()
                }
            }
            .navigationDestination(for: LibraryFilter.self) { FilterView(filter: $0) }
            .alert("New Album", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") { withAnimation { _ = store.createAlbum(clean(name)) } }
            }
            .alert("Rename Album", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { album in
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") { store.rename(album.id, to: clean(name)) }
            }
            .confirmationDialog("Delete this album?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { album in
                Button("Delete Album", role: .destructive) { withAnimation { store.deleteAlbum(album.id) } }
            } message: { _ in Text("The photos and videos stay in your library.") }
        }
    }

    private func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    private func card(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let cover = store.cover(of: album) {
                    ThumbView(id: cover.id)
                } else {
                    Color(white: 0.14).overlay { Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary) }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(album.name).font(.subheadline.weight(.medium)).lineLimit(1)
            Text("\(store.items(in: album).count)").font(.footnote).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func row(_ title: String, _ icon: String, _ count: Int?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).foregroundStyle(.orange).frame(width: 26)
            Text(title).foregroundStyle(.white)
            Spacer()
            if let count { Text("\(count)").foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

struct AlbumDetailView: View {
    @Environment(VaultStore.self) private var store
    let id: UUID
    @State private var selection = GridSelection()

    var body: some View {
        if let album = store.albums.first(where: { $0.id == id }) {
            let items = store.items(in: album)
            MediaGrid(items: items, place: .album(id), grouped: false, selection: selection)
                .overlay {
                    if items.isEmpty {
                        ContentUnavailableView("Empty Album", systemImage: "rectangle.stack",
                                               description: Text("Tap + to add new items, or use Add to Album in your library."))
                    }
                }
                .navigationTitle(album.name)
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(selection.active)
                .toolbar { if !selection.active { ToolbarItem(placement: .topBarTrailing) { AddMenu(album: id) } } }
                .modifier(SelectionChrome(selection: selection, place: .album(id), items: items))
        }
    }
}

struct FilterView: View {
    @Environment(VaultStore.self) private var store
    let filter: LibraryFilter
    @State private var selection = GridSelection()

    var body: some View {
        let items = store.library.filter(filter.matches)
        MediaGrid(items: items, place: .library, selection: selection)
            .overlay { if items.isEmpty { ContentUnavailableView("No \(filter.rawValue)", systemImage: filter.icon) } }
            .navigationTitle(filter.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(selection.active)
            .modifier(SelectionChrome(selection: selection, place: .library, items: items))
    }
}

struct TrashView: View {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    @State private var selection = GridSelection()

    var body: some View {
        let items = store.trash
        MediaGrid(items: items, place: .trash, grouped: false, selection: selection)
            .safeAreaInset(edge: .top) {
                if !items.isEmpty {
                    Text("Items are deleted for good after \(VaultStore.trashDays) days.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8).frame(maxWidth: .infinity).background(.bar)
                }
            }
            .overlay { if items.isEmpty { ContentUnavailableView("Nothing Here", systemImage: "trash") } }
            .navigationTitle("Recently Deleted")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(selection.active)
            .toolbar {
                if !selection.active, !items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Empty") { gallery.toDelete = .init(ids: items.map(\.id)) }
                    }
                }
            }
            .modifier(SelectionChrome(selection: selection, place: .trash, items: items))
    }
}

/// "Add to Album" sheet.
struct AlbumPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    let ids: [UUID]
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button("New Album…", systemImage: "plus") { naming = true }
                ForEach(store.albums) { album in
                    Button {
                        store.add(ids, to: album.id)
                        finish(album.name)
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if let cover = store.cover(of: album) { ThumbView(id: cover.id) } else { Color(white: 0.2) }
                            }
                            .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 7))
                            Text(album.name).foregroundStyle(.white)
                            Spacer()
                            if Set(ids).isSubset(of: album.itemIDs) { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            .navigationTitle(ids.count == 1 ? "Add to Album" : "Add \(ids.count) Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New Album", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(store.createAlbum(trimmed.isEmpty ? "Untitled" : trimmed, items: ids).name)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func finish(_ album: String) {
        dismiss()
        gallery.show("Added to \(album)")
    }
}
