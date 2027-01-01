import CoreMotion
import SwiftUI

@MainActor @Observable
final class AppState {
    enum Screen { case setup, calculator, gallery }

    private(set) var screen: Screen = .calculator
    private(set) var gallery: GalleryModel?
    let passcodes = Passcodes()
    let calculator = CalculatorModel()
    var problem: String?

    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var leftAt: Date?
    /// A library that was locked while still importing. Reopening it must reuse the same object.
    @ObservationIgnored private var busyStores: [UUID: VaultStore] = [:]
    /// Results of imports that finished while locked, shown on the next visit.
    @ObservationIgnored private var finishedImports: [UUID: ImportSummary] = [:]
    @ObservationIgnored private let shield = PrivacyShield()
    @ObservationIgnored private let motion = CMMotionManager()

    init() {
        refresh()
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (AppState) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
        }
        on(UIApplication.willResignActiveNotification) { $0.resignActive() }
        on(UIApplication.didEnterBackgroundNotification) { $0.enterBackground() }
        on(UIApplication.didBecomeActiveNotification) { $0.becomeActive() }
    }

    private func refresh() {
        guard passcodes.status != .ready else { return }
        passcodes.load()
        if passcodes.status == .needsSetup { screen = .setup }
    }

    func finishSetup() { withAnimation { screen = .calculator } }

    // MARK: Opening

    func keyPressed(_ key: CalcKey) {
        attempt?.cancel()
        let onEquals = Prefs.bool(Prefs.needsEquals)
        switch key {
        case .digit where !onEquals: tryCode(calculator.typed, waitForMore: true)
        case .equals:
            if onEquals { tryCode(calculator.typed, waitForMore: false) }
            calculator.forgetTyped()
        default: break
        }
    }

    private func tryCode(_ code: String, waitForMore: Bool) {
        refresh()
        guard passcodes.hasCode(ofLength: code.count) else { return }
        attempt = Task {
            guard let vault = await passcodes.unlock(code), !Task.isCancelled else { return }
            // If a longer code exists, this one could be its beginning: give the next digit a moment.
            if waitForMore, passcodes.hasLongerCode(than: code.count) {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
            }
            await open(vault)
        }
    }

    func keyHeld(_ key: CalcKey) {
        guard Prefs.bool(Prefs.quickUnlock), HoldKey.opens(key, display: calculator.engine.display(digits: 9)) else { return }
        Task { if let vault = await passcodes.unlockWithBiometrics() { await open(vault) } }
    }

    func open(_ vault: UnlockedVault) async {
        guard screen != .gallery else { return }
        do {
            let store: VaultStore
            if let busy = busyStores[vault.record.id] { store = busy } else { store = try await VaultStore.open(vault) }
            #if DEBUG
            await DemoData.fillIfAsked(store)
            #endif
            guard screen != .gallery else { return }
            busyStores[vault.record.id] = nil
            store.whenImportEnds = nil
            if let summary = finishedImports.removeValue(forKey: vault.record.id) { store.summary = summary }
            gallery = GalleryModel(store: store, app: self)
            withAnimation(.snappy(duration: 0.3)) { screen = .gallery }
            calculator.reset()
            watchMotion()
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Locking

    func lock(animated: Bool = true) {
        guard screen == .gallery, let gallery else { return }
        let store = gallery.store
        gallery.viewer?.stop()
        if store.importer.isRunning {
            busyStores[store.vault.record.id] = store
            let id = store.vault.record.id
            store.whenImportEnds = { [weak self] summary in
                self?.busyStores[id] = nil
                self?.finishedImports[id] = summary
            }
        }
        FilePicker.close()
        UIApplication.shared.keyRoot?.dismiss(animated: false)
        calculator.reset()
        withAnimation(animated ? .snappy(duration: 0.3) : nil) { screen = .calculator }
        self.gallery = nil
        if busyStores.isEmpty { Temporary.wipe() }
        stopWatchingMotion()
    }

    /// Erases the open library. Erasing the main one starts the app over.
    func eraseOpenLibrary() {
        guard let gallery else { return }
        let record = gallery.store.vault.record
        do {
            if record.role == .main { for other in passcodes.records where other.id != record.id { try passcodes.remove(other.id) } }
            try passcodes.remove(record.id)
            gallery.store.importer.cancelled = true
            lock()
            if record.role == .main { UserDefaults.standard.set(false, forKey: Prefs.quickUnlock) }
            if passcodes.status == .needsSetup { withAnimation { screen = .setup } }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func resignActive() {
        if screen == .gallery, !Permission.isAsking { shield.show() }
    }

    private func enterBackground() {
        leftAt = .now
        if UserDefaults.standard.integer(forKey: Prefs.lockDelay) == 0 { lock(animated: false) }
        if screen == .gallery { shield.show() }
    }

    private func becomeActive() {
        refresh()
        if let leftAt, Date.now.timeIntervalSince(leftAt) >= Double(UserDefaults.standard.integer(forKey: Prefs.lockDelay)) {
            lock(animated: false)
        }
        leftAt = nil
        shield.hide()
    }

    // MARK: Face down and shaking

    func watchMotion() {
        stopWatchingMotion()
        let faceDown = Prefs.bool(Prefs.lockFaceDown), shake = Prefs.bool(Prefs.shakeLock)
        guard screen == .gallery, faceDown || shake, motion.isAccelerometerAvailable else { return }
        // Both signals are needed, or reading in bed with the phone overhead would lock it.
        if faceDown { UIDevice.current.isProximityMonitoringEnabled = true }
        motion.accelerometerUpdateInterval = shake ? 0.05 : 0.2
        var jolts: [Date] = []
        motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let a = data?.acceleration else { return }
            MainActor.assumeIsolated {
                if faceDown, a.z > 0.85, UIDevice.current.proximityState { self?.lock(animated: false); return }
                // Several hard jolts within a second, so a bump or a step doesn't count.
                guard shake, (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot() > 2.3 else { return }
                jolts = jolts.filter { $0.timeIntervalSinceNow > -1 } + [.now]
                if jolts.count >= 3 { self?.lock(animated: false) }
            }
        }
    }

    private func stopWatchingMotion() {
        motion.stopAccelerometerUpdates()
        UIDevice.current.isProximityMonitoringEnabled = false
    }
}

/// A calculator on its own window above everything, including sheets, so the app switcher
/// never shows the gallery.
@MainActor
final class PrivacyShield {
    private var window: UIWindow?

    func show() {
        guard window == nil, let scene = UIApplication.shared.mainScene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: CalculatorView(model: CalculatorModel()))
        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

extension UIApplication {
    var mainScene: UIWindowScene? { connectedScenes.compactMap { $0 as? UIWindowScene }.first }
    var keyRoot: UIViewController? {
        mainScene?.windows.first { $0.windowLevel == .normal }?.rootViewController
    }
    /// Waits for a menu or message that is still closing. Closing it would take along anything shown on top of it.
    func waitUntilClear() async {
        for _ in 0..<100 where keyRoot?.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
    }
    var topController: UIViewController? {
        var top = keyRoot
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
