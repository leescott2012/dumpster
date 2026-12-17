import Foundation
import SwiftData
import UIKit

// MARK: - AI Profile Sync (NATIVE_PORT.md §1)
//
// Native port of client/src/lib/aiProfileSync.ts.
// Keeps taste_profile, ai_rules, and caption_pool in sync with Supabase
// so the user's AI knowledge persists across iOS devices (and web).
//
// What syncs:    taste_profile, ai_rules, caption_pool
// What does NOT: workspace state. Photos + dumps: CloudLibrary, at the end of this file.
//
// Merge semantics (must match web exactly):
// - Scalars (taste_profile, ai_rules): cloud wins if non-empty, else keep local.
// - Caption pool: union by id. Tombstone (deleted=true) from either side wins.
// - Second-pass dedup by (style|text) lowercase — resolves legacy random-id duplicates.
//   Conflict priority: tombstone > favorited/banned flag > older createdAt.
//
// UserDefaults keys:
//   "ai_style_profile" = taste_profile
//   "ai_rules"         = ai_rules
//   DumpCaption SwiftData rows with dumpId == nil = caption_pool

// MARK: - Cloud shape

private struct CloudCaption: Codable {
    var id: String
    var text: String
    var style: String
    var favorited: Bool
    var banned: Bool
    var deleted: Bool?
    var createdAt: Double       // Unix ms (matches web)
    var dumpId: String?
    var archived: Bool?
    var usedAt: Double?
    var usedInDumpId: String?
}

private struct CloudAIProfile: Codable {
    var taste_profile: String
    var ai_rules: String
    var caption_pool: [CloudCaption]
    var dump_styles: [DumpStyle]?
    var active_dump_style: String?
    var updated_at: String
}

// MARK: - Sync service

@MainActor
final class AIProfileSync {

    // MARK: - Singleton
    static let shared = AIProfileSync()
    private init() {}

    // MARK: - Debounce state
    private var saveTask: Task<Void, Never>?
    /// Account whose cloud row exists but couldn't be decoded: never write over it.
    private var unreadableUser: String?

    // MARK: - One-shot sync on sign-in

    /// Mirror of syncAIProfileOnSignIn(userId) in aiProfileSync.ts.
    ///
    /// Pass a ModelContext that can query / insert / delete DumpCaption rows.
    /// If context is nil (e.g., called before SwiftData is ready) the sync is skipped.
    func syncOnSignIn(userId: String, jwt: String, context: ModelContext? = nil) async {
        let ctx = context ?? ModelContextHolder.shared.context
        guard let ctx else {
            print("[AIProfileSync] no model context — skipping sync")
            return
        }

        let cloud: CloudAIProfile
        do {
            cloud = try await loadCloud(userId: userId, jwt: jwt)
            unreadableUser = nil
        } catch SupabaseClient.SupabaseError.noRow {
            // New user — bootstrap from local
            try? await saveCloud(userId: userId, jwt: jwt, context: ctx)
            return
        } catch {
            // Transient or decode error — leave cloud alone, don't overwrite
            if error is DecodingError { unreadableUser = userId }
            print("[AIProfileSync] cloud load failed — skipping sync:", error.localizedDescription)
            CrashReporter.shared.capture(error, tags: ["action": "ai_profile_sync_sign_in"])
            return
        }

        mergeIntoLocal(cloud: cloud, context: ctx)
        // Push merged state back so cloud reflects the union
        Task {
            try? await saveCloud(userId: userId, jwt: jwt, context: ctx)
        }
    }

    // MARK: - Debounced save

