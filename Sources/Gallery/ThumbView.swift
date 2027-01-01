import SwiftUI

/// Fills its frame with an item's thumbnail, decrypted on demand.
struct ThumbView: View {
    @Environment(VaultStore.self) private var store
    let id: UUID
    /// Shows the whole picture with space around it instead of filling the frame.
    var whole = false
    @State private var image: UIImage?

    var body: some View {
        Color(white: whole ? 0.06 : 0.12)
            .overlay {
                if let shown = image ?? store.cachedThumb(id) {
                    Image(uiImage: shown).resizable().aspectRatio(contentMode: whole ? .fit : .fill)
                }
            }
            .clipped()
            .task(id: id) {
                image = store.cachedThumb(id)
                if image == nil { image = await store.thumb(id) }
            }
    }
}

struct GridCell: View {
    let item: MediaItem
    let compact: Bool
    var whole = false
    let selecting: Bool
    let selected: Bool
    var daysLeft: Int?

    var body: some View {
        ThumbView(id: item.id, whole: whole)
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .bottom) { if !compact, hasBadge { badges } }
            .overlay { if selected { Color.white.opacity(0.3) } }
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selected ? .orange : .clear)
                        .font(compact ? .callout : .title3)
                        .shadow(radius: 2)
                        .padding(5)
                }
            }
            .contentShape(Rectangle())
    }

    private var hasBadge: Bool { item.favorite || item.kind != .photo || daysLeft != nil }

    private var badges: some View {
        HStack(spacing: 4) {
            if item.favorite { Image(systemName: "heart.fill") }
            if item.kind == .live { Image(systemName: "livephoto") }
            if item.kind == .gif { Text("GIF") }
            Spacer(minLength: 0)
            if let daysLeft { Text("\(daysLeft)d") } else if item.isVideo { Text(item.durationText).monospacedDigit() }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(5)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
    }
}
