import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The + button: Photos, camera, Files, or paste. Items go into `album` too when given.
struct AddMenu: View {
    @Environment(AppState.self) private var app
    @Environment(VaultStore.self) private var store
    var album: UUID?
    @State private var showsPhotos = false
    @State private var showsCamera = false

    var body: some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo.on.rectangle") { showsPhotos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Camera", systemImage: "camera") { showsCamera = true }
            }
            Button("Choose Files", systemImage: "folder") { pick(album == nil ? .files : .filesOnly) }
            if album == nil {
                Button("Import Folder as Album", systemImage: "rectangle.stack.badge.plus") {
                    if Signing.allowsFolders { pick(.folder) } else { explainFolders() }
                }
            }
            Button("Paste", systemImage: "doc.on.clipboard", action: paste)
        } label: {
            Image(systemName: "plus")
        }
        .disabled(store.importer.isRunning)
        .accessibilityLabel("Add")
        .accessibilityIdentifier("add")
        .sheet(isPresented: $showsPhotos) {
            PhotoPicker { results in
                showsPhotos = false
                run(results.map { ImportFetch.job($0.itemProvider, assetID: $0.assetIdentifier) })
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker { job in
                showsCamera = false
                if let job { run([job]) }
            }
            .ignoresSafeArea()
        }
    }

    /// A UIKit message, because SwiftUI's would close the Files screen that its button opens.
    private func explainFolders() {
        let help = UIAlertController(
            title: "Import a Folder",
            message: "iOS won't let this copy of the app open folders directly. Pick one of these instead:\n\n1. In Files, hold the folder and tap Copy, then come back and tap Paste Folder.\n\n2. In Files, paste the folder into On My iPhone › Calculator, then open your library again.\n\n3. In Files, hold the folder and tap Compress, then choose the zip here.",
            preferredStyle: .alert)
        help.addAction(UIAlertAction(title: "Paste Folder", style: .default) { _ in paste() })
        help.addAction(UIAlertAction(title: "Choose Zip", style: .default) { _ in pick(.zip) })
        help.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        help.view.tintColor = .systemOrange
        Task {
            await UIApplication.shared.waitUntilClear()
            if app.screen == .gallery { UIApplication.shared.topController?.present(help, animated: true) }
        }
    }

    private func pick(_ kind: FilePicker.Kind) {
        let store = store, album = album
        FilePicker.show(kind) { urls in
            Task { if kind == .folder { await store.importFolders(urls) } else { await store.importFiles(urls, album: album) } }
        }
    }

    private func paste() {
        let providers = UIPasteboard.general.itemProviders, store = store, album = album
        guard !providers.isEmpty else { return store.message = "Nothing is copied. Copy a photo, video or folder first." }
        Task { await store.importPasted(providers, album: album) }
    }

    private func run(_ jobs: [ImportJob]) {
        let store = store, album = album
        Task { await store.runImport(jobs, album: album) }
    }
}

private struct PhotoPicker: UIViewControllerRepresentable {
    let done: ([PHPickerResult]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 0
        config.filter = .any(of: [.images, .videos])
        config.preferredAssetRepresentationMode = .current // originals, no conversion
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let done: ([PHPickerResult]) -> Void
        init(done: @escaping ([PHPickerResult]) -> Void) { self.done = done }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) { done(results) }
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    let done: (ImportJob?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.videoMaximumDuration = 3600
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (ImportJob?) -> Void
        init(done: @escaping (ImportJob?) -> Void) { self.done = done }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL { done(ImportFetch.job(recording: url)) }
            else if let image = info[.originalImage] as? UIImage { done(ImportFetch.job(photo: image)) }
            else { done(nil) }
        }
    }
}