    /// Call after any mutation to taste_profile, ai_rules, or caption pool.
    /// 2s debounce matching the web implementation.
    func scheduleSave(userId: String, jwt: String, context: ModelContext? = nil) {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            let ctx = context ?? ModelContextHolder.shared.context
            guard let ctx else { return }
            try? await saveCloud(userId: userId, jwt: jwt, context: ctx)
        }
    }

    /// A save still waiting must not run after the account changed.
    func cancelPendingSave() { saveTask?.cancel() }

    // MARK: - Load from Supabase

    private func loadCloud(userId: String, jwt: String) async throws -> CloudAIProfile {
        let query = "user_id=eq.\(userId)&select=taste_profile,ai_rules,caption_pool,dump_styles,active_dump_style,updated_at"
        let data = try await SupabaseClient.shared.get(table: "user_ai_profile", query: query, jwt: jwt)
        return try JSONDecoder().decode(CloudAIProfile.self, from: data)
    }

    // MARK: - Save to Supabase

    func saveCloud(userId: String, jwt: String, context: ModelContext) async throws {
        guard userId != unreadableUser else { return }
        let taste = UserDefaults.standard.string(forKey: "ai_style_profile") ?? ""
        let rules = UserDefaults.standard.string(forKey: "ai_rules") ?? ""
        let rawCaptions = fetchRawCaptions(context: context)   // includes tombstones

        let cloudCaptions = rawCaptions.map { c -> [String: Any] in
            var d: [String: Any] = [
                "id": c.id,
                "text": c.text,
                "style": c.style,
                "favorited": c.favorited,
                "banned": c.banned,
                "deleted": c.deleted,
                "createdAt": c.createdAt.timeIntervalSince1970 * 1000,
            ]
            if let dumpId = c.dumpId { d["dumpId"] = dumpId }
            d["archived"] = c.archived
            if let at = c.usedAt { d["usedAt"] = at }
            if let used = c.usedInDumpId { d["usedInDumpId"] = used }
            return d
        }

        let body: [String: Any] = [
            "user_id": userId,
            "taste_profile": taste,
            "ai_rules": rules,
            "caption_pool": cloudCaptions,
            "dump_styles": DumpStyle.load().map { s in
                ["id": s.id, "name": s.name, "profile": s.profile, "rules": s.rules, "updatedAt": s.updatedAt]
            },
            "active_dump_style": DumpStyle.activeId(),
            "updated_at": ISO8601DateFormatter().string(from: Date()),
        ]

        try await SupabaseClient.shared.upsert(table: "user_ai_profile", body: body, jwt: jwt)
    }

    // MARK: - Merge cloud → local

    /// Exact port of mergeIntoLocal() in aiProfileSync.ts.
    private func mergeIntoLocal(cloud: CloudAIProfile, context: ModelContext) {

        // — Scalars ——————————————————————————————————————————————————————
        let localTaste = UserDefaults.standard.string(forKey: "ai_style_profile") ?? ""
        if !cloud.taste_profile.isEmpty && localTaste.isEmpty {
            UserDefaults.standard.set(cloud.taste_profile, forKey: "ai_style_profile")
        } else if !cloud.taste_profile.isEmpty && !localTaste.isEmpty && cloud.taste_profile != localTaste {
            let localLines = Set(localTaste.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
            let newLines = cloud.taste_profile
                .components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !localLines.contains($0.trimmingCharacters(in: .whitespaces)) }
            if !newLines.isEmpty {
                UserDefaults.standard.set(localTaste + "\n" + newLines.joined(separator: "\n"),
                                          forKey: "ai_style_profile")
            }
        }

        let localRules = UserDefaults.standard.string(forKey: "ai_rules") ?? ""
        if !cloud.ai_rules.isEmpty && localRules.isEmpty {
            UserDefaults.standard.set(cloud.ai_rules, forKey: "ai_rules")
        }
        // If both have rules, prefer local (user typed those explicitly, don't override).

        // — Dump styles: union by id, newer updatedAt wins; cloud active id only if local empty —
        let localStyles = DumpStyle.load()
        let mergedStyles = DumpStyle.merge(local: localStyles, cloud: cloud.dump_styles ?? [])
        if mergedStyles != localStyles { DumpStyle.save(mergedStyles) }
        if let a = cloud.active_dump_style, !a.isEmpty, DumpStyle.activeId().isEmpty {
            UserDefaults.standard.set(a, forKey: DumpStyle.activeKey)
        }

        // — Caption pool ——————————————————————————————————————————————————
        let localRaw = fetchRawCaptions(context: context)
        var localById: [String: DumpCaption] = [:]
        for c in localRaw { localById[c.id] = c }

        var cloudById: [String: CloudCaption] = [:]
        for c in cloud.caption_pool { cloudById[c.id] = c }

        // Union by id with tombstone-aware merge
        var merged: [(DumpCaption?, CloudCaption?)] = []
        for (id, cloudCap) in cloudById {
            merged.append((localById[id], cloudCap))
        }
        for (id, localCap) in localById {
            if cloudById[id] == nil {
                merged.append((localCap, nil))
            }
        }

        // Apply merge rules
        for (local, cloud) in merged {
            let cloudDeleted = cloud?.deleted ?? false
            let localDeleted = local?.deleted ?? false
            let tombstone = cloudDeleted || localDeleted

            if let local {
                // Update existing local row
                if tombstone {
                    local.deleted = true
                    local.favorited = false
                    local.banned = true // delete implies never-use, see removeCaption
                } else if let cloud {
                    // Cloud's flag state wins for favorited/banned
                    local.favorited = cloud.favorited
                    local.banned = cloud.banned
                    // Rows pushed by older builds have no "archived": keep what this phone knows.
                    if let archived = cloud.archived {
                        local.archived = archived
                        local.usedAt = cloud.usedAt
                        local.usedInDumpId = cloud.usedInDumpId
                    }
                }
            } else if let cloud, local == nil {
                // New caption from cloud — insert into SwiftData
                let cap = DumpCaption(
                    id: cloud.id,
                    text: cloud.text,
                    style: cloud.style,
                    dumpId: cloud.dumpId,
                    favorited: tombstone ? false : cloud.favorited,
                    banned: tombstone ? true : cloud.banned,
                    deleted: tombstone
                )
                cap.createdAt = Date(timeIntervalSince1970: cloud.createdAt / 1000)
                cap.archived = cloud.archived ?? false
                cap.usedAt = cloud.usedAt
                cap.usedInDumpId = cloud.usedInDumpId
                context.insert(cap)
            }
        }

        // — Second-pass dedup by (style|text) ————————————————————————————
        // Handles legacy rows where the same seed caption ended up with different
        // random IDs across devices. Without this, every new device adds seed duplicates.
        //
        // Conflict priority (highest wins):
        //   1. Tombstoned rows — keep the deletion
        //   2. Rows with favorited or banned flag — preserve user state
        //   3. Older createdAt — the original, not the duplicate

        func rank(_ c: DumpCaption) -> Int {
            if c.deleted { return 3 }
            if c.favorited || c.banned { return 2 }
            return 1
        }

        let allAfterMerge = fetchRawCaptions(context: context)
        var seen: [String: DumpCaption] = [:]

        let sorted = allAfterMerge.sorted {
            let ra = rank($0), rb = rank($1)
            if ra != rb { return ra > rb }
            return $0.createdAt < $1.createdAt
        }

        for cap in sorted {
            let key = cap.style + "|" + cap.text.trimmingCharacters(in: .whitespaces).lowercased()
            if let existing = seen[key] {
                // Duplicate — delete the lower-priority one (the current `cap`, since sorted higher-first)
                // Actually: `seen` already has the winner, so we delete the current one
                context.delete(cap)
                _ = existing // silence warning
            } else {
                seen[key] = cap
            }
        }

        try? context.save()
    }

    // MARK: - SwiftData helpers

    /// All pool-level captions including tombstones. Mirror of loadCaptionsRaw() on web.
    func fetchRawCaptions(context: ModelContext) -> [DumpCaption] {
        let descriptor = FetchDescriptor<DumpCaption>(
            predicate: #Predicate { $0.dumpId == nil }
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Visible pool captions — tombstones excluded. Mirror of loadCaptions() on web.
    func fetchVisibleCaptions(context: ModelContext) -> [DumpCaption] {
        let descriptor = FetchDescriptor<DumpCaption>(
            predicate: #Predicate { $0.dumpId == nil && $0.deleted == false },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Tombstone-delete a caption. Mirror of removeCaption(id) on web — also
    /// bans it (delete implies never-use, see CaptionPoolView's trash button).
    func removeCaption(id: String, context: ModelContext) {
        let descriptor = FetchDescriptor<DumpCaption>(
            predicate: #Predicate { $0.id == id }
        )
        guard let cap = (try? context.fetch(descriptor))?.first else { return }
        cap.deleted = true
        cap.favorited = false
        cap.banned = true
        try? context.save()
    }

    // MARK: - Seed captions (first launch)

    /// Seed the pool with default captions on first install.
    /// Uses DumpCaption.seedId() so IDs are deterministic across all devices.
    func seedIfNeeded(context: ModelContext) {
        let existing = fetchRawCaptions(context: context)
        guard existing.isEmpty else { return }

        // IMPORTANT: these texts must be byte-for-byte identical to seedCaptions() in
        // web/client/src/lib/captionPool.ts so deterministic IDs match across platforms.
        let seeds: [(style: String, text: String)] = [
            ("storytelling", "the kind of night you tell stories about"),
            ("storytelling", "we didn't plan this, it just happened"),
            ("storytelling", "somewhere between the chaos and the calm"),
            ("storytelling", "a collection of moments I refuse to forget"),
            ("emoji",        "📸✨🔥"),
            ("emoji",        "🌙💫🖤"),
            ("emoji",        "🏎💨✨"),
            ("clean",        "recent."),
            ("clean",        "documented."),
            ("clean",        "filed under: good times"),
            ("numbered",     "1. showed up  2. showed out"),
            ("numbered",     "1/10 of why this week hit different"),
        ]

        let now = Date()
        for (i, s) in seeds.enumerated() {
            let cap = DumpCaption(
                id: DumpCaption.seedId(style: s.style, text: s.text),
                text: s.text,
                style: s.style
            )
            cap.createdAt = Date(timeIntervalSinceNow: -Double(seeds.count - i))
            _ = now
            context.insert(cap)
        }
        try? context.save()
    }
}

// MARK: - ModelContextHolder
//
// Holds a shared ModelContext so AIProfileSync can reach SwiftData
// without requiring callers to always pass a context.
// Set once from DumpsterApp after the modelContainer is ready.

@MainActor
final class ModelContextHolder {
    static let shared = ModelContextHolder()
    var context: ModelContext?
    private init() {}
}

// MARK: - Account library
//
// Each account on this iPhone has its own photos, dumps, captions and taste settings.
// Signing out leaves the last library on screen; a different account switches to its own.

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    private static let homeKey = "library_home"       // account that owns default.store
    private static let activeKey = "library_active"   // account whose library is showing

    @Published private(set) var container: ModelContainer
    @Published private(set) var active: String?
    private var home: String?
    private var opened: [String: ModelContainer] = [:]   // kept alive: views may still hold their models
    private(set) var didRecoverStore = false
    /// Sample content for people who never signed in. In memory only; kept after leaving
    /// because views may still hold its models.
    private var demo: ModelContainer?
    var isDemo: Bool { container === demo }

    private init() {
        let d = UserDefaults.standard
        // Installs from before this change: the last downloaded or signed-in account owns what is there.
        let home = d.string(forKey: Self.homeKey) ?? d.string(forKey: "cloud_pulled_owner")
            ?? AuthManager.shared.userId
        let active = d.string(forKey: Self.activeKey) ?? home
        let name = AccountSlots.storeName(active, home: home)
        let made = Self.open(name)
        self.home = home
        self.active = active
        container = made.container
        didRecoverStore = made.recovered
        opened[name] = made.container
        d.set(home, forKey: Self.homeKey)
        d.set(active, forKey: Self.activeKey)
        ModelContextHolder.shared.context = made.container.mainContext
        if let signedIn = AuthManager.shared.userId {
            activate(signedIn)
        } else {
            DemoContent.removeFiles()
        }
    }

    private static func hasNoMedia(_ c: ModelContainer) -> Bool {
        (try? c.mainContext.fetchCount(FetchDescriptor<DumpPhoto>())) == 0
            && (try? c.mainContext.fetchCount(FetchDescriptor<VideoItem>())) == 0
    }

    private func startDemo() {
        guard let sample = try? ModelContainer(for: container.schema,
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true)) else { return }
        demo = sample
        container = sample
        ModelContextHolder.shared.context = sample.mainContext
        DemoContent.seed(into: sample.mainContext)
    }

    /// Back to this iPhone's own library. Samples are thrown away; captions the visitor wrote are kept.
    private func leaveDemo() {
        guard isDemo, let real = opened[AccountSlots.storeName(active, home: home)] else { return }
        let typed = (try? container.mainContext.fetch(FetchDescriptor<DumpCaption>())) ?? []
        AIProfileSync.shared.seedIfNeeded(context: real.mainContext)
        let have = Set(((try? real.mainContext.fetch(FetchDescriptor<DumpCaption>())) ?? []).map(\.id))
        for c in typed where c.dumpId == nil && !have.contains(c.id) {
            let copy = DumpCaption(id: c.id, text: c.text, style: c.style)
            copy.favorited = c.favorited
            copy.banned = c.banned
            copy.deleted = c.deleted
            copy.createdAt = c.createdAt
            real.mainContext.insert(copy)
        }
        try? real.mainContext.save()
        container = real
        ModelContextHolder.shared.context = real.mainContext
        LabelHealthManager.shared.reload()
        DemoContent.removeFiles()
    }

    /// Where something the visitor adds themselves belongs: never the sample library.
    func userContext(_ context: ModelContext) -> ModelContext {
        guard context.container === demo else { return context }
        leaveDemo()
        return container.mainContext
    }

    /// Call before anything reads or syncs data for `user`.
    func activate(_ user: String) {
        leaveDemo()
        let d = UserDefaults.standard
        guard let old = active else {   // first account on this phone keeps what is already there
            home = user
            active = user
            d.set(user, forKey: Self.homeKey)
            d.set(user, forKey: Self.activeKey)
            return
        }
        guard user != old else { return }
        AIProfileSync.shared.cancelPendingSave()
        try? container.mainContext.save()
        AccountSlots.swapSettings(from: old, to: user, in: d)
        let name = AccountSlots.storeName(user, home: home)
        let next = opened[name] ?? Self.open(name).container
        opened[name] = next
        container = next
        active = user
        d.set(user, forKey: Self.activeKey)
        ModelContextHolder.shared.context = next.mainContext
        AIProfileSync.shared.seedIfNeeded(context: next.mainContext)
        LabelHealthManager.shared.reload()
    }

    /// The account was deleted: drop its settings along with its data.
    func forgetSettings() {
        AccountSlots.personalKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        LabelHealthManager.shared.reload()
    }

    private static func open(_ name: String) -> (container: ModelContainer, recovered: Bool) {
        let schema = Schema([
            DumpPhoto.self, PhotoDump.self, DumpCaption.self,
            AITasteExample.self, SavedScrub.self, DumpChatMessage.self, VideoItem.self
        ] as [any PersistentModel.Type])
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = ModelConfiguration(schema: schema, url: dir.appendingPathComponent(name))
        do {
            return (try ModelContainer(for: schema, configurations: config), false)
        } catch {
            CrashReporter.shared.capture(error, tags: ["action": "model_container_init"])
        }
        // Recovery: move the unreadable store aside (kept as .bak, not deleted) and start fresh.
        // Last resort: in-memory so the app still launches instead of crashing.
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let src = dir.appendingPathComponent(name + suffix)
            if FileManager.default.fileExists(atPath: src.path) {
                try? FileManager.default.moveItem(at: src, to: dir.appendingPathComponent("\(name)\(suffix).bak-\(stamp)"))
            }
        }
        if let fresh = try? ModelContainer(for: schema, configurations: config) { return (fresh, true) }
        guard let memory = try? ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) else {
            // In-memory creation only fails if the schema itself is invalid (a build-time bug).
            preconditionFailure("SwiftData schema is invalid")
        }
        return (memory, true)
    }
}

