import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// What to do to a photo. Applied to a small copy while editing and to the full photo when saving.
struct PhotoEdit: Equatable {
    enum Look: String, CaseIterable, Identifiable {
        case original = "Original", vivid = "Vivid", chrome = "Chrome", fade = "Fade", instant = "Instant"
        case process = "Process", transfer = "Transfer", mono = "Mono", noir = "Noir", tonal = "Tonal"
        var id: Self { self }

        var filter: String? {
            switch self {
            case .original, .vivid: nil
            case .chrome: "CIPhotoEffectChrome"
            case .fade: "CIPhotoEffectFade"
            case .instant: "CIPhotoEffectInstant"
            case .process: "CIPhotoEffectProcess"
            case .transfer: "CIPhotoEffectTransfer"
            case .mono: "CIPhotoEffectMono"
            case .noir: "CIPhotoEffectNoir"
            case .tonal: "CIPhotoEffectTonal"
            }
        }
    }

    var look = Look.original
    var exposure = 0.0, contrast = 0.0, saturation = 0.0, warmth = 0.0, sharpness = 0.0
    /// Quarter turns to the right, after mirroring.
    var turns = 0
    var mirrored = false
    /// The part to keep, as fractions of the turned picture, from the top left.
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Everything except cropping, so the crop frame can be drawn over the result.
    func uncropped(_ image: CIImage) -> CIImage {
        var out = image
        if mirrored { out = out.oriented(.upMirrored) }
        switch turns % 4 {
        case 1: out = out.oriented(.right)
        case 2: out = out.oriented(.down)
        case 3: out = out.oriented(.left)
        default: break
        }
        out = out.transformed(by: .init(translationX: -out.extent.minX, y: -out.extent.minY))
        if exposure != 0 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = out; f.ev = Float(exposure * 2)
            out = f.outputImage ?? out
        }
        if contrast != 0 || saturation != 0 {
            let f = CIFilter.colorControls()
            f.inputImage = out; f.contrast = Float(1 + contrast * 0.5); f.saturation = Float(1 + saturation); f.brightness = 0
            out = f.outputImage ?? out
        }
        if warmth != 0 {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = out; f.neutral = CIVector(x: 6500 + warmth * 2500, y: 0); f.targetNeutral = CIVector(x: 6500, y: 0)
            out = f.outputImage ?? out
        }
        if look == .vivid {
            let f = CIFilter.vibrance()
            f.inputImage = out; f.amount = 0.8
            out = f.outputImage ?? out
        } else if let name = look.filter {
            out = out.applyingFilter(name)
        }
        if sharpness > 0 {
            let f = CIFilter.sharpenLuminance()
            f.inputImage = out.clampedToExtent(); f.sharpness = Float(sharpness * 1.5)
            out = (f.outputImage ?? out).cropped(to: out.extent)
        }
        return out
    }

    func apply(_ image: CIImage) -> CIImage {
        let whole = uncropped(image), size = whole.extent.size
        // Core Image counts from the bottom.
        let part = CGRect(x: crop.minX * size.width, y: (1 - crop.maxY) * size.height,
                          width: crop.width * size.width, height: crop.height * size.height).integral.intersection(whole.extent)
        return whole.cropped(to: part)
    }

    /// The edited photo as a new JPEG.
    func export(_ data: Data, using context: CIContext) throws -> Data {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { throw VaultError.unsupported }
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let out = context.jpegRepresentation(of: apply(image), colorSpace: space,
                                                   options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])
        else { throw VaultError.saveFailed }
        return out
    }
}

