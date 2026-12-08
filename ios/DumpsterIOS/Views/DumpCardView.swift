import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import PhotosUI

// MARK: - Drag and drop (reorder, move between dumps, back to the pool)

/// Drop target for a dump's slide, a dump card (`targetId` nil) or the pool (`dump` nil).
struct DumpDropDelegate: DropDelegate {
    let dump: PhotoDump?
    var targetId: String? = nil
    let appState: AppState
    let modelContext: ModelContext

    func validateDrop(info: DropInfo) -> Bool { appState.draggingItemId != nil }

    /// Live reorder while dragging inside one dump. Moves between dumps wait for the drop.
    func dropEntered(info: DropInfo) {
        guard let dump, let targetId,
              let from = appState.draggingItemId, from != targetId,
              let fromIdx = dump.photoIDs.firstIndex(of: from),
              let toIdx = dump.photoIDs.firstIndex(of: targetId) else { return }
        HapticManager.shared.playTick()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
            dump.photoIDs.move(fromOffsets: IndexSet(integer: fromIdx),
                               toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard let id = appState.draggingItemId else { return false }
        appState.draggingItemId = nil
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
            if let dump, !dump.photoIDs.contains(id) {
                guard dump.photoIDs.count < 20 else { return }   // full: leave it where it was
                let at = targetId.flatMap { dump.photoIDs.firstIndex(of: $0) } ?? dump.photoIDs.count
                dump.photoIDs.insert(id, at: at)
            }
            // A slide lives in one place: take it out of every other dump.
            if dump?.photoIDs.contains(id) ?? true {
                for other in (try? modelContext.fetch(FetchDescriptor<PhotoDump>())) ?? []
                where other.id != dump?.id && other.photoIDs.contains(id) {
                    other.photoIDs.removeAll { $0 == id }
                }
            }
        }
        HapticManager.shared.playDrop()
        try? modelContext.save()
        return true
    }
}

// MARK: - DumpCardView

struct DumpCardView: View {

    let dump: PhotoDump
    let isActive: Bool
    let allPhotos: [DumpPhoto]
    let allVideos: [VideoItem]
    let tasteExamples: [AITasteExample]

    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var cs

    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var showDeleteConfirm = false
    @State private var showCaptionSheet = false
    @State private var showDumpMenu = false
    @State private var showChatSheet = false
    @State private var show3DPreview = false
    @State private var showReminder = false
    @State private var highlightedPhotoId: String? = nil
    @State private var recyclePhoto: DumpPhoto? = nil
    @State private var showVideoPicker = false
    @State private var libraryItems: [PhotosPickerItem] = []
    @State private var playingVideo: VideoItem? = nil

    private var photos: [DumpPhoto] {
        let byID = Dictionary(uniqueKeysWithValues: allPhotos.map { ($0.id, $0) })
        return dump.photoIDs.compactMap { byID[$0] }
    }

    /// Photos and videos in order. `photos` above is stills only: that is what AI sees.
    private var slides: [DumpSlide] { dump.slides(allPhotos, allVideos) }

