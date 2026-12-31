import SwiftUI

/// The row of tiny thumbnails under the current item. Drag it to skim through everything.
struct Filmstrip: UIViewRepresentable {
    let model: ViewerModel
    let ids: [UUID]
    let current: UUID
    static let height: CGFloat = 46

    func makeUIView(context: Context) -> StripView { StripView(model: model) }
    func updateUIView(_ view: StripView, context: Context) { view.sync(ids: ids, current: current) }
}

final class StripView: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private static let cell = CGSize(width: 31, height: Filmstrip.height)
    private static let gap: CGFloat = 3
    private let model: ViewerModel
    private var ids: [UUID] = []
    private var current: UUID?
    private var lastWidth: CGFloat = 0

    init(model: ViewerModel) {
        self.model = model
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = Self.cell
        layout.minimumLineSpacing = Self.gap
        super.init(frame: .zero, collectionViewLayout: layout)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        decelerationRate = .fast
        dataSource = self
        delegate = self
        register(StripCell.self, forCellWithReuseIdentifier: "cell")
        accessibilityIdentifier = "filmstrip"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var userIsScrolling: Bool { isTracking || isDragging || isDecelerating }

    func sync(ids new: [UUID], current id: UUID) {
        let listChanged = new != ids
        if listChanged { ids = new; reloadData() }
        guard listChanged || id != current else { return }
        current = id
        if !userIsScrolling { center(animated: !listChanged) }
        visibleCells.forEach { ($0 as? StripCell)?.mark(($0 as? StripCell)?.id == id) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != lastWidth, bounds.width > 0 else { return }
        lastWidth = bounds.width
        let side = (bounds.width - Self.cell.width) / 2
        contentInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        center(animated: false)
    }

    private func center(animated: Bool) {
        guard bounds.width > 0, let current, let i = ids.firstIndex(of: current) else { return }
        setContentOffset(CGPoint(x: CGFloat(i) * (Self.cell.width + Self.gap) - contentInset.left, y: 0), animated: animated)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard userIsScrolling, !ids.isEmpty else { return }
        let i = Int(((contentOffset.x + contentInset.left) / (Self.cell.width + Self.gap)).rounded())
        let id = ids[min(max(i, 0), ids.count - 1)]
        guard id != current else { return }
        model.isSkimming = true
        model.show(id)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) { if !willDecelerate { finish() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finish() }

    private func finish() {
        model.isSkimming = false
        center(animated: true)
    }

    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { ids.count }

    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier: "cell", for: path) as! StripCell
        cell.load(ids[path.item], from: model.store)
        cell.mark(ids[path.item] == current)
        return cell
    }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) { model.show(ids[path.item]) }
}

private final class StripCell: UICollectionViewCell {
    private(set) var id: UUID?
    private let picture = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.frame = contentView.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerRadius = 4
        picture.backgroundColor = UIColor(white: 0.2, alpha: 1)
        contentView.addSubview(picture)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func load(_ id: UUID, from store: VaultStore) {
        self.id = id
        picture.image = store.cachedThumb(id)
        guard picture.image == nil else { return }
        Task { [weak self] in
            let image = await store.thumb(id)
            if self?.id == id { self?.picture.image = image }
        }
    }

    func mark(_ on: Bool) {
        picture.layer.borderWidth = on ? 2 : 0
        picture.layer.borderColor = UIColor.white.cgColor
        picture.alpha = on ? 1 : 0.65
    }
}
