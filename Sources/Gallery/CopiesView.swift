import SwiftUI

/// Exact copies in the library, side by side.
struct CopiesView: View {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    @State private var groups: [[MediaItem]]?

    var body: some View {
        Group {
            if let groups, !groups.isEmpty {
                List {
                    Section {
                        Button("Keep One of Each") { clean(groups) }
                    } footer: {
                        Text("\(groups.reduce(0) { $0 + $1.count - 1 }) extra copies, \(groups.reduce(Int64(0)) { $0 + $1[0].bytes * Int64($1.count - 1) }.formatted(.byteCount(style: .file))). They go to Recently Deleted. The one that stays keeps the albums of all of them.")
                    }
                    ForEach(groups, id: \.[0].id) { group in
                        HStack(spacing: 6) {
                            ForEach(group.prefix(4)) { ThumbView(id: $0.id).frame(width: 58, height: 58).clipShape(RoundedRectangle(cornerRadius: 6)) }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text("\(group.count) copies").font(.subheadline)
                                Button("Keep One") { clean([group]) }.font(.footnote).buttonStyle(.borderless)
                            }
                        }
                    }
                }
            } else if groups != nil {
                ContentUnavailableView("No Duplicates", systemImage: "checkmark.circle", description: Text("Every photo and video here is different."))
            } else {
                ProgressView("Comparing…")
            }
        }
        .navigationTitle("Duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.revision) {
            let items = store.library, blobs = store.blobs
            groups = await Task.detached(priority: .userInitiated) { Copies.groups(items, blobs: blobs) }.value
        }
    }

    private func clean(_ groups: [[MediaItem]]) {
        store.keepOne(of: groups)
        gallery.show("Extra copies removed")
    }
}
