import SwiftUI

/// Swipe between items, pull down to close, swipe up for info.
struct Pager: UIViewControllerRepresentable {
    let model: ViewerModel
    let ids: [UUID]
    let current: UUID
    let fit: Fit

    func makeUIViewController(context: Context) -> PagerController { PagerController(model: model) }
    func updateUIViewController(_ controller: PagerController, context: Context) {
        controller.setFit(fit)
        controller.sync(ids: ids, current: current)
    }

    static func dismantleUIViewController(_ controller: PagerController, coordinator: ()) { controller.deactivate() }
}

final class PagerController: UIPageViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
                             UIGestureRecognizerDelegate {
    private let model: ViewerModel
    private var ids: [UUID] = []
    private var shown: UUID?
    private var fit = Fit()
    private weak var active: MediaPage?
    private var settle: DispatchWorkItem?
    private lazy var pullDown = UIPanGestureRecognizer(target: self, action: #selector(pulled))

    init(model: ViewerModel) {
        self.model = model
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var page: MediaPage? { viewControllers?.first as? MediaPage }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dataSource = self
        delegate = self
        pullDown.delegate = self
        pullDown.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pullDown)
        view.subviews.compactMap { $0 as? UIScrollView }.forEach { $0.panGestureRecognizer.require(toFail: pullDown) }
        model.goForward = { [weak self] in self?.goForward() ?? false }
        model.stopPlayback = { [weak self] in self?.deactivate() }
    }

    // MARK: Pages

    private func makePage(_ id: UUID) -> MediaPage? {
        guard let item = model.store.item(id) else { return nil }
        let page = MediaPage(item: item, model: model)
        page.setFit(fit, animated: false)
        page.scroll.panGestureRecognizer.require(toFail: pullDown)
        return page
    }

    func setFit(_ new: Fit) {
        guard new != fit else { return }
        fit = new
        children.compactMap { $0 as? MediaPage }.forEach { $0.setFit(new, animated: $0 === page) }
    }

    func sync(ids new: [UUID], current: UUID) {
        guard new != ids || current != shown else { return }
        let old = shown.flatMap(new.firstIndex(of:)) ?? 0, target = new.firstIndex(of: current) ?? 0
        ids = new
        // Setting pages again, even the same one, also makes UIKit forget its cached neighbours.
        guard let page = current == shown ? page : makePage(current) else { return }
        shown = current
        setViewControllers([page], direction: target >= old ? .forward : .reverse, animated: false)
        activate(page, delay: model.isSkimming ? 0.25 : 0)
    }

    private func activate(_ page: MediaPage, delay: Double = 0) {
        page.setFit(fit, animated: true)
        settle?.cancel()
        if active !== page { active?.setActive(false) }
        active = page
        let work = DispatchWorkItem { [weak self, weak page] in
            guard let self, let page, self.active === page else { return }
            page.setActive(true)
            self.model.playback = page.playback
            self.model.pageSettled()
        }
        settle = work
        // Never change model state while SwiftUI is still updating this view.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func deactivate() {
        settle?.cancel()
        active?.setActive(false)
        active = nil
    }

    private func goForward() -> Bool {
        guard let shown, let i = ids.firstIndex(of: shown), i + 1 < ids.count, let next = makePage(ids[i + 1]) else { return false }
        setViewControllers([next], direction: .forward, animated: true) { [weak self, weak next] finished in
            guard finished, let self, let next else { return }
            self.shown = next.item.id
            self.model.show(next.item.id)
            self.activate(next)
        }
        return true
    }

    private func neighbour(of controller: UIViewController, _ step: Int) -> UIViewController? {
        guard let page = controller as? MediaPage, let i = ids.firstIndex(of: page.item.id),
              ids.indices.contains(i + step) else { return nil }
        return makePage(ids[i + step])
    }

    func pageViewController(_ c: UIPageViewController, viewControllerBefore v: UIViewController) -> UIViewController? { neighbour(of: v, -1) }
    func pageViewController(_ c: UIPageViewController, viewControllerAfter v: UIViewController) -> UIViewController? { neighbour(of: v, 1) }

    func pageViewController(_ c: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let page else { return }
        shown = page.item.id
        model.show(page.item.id)
        activate(page)
    }

    // MARK: Pull down / swipe up

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === pullDown else { return true }
        let v = pullDown.velocity(in: nil)
        return page?.isZoomed == false && abs(v.y) > abs(v.x) * 1.2
    }

    @objc private func pulled(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: nil), speed = pan.velocity(in: nil)
        switch pan.state {
        case .changed:
            if move.y > 0 || model.pull.height > 0 { model.pull = CGSize(width: move.x, height: max(0, move.y)) }
        case .ended:
            if model.pull.height > 110 || (model.pull.height > 20 && speed.y > 700) {
                model.close()
            } else {
                if move.y < -60 { model.showsInfo = true }
                withAnimation(.snappy(duration: 0.25)) { model.pull = .zero }
            }
        case .cancelled, .failed:
            withAnimation(.snappy(duration: 0.25)) { model.pull = .zero }
        default: break
        }
    }
}
