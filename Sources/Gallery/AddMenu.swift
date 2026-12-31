import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The + button: Photos, camera, Files, or paste. Items go into `album` too when given.
struct AddMenu: View {
    @Environment(VaultStore.self) private var store
    var album: UUID?
    @State private var showsPhotos = false
    @State private var showsCamera = false
    @State private var picking: FilePicker.Kind?
    @State private var picked: (kind: FilePicker.Kind, urls: [URL])?
    @State private var cancelled = false
    @State private var lastKind = FilePicker.Kind.files
    @State private var showsZipHelp = false

    var body: some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo.on.rectangle") { showsPhotos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Camera", systemImage: "camera") { showsCamera = true }
            }
            Button("Choose Files", systemImage: "folder") { picking = album == nil ? .files : .filesOnly }
            if album == nil {
                Button("Import Folder as Album", systemImage: "rectangle.stack.badge.plus") {
                    if Signing.allowsFolders { picking = .folder } else { showsZipHelp = true }
                }
            }
            Button("Paste", systemImage: "doc.on.clipboard") {
                let jobs = UIPasteboard.general.itemProviders.map { ImportFetch.job($0) }
                if jobs.isEmpty { store.message = "There's no photo or video on the clipboard." } else { run(jobs) }
            }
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
        .sheet(item: $picking, onDismiss: afterPicking) { kind in
            FilePicker(kind: kind) { urls in
                picked = urls.map { (kind, $0) }
                cancelled = urls == nil
                picking = nil
            }
            .ignoresSafeArea()
            .interactiveDismissDisabled()
            .onAppear { lastKind = kind }
        }
        .alert("Import a Folder", isPresented: $showsZipHelp) {
            Button("Choose Zip") { picking = .zip }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Because of how this app was signed, iOS won't let it open folders. A zip works instead: in the Files app, hold the folder and tap Compress. Then come back here and choose the zip.")
        }
    }

    /// Waits until the Files screen is gone, so messages about the import can appear.
    private func afterPicking() {
        let (choice, wasCancelled) = (picked, cancelled)
        picked = nil
        cancelled = false
        guard let (kind, urls) = choice, !urls.isEmpty else {
            // Closed without an answer: iOS refused to hand the choice over.
            if wasCancelled { return }
            if lastKind == .folder { showsZipHelp = true } else { store.message = "iOS didn't hand over what you picked. Please try again." }
            return
        }
        let store = store, album = album
        Task {
            if kind == .folder { await store.importFolders(urls) } else { await store.importFiles(urls, album: album) }
        }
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
