import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Looks the person made or imported, kept on this iPhone.
enum LookStore {
    private static let key = "my_looks_v1"
    static func load() -> [LookSettings] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([LookSettings].self, from: data) else { return [] }
        return list
    }
    static func save(_ list: [LookSettings]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

/// Photo filters: pick a look, set how strong it is, fine-tune with Lightroom-style sliders,
/// or bring in your own Lightroom presets (.xmp). Opened from the crop editor ("Filters").
struct PhotoLooksView: View {
    let photo: DumpPhoto
    let onFinish: () -> Void

    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext

    private enum Tab { case looks, adjust }
    private struct RenderKey: Hashable { let look: LookSettings; let strength: Double }

    @State private var base: CIImage?              // the photo, upright, about 1400 px
    @State private var preview: UIImage?
    @State private var look = LookSettings()
    @State private var strength = 1.0
    @State private var tab: Tab = .looks
    @State private var mine = LookStore.load()
    @State private var thumbs: [String: UIImage] = [:]
    @State private var small: CIImage?
    @State private var importing = false
    @State private var naming = false
    @State private var newName = ""
    @State private var message: String?
    @State private var saving = false

    private let gold = Color(red: 0.784, green: 0.663, blue: 0.431)

    private static let sliders: [(String, WritableKeyPath<LookSettings, Double>, ClosedRange<Double>)] = [
        ("Exposure", \.exposure, -3...3), ("Contrast", \.contrast, -100...100),
        ("Highlights", \.highlights, -100...100), ("Shadows", \.shadows, -100...100),
        ("Whites", \.whites, -100...100), ("Blacks", \.blacks, -100...100),
        ("Temperature", \.temperature, -100...100), ("Tint", \.tint, -100...100),
        ("Vibrance", \.vibrance, -100...100), ("Saturation", \.saturation, -100...100),
        ("Clarity", \.clarity, -100...100), ("Fade", \.fade, 0...100),
        ("Vignette", \.vignette, 0...100), ("Grain", \.grain, 0...100),
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                topBar
                Group {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFit()
                    } else {
                        ProgressView().tint(gold)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Picker("", selection: $tab) {
                    Text("Looks").tag(Tab.looks)
                    Text("Adjust").tag(Tab.adjust)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                Group {
                    if tab == .looks { looksPanel } else { adjustPanel }
                }
                .frame(height: 210)
            }
            .padding(.top, ScreenInsets.top + 4)
            .padding(.bottom, 24)
            if let message {
                VStack {
                    Text(message).font(.system(size: 13, weight: .semibold)).foregroundColor(.black)
                        .padding(.horizontal, 14).padding(.vertical, 8).background(gold).clipShape(Capsule())
                        .padding(.top, ScreenInsets.top + 56)
                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .task { await load() }
        .task(id: RenderKey(look: look, strength: strength)) { await refresh() }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "xmp") ?? .xml, .xml, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importPresets(urls) }
        }
        .alert("Name this look", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { saveMine() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Button { onFinish() } label: { pill("Cancel") }
            Spacer()
            Text("FILTERS").font(.system(size: 12, weight: .heavy)).tracking(2).foregroundColor(gold)
            Spacer()
            Button { save() } label: {
                Text(saving ? "Saving…" : "Done")
                    .font(.system(size: 14, weight: .bold)).foregroundColor(.black)
                    .padding(.horizontal, 18).frame(height: 40).background(gold).clipShape(Capsule())
            }
            .disabled(base == nil || saving)
        }
        .padding(.horizontal, 16)
    }

    private func pill(_ text: String) -> some View {
        Text(text).font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
            .padding(.horizontal, 16).frame(height: 40).background(Color(white: 0.14)).clipShape(Capsule())
    }

    private var looksPanel: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    tile(LookSettings())
                    ForEach(LookPresets.all) { tile($0) }
                    ForEach(mine) { tile($0, mine: true) }
                    Button { importing = true } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 20))
                            Text("Import").font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(gold)
                        .frame(width: 64, height: 80)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(gold.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4])))
                    }
                }
                .padding(.horizontal, 16)
            }
            if !look.isNeutral {
                HStack {
                    Text("Strength").font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                    Slider(value: $strength, in: 0...1).tint(gold)
                    Text("\(Int(strength * 100))%").font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.6)).frame(width: 40, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                HStack(spacing: 16) {
                    Button("Save as my look") { newName = look.name == "Custom" ? "" : look.name; naming = true }
                    Text("Import takes Lightroom presets (.xmp).").foregroundColor(.white.opacity(0.35))
                }
                .font(.system(size: 11, weight: .semibold)).foregroundColor(gold)
            } else {
                Text("Tap a look. Import brings in your own Lightroom presets (.xmp); curves and colour mixing in them are skipped.")
                    .font(.system(size: 11)).foregroundColor(.white.opacity(0.4)).multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            Spacer(minLength: 0)
        }
    }

    private func tile(_ preset: LookSettings, mine isMine: Bool = false) -> some View {
        let selected = preset.id == look.id || (preset.isNeutral && look.isNeutral)
        return Button {
            look = preset
            strength = 1
            HapticManager.shared.playTick()
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let t = thumbs[preset.isNeutral ? "original" : preset.id] {
                        Image(uiImage: t).resizable().scaledToFill()
                    } else {
                        Color(white: 0.15)
                    }
                }
                .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? gold : .clear, lineWidth: 2))
                Text(preset.name).font(.system(size: 10, weight: .semibold))
                    .foregroundColor(selected ? gold : .white.opacity(0.7)).lineLimit(1).frame(width: 64)
            }
        }
        .contextMenu {
            if isMine {
                Button("Delete", role: .destructive) {
                    mine.removeAll { $0.id == preset.id }
                    LookStore.save(mine)
                }
            }
        }
    }

    private var adjustPanel: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(Self.sliders, id: \.0) { name, path, range in
                    HStack {
                        Text(name).font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.7))
                            .frame(width: 90, alignment: .leading)
                        Slider(value: Binding(get: { look[keyPath: path] },
                                              set: { look[keyPath: path] = $0; look.name = "Custom"; look.id = "custom"; strength = 1 }),
                               in: range).tint(gold)
                        Text(String(format: range.upperBound <= 3 ? "%.1f" : "%.0f", look[keyPath: path]))
                            .font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundColor(.white.opacity(0.5))
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                Toggle("Black and white", isOn: Binding(get: { look.mono },
                                                        set: { look.mono = $0; look.name = "Custom"; look.id = "custom"; strength = 1 }))
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.7)).tint(gold)
                Button("Reset") { look = LookSettings(); strength = 1 }
                    .font(.system(size: 12, weight: .bold)).foregroundColor(gold).padding(.top, 4)
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Work

    private static func upright(_ image: UIImage, maxPixel: CGFloat) -> UIImage {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let k = min(1, maxPixel / max(pixels.width, pixels.height, 1))
        let size = CGSize(width: max(1, (pixels.width * k).rounded()), height: max(1, (pixels.height * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    private func load() async {
        let path = photo.localPath
        let loaded = await Task.detached(priority: .userInitiated) { () -> (UIImage, UIImage)? in
            guard let image = PhotoStorageManager.shared.loadImage(relativePath: path) else { return nil }
            return (Self.upright(image, maxPixel: 1400), Self.upright(image, maxPixel: 140))
        }.value
        guard let (big, tiny) = loaded, let bigCG = big.cgImage, let tinyCG = tiny.cgImage else {
            flash("Couldn't open this photo")
            return
        }
        base = CIImage(cgImage: bigCG)
        small = CIImage(cgImage: tinyCG)
        preview = big
        await renderThumbs(for: [LookSettings()] + LookPresets.all + mine)
    }

    private func renderThumbs(for looks: [LookSettings]) async {
        guard let small else { return }
        for l in looks {
            let key = l.isNeutral ? "original" : l.id
            if thumbs[key] != nil { continue }
            let cg = await Task.detached(priority: .utility) { LookEngine.render(l, strength: 1, input: small) }.value
            if let cg { thumbs[key] = UIImage(cgImage: cg) }
        }
    }

    private func refresh() async {
        guard let base else { return }
        let l = look, s = strength
        let cg = await Task.detached(priority: .userInitiated) { LookEngine.render(l, strength: s, input: base) }.value
        if let cg, !Task.isCancelled { preview = UIImage(cgImage: cg) }
    }

    private func importPresets(_ urls: [URL]) {
        var added: [LookSettings] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url),
               var l = LookXMP.parse(data, fallbackName: url.deletingPathExtension().lastPathComponent) {
                l.id = UUID().uuidString
                added.append(l)
            }
        }
        guard !added.isEmpty else { flash("Those files had no settings Dumpstr can read"); return }
        mine.append(contentsOf: added)
        LookStore.save(mine)
        look = added[0]
        strength = 1
        HapticManager.shared.playSuccess()
        flash(added.count == 1 ? "Added \(added[0].name)" : "Added \(added.count) looks")
        Task { await renderThumbs(for: added) }
    }

    private func saveMine() {
        var l = look
        l.id = UUID().uuidString
        l.name = newName.trimmingCharacters(in: .whitespaces).isEmpty ? "My look" : newName
        // Bake the strength in, so the saved look is what you see.
        func s(_ x: Double) -> Double { x * strength }
        l.exposure = s(l.exposure); l.contrast = s(l.contrast); l.highlights = s(l.highlights); l.shadows = s(l.shadows)
        l.whites = s(l.whites); l.blacks = s(l.blacks); l.temperature = s(l.temperature); l.tint = s(l.tint)
        l.vibrance = s(l.vibrance); l.saturation = s(l.saturation); l.clarity = s(l.clarity)
        l.fade = s(l.fade); l.vignette = s(l.vignette); l.grain = s(l.grain)
        mine.append(l)
        LookStore.save(mine)
        look = l
        strength = 1
        flash("Saved \(l.name)")
        Task { await renderThumbs(for: [l]) }
    }

    private func flash(_ text: String) {
        withAnimation { message = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            withAnimation { message = nil }
        }
    }

    /// Full-size result, written like the crop editor does (the untouched photo is kept for "Revert").
    private func save() {
        guard !look.isNeutral, strength > 0 else { onFinish(); return }
        saving = true
        let path = photo.localPath, l = look, s = strength
        Task {
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let image = PhotoStorageManager.shared.loadImage(relativePath: path) else { return nil }
                let full = Self.upright(image, maxPixel: 4096)
                guard let cg = full.cgImage else { return nil }
                let out = LookEngine.apply(l, strength: s, to: CIImage(cgImage: cg))
                return LookEngine.context.jpegRepresentation(
                    of: out, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                    options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92])
            }.value
            saving = false
            guard let data, let newPath = PhotoStorageManager.shared.saveImageData(data) else {
                appState.showStatus("Couldn't save the filter", duration: 3)
                return
            }
            let previous = photo.localPath
            photo.localPath = newPath
            if photo.originalPath == nil {
                photo.originalPath = previous
                try? modelContext.save()
            } else if (try? modelContext.save()) != nil {
                PhotoStorageManager.shared.deleteImage(relativePath: previous)
            }
            HapticManager.shared.playSuccess()
            appState.showStatus("Filter applied", duration: 2)
            onFinish()
        }
    }
}