/// Crop, turn, adjust and filter. Always saves a copy: the original is never touched.
struct PhotoEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(GalleryModel.self) private var gallery
    @Environment(VaultStore.self) private var store
    let item: MediaItem
    let album: UUID?

    private enum Tab: String, CaseIterable { case crop = "Crop", adjust = "Adjust", looks = "Filters" }

    @State private var edit = PhotoEdit()
    @State private var tab = Tab.crop
    @State private var small: CIImage?
    @State private var preview: UIImage?
    @State private var failed = false
    @State private var saving = false
    private let context = CIContext()

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ZStack {
                    if let preview {
                        CropFrame(image: preview, crop: $edit.crop, active: tab == .crop)
                    } else if failed {
                        ContentUnavailableView("This photo can't be edited.", systemImage: "photo")
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                controls.frame(height: 190, alignment: .top)
                Picker("Tool", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
            }
            .padding(16)
            .background(.black)
            .navigationTitle("Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Copy", action: save).disabled(edit == PhotoEdit() || small == nil || saving)
                }
            }
            .overlay { if saving { ProgressView().controlSize(.large) } }
        }
        .tint(.orange)
        .preferredColorScheme(.dark)
        .task { await load() }
        .onChange(of: edit) { old, new in
            // Moving the crop frame doesn't change the picture under it.
            var moved = old
            moved.crop = new.crop
            if moved != new { draw() }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch tab {
        case .crop:
            VStack(spacing: 18) {
                HStack(spacing: 26) {
                    button("Turn Left", "rotate.left") { turn(3) }
                    button("Turn Right", "rotate.right") { turn(1) }
                    button("Mirror", "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        // Mirroring comes before turning, so a sideways picture also needs half a turn.
                        edit.mirrored.toggle()
                        if edit.turns % 2 == 1 { edit.turns = (edit.turns + 2) % 4 }
                        edit.crop.origin.x = 1 - edit.crop.maxX
                    }
                    button("Start Over", "arrow.counterclockwise") { edit = PhotoEdit() }
                }
                HStack(spacing: 10) {
                    shape("Free", nil)
                    shape("1:1", 1)
                    shape("4:3", 4 / 3)
                    shape("3:4", 3 / 4)
                    shape("16:9", 16 / 9)
                    shape("9:16", 9 / 16)
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        case .adjust:
            ScrollView {
                VStack(spacing: 6) {
                    slider("Exposure", $edit.exposure)
                    slider("Contrast", $edit.contrast)
                    slider("Color", $edit.saturation)
                    slider("Warmth", $edit.warmth)
                    slider("Sharpness", $edit.sharpness, from: 0)
                }
            }
        case .looks:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PhotoEdit.Look.allCases) { look in
                        Button(look.rawValue) { edit.look = look }
                            .buttonStyle(.bordered)
                            .tint(edit.look == look ? .orange : .gray)
                    }
                }
            }
        }
    }

    private func button(_ name: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).font(.title2).frame(width: 44, height: 40) }.accessibilityLabel(name)
    }

    private func slider(_ name: String, _ value: Binding<Double>, from low: Double = -1) -> some View {
        HStack {
            Text(name).font(.footnote).frame(width: 78, alignment: .leading)
            Slider(value: value, in: low...1).accessibilityLabel(name)
            Text("\(Int((value.wrappedValue * 100).rounded()))").font(.footnote.monospacedDigit()).frame(width: 38, alignment: .trailing)
        }
        .onTapGesture(count: 2) { value.wrappedValue = 0 }
    }

    /// The largest centered frame with these proportions.
    private func shape(_ name: String, _ ratio: CGFloat?) -> some View {
        Button(name) {
            guard let ratio, let size = preview?.size, size.width > 0, size.height > 0 else {
                return edit.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
            let wanted = ratio * size.height / size.width
            let width = min(1, wanted), height = min(1, 1 / wanted)
            edit.crop = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
        }
    }

    /// The crop frame turns along with the picture.
    private func turn(_ quarters: Int) {
        edit.turns = (edit.turns + quarters) % 4
        let c = edit.crop
        edit.crop = quarters == 1 ? CGRect(x: 1 - c.maxY, y: c.minX, width: c.height, height: c.width)
                                  : CGRect(x: c.minY, y: 1 - c.maxX, width: c.height, height: c.width)
    }

    private func load() async {
        let blobs = store.blobs, id = item.id
        small = await Task.detached(priority: .userInitiated) { () -> CIImage? in
            guard let data = try? blobs.data(id, .main), let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
            let scale = min(1, 1600 / max(image.extent.width, image.extent.height))
            let shrunk = image.transformed(by: .init(scaleX: scale, y: scale))
            // Drawn once here, or every change would decode the whole photo again.
            return CIContext().createCGImage(shrunk, from: shrunk.extent.integral).map { CIImage(cgImage: $0) }
        }.value
        failed = small == nil
        draw()
    }

    private func draw() {
        guard let small else { return }
        let image = edit.uncropped(small)
        if let drawn = context.createCGImage(image, from: image.extent) { preview = UIImage(cgImage: drawn) }
    }

    private func save() {
        saving = true
        let blobs = store.blobs, item = item, edit = edit, context = context
        Task {
            defer { saving = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try edit.export(blobs.data(item.id, .main), using: context) }.value
                let url = try ImportFetch.write(data, name: "\(item.name) edited".replacingOccurrences(of: "/", with: "-"), ext: "jpg")
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                try await store.add(ImportSource(main: url, name: "\(item.name) edited", created: item.created), to: album)
                dismiss()
                gallery.show("Saved as a Copy")
            } catch { store.message = error.localizedDescription }
        }
    }
}

/// The picture with a frame that can be moved and resized by its corners.
private struct CropFrame: View {
    let image: UIImage
    @Binding var crop: CGRect
    let active: Bool
    @State private var start: CGRect?

    private static let smallest: CGFloat = 0.08

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / max(image.size.width, 1), geo.size.height / max(image.size.height, 1))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let frame = CGRect(x: crop.minX * size.width, y: crop.minY * size.height, width: crop.width * size.width, height: crop.height * size.height)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(frame)
                }
                .fill(.black.opacity(active ? 0.55 : 1), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                if active {
                    Rectangle().strokeBorder(.white, lineWidth: 1.5)
                        .contentShape(Rectangle())
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .gesture(drag(size) { from, x, y in
                            CGRect(x: min(max(from.minX + x, 0), 1 - from.width), y: min(max(from.minY + y, 0), 1 - from.height),
                                   width: from.width, height: from.height)
                        })
                    ForEach(0..<4, id: \.self) { corner in
                        let right = corner % 2 == 1, bottom = corner > 1
                        Circle().fill(.white).frame(width: 18, height: 18)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                            .offset(x: (right ? frame.maxX : frame.minX) - 22, y: (bottom ? frame.maxY : frame.minY) - 22)
                            .gesture(drag(size) { from, x, y in
                                let left = right ? from.minX : min(max(from.minX + x, 0), from.maxX - Self.smallest)
                                let top = bottom ? from.minY : min(max(from.minY + y, 0), from.maxY - Self.smallest)
                                let end = right ? max(min(from.maxX + x, 1), from.minX + Self.smallest) : from.maxX
                                let low = bottom ? max(min(from.maxY + y, 1), from.minY + Self.smallest) : from.maxY
                                return CGRect(x: left, y: top, width: end - left, height: low - top)
                            })
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private func drag(_ size: CGSize, _ move: @escaping (CGRect, CGFloat, CGFloat) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let from = start ?? crop
                start = from
                crop = move(from, value.translation.width / max(size.width, 1), value.translation.height / max(size.height, 1))
            }
            .onEnded { _ in start = nil }
    }
}
