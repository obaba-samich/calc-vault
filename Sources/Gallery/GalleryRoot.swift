import SwiftUI

struct GalleryRoot: View {
    @Environment(AppState.self) private var app
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    @State private var waiting = 0
    @State private var asksPermissions = false

    var body: some View {
        @Bindable var gallery = gallery
        @Bindable var store = store
        ZStack {
            TabView {
                LibraryView().tabItem { Label("Library", systemImage: "photo.on.rectangle.angled") }
                AlbumsView().tabItem { Label("Albums", systemImage: "rectangle.stack.fill") }
                SettingsView().tabItem { Label("Settings", systemImage: "gearshape.fill") }
            }
            .accessibilityHidden(gallery.viewer != nil)

            if let viewer = gallery.viewer {
                ViewerView(model: viewer)
                    .id(viewer.id)
                    .transition(.scale(scale: 0.2, anchor: viewer.anchor).combined(with: .opacity))
                    .zIndex(1)
            }
            overlays.zIndex(2)
        }
        .tint(.orange)
        .task { await store.readText() }
        .task {
            // The decoy never mentions these, or it would give away that there's something to hide.
            guard gallery.isMain, store.summary == nil, !store.importer.isRunning else { return }
            // Libraries from before 1.2 never saw the page during setup.
            if Prefs.bool(Prefs.askedPermissions) { await lookForDropped() } else { asksPermissions = true }
        }
        .sheet(isPresented: $asksPermissions, onDismiss: { Task { await lookForDropped() } }) {
            PermissionsPage { asksPermissions = false }.interactiveDismissDisabled()
        }
        .alert("Import from Files?", isPresented: Binding(get: { waiting > 0 }, set: { if !$0 { waiting = 0 } })) {
            Button("Import and Remove") { Task { await store.importDropped() } }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("\(waiting == 1 ? "1 file is" : "\(waiting) files are") waiting in the Calculator folder in Files. Each one is removed from there once it's safely hidden here.")
        }
        .sheet(item: $gallery.albumPicker) { AlbumPicker(ids: $0.ids) }
        .confirmationDialog("Delete for good?", isPresented: present($gallery.toDelete), titleVisibility: .visible, presenting: gallery.toDelete) { selection in
            Button(selection.ids.count == 1 ? "Delete Item" : "Delete \(selection.ids.count) Items", role: .destructive) {
                withAnimation { store.deleteForever(Set(selection.ids)) }
            }
        } message: { _ in Text("This can't be undone.") }
        .alert(store.summary?.restored == true ? "Restore finished" : "Import finished", isPresented: present($store.summary), presenting: store.summary) { summary in
            if summary.originals.isEmpty {
                Button("OK") {}
            } else {
                Button("Remove from Photos", role: .destructive) { Task { await store.removeOriginals(summary.originals) } }
                Button("Keep Originals", role: .cancel) {}
            }
        } message: { Text(text(for: $0)) }
        .alert("Heads up", isPresented: present($store.message), presenting: store.message) { _ in
            Button("OK") {}
        } message: { Text($0) }
    }

    private func lookForDropped() async {
        waiting = await Task.detached { DropFolder.waiting() }.value
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func text(for summary: ImportSummary) -> String {
        var lines: [String] = []
        if summary.restored {
            lines.append(summary.added == 1 ? "1 item was restored." : "\(summary.added) items were restored.")
            if summary.copies > 0 { lines.append(summary.copies == 1 ? "1 was already here." : "\(summary.copies) were already here.") }
            if summary.failed > 0 { lines.append("\(summary.failed) couldn't be restored.") }
            if let reason = summary.reason { lines.append(reason) }
            return lines.joined(separator: "\n")
        }
        let place = switch summary.folders?.albums ?? 0 {
        case 0: "here"
        case 1: "here, in a new album"
        case let count: "here, in \(count) new albums"
        }
        if summary.added > 0 { lines.append(summary.added == 1 ? "1 item is now hidden \(place)." : "\(summary.added) items are now hidden \(place).") }
        if summary.copies > 0 { lines.append(summary.copies == 1 ? "1 item was already here." : "\(summary.copies) items were already here.") }
        if summary.failed > 0 { lines.append("\(summary.failed) couldn't be imported. \(summary.reason ?? "")") }
        if let folders = summary.folders {
            if folders.stopped { lines.append("Stopped before the end, so the rest wasn't imported.") }
            else if summary.added == 0, summary.copies == 0, summary.failed == 0 { lines.append("There were no photos or videos to import.") }
            if folders.skipped > 0 {
                lines.append(folders.skipped == 1 ? "1 file isn't a photo or video and was skipped." : "\(folders.skipped) files aren't photos or videos and were skipped.")
            }
            if folders.moved {
                if summary.failed > 0 || folders.skipped > 0 { lines.append("What wasn't imported is still in the Calculator folder in Files.") }
            } else if summary.added > 0 { lines.append(folders.zipped ? "The zip and the originals are still in Files." : "The originals are still in Files.") }
        }
        if !summary.originals.isEmpty {
            lines.append("Remove the originals from Photos? They stay in Photos' own Recently Deleted for 30 days unless you empty it.")
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var overlays: some View {
        VStack {
            if let notice = gallery.notice {
                Text(notice).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if store.importer.isRunning {
                ImportBanner(progress: store.importer).padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.top, 6)
        .animation(.snappy, value: store.importer.isRunning)
        if let busy = gallery.busy {
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text(busy).font(.subheadline)
            }
            .padding(26)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

private struct ImportBanner: View {
    let progress: ImportProgress

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text(progress.total == 0 ? "Getting ready…" : "\(progress.title) \(min(progress.done + 1, progress.total)) of \(progress.total)").font(.subheadline.weight(.semibold))
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            }
            Button { progress.cancelled = true } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
            }
            .accessibilityLabel("Stop")
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 16)
    }
}
