import SwiftUI
import SwiftData
import UIKit
import Network

/// Keeps this iPhone and the account (so the website too) showing the same photos and dumps.
///
/// Both ways, every minute or two while the app is open:
///  - down: new photos and dumps from the account arrive here (CloudLibrary.pull)
///  - up: photos and dumps that are only on this iPhone are added to the account
/// Nothing is ever removed from either side. Videos never go up. It is on by default (the website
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
                try? await Task.sleep(for: .seconds(75))
            }
        }
    }

    private struct IdRow: Decodable { let id: String }

    private func round() async {
        guard !busy, let uid = AuthManager.shared.userId, let context = ModelContextHolder.shared.context else { return }
        busy = true
        defer { busy = false }
        await AuthManager.shared.refreshIfStale()
        guard let jwt = AuthManager.shared.jwt, AuthManager.shared.userId == uid else { return }
        guard Self.isOn(uid) else { status = "Off"; return }

        // Down first: whatever the website added since last time.
        await CloudLibrary.pull(userId: uid, context: context)

        guard let cloudPhotos: [IdRow] = try? await CloudLibrary.rows("photos?select=id&user_id=eq.\(uid)", jwt: jwt),
              let cloudDumps: [IdRow] = try? await CloudLibrary.rows("dumps?select=id&user_id=eq.\(uid)", jwt: jwt) else { return }
        var inCloud = Set(cloudPhotos.map(\.id))
        let dumpsInCloud = Set(cloudDumps.map(\.id))

        let allPhotos = ((try? context.fetch(FetchDescriptor<DumpPhoto>())) ?? [])
            .filter { !VideoStore.isVideoPath($0.localPath) }
        struct Item { let id: String; let cloudId: String; let path: String; let category: String; let label: String }
        let byLocalId = Dictionary(allPhotos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items = allPhotos.map {
            Item(id: CloudLibrary.uploadId($0), cloudId: SocialStore.cloudDumpId(CloudLibrary.uploadId($0)),
                 path: $0.localPath, category: $0.category.capitalized, label: $0.labels.first ?? "")
        }
        struct DumpItem { let id: String; let title: String; let photoIds: [String] }
        let dumps = ((try? context.fetch(FetchDescriptor<PhotoDump>())) ?? [])
            .filter { !dumpsInCloud.contains(SocialStore.cloudDumpId($0.id)) }
            .map { d in
                DumpItem(id: d.id, title: d.title,
                         photoIds: d.photoIDs.compactMap { byLocalId[$0].map { CloudLibrary.uploadId($0) } })
            }
            .filter { !$0.photoIds.isEmpty && $0.photoIds.count <= 20 }
        let todo = items.filter { !inCloud.contains($0.cloudId) }
        guard !todo.isEmpty || !dumps.isEmpty else { status = "In sync"; return }

        // Big uploads wait for Wi-Fi (not cellular or Personal Hotspot).
        guard !Wifi.shared.expensive else { status = "Waiting for Wi-Fi"; return }

        var calls = 0   // the server allows 120 calls per 10 minutes: stop early, finish next round
        for (i, item) in todo.enumerated() {
            guard calls < 100, !Task.isCancelled, AuthManager.shared.userId == uid else { break }
            status = "Syncing photos \(i + 1) of \(todo.count)"
            // Re-encoded from pixels only, like Save to my account: no location or camera data goes up.
            let jpeg = await Task.detached { LabelService.jpegDataURL(relativePath: item.path, maxDim: 2048, quality: 0.85) }.value
            guard let jpeg else { continue }
            do {
                _ = try await SocialStore.shared.dumpUpload(["action": "photo", "photoId": item.id, "dataUrl": jpeg,
                                                             "category": item.category, "label": item.label])
                inCloud.insert(item.cloudId)
                calls += 1
            } catch {
                status = "Will try again"
                return
            }
        }
        for d in dumps where calls < 100 {
            // A dump goes up only when every one of its photos is in the account.
            guard d.photoIds.allSatisfy({ inCloud.contains(SocialStore.cloudDumpId($0)) }) else { continue }
            do {
                _ = try await SocialStore.shared.dumpUpload(["action": "dump", "dumpId": d.id, "title": d.title, "photoIds": d.photoIds])
                calls += 1
            } catch {
                status = "Will try again"
                return
            }
        }
        status = calls >= 100 ? "Syncing, more soon" : "In sync"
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
