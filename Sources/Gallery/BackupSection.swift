import SwiftUI

/// The backup part of Settings.
struct BackupSection: View {
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    @State private var choosing = false
    @State private var opening: Picked?

    private struct Picked: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        Section {
            Button("Back Up Library…") { choosing = true }
                .disabled(store.library.isEmpty || store.importer.isRunning)
                .sheet(isPresented: $choosing) {
                    PasswordSheet(title: "Back Up", action: "Back Up", repeats: true,
                                  note: "The backup is one encrypted file. You need this password to restore it, and it can't be reset.") { password in
                        choosing = false
                        backUp(password)
                        return nil
                    }
                }
            Button("Restore from Backup…") {
                FilePicker.show(.backup) { urls in if let url = urls.first { opening = Picked(url: url) } }
            }
            .disabled(store.importer.isRunning)
            .sheet(item: $opening) { picked in
                PasswordSheet(title: "Restore", action: "Restore", repeats: false,
                              note: "Everything in the backup is added to this library. Nothing here is removed.") { password in
                    do {
                        let backup = try await Task.detached(priority: .userInitiated) { try BackupReader(picked.url, password: password) }.value
                        opening = nil
                        let store = store
                        Task { await store.restore(backup); Temporary.discard(picked.url) }
                        return nil
                    } catch { return error.localizedDescription }
                }
            }
        } header: { Text("Backup") } footer: {
            Text("This app holds the only copy of what you import. Keep a backup somewhere else, and use it to move to a new phone or a freshly signed copy of the app.")
        }
    }

    private func backUp(_ password: String) {
        let store = store, gallery = gallery
        Task {
            guard let file = await store.backUp(password: password) else { return }
            FilePicker.save(file) { saved in
                Temporary.discard(file.deletingLastPathComponent())
                if saved { gallery.show("Backup Saved") }
            }
        }
    }
}

private struct PasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String
    let repeats: Bool
    let note: String
    /// Returns what went wrong, if anything.
    let run: (String) async -> String?
    @State private var password = ""
    @State private var again = ""
    @State private var problem: String?
    @State private var working = false
    @FocusState private var focused: Bool

    private var ready: Bool { !working && (repeats ? password.count >= 6 && password == again : !password.isEmpty) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(repeats ? "Password (6 or more characters)" : "Password", text: $password)
                        .focused($focused).accessibilityIdentifier("backup.password")
                    if repeats { SecureField("Password again", text: $again).accessibilityIdentifier("backup.again") }
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) } else { Text(note) }
                }
                // Keeps iOS from offering to save it in Passwords, next to the name of this app.
                .textContentType(.oneTimeCode)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action) {
                        working = true
                        problem = nil
                        Task { problem = await run(password); working = false }
                    }
                    .disabled(!ready)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(working)
    }
}
