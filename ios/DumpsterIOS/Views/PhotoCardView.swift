import SwiftUI
import SwiftData
import Photos

/// Reusable photo tile used by both the pool grid and dump carousels.
///
/// Visual states (mutually compatible):
///   • default      — image fills, rounded corners
///   • selected     — green border + green tint (add-to-dump mode)
///   • used (pool)  — 40% black overlay + checkmark badge
///   • dragging     — gold border + 1.05 scale (dump context only)
///
/// Context rules:
///   • pool context  — no slot number, no category label, shows "Delete Photo" in menu
///   • dump context  — slot number pill, category gradient, shows "Remove from Dump" in menu
struct PhotoCardView: View {

    enum CardContext {
        case pool
        case dump(dumpId: String)
    }

    let photo: DumpPhoto
    let context: CardContext
    var isSelected: Bool = false
    var isHighlighted: Bool = false
    var isDuplicate: Bool = false
    var isUsed: Bool = false
    var slotIndex: Int? = nil
    var totalInDump: Int? = nil
    var size: CGSize = CGSize(width: 160, height: 200)
    var showDotsButton: Bool = true

    var onTap: (() -> Void)? = nil
    var onRemoveFromDump: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onSaveToPhotos: (() -> Void)? = nil
    var onCrop: (() -> Void)? = nil
    var onRecycle: (() -> Void)? = nil
    var onDismissDuplicate: (() -> Void)? = nil

    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @State private var showMenu = false
    @State private var showPhotoMenu = false
    @State private var isDragging = false
    @State private var lastTapTime: Date = .distantPast
    /// Thumbnail decoded off the main thread (see `loadThumbnail`).
    @State private var loadedThumb: UIImage?
    /// Which path+size `loadedThumb` belongs to, so a crop never shows the old image.
    @State private var loadedThumbKey: String?

    private var isDumpContext: Bool {
        if case .dump = context { return true }
        return false
    }

    var body: some View {
        ZStack {
            imageLayer
            if isUsed { usedOverlay }
            if isSelected { selectedOverlay }
            descriptionGradient
            badgeLayer
            starBadge
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(borderOverlay)
        .scaleEffect(isDragging ? 1.05 : 1.0)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isDragging)
        // Single recognizer only — a count:2 sibling here previously forced SwiftUI's
        // double-tap disambiguation wait on every tap (~300-400ms perceived lag), so
        // double-tap is detected manually via timestamp instead (mirrors web's
        // PhotoCard.tsx handleTouchEnd), matching web parity: single tap selects/
        // highlights, double tap (within 300ms) opens the lightbox (NATIVE_PORT.md §I).
        .onTapGesture(count: 1) {
            if appState.addingToDumpId != nil && !isDumpContext {
                onTap?()
            } else {
                let now = Date()
                if now.timeIntervalSince(lastTapTime) < 0.3 {
                    lastTapTime = .distantPast
                    appState.lightboxPhotoId = photo.id
                } else {
                    lastTapTime = now
                    onTap?()
                }
            }
        }
        .sheet(isPresented: $showPhotoMenu) {
            PhotoMenuSheet(
                photo: photo,
                isDumpContext: isDumpContext,
                isDuplicate: isDuplicate,
                onRecycle: onRecycle,
                onToggleStar: {
                    photo.starred.toggle()
                    try? modelContext.save()
                },
                onLightbox: { appState.lightboxPhotoId = photo.id },
                onCrop: { onCrop?() },
                onSaveToPhotos: { if let cb = onSaveToPhotos { cb() } else { saveToPhotoLibrary() } },
                onDismissDuplicate: { onDismissDuplicate?() },
                onRescan: { rescanLabel() },
                onRemove: { isDumpContext ? onRemoveFromDump?() : onDelete?() }
            )
        }
    }

    private func rescanLabel() {
        Task {
            guard let jwt = AuthManager.shared.jwt else { appState.showStatus("Sign in to use AI", duration: 3); return }
            appState.showStatus("Scanning photo...", duration: 20)
            let found = await LabelService.shared.label(photos: [(photo.id, photo.localPath)], jwt: jwt)
            if let r = found.first {
                photo.category = r.category
                photo.labels = [r.label]
                try? modelContext.save()
                LabelHealthManager.shared.noteScan(found)
            }
            appState.showStatus(found.isEmpty ? "Scan failed, try again" : "Photo rescanned", duration: 3)
        }
    }

    // MARK: - Layers

