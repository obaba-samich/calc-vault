import SwiftUI

struct ViewerView: View {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    @Bindable var model: ViewerModel

    @AppStorage(Prefs.fitVideos) private var fitVideos = true
    @AppStorage(Prefs.fitPhotos) private var fitPhotos = true
    @AppStorage(Prefs.clearBars) private var clearBars = true
    @AppStorage(Prefs.showsStrip) private var showsStrip = true

    private var fit: Fit {
        Fit(isOn: model.showsControls && model.bottomEdge > 0, top: model.topEdge, bottom: model.bottomEdge,
            videos: fitVideos, photos: fitPhotos)
    }

    private var pulled: Double { min(Double(model.pull.height) / 400, 1) }

    var body: some View {
        ZStack {
            Color.black.opacity(Double(1 - pulled * 0.8)).ignoresSafeArea()
            Pager(model: model, ids: model.ids, current: model.currentID, fit: fit)
                .scaleEffect(CGFloat(1 - pulled * 0.35))
                .offset(model.pull)
                .ignoresSafeArea()
            if model.showsControls, model.pull == .zero, let item = model.item {
                VStack(spacing: 0) {
                    topBar(item).onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { model.topEdge = $0 }
                    Spacer()
                    bottomBar(item).onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { model.bottomEdge = $0 }
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!model.showsControls)
        .persistentSystemOverlays(model.showsControls ? .automatic : .hidden)
        .onChange(of: store.revision) { withAnimation { model.sync() } }
        .sheet(isPresented: $model.showsSettings) {
            NavigationStack {
                ViewerSettings()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showsSettings = false } } }
            }
            .presentationDetents([.medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .fullScreenCover(item: $model.editing) { item in
            PhotoEditor(item: item, album: { if case .album(let id) = model.place { id } else { nil } }())
                .environment(store).environment(gallery)
        }
        .sheet(isPresented: $model.showsInfo) { if let item = model.item { InfoSheet(item: item).environment(store) } }
    }

    // MARK: Top

    private func topBar(_ item: MediaItem) -> some View {
        HStack {
            Button { model.close() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44) }
                .accessibilityLabel("Back").accessibilityIdentifier("viewer.back")
            Spacer()
            VStack(spacing: 1) {
                Text(item.created.formatted(date: .abbreviated, time: .omitted)).font(.subheadline.weight(.semibold))
                Text("\(item.created.formatted(date: .omitted, time: .shortened)) · \(model.position) of \(model.ids.count)")
                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("viewer.position")
            }
            Spacer()
            menu(item)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .foregroundStyle(.white)
        .modifier(Readable(on: clearBars))
        .background { barBackground(.top) }
        .overlay(alignment: .bottomLeading) {
            if item.kind == .live {
                Label("LIVE", systemImage: "livephoto").font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .offset(x: 12, y: 36)
            }
        }
    }

    private func menu(_ item: MediaItem) -> some View {
        Menu {
            if model.place != .trash {
                Button("Add to Album", systemImage: "rectangle.stack.badge.plus") { gallery.albumPicker = .init(ids: [item.id]) }
                if case .album(let id) = model.place {
                    Button("Make Album Cover", systemImage: "photo") { store.setCover(item.id, of: id); gallery.show("Cover changed") }
                    Button("Remove from Album", systemImage: "rectangle.stack.badge.minus") { store.remove([item.id], from: id); model.close() }
                }
                Button("Save to Photos", systemImage: "square.and.arrow.down") { gallery.saveToPhotos([item.id]) }
            }
            Button("Slideshow", systemImage: "play.rectangle.on.rectangle") { model.startSlideshow() }
            if let text = item.text, !text.isEmpty {
                Button("Copy Text", systemImage: "doc.on.doc") { UIPasteboard.general.string = text; gallery.show("Text Copied") }
            }
            Button("Viewer Settings", systemImage: "gearshape") { model.showsSettings = true }
            if let playback = model.playback {
                Button("Save This Frame", systemImage: "camera.viewfinder") { model.saveFrame() }
                Picker(selection: Binding(get: { playback.speed }, set: { playback.setSpeed($0) })) {
                    ForEach([Float(0.25), 0.5, 1, 1.5, 2], id: \.self) { Text("\($0.formatted())×").tag($0) }
                } label: { Label("Speed", systemImage: "gauge.with.dots.needle.67percent") }
                .pickerStyle(.menu)
            }
        } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
            .accessibilityLabel("More")
    }

    // MARK: Bottom

    private func bottomBar(_ item: MediaItem) -> some View {
        VStack(spacing: 10) {
            if item.isVideo, let playback = model.playback {
                VideoControls(playback: playback).modifier(Readable(on: clearBars)).padding(.horizontal, 16)
            }
            if showsStrip, model.ids.count > 1 {
                Filmstrip(model: model, ids: model.ids, current: model.currentID).frame(height: Filmstrip.height)
            }
            HStack {
                if model.place == .trash {
                    Button("Recover") { store.restore([item.id]) }
                    Spacer()
                    Button("Delete", role: .destructive) { gallery.toDelete = .init(ids: [item.id]) }
                } else {
                    tool("Share", "square.and.arrow.up") { gallery.share([item.id]) }
                    Spacer()
                    tool(item.favorite ? "Unfavorite" : "Favorite", item.favorite ? "heart.fill" : "heart") { store.setFavorite([item.id], !item.favorite) }
                    Spacer()
                    if item.kind == .photo || item.kind == .live {
                        tool("Edit", "slider.horizontal.3") { model.editing = item }
                        Spacer()
                    }
                    tool("Info", "info.circle") { model.showsInfo = true }
                    Spacer()
                    tool("Delete", "trash") { store.moveToTrash([item.id]); gallery.show("Moved to Recently Deleted") }
                }
            }
            .font(.title3)
            .modifier(Readable(on: clearBars))
            .padding(.horizontal, 22)
            .frame(height: 40)
        }
        .padding(.top, 10)
        .foregroundStyle(.white)
        .background { barBackground(.bottom) }
    }

    @ViewBuilder
    private func barBackground(_ edge: Edge.Set) -> some View {
        if !clearBars { Rectangle().fill(.ultraThinMaterial.opacity(0.95)).ignoresSafeArea(edges: edge) }
    }

    private func tool(_ name: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 40) }
            .accessibilityLabel(name)
    }
}

