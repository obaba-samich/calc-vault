import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store

    @AppStorage(Prefs.lockDelay) private var lockDelay = 0
    @AppStorage(Prefs.needsEquals) private var needsEquals = false
    @AppStorage(Prefs.lockFaceDown) private var lockFaceDown = false
    @AppStorage(Prefs.shakeLock) private var shakeLock = false
    @AppStorage(Prefs.quickUnlock) private var quickUnlock = false
    @AppStorage(Prefs.holdKey) private var holdKey = HoldKey.equals.rawValue
    @AppStorage(Prefs.holdSeconds) private var holdSeconds = 0.6
    @AppStorage(Prefs.holdOnZero) private var holdOnZero = false
    @AppStorage(Prefs.readsText) private var readsText = true
    @AppStorage(Prefs.skipsCopies) private var skipsCopies = true
    @AppStorage(Prefs.afterImport) private var afterImport = "ask"

    @State private var sheet: CodeSheet?
    @State private var erasing = false
    @State private var dropFolder = DropFolder.isShown
    @State private var removingDecoy = false

    private enum CodeSheet: Identifiable {
        case change, decoy
        var id: Self { self }
    }

    private var hasDecoy: Bool { app.passcodes.records.contains { $0.role == .decoy } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Change Code") { sheet = .change }
                    Picker("Open Library", selection: $needsEquals) {
                        Text("When code is typed").tag(false)
                        Text("After pressing =").tag(true)
                    }
                } header: { Text("Code") }

                if gallery.isMain, Passcodes.biometricsAvailable {
                    Section {
                        Toggle("Open with Face ID", isOn: Binding(get: { quickUnlock }, set: setQuickUnlock))
                        if quickUnlock {
                            Picker("Key to Hold", selection: $holdKey) {
                                ForEach(HoldKey.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                            }
                            Picker("Hold For", selection: $holdSeconds) {
                                ForEach([0.3, 0.6, 1, 2, 3, 5], id: \.self) { Text(seconds($0)).tag($0) }
                            }
                            Toggle("Only When It Shows 0", isOn: $holdOnZero)
                        }
                    } header: { Text("Face ID") } footer: {
                        Text(quickUnlock ? holdHelp : "Hold a key on the calculator to open your library with Face ID. Your code keeps working.")
                    }
                }

                Section {
                    Picker("Lock After Leaving", selection: $lockDelay) {
                        Text("Right away").tag(0)
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                    }
                    Toggle("Lock When Face Down", isOn: $lockFaceDown)
                        .onChange(of: lockFaceDown) { app.watchMotion() }
                    Toggle("Lock When Shaken", isOn: $shakeLock)
                        .onChange(of: shakeLock) { app.watchMotion() }
                } header: { Text("Locking") } footer: {
                    Text("Face down: put the phone on a table screen-down and it goes back to the calculator. The app switcher always shows the calculator.")
                }

                if gallery.isMain {
                    Section {
                        if hasDecoy {
                            Button("Remove Decoy Library", role: .destructive) { removingDecoy = true }
                        } else {
                            Button("Set Up Decoy Library") { sheet = .decoy }
                        }
                    } header: { Text("Decoy") } footer: {
                        Text("A second code that opens a separate library. Put a few harmless photos in it. It never mentions this one. To change its code, open it and use its own settings.")
                    }
                }

                Section {
                    NavigationLink("Viewer") { ViewerSettings() }
                } footer: { Text("Shrink to fit, transparent bars, videos and slideshow.") }

                Section {
                    Toggle("Find Text in Photos", isOn: $readsText)
                } header: { Text("Search") } footer: {
                    Text("Search for words in your photos, like a shop's name on a gift card. It all happens on this phone.")
                }

                Section {
                    Picker("Originals in Photos", selection: $afterImport) {
                        Text("Ask every time").tag("ask")
                        Text("Always remove").tag("remove")
                        Text("Always keep").tag("keep")
                    }
                    Toggle("Skip Duplicates", isOn: $skipsCopies)
                    if gallery.isMain {
                        Toggle("Folder in Files", isOn: Binding(get: { dropFolder }, set: { DropFolder.show($0); dropFolder = DropFolder.isShown }))
                    }
                } header: { Text("Importing") } footer: {
                    if gallery.isMain {
                        Text("Folder in Files adds On My iPhone › Calculator › Import. Put photos, videos or whole folders in it, and they're brought in the next time you open your library. Anyone looking in Files can see that folder.")
                    }
                }

                Section {
                    NavigationLink("Permissions") { PermissionSettings() }
                } footer: { Text("Photos, camera, microphone and Face ID.") }

                BackupSection()

                Section("Library") {
                    LabeledContent("Photos", value: "\(store.library.filter { !$0.isVideo }.count)")
                    LabeledContent("Videos", value: "\(store.library.filter(\.isVideo).count)")
                    LabeledContent("Size", value: store.totalBytes.formatted(.byteCount(style: .file)))
                    LabeledContent("App Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                    if !store.library.isEmpty {
                        Button("Save Everything to Photos") { gallery.saveToPhotos(store.library.map(\.id)) }
                    }
                }

                Section {
                    Button("Erase Library", role: .destructive) { erasing = true }
                } footer: {
                    Text("Your code can't be reset. Without it, nobody can open this library, including you. Deleting the app deletes everything in it.")
                }
            }
            .navigationTitle("Settings")
            .sheet(item: $sheet) { sheet in
                NavigationStack {
                    NewCodeView(title: sheet == .change ? "New Code" : "Decoy Code",
                                note: sheet == .change ? "This replaces your current code."
                                                       : "It has to be different from your real code.") { await save(sheet, $0) }
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { self.sheet = nil } } }
                }
            }
            .confirmationDialog("Erase this library?", isPresented: $erasing, titleVisibility: .visible) {
                Button("Erase \(store.library.count + store.trash.count) Items", role: .destructive) { app.eraseOpenLibrary() }
            } message: {
                Text(gallery.isMain && hasDecoy ? "Everything here and in the decoy library is deleted for good, and the app starts over."
                                                : "Everything here is deleted for good.")
            }
            .confirmationDialog("Remove the decoy library?", isPresented: $removingDecoy, titleVisibility: .visible) {
                Button("Remove Decoy", role: .destructive) {
                    if let decoy = app.passcodes.records.first(where: { $0.role == .decoy }) { attempt { try app.passcodes.remove(decoy.id) } }
                }
            } message: { Text("Anything saved in it is deleted for good.") }
        }
    }

    private func seconds(_ value: Double) -> String { value == 1 ? "1 second" : "\(value.formatted()) seconds" }

    private var holdHelp: String {
        let key = (HoldKey(rawValue: holdKey) ?? .equals).title
        return "Hold \(key) on the calculator for \(seconds(holdSeconds)) to open your library. "
            + (holdOnZero ? "It only works while the calculator shows 0." : "It works whatever the calculator shows.")
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { store.message = error.localizedDescription }
    }

    private func setQuickUnlock(_ on: Bool) {
        attempt {
            if on { try app.passcodes.enableBiometrics(store.vault) } else { app.passcodes.disableBiometrics() }
            quickUnlock = on
        }
    }

    private func save(_ sheet: CodeSheet, _ code: String) async -> String? {
        // A code that already opens something can't be used twice.
        if await app.passcodes.unlock(code) != nil { return "Pick a different code." }
        do {
            switch sheet {
            case .change:
                try await app.passcodes.change(store.vault, to: code)
            case .decoy:
                _ = try await app.passcodes.create(role: .decoy, code: code)
            }
        } catch { return error.localizedDescription }
        self.sheet = nil
        gallery.show("Code Saved")
        return nil
    }
}