    private var thumbMaxPixel: CGFloat {
        max(size.width, size.height) * UIScreen.main.scale
    }

    private var thumbKey: String {
        "\(photo.localPath)#\(Int(thumbMaxPixel.rounded(.up)))"
    }

    /// Cache hits show at once; misses are read and decoded in the background so
    /// the grid never blocks the main thread on disk I/O (Sentry app hangs).
    private var currentThumb: UIImage? {
        if loadedThumbKey == thumbKey, let img = loadedThumb { return img }
        return PhotoStorageManager.shared.cachedThumbnail(
            relativePath: photo.localPath, maxPixel: thumbMaxPixel)
    }

    private func loadThumbnail() async {
        let path = photo.localPath
        let px = thumbMaxPixel
        let key = thumbKey
        if let hit = PhotoStorageManager.shared.cachedThumbnail(relativePath: path, maxPixel: px) {
            loadedThumb = hit
            loadedThumbKey = key
            return
        }
        let img = await Task.detached(priority: .userInitiated) {
            PhotoStorageManager.shared.thumbnail(relativePath: path, maxPixel: px)
        }.value
        guard !Task.isCancelled else { return }
        loadedThumb = img
        loadedThumbKey = key
    }

    private var imageLayer: some View {
        Group {
            if let img = currentThumb {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(Color.gray.opacity(0.2))
                    .overlay(
                        Image(systemName: "photo")
                            .foregroundColor(.gray)
                            .font(.system(size: 28))
                    )
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: thumbKey) {
            await loadThumbnail()
        }
    }

    private var usedOverlay: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.4)
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.white)
                .font(.system(size: 14))
                .padding(6)
        }
    }

    private var selectedOverlay: some View {
        ZStack(alignment: .center) {
            Color.green.opacity(0.2)
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.system(size: 24))
        }
    }

    /// Category label gradient — only shown in dump context.
    /// Specific AI description (e.g. "Matte black G-Wagon") — matches web's
    /// PhotoCard.tsx: category is an internal filter bucket, not user-facing
    /// copy, so it doesn't render here (moved to the lightbox metadata panel
    /// instead). Shown in both pool and dump context now, not dump-only.
    @ViewBuilder
    private var descriptionGradient: some View {
        if let label = photo.labels.first, !label.isEmpty {
            VStack {
                Spacer()
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.85), Color.clear],
                        startPoint: .bottom,
                        endPoint: .top
                    )
                    .frame(height: 36)
                    Text(label)
                        .font(.system(size: 9, weight: .medium))
                        .tracking(0.4)
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            }
        }
    }

    @ViewBuilder
    private var badgeLayer: some View {
        VStack {
            HStack(alignment: .top, spacing: 4) {
                Spacer()
                // Possible-duplicate badge — amber, mirrors web's "Dupe?" chip.
                if isDuplicate && !isSelected {
                    Text("DUPE?")
                        .fixedSize()   // narrow cells wrapped it one letter per line
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(.top, 9)   // slim sides: the dots button must stay inside the cell
                }
                // "..." dots button — pool and dump both (was dump-only, blocking
                // pool-context access to Delete Photo / Not a duplicate)
                if showDotsButton {
                    Button { showPhotoMenu = true } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.55))
                            .clipShape(Circle())
                    }
                    .padding(6)
                }
            }
            Spacer()
        }
    }

    /// Gold star, top-left — web PhotoCard "Gold star badge" (a star, never a number).
    @ViewBuilder
    private var starBadge: some View {
        if photo.starred {
            VStack {
                HStack {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11))
                        .foregroundColor(appState.accentColor)
                        .frame(width: 22, height: 22)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Circle())
                        .padding(7)
                    Spacer()
                }
                Spacer()
            }
            .allowsHitTesting(false)
        }
    }

    private func saveToPhotoLibrary() {
        guard let img = PhotoStorageManager.shared.loadImage(relativePath: photo.localPath) else { return }
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
    }

    @ViewBuilder
    private var borderOverlay: some View {
        let cornerRadius: CGFloat = 10
        if isDragging {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(appState.accentColor, lineWidth: 2)
        } else if isSelected {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color.green, lineWidth: 2)
        } else if isHighlighted {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(appState.accentColor, lineWidth: 2)
        } else if isDuplicate {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Color(red: 0.96, green: 0.62, blue: 0.04), lineWidth: 2)
        } else {
            EmptyView()
        }
    }
}