    private var poolPhotos: [DumpPhoto] {
        let inDump = Set(dump.photoIDs)
        return Array(allPhotos.filter { !inDump.contains($0.id) }.prefix(30))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            tagBreadcrumb
            DumpCaptionBubble(dump: dump)
                .padding(.horizontal, 14)
            carousel
            progressBar
            actionRow
        }
        .padding(.vertical, 14)
        .background(Theme.bg1(appState.colorMode, cs))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(
                    isActive ? appState.accentColor : Theme.border(appState.colorMode, cs),
                    lineWidth: isActive ? 2 : 1
                )
        )
        // Drop anywhere else on the card to add to the end of this dump.
        .onDrop(of: [UTType.plainText], delegate: DumpDropDelegate(
            dump: dump, appState: appState, modelContext: modelContext))
        .padding(.horizontal, 12)
        .onChange(of: appState.lightboxPhotoId) { _, newValue in
            if newValue != nil { highlightedPhotoId = nil }
        }
        .sheet(isPresented: $showDumpMenu) {
            DumpMenuSheet(
                dump: dump,
                isGenerating: false,
                photosEmpty: photos.isEmpty,
                hasCaptions: dumpHasCaptions,
                onChat: { showChatSheet = true },
                onCaptions: { showCaptionSheet = true },
                onShare: shareDump,
                onPreview3D: { show3DPreview = true },
                onInstagram: sendToInstagram,
                onRemind: { showReminder = true },
                onDelete: { showDeleteConfirm = true },
                onHeart: toggleDumpFavorite,
                onRate: rateDump,
                onArchive: toggleArchive
            )
        }
        .sheet(isPresented: $showCaptionSheet) {
            CaptionSheetView(initialDumpID: dump.id, allPhotos: allPhotos, tasteExamples: tasteExamples)
        }
        .sheet(isPresented: $showReminder) {
            PostReminderSheet(dumpID: dump.id, title: dump.title)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showChatSheet) {
            DumpChatSheet(
                dump: dump,
                dumpPhotos: photos,
                poolPhotos: poolPhotos,
                tasteExamples: tasteExamples
            )
        }
        .modifier(DumpVideoSheets(dump: dump, showPicker: $showVideoPicker, playing: $playingVideo))
        .onChange(of: libraryItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await addFromLibrary(items) }
        }
        .sheet(item: $recyclePhoto) { photo in
            RecycleSheet(dump: dump, photo: photo, allPhotos: allPhotos, tasteExamples: tasteExamples)
        }
        .fullScreenCover(isPresented: $show3DPreview) {
            Dump3DCarouselView(dump: dump, photos: photos)
                .environmentObject(appState)
        }
        .confirmationDialog("Delete this dump?", isPresented: $showDeleteConfirm) {
            Button("Delete Dump", role: .destructive) { deleteDump() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Photos will remain in your pool.")
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("DUMP \(String(format: "%02d", dump.num))")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(2.0)
                    .foregroundColor(appState.accentColor)

                if dump.vibeBadge == "mismatch" {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.yellow)
                }

                if dump.isAIGenerated {
                    Text("AI")
                        .font(.system(size: 8, weight: .black))
                        .tracking(1.0)
                        .foregroundColor(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(appState.accentColor)
                        .clipShape(Capsule())
                }

                Spacer()

                Button { showDumpMenu = true } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Theme.text2(appState.colorMode, cs))
                        .frame(width: 28, height: 28)
                        .background(Theme.bg2(appState.colorMode, cs))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .tourAnchor(.dumpMenu)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleView
                if dump.titleApproved == nil {
                    approveButtons
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var titleView: some View {
        if editingTitle {
            TextField("Dump title", text: $titleDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(Theme.text(appState.colorMode, cs))
                .tracking(-0.3)
                .submitLabel(.done)
                .onSubmit { commitTitle() }
        } else {
            Text(dump.title)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(Theme.text(appState.colorMode, cs))
                .tracking(-0.3)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture {
                    titleDraft = dump.title
                    editingTitle = true
                }
        }
    }

    private var approveButtons: some View {
        HStack(spacing: 4) {
            Button {
                HapticManager.shared.playAdded()
                dump.titleApproved = true
                try? modelContext.save()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(appState.accentColor)
                    .frame(width: 20, height: 20)
                    .background(appState.accentColor.opacity(0.15))
                    .clipShape(Circle())
            }
            Button {
                HapticManager.shared.playTick()
                dump.titleApproved = false
                dump.title = FormulaEngine.generateDumpTitle(for: photos)
                try? modelContext.save()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Theme.text2(appState.colorMode, cs))
                    .frame(width: 20, height: 20)
                    .background(Theme.bg2(appState.colorMode, cs))
                    .clipShape(Circle())
            }
        }
    }

    private func commitTitle() {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            dump.title = trimmed
            dump.titleApproved = true
            try? modelContext.save()
            HapticManager.shared.playTick()
        }
        editingTitle = false
    }

    // MARK: - Tag breadcrumb

    private var tagBreadcrumb: some View {
        HStack(spacing: 6) {
            Text(uniqueCategories.joined(separator: " / "))
                .font(.system(size: 11))
                .foregroundColor(Theme.text2(appState.colorMode, cs))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("\(slides.count)/20 photos")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Theme.text3(appState.colorMode, cs))
        }
        .padding(.horizontal, 14)
    }

    private var uniqueCategories: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for p in photos {
            let cap = p.category.capitalized
            if !cap.isEmpty && !seen.contains(cap) {
                seen.insert(cap)
                ordered.append(cap)
            }
        }
        return Array(ordered.prefix(5))
    }

    // MARK: - Carousel (with drag-to-reorder)

    private var carousel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(slides) { slide in
                    slideCard(slide)
                        .onDrag {
                            appState.draggingItemId = slide.id
                            return NSItemProvider(object: slide.id as NSString)
                        }
                        .onDrop(of: [UTType.plainText], delegate: DumpDropDelegate(
                            dump: dump, targetId: slide.id, appState: appState, modelContext: modelContext))
                }
                if slides.count < 20 {
                    if slides.isEmpty {
                        // Empty dump → show clear options
                        fromPoolCard
                        fromLibraryCard
                        addVideoCard
                    } else {
                        addPhotosCard
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: dump.photoIDs)
    }

    @ViewBuilder
    private func slideCard(_ slide: DumpSlide) -> some View {
        switch slide {
        case .photo(let photo):
            PhotoCardView(
                photo: photo,
                context: .dump(dumpId: dump.id),
                isHighlighted: highlightedPhotoId == photo.id,
                size: CGSize(width: 145, height: 195),
                onTap: {
                    highlightedPhotoId = (highlightedPhotoId == photo.id) ? nil : photo.id
                },
                onRemoveFromDump: { remove(photo.id) },
                onCrop: {
                    appState.cropPhotoId = photo.id
                },
                onRecycle: {
                    // Let the photo menu finish dismissing before the next sheet presents.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { recyclePhoto = photo }
                }
            )
            .tourAnchor(.photoCard)
        case .video(let video):
            DumpVideoCard(video: video, onPlay: { playingVideo = video }, onRemove: { remove(video.id) })
        }
    }

    private var addVideoCard: some View {
        Button { showVideoPicker = true } label: {
            VStack(spacing: 8) {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 24, weight: .semibold))
                Text("Add Video")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(0.6)
                Text("From your Video Pool")
                    .font(.system(size: 9))
                    .foregroundColor(Theme.text3(appState.colorMode, cs))
            }
            .foregroundColor(Theme.text2(appState.colorMode, cs))
            .frame(width: 145, height: 195)
            .background(Theme.bg2(appState.colorMode, cs))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.border(appState.colorMode, cs), style: StrokeStyle(lineWidth: 1, dash: [4]))
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    /// "Pick from Pool" — animates a scroll down to the photo pool with this dump in selection mode
    @ViewBuilder
    private var fromPoolCard: some View {
        let accent = appState.accentColor
        let text3  = Theme.text3(appState.colorMode, cs)
        Button {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                appState.addingToDumpId = dump.id
                appState.activePoolTab = .photos
                appState.scrollToPool = UUID()
            }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "square.stack.3d.down.right")
                    .font(.system(size: 24, weight: .semibold))
                Text("From Pool")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(0.6)
                Text("Pick photos already imported")
                    .font(.system(size: 9))
                    .foregroundColor(text3)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
            }
            .foregroundColor(accent)
            .frame(width: 145, height: 195)
            .background(accent.opacity(0.06))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(accent.opacity(0.45), lineWidth: 1.2)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    /// "Add More" — phone library straight into this dump.
    private var fromLibraryCard: some View {
        // Read outside the picker's label, which isn't main-actor isolated.
        let bg2    = Theme.bg2(appState.colorMode, cs)
        let text2  = Theme.text2(appState.colorMode, cs)
        let text3  = Theme.text3(appState.colorMode, cs)
        let border = Theme.border(appState.colorMode, cs)
        return libraryPicker {
            VStack(spacing: 8) {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 24, weight: .semibold))
                Text("Add More")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(0.6)
                Text("Upload from your device")
                    .font(.system(size: 9))
                    .foregroundColor(text3)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
            }
            .foregroundColor(text2)
            .frame(width: 145, height: 195)
            .background(bg2)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(border, style: StrokeStyle(lineWidth: 1, dash: [4]))
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func libraryPicker<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        let content = label()
        return PhotosPicker(selection: $libraryItems,
                            maxSelectionCount: max(1, 20 - slides.count),
                            selectionBehavior: .ordered,
                            matching: .images) { content }
            .buttonStyle(.plain)
    }

    private func addFromLibrary(_ items: [PhotosPickerItem]) async {
        libraryItems = []
        appState.showStatus("Adding photos...", duration: 60)
        let ids = await importPickedPhotoItems(items, into: modelContext)
        dump.photoIDs.append(contentsOf: ids.prefix(max(0, 20 - dump.photoIDs.count)))
        try? modelContext.save()
        HapticManager.shared.playAdded()
        appState.showStatus(ids.isEmpty ? "Couldn't add those photos" : "Added to \(dump.title)")
    }

    /// Compact card shown once a dump already has slides.
    private var addPhotosCard: some View {
        let libraryRow = addRow("plus.square.on.square", "Add More")
        return VStack(spacing: 6) {
            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                    appState.addingToDumpId = dump.id
                    appState.activePoolTab = .photos
                    appState.scrollToPool = UUID()
                }
            } label: { addRow("plus", "From Pool") }
            libraryPicker { libraryRow }
            Button { showVideoPicker = true } label: { addRow("play.rectangle", "Add Video") }
        }
        .buttonStyle(.plain)
        .frame(width: 145, height: 195)
    }

    private func addRow(_ symbol: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
            Text(label).font(.system(size: 10, weight: .medium))
        }
        .foregroundColor(Theme.text2(appState.colorMode, cs))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg2(appState.colorMode, cs))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Theme.border(appState.colorMode, cs), style: StrokeStyle(lineWidth: 1, dash: [4]))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Progress bar

    private var progressBar: some View {
        let count = slides.count
        let isPeak = count >= 10 && count <= 12
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.bg3(appState.colorMode, cs))
                    .frame(height: 3)
                RoundedRectangle(cornerRadius: 2)
                    .fill(isPeak ? appState.accentColor : Color.white.opacity(0.4))
                    .frame(width: geo.size.width * min(1.0, CGFloat(count) / 20.0), height: 3)
            }
        }
        .frame(height: 3)
        .padding(.horizontal, 14)
    }

    // MARK: - Action row

    private var actionRow: some View {
        HStack(spacing: 6) {
            Text("\(slides.count)/20")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(Theme.text3(appState.colorMode, cs))
            if slides.count >= 10 && slides.count <= 12 {
                Text("PEAK")
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(1.0)
                    .foregroundColor(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(appState.accentColor)
                    .cornerRadius(3)
            }
            if dump.liked {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.red.opacity(0.8))
            }
            Spacer()
        }
        .padding(.horizontal, 14)
    }

    // MARK: - Actions

    private func remove(_ id: String) {
        HapticManager.shared.playRemove()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            dump.photoIDs.removeAll { $0 == id }
        }
        try? modelContext.save()
    }

    private func deleteDump() {
        HapticManager.shared.playDelete()
        InstagramHandoff.shared.cancelReminder(dumpID: dump.id)
        modelContext.delete(dump)
        try? modelContext.save()
    }

    private func shareDump() {
        let images: [UIImage] = photos.compactMap {
            PhotoStorageManager.shared.loadImage(relativePath: $0.localPath)
        }
        guard !images.isEmpty else { return }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first?.rootViewController else { return }
        let av = UIActivityViewController(activityItems: images, applicationActivities: nil)
        av.popoverPresentationController?.sourceView = root.view
        av.completionWithItemsHandler = { _, completed, _, _ in
            guard completed else { return }
            DispatchQueue.main.async { appState.confettiTrigger += 1 }
        }
        root.present(av, animated: true)
        // Dashboard: a dump's photos were exported/shared.
        Analytics.track(.dumpExported, metadata: ["photo_count": images.count])
    }

    private func sendToInstagram() {
        let photos = photos
        let caption = DumpCaption.forPosting(dumpID: dump.id, in: modelContext)
        Task { await InstagramHandoff.shared.send(photos: photos, caption: caption) }
    }

    private func recordTasteExample(positive: Bool) {
        let example = AITasteExample.from(dump: dump, photos: photos, isPositive: positive)
        modelContext.insert(example)
        if positive {
            dump.liked = true
        }
        try? modelContext.save()
    }

    /// True when this dump already has saved captions — flips the menu label
    /// to "Regenerate Captions" (parity with web DumpActionSheet).
    private var dumpHasCaptions: Bool {
        let id: String? = dump.id
        let d = FetchDescriptor<DumpCaption>(predicate: #Predicate { $0.dumpId == id && !$0.deleted })
        return ((try? modelContext.fetchCount(d)) ?? 0) > 0
    }

    private func toggleDumpFavorite() {
        if dump.liked {
            dump.liked = false
            try? modelContext.save()
        } else {
            recordTasteExample(positive: true) // sets liked + saves
        }
    }

    private func rateDump(_ rating: String?) {
        dump.rating = rating
        try? modelContext.save()
        // Thumbs-down opens Valet to ask why (parity with web onThumbsDown).
        if rating == "down" { showChatSheet = true }
    }

    private func toggleArchive() {
        dump.archived.toggle()
        try? modelContext.save()
    }
}
