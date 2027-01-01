import AVFoundation
import LocalAuthentication
import Photos
import SwiftUI

/// Everything iOS makes the app ask for, so it can be asked in one go instead of in the middle of something.
enum Permission: CaseIterable, Identifiable {
    case photos, camera, microphone, faceID

    enum State { case unasked, on, limited, off }

    var id: Self { self }

    /// Face ID is the only one some phones don't have.
    static var offered: [Permission] { allCases.filter { $0 != .faceID || faceIDExists } }

    var title: String {
        switch self {
        case .photos: "Photos"
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .faceID: "Face ID"
        }
    }

    var icon: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .camera: "camera.fill"
        case .microphone: "mic.fill"
        case .faceID: "faceid"
        }
    }

    var why: String {
        switch self {
        case .photos: "To save items back and to remove originals. That needs Allow Full Access."
        case .camera: "To take pictures that go straight into your library."
        case .microphone: "For the sound in videos you record here."
        case .faceID: "To open your library by holding a key, if you turn that on in Settings."
        }
    }

    var state: State {
        switch self {
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .notDetermined: .unasked
            case .authorized: .on
            case .limited: .limited
            default: .off
            }
        case .camera: Self.capture(.video)
        case .microphone: Self.capture(.audio)
        case .faceID:
            // iOS doesn't tell "not asked yet" and "allowed" apart.
            if !Passcodes.biometricsAvailable { .off }
            else if Prefs.bool(Prefs.askedFaceID) || Prefs.bool(Prefs.quickUnlock) { .on }
            else { .unasked }
        }
    }

    private static func capture(_ type: AVMediaType) -> State {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .notDetermined: .unasked
        case .authorized: .on
        default: .off
        }
    }

    private static var faceIDExists: Bool {
        let context = LAContext()
        var error: NSError?
        let works = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        // "Not available" on a phone with Face ID means it was refused for this app. Not set up at all is different.
        return context.biometryType == .faceID && (works || error?.code == LAError.biometryNotAvailable.rawValue)
    }

    /// iOS's questions make the app inactive, but it hasn't been left: the calculator shouldn't cover it then.
    @MainActor private(set) static var isAsking = false

    /// Asks for everything that wasn't asked before, one after another. iOS only ever asks once.
    @MainActor static func askAll() async {
        isAsking = true
        defer { isAsking = false }
        for permission in offered where permission.state == .unasked {
            switch permission {
            case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
            case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .faceID:
                let context = LAContext()
                context.localizedFallbackTitle = ""
                _ = try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Check that it works")
                UserDefaults.standard.set(true, forKey: Prefs.askedFaceID)
            }
        }
    }
}

/// Shown once: after choosing a code, or the first time an older library is opened.
struct PermissionsPage: View {
    let done: () -> Void
    @State private var asking = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "hand.raised.fill").font(.system(size: 50)).foregroundStyle(.orange)
            Text("Permissions").font(.largeTitle.bold())
            Text("iOS asks about these one by one. You can say no to any of them and change it later.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 20) {
                ForEach(Permission.offered) { PermissionRow(permission: $0) }
            }
            Spacer()
            Button {
                asking = true
                Task {
                    await Permission.askAll()
                    finish()
                }
            } label: {
                Text("Continue").font(.headline).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .background(.orange, in: Capsule())
            }
            .accessibilityIdentifier("permissions.continue")
            Button("Not Now", action: finish).foregroundStyle(.secondary)
        }
        .disabled(asking)
        .padding(.horizontal, 32).padding(.bottom, 24)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Prefs.askedPermissions)
        done()
    }
}

private struct PermissionRow: View {
    let permission: Permission

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: permission.icon).foregroundStyle(.orange).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.title).font(.headline)
                Text(permission.why).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Settings › Permissions: what's on, and where to change it.
struct PermissionSettings: View {
    @State private var states: [Permission: Permission.State] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(Permission.offered) { permission in
                    HStack {
                        PermissionRow(permission: permission)
                        Spacer()
                        Text(name(states[permission])).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                if states.values.contains(.unasked) {
                    Button("Ask Now") { Task { await Permission.askAll(); refresh() } }
                }
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            } footer: {
                Text("iOS asks once. After that, permissions can only be changed in iOS Settings. iOS may close this app when you change one.")
            }
        }
        .navigationTitle("Permissions")
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() { states = Dictionary(uniqueKeysWithValues: Permission.offered.map { ($0, $0.state) }) }

    private func name(_ state: Permission.State?) -> String {
        switch state {
        case .on: "On"
        case .limited: "Limited"
        case .off: "Off"
        case .unasked: "Not asked"
        case nil: ""
        }
    }
}