/// Keeps white icons visible over bright pictures when the bars have no background.
private struct Readable: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { content.shadow(color: .black.opacity(on ? 0.7 : 0), radius: 3) }
}

private struct VideoControls: View {
    let playback: VideoPlayback

    var body: some View {
        if playback.failed {
            Text("This video can't be played on this phone.").font(.footnote).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 12) {
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 32, height: 36)
                }
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play").accessibilityIdentifier("video.toggle")
                Text(MediaItem.clock(playback.time.rounded(.down))).accessibilityIdentifier("video.time")
                ScrubBar(playback: playback)
                Text("-" + MediaItem.clock(max(0, playback.duration - playback.time)))
                Button { playback.setMuted(!playback.isMuted) } label: {
                    Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 32, height: 36)
                }
                .accessibilityLabel(playback.isMuted ? "Unmute" : "Mute").accessibilityIdentifier("video.mute")
            }
            .font(.caption.monospacedDigit())
        }
    }
}

private struct ScrubBar: View {
    let playback: VideoPlayback
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let part = playback.duration > 0 ? min(max(playback.time / playback.duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white).frame(width: geo.size.width * part)
            }
            .frame(height: dragging ? 9 : 5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !dragging { dragging = true; playback.beginScrub() }
                    playback.seek(to: value.location.x / max(geo.size.width, 1) * playback.duration)
                }
                .onEnded { _ in
                    dragging = false
                    playback.endScrub()
                })
            .animation(.snappy(duration: 0.2), value: dragging)
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(MediaItem.clock(playback.time))
        .accessibilityAdjustableAction { playback.skip($0 == .increment ? 5 : -5) }
        .accessibilityIdentifier("video.scrub")
    }
}

private struct InfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(VaultStore.self) private var store
    let item: MediaItem
    @State private var caption = ""
    @State private var name = ""
    @State private var date = Date.now

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Add a caption", text: $caption, axis: .vertical).lineLimit(1...4) }
                Section {
                    DatePicker("Taken", selection: $date)
                    LabeledContent("Added", value: item.added.formatted(date: .abbreviated, time: .shortened))
                }
                Section {
                    LabeledContent("Name") { TextField("Name", text: $name).multilineTextAlignment(.trailing).submitLabel(.done) }
                    LabeledContent("Format", value: item.ext.uppercased())
                    LabeledContent("Dimensions", value: "\(item.width) × \(item.height)")
                    if item.isVideo { LabeledContent("Length", value: item.durationText) }
                    LabeledContent("Size", value: item.bytes.formatted(.byteCount(style: .file)))
                    let albums = store.albums.filter { $0.itemIDs.contains(item.id) }.map(\.name)
                    if !albums.isEmpty { LabeledContent("Albums", value: albums.formatted()) }
                }
                if let text = item.text, !text.isEmpty {
                    Section("Text in This Photo") {
                        Text(text).font(.callout).textSelection(.enabled)
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                    }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            caption = item.caption
            name = item.name
            date = item.created
        }
        .onDisappear {
            let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            if text != item.caption { store.setCaption(item.id, text) }
            let newName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newName.isEmpty, newName != item.name { store.setName(item.id, newName) }
            if date != item.created { store.setDate(item.id, date) }
        }
    }
}
