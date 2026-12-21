import SwiftUI
import SwiftData
import UIKit
import Network

/// Keeps this iPhone and the account (so the website too) showing the same photos and dumps.
///
/// Both ways, every 15 seconds while the app is open, and right away when the app opens or a dump is deleted:
///  - down: new photos and dumps from the account arrive here (CloudLibrary.pull)
///  - up: photos and dumps that are only on this iPhone are added to the account
///  - dumps both sides have are merged: photos, order and title, whichever side changed them
///  - a dump deleted on either side is deleted on the other (one changed since on this side is kept)
/// Deleting a whole photo on one side does not delete it on the other. Videos never go up. It is on by default (the website
/// does the same); Settings has the switch. Photos only go up on Wi-Fi.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()
    @Published private(set) var status = ""
    private var loop: Task<Void, Never>?
    private var busy = false
    private init() {}

    private static func key(_ uid: String) -> String { "cloud_sync_choice_" + uid }
/// On unless the person turned it off.
    static func isOn(_ uid: String) -> Bool { (UserDefaults.standard.object(forKey: key(uid)) as? Bool) ?? true }
    static func setChoice(_ on: Bool, for uid: String) { UserDefaults.standard.set(on, forKey: key(uid)) }

    /// Once per launch. The loop looks up the signed-in account and library each round.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.round()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// Sync right now (app opened, something deleted) instead of waiting for the next round.
    func kick() { Task { await round() } }

    private struct IdRow: Decodable { let id: String }
    private struct DumpRow: Decodable { let id: String; let title: String?; let captions: [String]? }
    private struct LinkRow: Decodable { let dump_id: String; let photo_id: String; let order: Int? }
    /// A dump as both sides last agreed on it.
    private struct Agreed: Codable { var photos: [String]; var title: String }

    private static let agreedKey = "cloud_dumps_agreed"   // all three are per account (AccountSlots.personalKeys)
    private static let mergedKey = "cloud_first_merge_done"
    private static let twinsKey = "cloud_twins_to_merge"
    private static var agreed: [String: Agreed] {
        get { UserDefaults.standard.data(forKey: agreedKey).flatMap { try? JSONDecoder().decode([String: Agreed].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: agreedKey) }
    }
    private static let capsKey = "cloud_caps_agreed"   // each dump's captions as both sides last agreed (per account)
    private static var agreedCaps: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: capsKey) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: capsKey) }
    }
    private static let deletedKey = "cloud_dumps_deleted"
    private static var deletedHere: [String] {   // account ids of dumps deleted on this iPhone, not yet sent
        get { UserDefaults.standard.stringArray(forKey: deletedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: deletedKey) }
    }
    /// The person deleted this dump. Recorded, never guessed from what's missing.
    static func dumpDeleted(_ localId: String) { deletedHere.append(SocialStore.cloudDumpId(localId)) }

    private static var twins: [[String]] {   // [account id to drop, account id to keep]
        get { UserDefaults.standard.array(forKey: twinsKey) as? [[String]] ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: twinsKey) }
    }

    private static func cloudId(_ p: DumpPhoto) -> String { SocialStore.cloudDumpId(CloudLibrary.uploadId(p)) }

    private func round() async {
        guard !busy, let uid = AuthManager.shared.userId, let context = ModelContextHolder.shared.context else { return }
        guard Self.isOn(uid) else { status = "Off"; return }
        busy = true
        defer { busy = false }
        Self.dropOwnCopies(context)
        // Down first: whatever the website added since last time.
        await CloudLibrary.pull(userId: uid, context: context)
        do {
            try await sendDeletions(uid)
            let done = try await up(uid, context)
            try await mergeDumps(uid, context, report: done)
        } catch { status = "Will try again" }
    }

    private func jwt(_ uid: String) async throws -> String {
        await AuthManager.shared.refreshIfStale()
        guard AuthManager.shared.userId == uid, let jwt = AuthManager.shared.jwt else { throw CancellationError() }
        return jwt
    }

    private func sendDeletions(_ uid: String) async throws {
        for id in Self.deletedHere {
            _ = try await jwt(uid)
            _ = try await SocialStore.shared.dumpUpload(["action": "delete_dump", "dumpId": id])
            guard AuthManager.shared.userId == uid else { throw CancellationError() }
            Self.deletedHere.removeAll { $0 == id }
            Self.agreed[id] = nil
        }
    }

    /// Build 21 could download a photo or dump this iPhone had just uploaded and show it twice.
    /// The extra's id is exactly the account id of the one it came from, so this can't hit anything else.
    private static func dropOwnCopies(_ context: ModelContext) {
        let photos = (try? context.fetch(FetchDescriptor<DumpPhoto>())) ?? []
        let dumps = (try? context.fetch(FetchDescriptor<PhotoDump>())) ?? []
        var mine: [String: DumpPhoto] = [:]
        for p in photos { for id in [cloudId(p), SocialStore.cloudDumpId(p.id)] where id != p.id { mine[id] = p } }
        var swap: [String: String] = [:]
        for copy in photos { if let own = mine[copy.id], own.id != copy.id, copy.originalPath == nil { swap[copy.id] = own.id } }
        let ownDumps = Dictionary(dumps.filter { SocialStore.cloudDumpId($0.id) != $0.id }.map { (SocialStore.cloudDumpId($0.id), $0) },
                                  uniquingKeysWith: { a, _ in a })
        let copies = dumps.filter { ownDumps[$0.id] != nil }
        guard !swap.isEmpty || !copies.isEmpty else { return }
        for d in dumps where d.photoIDs.contains(where: { swap[$0] != nil }) {
            d.photoIDs = SyncLogic.unique(d.photoIDs.map { swap[$0] ?? $0 })
        }
        for c in copies {
            guard let own = ownDumps[c.id] else { continue }
            own.photoIDs = Array(SyncLogic.unique(own.photoIDs + c.photoIDs).prefix(20))
            let id: String? = c.id
            for cap in (try? context.fetch(FetchDescriptor<DumpCaption>(predicate: #Predicate { $0.dumpId == id }))) ?? [] { cap.dumpId = own.id }
            context.delete(c)
        }
        let extras = photos.filter { swap[$0.id] != nil }
        let paths = extras.map(\.localPath)
        extras.forEach(context.delete)
        if (try? context.save()) != nil { paths.forEach(PhotoStorageManager.shared.deleteImage(relativePath:)) }
    }

    /// Photos and new dumps the account doesn't have yet. False when some are still waiting.
    private func up(_ uid: String, _ context: ModelContext) async throws -> Bool {
        var inCloud = Set(try await CloudLibrary.all(IdRow.self, "photos?select=id&user_id=eq.\(uid)", jwt: jwt(uid)).map(\.id))
        let dumpsInCloud = Set(try await CloudLibrary.all(IdRow.self, "dumps?select=id&user_id=eq.\(uid)", jwt: jwt(uid)).map(\.id))
        let d = UserDefaults.standard
        let firstTime = !d.bool(forKey: Self.mergedKey)
        // Once both sides have met, something the account had and no longer has was removed there on purpose.
        let known = firstTime ? [] : CloudLibrary.known

        struct Item { let id: String; let cloudId: String; let path: String; let category: String; let label: String }
        let photos = try context.fetch(FetchDescriptor<DumpPhoto>()).filter { !VideoStore.isVideoPath($0.localPath) }
        let items = photos.map {
            Item(id: CloudLibrary.uploadId($0), cloudId: Self.cloudId($0),
                 path: $0.localPath, category: $0.category.capitalized, label: $0.labels.first ?? "")
        }.filter { !inCloud.contains($0.cloudId) && !known.contains($0.cloudId) }

        var calls = 0, failed = 0, waiting = false, onWifi = 0   // the server allows 120 calls per 10 minutes
        for (i, item) in items.enumerated() {
            // Big uploads wait for Wi-Fi (not cellular or Personal Hotspot).
            guard !Wifi.shared.expensive else { onWifi = items.count - i; waiting = true; break }
            guard calls < 90, failed < 3 else { waiting = true; break }
            status = "Syncing photos \(i + 1) of \(items.count)"
            // Re-encoded from pixels only, like Save to my account: no location or camera data goes up.
            let jpeg = await Task.detached { LabelService.jpegDataURL(relativePath: item.path, maxDim: 2048, quality: 0.85) }.value
            guard let jpeg else { continue }
            calls += 1
            do {
                _ = try await jwt(uid)
                _ = try await SocialStore.shared.dumpUpload(["action": "photo", "photoId": item.id, "dataUrl": jpeg,
                                                             "category": item.category, "label": item.label])
                inCloud.insert(item.cloudId)
                CloudLibrary.remember([item.cloudId])
            } catch { failed += 1; waiting = true }   // one bad photo must not hold up the rest
        }

        let now = try context.fetch(FetchDescriptor<DumpPhoto>()).filter { !VideoStore.isVideoPath($0.localPath) }
        CloudLibrary.remember(now.map(Self.cloudId).filter(inCloud.contains))
        // An edited photo takes the place of its earlier version everywhere.
        for p in now where p.originalPath != nil {
            let pair = [SocialStore.cloudDumpId(p.id), Self.cloudId(p)]
            if pair.allSatisfy(inCloud.contains) && !Self.twins.contains(pair) { Self.twins.append(pair) }
        }
        for pair in Self.twins where pair.count == 2 {
            if !inCloud.contains(pair[0]) { Self.twins.removeAll { $0 == pair }; continue }
            guard inCloud.contains(pair[1]) else { continue }
            _ = try await jwt(uid)
            _ = try await SocialStore.shared.dumpUpload(["action": "merge_photo", "removeId": pair[0], "keepId": pair[1]])
            inCloud.remove(pair[0])
            // Reverting the edit must be able to send the earlier version up again.
            if now.contains(where: { SocialStore.cloudDumpId($0.id) == pair[0] }) { CloudLibrary.forget([pair[0]]) }
            Self.twins.removeAll { $0 == pair }
            Self.agreed = Self.agreed.mapValues {
                Agreed(photos: SyncLogic.unique($0.photos.map { $0 == pair[0] ? pair[1] : $0 }), title: $0.title)
            }
        }

        let met = Self.agreed
        let cloudOf = Dictionary(try context.fetch(FetchDescriptor<DumpPhoto>()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newDumps = try context.fetch(FetchDescriptor<PhotoDump>()).compactMap { dump -> (id: String, cloudId: String, title: String, photos: [String])? in
            let cid = SocialStore.cloudDumpId(dump.id)
            guard !dumpsInCloud.contains(cid), !known.contains(cid), met[cid] == nil else { return nil }
            let ids = dump.photoIDs.compactMap { cloudOf[$0] }.map(Self.cloudId)
            return ids.isEmpty || ids.count > 20 ? nil : (dump.id, cid, dump.title, ids)
        }
        for dump in newDumps {
            guard dump.photos.allSatisfy(inCloud.contains) else { waiting = true; continue }
            _ = try await jwt(uid)
            _ = try await SocialStore.shared.dumpUpload(["action": "dump", "dumpId": dump.id, "title": dump.title, "photoIds": dump.photos])
            CloudLibrary.remember([dump.cloudId])
        }
        if waiting { status = onWifi > 0 ? "\(onWifi) photos waiting for Wi-Fi" : "Syncing, more soon"; return false }
        d.set(true, forKey: Self.mergedKey)
        return true
    }

    /// Dumps both sides have: same photos, same order, same title, whichever side changed them.
    private func mergeDumps(_ uid: String, _ context: ModelContext, report: Bool) async throws {
        let rows = try await CloudLibrary.all(DumpRow.self, "dumps?select=id,title,captions&user_id=eq.\(uid)", jwt: jwt(uid))
        let titles = Dictionary(rows.map { ($0.id, $0.title ?? "") }, uniquingKeysWith: { a, _ in a })
        var links: [String: [LinkRow]] = [:]
        for start in stride(from: 0, to: rows.count, by: 40) {
            let ids = rows[start..<min(start + 40, rows.count)].map(\.id).joined(separator: ",")
            let part = try await CloudLibrary.rows("dump_photos?select=dump_id,photo_id,order&dump_id=in.(\(ids))&limit=1000", jwt: jwt(uid)) as [LinkRow]
            for l in part { links[l.dump_id, default: []].append(l) }
        }
        let photos = try context.fetch(FetchDescriptor<DumpPhoto>()).filter { !VideoStore.isVideoPath($0.localPath) }
        let byLocal = Dictionary(photos.map { ($0.id, Self.cloudId($0)) }, uniquingKeysWith: { a, _ in a })
        let byCloud = Dictionary(photos.map { (Self.cloudId($0), $0.id) }, uniquingKeysWith: { a, _ in a })
        let videos = Set(((try? context.fetch(FetchDescriptor<VideoItem>())) ?? []).map(\.id))

        for dump in try context.fetch(FetchDescriptor<PhotoDump>()) {
            let cid = SocialStore.cloudDumpId(dump.id)
            guard dump.modelContext != nil else { continue }
            guard let cloudTitle = titles[cid] else {
                // Both sides had it and the account no longer does: it was deleted on the website.
                guard let last = Self.agreed[cid], AuthManager.shared.userId == uid else { continue }
                Self.agreed[cid] = nil
                if dump.title == last.title && dump.photoIDs.compactMap({ byLocal[$0] }) == last.photos {
                    InstagramHandoff.shared.cancelReminder(dumpID: dump.id)
                    context.delete(dump)
                } else {
                    CloudLibrary.forget([cid])   // changed here since: keep it, and send it up again
                }
                continue
            }
            let before = dump.photoIDs, title = dump.title, last = Self.agreed[cid]
            let mine = before.compactMap { byLocal[$0] }
            let theirs = (links[cid] ?? []).sorted { ($0.order ?? 0) < ($1.order ?? 0) }.map(\.photo_id)
            let videoCount = before.filter(videos.contains).count
            let merged = Array(SyncLogic.mergeOrder(base: last?.photos, mine: mine, theirs: theirs).prefix(max(0, 20 - videoCount)))
            let missing = merged.filter { byCloud[$0] == nil }
            guard missing.isEmpty else { CloudLibrary.forget(missing); continue }   // download it, finish next round
            let newTitle = last == nil || title != last?.title ? title : cloudTitle
            if !merged.isEmpty && (merged != theirs || newTitle != cloudTitle) {
                _ = try await jwt(uid)
                // Refused when the website changed it this very moment: next round sees the new version.
                guard (try? await SocialStore.shared.dumpUpload(["action": "set_dump", "dumpId": cid, "title": newTitle,
                                                                 "photoIds": merged, "expected": theirs])) != nil else { continue }
            }
            // Changed or deleted here while the request ran: leave it for next round.
            guard dump.modelContext != nil, !dump.isDeleted, dump.photoIDs == before, dump.title == title else { continue }
            let local = SyncLogic.weave(videosFrom: before.filter { videos.contains($0) || byLocal[$0] != nil },
                                        isVideo: videos.contains, into: merged.compactMap { byCloud[$0] })
            if local != before { dump.photoIDs = local }
            if newTitle != title { dump.title = newTitle }
            Self.agreed[cid] = Agreed(photos: merged, title: newTitle)
        }
        try await mergeCaptions(uid, rows, context)
        try context.save()
        if report { status = "In sync: \(photos.count) photos" }
    }

    /// Each dump's captions, both ways. A caption removed on one side is removed on the other.
    private func mergeCaptions(_ uid: String, _ rows: [DumpRow], _ context: ModelContext) async throws {
        let cloud = Dictionary(rows.map { ($0.id, $0.captions ?? []) }, uniquingKeysWith: { a, _ in a })
        for dump in try context.fetch(FetchDescriptor<PhotoDump>()) where dump.modelContext != nil {
            let cid = SocialStore.cloudDumpId(dump.id), localId: String? = dump.id
            guard let theirs = cloud[cid] else { continue }
            let own = (try? context.fetch(FetchDescriptor<DumpCaption>(
                predicate: #Predicate { $0.dumpId == localId && !$0.deleted && !$0.banned && !$0.archived },
                sortBy: [SortDescriptor(\.createdAt)]))) ?? []
            let mine = SyncLogic.unique(own.map(\.text))
            let merged = SyncLogic.mergeCaptions(last: Self.agreedCaps[cid], mine: mine, theirs: theirs)
            if merged != theirs {
                _ = try await jwt(uid)
                guard (try? await SocialStore.shared.dumpUpload(["action": "set_captions", "dumpId": cid, "captions": merged])) != nil else { continue }
            }
            if merged != mine {
                for c in own where !merged.contains(c.text) { c.deleted = true }
                for text in merged where !mine.contains(text) { context.insert(DumpCaption(text: text, dumpId: dump.id)) }
            }
            Self.agreedCaps[cid] = merged
        }
    }

    // MARK: Two copies of one picture

    /// Keeps the best copy of each group here and in the account. Dumps switch to the kept copy.
    static func mergeTwins(_ groups: [[String]], size: [String: Int], context: ModelContext) -> Int {
        let photos = Dictionary(((try? context.fetch(FetchDescriptor<DumpPhoto>())) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let dumps = (try? context.fetch(FetchDescriptor<PhotoDump>())) ?? []
        var swap: [String: String] = [:], paths: [String] = []
        for group in groups {
            let copies = group.compactMap { photos[$0] }
            guard copies.count > 1, let best = copies.max(by: { (size[$0.id] ?? 0) < (size[$1.id] ?? 0) }) else { continue }
            for extra in copies where extra.id != best.id {
                swap[extra.id] = best.id
                best.starred = best.starred || extra.starred
                twins.append([cloudId(extra), cloudId(best)])
                CloudLibrary.remember([cloudId(extra)])   // so it isn't downloaded again
                paths += [extra.localPath, extra.originalPath].compactMap { $0 }
                context.delete(extra)
            }
        }
        for d in dumps where d.photoIDs.contains(where: { swap[$0] != nil }) {
            d.photoIDs = SyncLogic.unique(d.photoIDs.map { swap[$0] ?? $0 })
        }
        guard (try? context.save()) != nil else { return 0 }
        paths.forEach(PhotoStorageManager.shared.deleteImage(relativePath:))
        return swap.count
    }
}

/// "2 duplicates · Merge" in the photo pool. Shows only for copies of the very same picture.
struct TwinsChip: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var context
    @Query private var photos: [DumpPhoto]
    @State private var groups: [[String]] = []
    @State private var size: [String: Int] = [:]
    @State private var asking = false
    private var extras: Int { groups.reduce(0) { $0 + $1.count - 1 } }

    var body: some View {
        Group {
            if extras > 0 {
                Button { asking = true } label: {
                    Label("\(extras) duplicate\(extras == 1 ? "" : "s") \u{00B7} Merge", systemImage: "square.on.square")
                        .font(.system(size: 12, weight: .bold)).foregroundColor(.black)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(appState.accentColor).clipShape(Capsule())
                }
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: photos.map { $0.id + $0.localPath }) { await find() }
        .confirmationDialog("Merge \(extras) duplicate photo\(extras == 1 ? "" : "s")?", isPresented: $asking, titleVisibility: .visible) {
            Button("Keep one of each", role: .destructive) {
                let n = CloudSync.mergeTwins(groups, size: size, context: context)
                groups = []
                HapticManager.shared.playSuccess()
                appState.showStatus("Merged \(n) duplicate\(n == 1 ? "" : "s")", duration: 3)
            }
        } message: {
            Text("The best copy stays, here and on the website, and your dumps keep the picture. The extra copies are deleted and can't be brought back.")
        }
    }

    private static var cache: [String: PhotoTwin] = [:]   // by file, so each photo is read once

    private func find() async {
        let items = photos.filter { !$0.dupeDismissed && !VideoStore.isVideoPath($0.localPath) }.map { (id: $0.id, path: $0.localPath, url: $0.imageURL) }
        let new = items.filter { Self.cache[$0.path] == nil }
        let read = await Task.detached(priority: .utility) {
            new.compactMap { item in autoreleasepool { PhotoTwin(url: item.url).map { (item.path, $0) } } }
        }.value
        guard !Task.isCancelled else { return }
        for (path, twin) in read { Self.cache[path] = twin }
        let known = items.compactMap { item in Self.cache[item.path].map { (id: item.id, twin: $0) } }
        size = Dictionary(known.map { ($0.id, $0.twin.pixels) }, uniquingKeysWith: { a, _ in a })
        groups = await Task.detached(priority: .utility) { PhotoTwin.groups(known) }.value
    }
}

/// Is the connection one that costs the person data (cellular, hotspot)?
final class Wifi {
    static let shared = Wifi()
    private(set) var expensive = false
    private let monitor = NWPathMonitor()
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in self?.expensive = path.isExpensive }
        monitor.start(queue: DispatchQueue(label: "dumpstr.wifi"))
    }
}
