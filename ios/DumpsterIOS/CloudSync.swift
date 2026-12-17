import SwiftUI
import SwiftData
import UIKit

/// Keeps this iPhone and the account (so the website too) showing the same photos and dumps.
///
/// Both ways, every minute or two while the app is open:
///  - down: new photos and dumps from the account arrive here (CloudLibrary.pull)
///  - up: photos and dumps that are only on this iPhone are added to the account
/// Nothing is ever removed from either side. Videos never go up. Asked once, in plain words,
/// and the answer can be changed in Settings.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()
    @Published private(set) var status = ""
    private var loop: Task<Void, Never>?
    private var busy = false
    private init() {}

    private static func key(_ uid: String) -> String { "cloud_sync_choice_" + uid }
    static func choice(_ uid: String) -> Bool? { UserDefaults.standard.object(forKey: key(uid)) as? Bool }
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
        let decided = Self.choice(uid)
        if decided == false { status = "Off"; return }

        // Down first: whatever the website added since last time.
        if decided == true { await CloudLibrary.pull(userId: uid, context: context) }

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

        // Ask once, and only when there is something to send and the first tour is done.
        if decided == nil {
            guard UserDefaults.standard.string(forKey: "dumpster_tour_seen_build_" + uid) != nil,
                  UserDefaults.standard.bool(forKey: "dumpster_onboarding_completed_" + uid) else { return }
            let yes = await Self.ask()
            Self.setChoice(yes, for: uid)
            guard yes else { status = "Off"; return }
        }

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

    // MARK: Permission

    private var askWindow: UIWindow?
    private static func ask() async -> Bool {
        await shared.presentAsk()
    }

    private func presentAsk() async -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return false }
        let host = UIWindow(windowScene: scene)
        host.windowLevel = .alert + 1
        host.rootViewController = UIViewController()
        host.makeKeyAndVisible()
        askWindow = host
        let yes = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(
                title: "Keep your photos in sync?",
                message: "Dumpstr can save your photos and dumps to your account, so the same ones show on the website and any other phone you sign in on. Videos never leave your iPhone. You can turn this off in Settings.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Not now", style: .cancel) { _ in c.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "Turn on", style: .default) { _ in c.resume(returning: true) })
            host.rootViewController?.present(alert, animated: true)
        }
        host.isHidden = true
        askWindow = nil
        return yes
    }
}