// MARK: - Cloud library

/// Brings the account's website photos and dumps onto this iPhone, and adds one dump to the
/// account when the user asks. Uploads only ever add, so the website copy can't be damaged.
/// Videos are never in the cloud: none come down and none go up.
@MainActor
enum CloudLibrary {
    private static let idsKey = "cloud_pulled_ids"   // photo + dump ids already on this iPhone
    /// Account ids this iPhone has had, downloaded or uploaded.
    static var known: Set<String> { Set(UserDefaults.standard.stringArray(forKey: idsKey) ?? []) }
    static func remember(_ ids: [String]) { UserDefaults.standard.set(Array(known.union(ids)), forKey: idsKey) }
    static func forget(_ ids: [String]) { UserDefaults.standard.set(Array(known.subtracting(ids)), forKey: idsKey) }
    private static var running = false   // one pull or upload at a time: both rewrite idsKey

    private struct PhotoRow: Decodable { let id: String; let url: String; let category: String?; let label: String? }
    private struct DumpRow: Decodable { let id: String; let title: String? }
    private struct LinkRow: Decodable { let dump_id: String; let photo_id: String; let order: Int? }

    /// The id a photo is uploaded under. A cropped photo gets its own, so sharing it can
    /// never show the uncropped copy that was uploaded earlier.
    static func uploadId(_ p: DumpPhoto) -> String {
        p.originalPath == nil ? p.id : SocialStore.cloudDumpId(p.id + "|" + p.localPath)
    }

