import SwiftUI
import SwiftData
import PhotosUI

/// The photo pool grid: header + filter chips + responsive LazyVGrid.
struct PhotoPoolView: View {

    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var cs

    let allPhotos: [DumpPhoto]
    let allDumps: [PhotoDump]

    @State private var showSearchField = false
    @State private var showBulkDelete = false
    @ObservedObject private var labelMgr = LabelHealthManager.shared
    @State private var freeScanNotice: String? = nil
    @State private var pickerItems: [PhotosPickerItem] = []
    // Ordered (not a Set) so pick order is preserved for the ordinal badge —
    // matches web's `selectedIds: string[]` + `selectedIds.indexOf(photo.id)`
    // (client/src/components/PhotoPool.tsx / PhotoCard.tsx selectionIndex).
    @State private var selectedPhotoIDs: [String] = []
    @State private var highlightedPhotoId: String? = nil
    @State private var pinchScale: CGFloat = 1.0
    // Bumped when background perceptual hashing lands new hashes, so the body
    // (and duplicatePhotoIds with it) re-evaluates. See PhotoDupes.
    @State private var dupHashVersion = 0

    // MARK: - Derived

    private var usedPhotoIDs: Set<String> {
        Set(allDumps.flatMap { $0.photoIDs })
    }

    private var filteredPhotos: [DumpPhoto] {
        // Videos live in the device-only Video Pool, never in the photo grid.
        var result = allPhotos.filter { !VideoStore.isVideoPath($0.localPath) }

        if appState.activeFilters.contains(.used) {
            result = result.filter { usedPhotoIDs.contains($0.id) }
        } else {
            result = result.filter { !usedPhotoIDs.contains($0.id) }
        }

        for filter in appState.activeFilters {
            switch filter {
            case .all:    break
            case .huji:   result = result.filter { $0.isHuji }
            case .used:   break
            case .videos: result = result.filter { isVideo($0.filename) }
            case .starred: result = result.filter { $0.starred }
            }
        }

        // Web parity: in the unfiltered view starred photos float to the top (stable).
        if !appState.activeFilters.contains(.starred) {
            result = result.filter { $0.starred } + result.filter { !$0.starred }
        }

        let q = appState.poolSearchQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            result = result.filter { p in
                p.filename.lowercased().contains(q) ||
                p.category.lowercased().contains(q) ||
                p.labels.contains { $0.lowercased().contains(q) }
            }
        }
        return result
    }

    // Possible-duplicate photo ids, computed across the whole workspace (pool +
    // every dump — allPhotos already covers both since dumps just hold ids into
    // this same store). Mirrors client/src/pages/Home.tsx's duplicatePhotoIds.
    // Byte-signature matches are instant; perceptual (aHash) matches land once
    // the background hashing task below has run (dupHashVersion bump).
    private var duplicatePhotoIds: Set<String> {
        _ = dupHashVersion
        let dismissed = Set(allPhotos.filter { $0.dupeDismissed }.map { $0.id })
        return PhotoDupes.findDuplicateIds(allPhotos).subtracting(dismissed)
    }

    private func isVideo(_ filename: String) -> Bool {
        let f = filename.lowercased()
        return f.hasSuffix(".mov") || f.hasSuffix(".mp4") || f.hasSuffix(".m4v")
    }

    // MARK: - Body

    private var poolIsEmpty: Bool { allPhotos.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heroHeader
            if !poolIsEmpty {
                filterAndSizeRow
            }
            if showSearchField && !poolIsEmpty { searchField }
            if appState.addingToDumpId != nil && !poolIsEmpty { selectionBanner }
            if poolIsEmpty { emptyStateHero } else { grid }
        }
        .background(Theme.bg(appState.colorMode, cs).ignoresSafeArea())
        .onChange(of: pickerItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            pickerItems.removeAll()   // cleared now, so re-picking mid-import can't import these twice
            Task { await importPickedPhotos(newItems) }
        }
        .onChange(of: allDumps.map(\.id), initial: true) { _, _ in exitAddModeIfDumpGone() }
        .onChange(of: appState.lightboxPhotoId) { _, newValue in
            if newValue != nil { highlightedPhotoId = nil }
        }
        .task(id: allPhotos.count) {
            backfillMetadata()
            // Perceptual-hash any unhashed photos off-main; bump the version so
            // duplicatePhotoIds picks up the new hash groups.
            let items = allPhotos.map { (id: $0.id, relativePath: $0.localPath) }
            if await PhotoDupes.hashMissingPhotos(items) {
                dupHashVersion += 1
            }
            // On-device place names for photos with GPS (new imports + backfill).
            await PlaceNamer.shared.fill(allPhotos)
            try? modelContext.save()
        }
    }

    // MARK: - Hero header

    @State private var showPoolMenu = false
    @State private var isRescanning = false

    /// Starred photos still in the pool (not in a dump) — the number the Starred chip filters to.
    private var starredCount: Int {
        allPhotos.filter { $0.starred && !VideoStore.isVideoPath($0.localPath) && !usedPhotoIDs.contains($0.id) }.count
    }

    /// Dumps also hold video ids, so count only the photos among them.
    private var inDumpsCount: Int { let used = usedPhotoIDs; return allPhotos.filter { used.contains($0.id) }.count }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("PHOTO POOL")
                .font(.system(size: 10, weight: .heavy))
                .tracking(2.5)
                .foregroundColor(appState.accentColor)
                .padding(.horizontal, 14)

            Text("Available Photos")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(Theme.text(appState.colorMode, cs))
                .tracking(-0.5)
                .padding(.horizontal, 14)

            HStack(alignment: .center) {
                Text("\(allPhotos.count - inDumpsCount) available · \(inDumpsCount) in dumps")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.text2(appState.colorMode, cs))
                Spacer()
                // Used photos are read-only here, as on the web.
                if !filteredPhotos.isEmpty && appState.addingToDumpId == nil && !appState.activeFilters.contains(.used) {
                    Button { showBulkDelete = true } label: {
                        Label("Select to Delete", systemImage: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundColor(Theme.text2(appState.colorMode, cs))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Theme.bg2(appState.colorMode, cs))
                            .clipShape(Capsule())
                    }
                }
                ScanButton(isRescanning: isRescanning) { rescanAll(useServer: $0) }
            }
            .padding(.horizontal, 14)
            .padding(.top, 2)

            LabelHealthChip()
                .padding(.horizontal, 14)
                .padding(.top, 4)
            TwinsChip()
                .padding(.horizontal, 14)
                .padding(.top, 4)
        }
        .padding(.top, 4)
        .sheet(isPresented: $showBulkDelete) {
            BulkDeleteSheet(photos: filteredPhotos, dumps: allDumps)
                .environmentObject(appState)
        }
        .alert("Free first scan", isPresented: Binding(get: { freeScanNotice != nil }, set: { if !$0 { freeScanNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(freeScanNotice ?? "") }
        .onChange(of: labelMgr.freeUsed) { _, used in
            if used { showOnce("free_scan_used_notice", "Your free first scan is used up. Scanning now costs 1 credit per photo — tap Scan when you want it.") }
        }
        .confirmationDialog("Photo Pool", isPresented: $showPoolMenu) {
            Button("Show Used Photos") { appState.activeFilters = [.used] }
            Button("Show All") { appState.activeFilters.removeAll() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Combined filter + size row

    private var filterAndSizeRow: some View {
        HStack(spacing: 8) {
            Button { showPoolMenu = true } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.text(appState.colorMode, cs))
                    .frame(width: 36, height: 32)
                    .background(Theme.bg2(appState.colorMode, cs))
                    .clipShape(RoundedRectangle(cornerRadius: 20))
            }

            pillButton(label: "All", icon: nil, isSelected: appState.activeFilters.isEmpty) {
                appState.activeFilters.removeAll()
            }

            pillButton(label: starredCount > 0 ? "★ Starred \(starredCount)" : "★ Starred", icon: nil,
                       isSelected: appState.activeFilters.contains(.starred)) {
                toggleFilter(.starred)
            }

            pillButton(label: "Used", icon: nil, isSelected: appState.activeFilters.contains(.used)) {
                toggleFilter(.used)
            }

            Spacer()

            Button { showSearchField.toggle() } label: {
                Image(systemName: showSearchField ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(showSearchField ? appState.accentColor : Theme.text(appState.colorMode, cs))
                    .frame(width: 32, height: 32)
                    .background(Theme.bg2(appState.colorMode, cs))
                    .clipShape(RoundedRectangle(cornerRadius: 20))
            }

            HStack(spacing: 4) {
                sizePill("S", size: .small)
                sizePill("M", size: .medium)
                sizePill("L", size: .large)
            }
        }
        .padding(.horizontal, 14)
    }

    private func pillButton(label: String, icon: String?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)                 // "★ Starred" / "Used" were wrapping onto two lines
                    .minimumScaleFactor(0.8)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(isSelected ? .black : Theme.text(appState.colorMode, cs))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(isSelected ? appState.accentColor : Theme.bg2(appState.colorMode, cs))
            .clipShape(Capsule())
        }
    }

    private func sizePill(_ label: String, size: PoolSize) -> some View {
        let isSelected = appState.poolSize == size
        return Button { appState.poolSize = size } label: {
            Text(label)
                .font(.system(size: 11, weight: .heavy))
                .foregroundColor(isSelected ? .black : Theme.text2(appState.colorMode, cs))
                .frame(width: 28, height: 28)
                .background(isSelected ? appState.accentColor : Theme.bg2(appState.colorMode, cs))
                .clipShape(RoundedRectangle(cornerRadius: 20))
        }
    }

    private func toggleFilter(_ filter: FilterType) {
        if appState.activeFilters.contains(filter) {
            appState.activeFilters.remove(filter)
        } else {
            appState.activeFilters.insert(filter)
        }
    }

    /// Re-label every photo. Primary: /api/ai-label (Claude — same specific
    /// labels as web Scan; costs credits, needs sign-in). Fallback when signed
    /// out, offline, or out of credits: on-device Apple Vision.
    private func rescanAll(useServer: Bool = true) {
        guard !allPhotos.isEmpty, !isRescanning else { return }
        isRescanning = true
        // Videos never go to AI; user-set labels are never overwritten.
        let eligible = allPhotos.filter {
            !LabelPhoto(id: $0.id, path: $0.localPath, category: $0.category, alt: "").isVideo
                && !LabelHealthManager.shared.isUserOwned($0.id)
        }
        let items = eligible.map { (id: $0.id, relativePath: $0.localPath) }
        let jwt = useServer ? AuthManager.shared.jwt : nil

        Task {
            var results: [String: (category: String, labels: [String])] = [:]

            if let jwt {
                let server = await LabelService.shared.label(photos: items, jwt: jwt)
                for r in server { results[r.id] = (r.category, [r.label]) }
                await LabelHealthManager.shared.noteScan(server)
            }

            // Fallback only for photos LabelService didn't resolve (offline,
            // no jwt, or a batch failure) -- NOT the whole pool. A network
            // blip on one batch used to wipe every already-succeeded result
            // and silently degrade the entire pool to on-device Vision.
            // Priority when falling back: the user's OWN configured provider
            // (LLMService) before on-device Vision.
            let unresolved = items.filter { results[$0.id] == nil }
            if !unresolved.isEmpty {
                let hasOwnKey = await LLMService.shared.hasAnyAPIKey
                for item in unresolved {
                    // Decode (downsampled) and run Vision off the main actor so the app doesn't freeze.
                    let decoded = await Task.detached {
                        autoreleasepool { PhotoStorageManager.shared.thumbnail(relativePath: item.relativePath, maxPixel: 512) }
                    }.value
                    guard let img = decoded else { continue }
                    if hasOwnKey, let c = try? await LLMService.shared.classifyPhoto(
                        image: img, sensitivity: LLMService.shared.labelingSensitivity
                    ) {
                        results[item.id] = (c.category, [c.label])
                    } else {
                        let c = await Task.detached {
                            autoreleasepool { PhotoAnalyzer.classifySingle(image: img) }
                        }.value
                        results[item.id] = (c.category, c.labels)
                    }
                }
            }

            await MainActor.run {
                // Fetched fresh: photos may have been deleted while the scan ran.
                for photo in (try? modelContext.fetch(FetchDescriptor<DumpPhoto>())) ?? [] {
                    if let r = results[photo.id] {
                        photo.category = r.category
                        photo.labels = r.labels
                    }
                }
                try? modelContext.save()
                isRescanning = false
            }
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(Theme.text3(appState.colorMode, cs))
            TextField("Search labels, category, filename…", text: $appState.poolSearchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundColor(Theme.text(appState.colorMode, cs))
            if !appState.poolSearchQuery.isEmpty {
                Button { appState.poolSearchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.text3(appState.colorMode, cs))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.bg2(appState.colorMode, cs))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 14)
    }

    // MARK: - Selection banner

    private var selectionBanner: some View {
        HStack {
            Text("\(selectedPhotoIDs.count) photos selected")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Theme.text(appState.colorMode, cs))
            Spacer()
            Button("Cancel") { cancelAddMode() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.text2(appState.colorMode, cs))
                .padding(.trailing, 6)
            Button {
                addSelectedPhotosToDump()
            } label: {
                Text("ADD TO DUMP")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(1.4)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.green)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.green.opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 14)
    }

    private func addSelectedPhotosToDump() {
        guard let dumpId = appState.addingToDumpId else { return }
        if let dump = allDumps.first(where: { $0.id == dumpId }) {
            let fresh = selectedPhotoIDs.filter { !dump.photoIDs.contains($0) }
            let adding = fresh.prefix(max(0, 20 - dump.photoIDs.count))
            dump.photoIDs.append(contentsOf: adding)
            try? modelContext.save()
            if adding.count < fresh.count { appState.showStatus("A dump holds up to 20 slides") }
            // Peak zone reached?
            let newCount = dump.photoIDs.count
            if newCount >= 10 && newCount <= 12 {
                HapticManager.shared.playSuccess()
            } else {
                HapticManager.shared.playAdded()
            }
            cancelAddMode()
        }
    }

    private func cancelAddMode() {
        appState.addingToDumpId = nil
        selectedPhotoIDs.removeAll()
    }

    private func exitAddModeIfDumpGone() {
        // Asks the store, not allDumps: a just-created dump may not be in the query yet.
        guard let id = appState.addingToDumpId,
              (try? modelContext.fetchCount(FetchDescriptor<PhotoDump>(predicate: #Predicate { $0.id == id }))) == 0
        else { return }
        cancelAddMode()
    }

    // MARK: - Grid

    // MARK: - Empty state hero

    @ViewBuilder
    private var emptyStateHero: some View {
        let accent = appState.accentColor
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.10))
                    .frame(width: 88, height: 88)
                Image(systemName: "photo.stack")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(accent)
            }

            VStack(spacing: 6) {
                Text("Your pool is empty")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(Theme.text(appState.colorMode, cs))
                Text("Import photos from your library to start\nbuilding dumps and generating captions.")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.text2(appState.colorMode, cs))
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            PhotosPicker(
                selection: $pickerItems,
                selectionBehavior: .ordered,
                matching: .images
            ) {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("IMPORT PHOTOS")
                        .font(.system(size: 11, weight: .heavy))
                        .tracking(1.4)
                }
                .foregroundColor(.black)
                .padding(.horizontal, 22)
                .padding(.vertical, 13)
                .background(accent)
                .clipShape(Capsule())
                .shadow(color: accent.opacity(0.30), radius: 10, x: 0, y: 4)
            }
            .tourAnchor(.addPhotos)
            .id("tourAddPhotos")
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .padding(.horizontal, 28)
    }

    private var grid: some View {
        let columns = ResponsiveGrid.columns(for: appState.poolSize, screenWidth: UIScreen.main.bounds.width)
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(filteredPhotos.enumerated()), id: \.element.id) { index, photo in
                PhotoCardView(
                    photo: photo,
                    context: .pool,
                    isSelected: selectedPhotoIDs.contains(photo.id),
                    isHighlighted: highlightedPhotoId == photo.id,
                    isDuplicate: duplicatePhotoIds.contains(photo.id),
                    slotIndex: 0,
                    totalInDump: 0,
                    size: ResponsiveGrid.photoSize(for: appState.poolSize, screenWidth: UIScreen.main.bounds.width),
                    onTap: {
                        // Add-to-dump mode: toggle multi-select. Otherwise: toggle the
                        // single-photo highlight — PhotoCardView opens the lightbox
                        // itself on a detected double-tap.
                        if appState.addingToDumpId != nil {
                            HapticManager.shared.playTick()
                            if selectedPhotoIDs.contains(photo.id) {
                                selectedPhotoIDs.removeAll { $0 == photo.id }
                            } else {
                                selectedPhotoIDs.append(photo.id)
                            }
                        } else {
                            highlightedPhotoId = (highlightedPhotoId == photo.id) ? nil : photo.id
                        }
                    },
                    onRemoveFromDump: nil,
                    onDelete: {
                        HapticManager.shared.playRemove()
                        deletePoolPhotos([photo], from: allDumps, context: modelContext)
                    },
                    onCrop: {
                        appState.cropPhotoId = photo.id
                    },
                    onDismissDuplicate: {
                        photo.dupeDismissed = true
                        try? modelContext.save()
                    }
                )
                .onDrag {   // drag onto a dump
                    appState.draggingItemId = photo.id
                    return NSItemProvider(object: photo.id as NSString)
                }
                .overlay(
                    Group {
                        // PhotoCardView already renders its own centered
                        // checkmark+tint for isSelected — the add-to-dump
                        // case is handled below by the ordinal badge instead,
                        // so it isn't duplicated here.
                        if usedPhotoIDs.contains(photo.id) && appState.addingToDumpId == nil && !appState.activeFilters.contains(.used) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 24))
                                .foregroundColor(.gray)
                        }
                    }
                )
                // Pick-order badge — add-to-dump multi-select only. Mirrors
                // web's green numbered circle (PhotoCard.tsx selectionIndex).
                .overlay(alignment: .topTrailing) {
                    if appState.addingToDumpId != nil, let idx = selectedPhotoIDs.firstIndex(of: photo.id) {
                        Text("\(idx + 1)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.green))
                            .padding(6)
                    }
                }
                // "pull blur-fade from Magic UI" — Lee's pick from the Motion Library.
                // Each tile fades in from a blur as it scrolls into the lazy grid's
                // render window (mirrors the web card's IntersectionObserver replay).
                .blurFadeIn(delay: Double(index % columns.count) * 0.05)
            }
            let cellSize = ResponsiveGrid.photoSize(for: appState.poolSize, screenWidth: UIScreen.main.bounds.width)
            let cellBg = Theme.bg2(appState.colorMode, cs)
            let accent = appState.accentColor
            PhotosPicker(
                selection: $pickerItems,
                selectionBehavior: .ordered,
                matching: .images
            ) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 40))
                    .foregroundColor(accent)
                    .frame(width: cellSize.width, height: cellSize.height)
                    .background(cellBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .tourAnchor(.addPhotos)
            .id("tourAddPhotos")
        }
        .padding(.horizontal, 14)
    }

    /// Photos imported before metadata extraction existed: read time/GPS/camera from the saved
    /// original once each (ids remembered so photos with no EXIF aren't re-read every launch).
    private func backfillMetadata() {
        let key = "exifBackfillTried"
        var tried = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        var changed = false
        for p in allPhotos where p.takenAt == nil && p.lat == nil && p.camera == nil
            && !tried.contains(p.id) && !VideoStore.isVideoPath(p.localPath) {
            _ = PhotoEXIF.backfill(p)
            tried.insert(p.id)
            changed = true
        }
        if changed {
            try? modelContext.save()
            UserDefaults.standard.set(Array(tried), forKey: key)
        }
    }

    private func showOnce(_ key: String, _ message: String) {
        // Both notices are about credit prices, and testing is free.
        guard !Features.beta, AuthManager.shared.jwt != nil, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        freeScanNotice = message
    }

    private func importPickedPhotos(_ items: [PhotosPickerItem]) async {
        appState.showStatus("Adding photos…", duration: 600)
        let added = await importPickedPhotoItems(items, into: modelContext)
        let failed = items.count - added.count
        appState.showStatus(failed > 0 ? "\(failed) couldn't be added" : "Added \(added.count) photo\(added.count == 1 ? "" : "s")")
        showOnce("free_scan_notice", "Your first \(LabelHealthConst.freeFirstScanPhotos) photos are scanned and labeled free. After that, Scan costs 1 credit per photo, and only when you tap it.")
    }
}

