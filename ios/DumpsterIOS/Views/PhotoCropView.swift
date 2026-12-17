import SwiftUI
import SwiftData

/// Full-screen crop editor shown when `appState.cropPhotoId != nil` (port of web CropSheet.tsx):
/// aspect ratios + lock, flip, rotate, straighten, drag corners/edges/frame.
/// Non-destructive: the crop is written as a new file and the pre-crop photo is kept
/// in `originalPath` so "Revert to original" always works.
struct PhotoCropView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query private var allPhotos: [DumpPhoto]

    @State private var work: UIImage?          // photo after any flips / quarter turns
    @State private var failed = false
    @State private var showLooks = false
    @State private var edited = false
    @State private var stage: CGSize = .zero
    @State private var rect: CGRect = .zero
    @State private var angle: Double = 0       // straighten, degrees
    @State private var zoom: CGFloat = 1
    @State private var ratio: CGFloat?         // nil = freeform
    @State private var ratioName = "Freeform"
    @State private var locked = false
    @State private var dragStart: CGRect?

    private static let maxPixels: CGFloat = 3000   // long side of the working/saved image
    private static let ratios: [(String, CGFloat?)] = [
        ("Original", nil), ("Freeform", nil), ("Square", 1), ("4:5", 4.0 / 5), ("5:4", 5.0 / 4),
        ("4:3", 4.0 / 3), ("3:4", 3.0 / 4), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16),
    ]

    private var photo: DumpPhoto? {
        guard let id = appState.cropPhotoId else { return nil }
        return allPhotos.first { $0.id == id }
    }

    private var geometry: CropGeometry { CropGeometry(stage: stage, image: work?.size ?? .zero) }
    private var lockedRatio: CGFloat? { locked ? ratio : nil }

    var body: some View {
        if let photo {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 14) {
                    topBar(photo)
                    toolBar
                    cropStage
                    straighten
                    if photo.originalPath != nil {
                        Button("Revert to original") { revert(photo) }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(appState.accentColor)
                    }
                }
                .padding(.top, 60)
                .padding(.bottom, 36)
            }
            .transition(.opacity)
            .task(id: photo.id) { load(photo) }
            .fullScreenCover(isPresented: $showLooks) {
                PhotoLooksView(photo: photo) { showLooks = false; close() }
                    .environmentObject(appState)
            }
        }
    }

    // MARK: - Controls

    private func pill<Content: View>(_ content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(Color(white: 0.14))
            .clipShape(Capsule())
    }

    private func topBar(_ photo: DumpPhoto) -> some View {
        HStack {
            Button { close() } label: { pill(Text("Cancel")) }
            Spacer()
            Button { save(photo) } label: {
                Text("Done")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(appState.accentColor)
                    .clipShape(Capsule())
            }
            .disabled(work == nil)
        }
        .padding(.horizontal, 16)
    }

    private var toolBar: some View {
        HStack(spacing: 6) {
            Button { flip() } label: { pill(Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")) }
                .accessibilityLabel("Flip")
            Button { rotate() } label: { pill(Image(systemName: "rotate.right")) }
                .accessibilityLabel("Rotate")
            Button { showLooks = true } label: {
                pill(HStack(spacing: 6) { Image(systemName: "wand.and.stars"); Text("Filters") })
            }
            .disabled(edited)
            .opacity(edited ? 0.4 : 1)
            .accessibilityLabel("Filters")
            Spacer()
            Menu {
                ForEach(Self.ratios, id: \.0) { name, value in
                    Button(name) { pick(name, value) }
                }
            } label: { pill(Text(ratioName)) }
            .accessibilityLabel("Aspect ratio")
        }
        .disabled(work == nil)
        .padding(.horizontal, 16)
    }

    private var straighten: some View {
        VStack(spacing: 4) {
            Text(angle == 0 ? "Straighten" : String(format: "Straighten %+.1f°", angle))
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.8))
                .onTapGesture(count: 2) { setAngle(0) }
            Slider(value: Binding(get: { angle }, set: setAngle), in: -45...45)
                .tint(appState.accentColor)
                .disabled(work == nil)
                .accessibilityLabel("Straighten")
        }
        .padding(.horizontal, 32)
    }

    // MARK: - Stage

    private var cropStage: some View {
        GeometryReader { geo in
            ZStack {
                if let work, stage != .zero {
                    let g = geometry
                    Image(uiImage: work)
                        .resizable()
                        .frame(width: work.size.width * g.fit * zoom, height: work.size.height * g.fit * zoom)
                        .rotationEffect(.degrees(angle))
                        .position(x: stage.width / 2, y: stage.height / 2)
                        .allowsHitTesting(false)
                    // Dim everything outside the frame.
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: stage).insetBy(dx: -2000, dy: -2000))
                        p.addRect(rect)
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    frame
                } else if failed {
                    Text("Couldn't load this photo.").font(.system(size: 13)).foregroundColor(.white.opacity(0.8))
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(name: "cropStage")
            // The zoomed picture and the dimming must not spill over the buttons.
            .clipShape(Rectangle().inset(by: -22))
            .onAppear { stage = geo.size; reset() }
            .onChange(of: geo.size) { _, size in stage = size; reset() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var frame: some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: rect.width, height: rect.height)
            .overlay(Rectangle().stroke(Color.white.opacity(0.9), lineWidth: 1))
            .gesture(drag(.init(x: 0, y: 0)))
            .position(x: rect.midX, y: rect.midY)

        Button {
            if locked { locked = false } else {
                ratio = ratio ?? rect.width / max(rect.height, 1)
                if ratioName == "Freeform" { ratioName = "Custom" }
                locked = true
            }
        } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(locked ? appState.accentColor : .white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.black.opacity(0.5)))
        }
        .accessibilityLabel(locked ? "Unlock aspect ratio" : "Lock aspect ratio")
        .position(x: rect.maxX - 26, y: rect.minY + 26)

        ForEach([-1, 0, 1], id: \.self) { y in
            ForEach([-1, 0, 1], id: \.self) { x in
                if x != 0 || y != 0 { handle(x, y) }
            }
        }
    }

    /// White bracket (corners) or bar (edges) with a 44pt touch target.
    private func handle(_ x: Int, _ y: Int) -> some View {
        Path { p in
            let c = CGPoint(x: 22, y: 22)
            if x != 0 && y != 0 {
                p.move(to: CGPoint(x: c.x - CGFloat(x) * 18, y: c.y))
                p.addLine(to: c)
                p.addLine(to: CGPoint(x: c.x, y: c.y - CGFloat(y) * 18))
            } else {
                let dx: CGFloat = x == 0 ? 14 : 0, dy: CGFloat = y == 0 ? 14 : 0
                p.move(to: CGPoint(x: c.x - dx, y: c.y - dy))
                p.addLine(to: CGPoint(x: c.x + dx, y: c.y + dy))
            }
        }
        .stroke(Color.white, lineWidth: 4)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .gesture(drag(.init(x: x, y: y)))
        .position(x: rect.midX + CGFloat(x) * rect.width / 2, y: rect.midY + CGFloat(y) * rect.height / 2)
    }

    private func drag(_ handle: CropGeometry.Handle) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("cropStage"))
            .onChanged { value in
                let start = dragStart ?? rect
                dragStart = start
                let wanted = geometry.resize(handle, from: start, dx: value.translation.width,
                                             dy: value.translation.height, ratio: lockedRatio)
                rect = geometry.slide(from: rect, to: wanted, angle: angle, zoom: zoom)
                edited = true
            }
            .onEnded { _ in dragStart = nil }
    }

    // MARK: - Actions

    private func load(_ photo: DumpPhoto) {
        guard let image = PhotoStorageManager.shared.loadImage(relativePath: photo.localPath) else {
            failed = true
            return
        }
        // Upright, size-capped copy: drawing applies the EXIF orientation.
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let k = min(1, Self.maxPixels / max(pixels.width, pixels.height, 1))
        let size = CGSize(width: (pixels.width * k).rounded(), height: (pixels.height * k).rounded())
        work = render(size) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        reset()
    }

    private func render(_ size: CGSize, _ draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    }

    /// Straight picture, frame as large as the current shape allows.
    private func reset() {
        guard work != nil, stage != .zero else { return }
        angle = 0
        zoom = 1
        rect = lockedRatio.map { geometry.fitting(ratio: $0, angle: 0, zoom: 1) } ?? geometry.full
    }

    private func setAngle(_ value: Double) {
        angle = value
        zoom = geometry.neededZoom(rect, angle: value)
        edited = true
    }

    private func pick(_ name: String, _ value: CGFloat?) {
        ratioName = name
        edited = true
        if name == "Freeform" { ratio = nil; locked = false; return }
        guard let work else { return }
        let r = value ?? work.size.width / work.size.height   // nil here = "Original"
        ratio = r
        locked = true
        rect = geometry.fitting(ratio: r, angle: angle, zoom: zoom)
    }

    private func flip() {
        guard let image = work else { return }
        work = render(image.size) { ctx in
            ctx.translateBy(x: image.size.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
            image.draw(at: .zero)
        }
        // Mirror the frame and tilt too, so it stays on the same part of the picture.
        angle = -angle
        rect.origin.x = stage.width - rect.maxX
        edited = true
    }

    private func rotate() {
        guard let image = work else { return }
        let size = CGSize(width: image.size.height, height: image.size.width)
        work = render(size) { ctx in
            ctx.translateBy(x: size.width, y: 0)
            ctx.rotate(by: .pi / 2)
            image.draw(at: .zero)
        }
        reset()
        edited = true
    }

    private func save(_ photo: DumpPhoto) {
        guard let work, edited else { close(); return }
        // Replay the preview transform at full resolution: what you see is what you get.
        let g = geometry
        let scale = g.fit * zoom                       // stage points per image pixel
        let size = CGSize(width: max(1, (rect.width / scale).rounded()), height: max(1, (rect.height / scale).rounded()))
        let cropped = render(size) { ctx in
            ctx.scaleBy(x: size.width / rect.width, y: size.height / rect.height)
            ctx.translateBy(x: stage.width / 2 - rect.minX, y: stage.height / 2 - rect.minY)
            ctx.rotate(by: CGFloat(angle * .pi / 180))
            ctx.scaleBy(x: scale, y: scale)
            work.draw(at: CGPoint(x: -work.size.width / 2, y: -work.size.height / 2))
        }
        guard let data = cropped.jpegData(compressionQuality: 0.95),
              let path = PhotoStorageManager.shared.saveImageData(data) else {
            appState.showStatus("Couldn't save the crop", duration: 3)
            return
        }
        let previous = photo.localPath
        photo.localPath = path
        if photo.originalPath == nil {
            photo.originalPath = previous              // keep the untouched photo
            try? modelContext.save()
        } else if (try? modelContext.save()) != nil {
            PhotoStorageManager.shared.deleteImage(relativePath: previous)   // an earlier crop
        }
        close()
    }

    private func revert(_ photo: DumpPhoto) {
        guard let original = photo.originalPath else { return }
        guard FileManager.default.fileExists(atPath: URL.documentsDirectory.appending(path: original).path) else {
            appState.showStatus("The original is no longer on this iPhone", duration: 3)
            return
        }
        let cropped = photo.localPath
        photo.localPath = original
        photo.originalPath = nil
        if (try? modelContext.save()) != nil { PhotoStorageManager.shared.deleteImage(relativePath: cropped) }
        close()
    }

    private func close() { appState.cropPhotoId = nil }
}
