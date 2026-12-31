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
    @State private var showsFiles = false
    @State private var picksFolders = false

    var body: some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo.on.rectangle") { showsPhotos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Camera", systemImage: "camera") { showsCamera = true }
            }
            Button("Choose Files", systemImage: "folder") { picksFolders = false; showsFiles = true }
            if album == nil {
                Button("Import Folder as Album", systemImage: "rectangle.stack.badge.plus") { picksFolders = true; showsFiles = true }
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
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: picksFolders ? [.folder] : [.image, .movie], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                if picksFolders {
                    let store = store
                    Task { await store.importFolders(urls) }
                } else {
                    run(urls.map { ImportFetch.job(file: $0) })
                }
            case .failure(let error): store.message = error.localizedDescription
            }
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