/// Shared import path (pool picker + onboarding): saves original bytes + EXIF into the pool.
/// Returns the new photo ids in pick order.
@MainActor @discardableResult
func importPickedPhotoItems(_ items: [PhotosPickerItem], into context: ModelContext) async -> [String] {
    var modelContext = context
    var added: [String] = []
    // Batches of 50: each batch's Data/decoded buffers are released (autoreleasepool)
    // and saved before the next starts, so a big pick doesn't balloon memory.
    let batchSize = 50
    for start in stride(from: 0, to: items.count, by: batchSize) {
        for item in items[start..<min(start + batchSize, items.count)] {
            // Save the ORIGINAL bytes verbatim — full resolution, original
            // format, and EXIF preserved (no UIImage decode/re-encode).
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let photo: DumpPhoto? = autoreleasepool {
                guard let localPath = PhotoStorageManager.shared.saveImageData(data) else { return nil }
                let p = DumpPhoto(localPath: localPath, filename: (localPath as NSString).lastPathComponent)
                // Extract EXIF from the original bytes we just saved (§B) — order
                // matters, this must happen before any future downscale step strips it.
                PhotoEXIF.populate(p, from: data)
                return p
            }
            if let photo {
                modelContext = Library.shared.userContext(modelContext)   // ends the demo
                modelContext.insert(photo)
                added.append(photo.id)
            }
        }
        try? modelContext.save()
    }
    // Dashboard: photos landed in the pool.
    if !added.isEmpty { Analytics.track(.photoUploaded, metadata: ["count": added.count]) }
    return added
}

/// Blur/opacity/upward-offset entrance, replayed each time the view re-appears —
/// port of the web library's ".bfwrap" blur-fade demo (client/src's blur-fade-on-view).
private struct BlurFadeIn: ViewModifier {
    @State private var appeared = false
    var delay: Double = 0

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .blur(radius: appeared ? 0 : 8)
            .offset(y: appeared ? 0 : 14)
            .onAppear {
                appeared = false
                withAnimation(.easeOut(duration: 0.45).delay(delay)) { appeared = true }
            }
            .onDisappear { appeared = false }
    }
}

private extension View {
    func blurFadeIn(delay: Double = 0) -> some View {
        modifier(BlurFadeIn(delay: delay))
    }
}