    /// Adds one dump (title, photos, order) to the account. Safe to repeat: the server keeps
    /// what is already there. True when the account already had this dump, left unchanged.
    static func upload(_ dump: PhotoDump, userId: String, progress: (Int, Int) -> Void) async throws -> Bool {
        guard let context = dump.modelContext else { throw SocialError(message: "This dump is gone.") }
        let byId = Dictionary(try context.fetch(FetchDescriptor<DumpPhoto>()).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        // Videos are VideoItems, never DumpPhotos, so they drop out here. Everything is read
        // before the first await: the library can be swapped while an upload runs.
        let items = dump.photoIDs.compactMap { byId[$0] }
            .filter { !VideoStore.isVideoPath($0.localPath) }
            .map { (id: uploadId($0), path: $0.localPath, category: $0.category.capitalized, label: $0.labels.first ?? "") }
        let dumpId = dump.id, title = dump.title
        guard !items.isEmpty else { throw SocialError(message: "No photos to upload. Videos stay on this iPhone.") }
        guard items.count <= 20 else { throw SocialError(message: "A dump can upload up to 20 photos.") }

        while running { try await Task.sleep(for: .milliseconds(300)) }
        running = true
        defer { running = false }

        func send(_ body: [String: Any], cloudId: String) async throws -> [String: Any] {
            await AuthManager.shared.refreshIfStale()
            guard AuthManager.shared.userId == userId else { throw SocialError(message: "Sign in required.") }
            let reply = try await SocialStore.shared.dumpUpload(body)
            // Marked as already here, so the next pull doesn't download a second copy.
            if AuthManager.shared.userId == userId {
                let ids = Set(UserDefaults.standard.stringArray(forKey: idsKey) ?? []).union([cloudId])
                UserDefaults.standard.set(Array(ids), forKey: idsKey)
            }
            return reply
        }

        for (i, item) in items.enumerated() {
            progress(i + 1, items.count)
            // Re-encoded from pixels only: no location, camera or other metadata leaves the phone.
            let jpeg = await Task.detached {
                LabelService.jpegDataURL(relativePath: item.path, maxDim: 2048, quality: 0.85)
            }.value
            guard let jpeg else { throw SocialError(message: "Photo \(i + 1) couldn't be read.") }
            _ = try await send(["action": "photo", "photoId": item.id, "dataUrl": jpeg,
                                "category": item.category, "label": item.label],
                               cloudId: SocialStore.cloudDumpId(item.id))
        }
        let reply = try await send(["action": "dump", "dumpId": dumpId, "title": title, "photoIds": items.map(\.id)],
                                   cloudId: SocialStore.cloudDumpId(dumpId))
        return reply["alreadySaved"] as? Bool ?? false
    }

    static func pull(userId: String, context: ModelContext) async {
        // Wait for an earlier pull (account switched mid-download) instead of dropping this one.
        while running {
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
        }
        running = true
        defer { running = false }
        await AuthManager.shared.refreshIfStale()
        guard AuthManager.shared.userId == userId, let jwt = AuthManager.shared.jwt else { return }
        do {
            let photos = try await all(PhotoRow.self, "photos?select=id,url,category,label&user_id=eq.\(userId)", jwt: jwt)
            let dumps = try await all(DumpRow.self, "dumps?select=id,title&user_id=eq.\(userId)", jwt: jwt)
            // An id the user deleted stays in `pulled`, so it does not come back.
            var pulled = Set(UserDefaults.standard.stringArray(forKey: idsKey) ?? [])
            // Under their account ids too: a photo uploaded from here must not come back as a second copy.
            var local = Set(try context.fetch(FetchDescriptor<DumpPhoto>())
                .flatMap { [$0.id, SocialStore.cloudDumpId($0.id), SocialStore.cloudDumpId(uploadId($0))] })
            let localDumps = Set(try context.fetch(FetchDescriptor<PhotoDump>()).map { SocialStore.cloudDumpId($0.id) })

            // ponytail: one at a time; parallel downloads if big libraries feel slow
            for row in photos where !pulled.contains(row.id) && !local.contains(row.id) {
                guard let url = URL(string: row.url), url.scheme == "https",
                      !VideoStore.isVideoPath(url.path),
                      let (data, resp) = try? await URLSession.shared.data(from: url),
                      (resp as? HTTPURLResponse)?.statusCode == 200,
                      UIImage(data: data) != nil else { continue }
                guard AuthManager.shared.userId == userId else { return }   // signed out meanwhile
                guard let path = PhotoStorageManager.shared.saveImageData(data) else { continue }
                let category = (row.category ?? "").isEmpty ? "LIFESTYLE" : row.category!
                context.insert(DumpPhoto(id: row.id, localPath: path, filename: url.lastPathComponent,
                                         category: category.uppercased(),
                                         labels: [row.label].compactMap { $0 }.filter { !$0.isEmpty }))
                try context.save()
                local.insert(row.id)
                pulled.insert(row.id)
                UserDefaults.standard.set(Array(pulled), forKey: idsKey)
            }

            let wanted = dumps.filter { !pulled.contains($0.id) && !localDumps.contains($0.id) }
            guard !wanted.isEmpty else { return }
            let list = wanted.map { "\"\($0.id)\"" }.joined(separator: ",")
                .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let links: [LinkRow] = try await rows("dump_photos?select=dump_id,photo_id,order&dump_id=in.(\(list))", jwt: jwt)
            guard AuthManager.shared.userId == userId else { return }
            let existing = try context.fetch(FetchDescriptor<PhotoDump>())
            // A website dump can reuse a photo uploaded from here, which has a different id locally.
            let uploaded = Dictionary(try context.fetch(FetchDescriptor<DumpPhoto>())
                .flatMap { [(SocialStore.cloudDumpId(uploadId($0)), $0.id), (SocialStore.cloudDumpId($0.id), $0.id)] },
                uniquingKeysWith: { a, _ in a })
            var num = existing.map(\.num).max() ?? 0
            for row in wanted where !existing.contains(where: { $0.id == row.id }) {
                let ids = links.filter { $0.dump_id == row.id }
                    .sorted { ($0.order ?? 0) < ($1.order ?? 0) }
                    .map(\.photo_id)
                // A photo still missing means a failed download: try the whole dump next time.
                guard ids.allSatisfy({ local.contains($0) || pulled.contains($0) }) else { continue }
                num += 1
                context.insert(PhotoDump(id: row.id, num: num, title: row.title ?? "Untitled Dump",
                                         photoIDs: ids.compactMap { uploaded[$0] }))
                pulled.insert(row.id)
            }
            try context.save()
            UserDefaults.standard.set(Array(pulled), forKey: idsKey)
        } catch {
            CrashReporter.shared.capture(error, tags: ["action": "cloud_library_pull"])
        }
    }

    /// Every row: the server hands out at most 1000 at a time.
    static func all<T: Decodable>(_ type: T.Type, _ path: String, jwt: String) async throws -> [T] {
        var out: [T] = []
        while true {
            let page: [T] = try await rows(path + "&order=id&limit=1000&offset=\(out.count)", jwt: jwt)
            out += page
            if page.count < 1000 { return out }
        }
    }

    static func rows<T: Decodable>(_ path: String, jwt: String) async throws -> [T] {
        guard let url = URL(string: "\(SupabaseClient.url)/rest/v1/\(path)") else { return [] }
        var req = URLRequest(url: url)
        SupabaseClient.shared.authHeaders(jwt: jwt).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw SupabaseClient.SupabaseError.httpError(status, "library") }
        return try JSONDecoder().decode([T].self, from: data)
    }
}
