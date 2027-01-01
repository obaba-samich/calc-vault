import SwiftUI

struct SetupView: View {
    @Environment(AppState.self) private var app
    @State private var created: UnlockedVault?
    @AppStorage(Prefs.askedPermissions) private var asked = false

    var body: some View {
        if created == nil {
            NewCodeView(title: "Choose a Code",
                        note: "Type it on the calculator to open your hidden library.") { code in
                do {
                    let vault = try await app.passcodes.create(role: .main, code: code)
                    withAnimation { created = vault }
                    return nil
                } catch { return error.localizedDescription }
            }
        } else if !asked {
            PermissionsPage {}
        } else {
            VStack(spacing: 28) {
                Spacer()
                Image(systemName: "lock.fill").font(.system(size: 54)).foregroundStyle(.orange)
                Text("You're Set").font(.largeTitle.bold())
                VStack(alignment: .leading, spacing: 20) {
                    tip("plus.forwardslash.minus", "It's a normal calculator until you type your code. Tap AC first if you've been doing sums.")
                    tip("key.fill", "Remember your code. There's no reset, and without it the library can't be opened by anyone.")
                    tip("iphone.slash", "Deleting the app deletes everything in it.")
                }
                .padding(.horizontal, 32)
                Spacer()
                Button {
                    app.finishSetup()
                } label: {
                    Text("Open Calculator").font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(.orange, in: Capsule())
                }
                .padding(.horizontal, 32).padding(.bottom, 24)
                .accessibilityIdentifier("setup.done")
            }
            .foregroundStyle(.white)
        }
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).foregroundStyle(.orange).frame(width: 26)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Pick a length, type a code, type it again. `save` returns an error message or nil.
struct NewCodeView: View {
    let title: String
    let note: String
    let save: (String) async -> String?

    @AppStorage("codeLength") private var length = 4
    @State private var entry = ""
    @State private var first: String?
    @State private var message: String?
    @State private var shake = 0
    @State private var saving = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)
            Text(first == nil ? title : "Type It Again").font(.title.bold())
            Text(message ?? (first == nil ? note : "Just to be sure."))
                .font(.subheadline)
                .foregroundStyle(message == nil ? Color.secondary : .orange)
                .multilineTextAlignment(.center)
                .frame(minHeight: 40, alignment: .top)
                .padding(.horizontal, 36)
            HStack(spacing: 16) {
                ForEach(0..<length, id: \.self) { i in
                    Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1.5)
                        .background(Circle().fill(i < entry.count ? .white : .clear))
                        .frame(width: 15, height: 15)
                }
            }
            .modifier(Shake(times: CGFloat(shake)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(entry.count) of \(length) digits")
            Picker("Length", selection: $length) {
                ForEach(Passcodes.lengths, id: \.self) { Text("\($0) digits").tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 48)
            .opacity(first == nil ? 1 : 0)
            .disabled(first != nil)
            Spacer(minLength: 8)
            pad.disabled(saving)
        }
        .padding(.bottom, 24)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .onChange(of: length) { entry = "" }
        .sensoryFeedback(.error, trigger: shake)
    }

    private var pad: some View {
        Grid(horizontalSpacing: 20, verticalSpacing: 14) {
            ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                GridRow { ForEach(row, id: \.self) { key($0) } }
            }
            GridRow {
                Button("Back") { first = nil; entry = ""; message = nil }
                    .opacity(first == nil ? 0 : 1).disabled(first == nil)
                key(0)
                Button { if !entry.isEmpty { entry.removeLast() } } label: {
                    Image(systemName: "delete.left").font(.title2).frame(width: 72, height: 72)
                }
                .opacity(entry.isEmpty ? 0 : 1)
                .accessibilityLabel("Delete")
            }
        }
    }

    private func key(_ digit: Int) -> some View {
        Button { type(digit) } label: {
            Text("\(digit)").font(.system(size: 32)).frame(width: 72, height: 72)
                .background(Color(white: 0.2), in: Circle())
        }
        .accessibilityIdentifier("pad.\(digit)")
    }

    private func type(_ digit: Int) {
        guard entry.count < length else { return }
        entry += "\(digit)"
        guard entry.count == length else { return }
        let code = entry
        Task {
            try? await Task.sleep(for: .milliseconds(150)) // let the last dot fill in
            if let first {
                if first == code {
                    saving = true
                    if let problem = await save(code) { fail(problem) }
                    saving = false
                } else {
                    fail("Those didn't match. Start again.")
                }
            } else {
                first = code
                entry = ""
                message = Self.isObvious(code) ? "That one's easy to type by accident. You can go back and change it." : nil
            }
        }
    }

    private func fail(_ text: String) {
        message = text
        first = nil
        entry = ""
        withAnimation(.linear(duration: 0.4)) { shake += 1 }
    }

    static func isObvious(_ code: String) -> Bool {
        let digits = code.compactMap(\.wholeNumberValue)
        let steps = Set(zip(digits, digits.dropFirst()).map { $1 - $0 })
        return steps.count == 1 && [0, 1, -1].contains(steps.first!)
    }
}

private struct Shake: GeometryEffect {
    var times: CGFloat
    var animatableData: CGFloat { get { times } set { times = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(times * .pi * 6), y: 0))
    }
}
