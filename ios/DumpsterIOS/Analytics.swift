import Foundation

// MARK: - Analytics
//
// Native twin of the web's client/src/lib/analytics.ts. Fire-and-forget event
// tracking that inserts rows directly into the shared Supabase `activity_log`
// table, so native usage shows up in the GENIUSS admin dashboard
// (/api/admin-stats) alongside web usage. The RLS policy
// `users_insert_own_activity` permits auth.uid() = user_id, so no backend
// endpoint is required.
//
// Same event names as analytics.ts:
//   session_start / photo_uploaded {count} / dump_exported {photo_count}  (dashboard)
//   feature_*   "tried it" signals, so the daily tip skips used features
//   learn_*     what the user keeps, rejects, swaps, copies (counts, categories
//               and lengths only, never caption text); see shared/learning.ts
//
// Rules (mirror analytics.ts):
//   - Never blocks the UI — always fired from a detached background Task.
//   - Silently no-ops when signed out.
//   - The owner IS tracked, as on the web (the dashboard tags that row).
//   - Errors are swallowed — telemetry is best-effort, never user-facing.

enum AnalyticsEvent: String {
    case sessionStart  = "session_start"
    case photoUploaded = "photo_uploaded"
    case dumpExported  = "dump_exported"
    case featureAutoGen = "feature_autogen"
    case featureValet = "feature_valet"
    case featureCaptions = "feature_captions"
    case featureIGScrub = "feature_igscrub"
    case featureRecycle = "feature_recycle"
    case featureFriends = "feature_friends"
    case featureVideo = "feature_video"
    case learnAutoGenKept = "learn_autogen_kept"
    case learnAutoGenRejected = "learn_autogen_rejected"
    case learnRecycle = "learn_recycle"
    case learnCaptionCopy = "learn_caption_copy"
    case learnCaptionFav = "learn_caption_fav"
    case learnCaptionBan = "learn_caption_ban"
}

enum Analytics {

    private static let usedKey = "tip_used_events"   // per account (AccountSlots.personalKeys)

    /// Features tried on this iPhone, for the local daily tip.
    static var usedFeatures: Set<String> { Set(UserDefaults.standard.stringArray(forKey: usedKey) ?? []) }

    /// A caption's shape (length, emoji, hashtag), never its words.
    static func learnCaption(_ event: AnalyticsEvent, _ text: String) {
        track(event, metadata: [
            "len": text.utf16.count,
            "emoji": text.unicodeScalars.contains { (0x2600...0x27BF).contains($0.value) || (0x1F000...0x1FBFF).contains($0.value) },
            "hashtag": text.range(of: "#\\w", options: .regularExpression) != nil,
        ])
    }

    /// Auto Gen kept / rejected: size plus category → count.
    static func learnDump(_ event: AnalyticsEvent, categories: [String]) {
        track(event, metadata: ["n": categories.count, "cats": categories.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }])
    }

    /// Fire an analytics event. Safe to call from any thread or actor.
    static func track(_ event: AnalyticsEvent, metadata: [String: Any]? = nil) {
        if event.rawValue.hasPrefix("feature_") || event == .dumpExported || event == .photoUploaded {
            UserDefaults.standard.set(Array(usedFeatures.union([event.rawValue])), forKey: usedKey)
        }
        Task.detached(priority: .background) {
            // AuthManager is @MainActor — read identity on the main actor.
            let (userID, jwt) = await MainActor.run {
                (AuthManager.shared.userId, AuthManager.shared.jwt)
            }
            guard let userID = userID, let jwt = jwt else { return }   // signed out → no-op

            // Always tag platform so the dashboard can tell native from web.
            var meta: [String: Any] = ["platform": "ios"]
            if let metadata = metadata { meta.merge(metadata) { _, new in new } }
            let row: [String: Any] = ["user_id": userID, "event": event.rawValue, "metadata": meta]

            guard let url = URL(string: "\(SupabaseClient.url)/rest/v1/activity_log"),
                  let body = try? JSONSerialization.data(withJSONObject: row) else { return }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            SupabaseClient.shared.authHeaders(jwt: jwt).forEach { req.setValue($1, forHTTPHeaderField: $0) }
            req.setValue("return=minimal", forHTTPHeaderField: "Prefer")
            req.httpBody = body
            _ = try? await URLSession.shared.data(for: req)
        }
    }
}
