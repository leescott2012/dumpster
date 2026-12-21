import Foundation

// Pure notification/messaging rules. Mirrors web shared/notifications.ts (copy must match).
// Check: swiftc -parse-as-library ios/DumpsterIOS/SocialLogic.swift ios/scripts/social.check.swift -o /tmp/sc && /tmp/sc

enum SocialLogic {
    static let dmMaxLen = 2000

    /// YYYY-MM-DD in the user's LOCAL calendar (server dedupes the daily reminder on it).
    static func localDay(_ d: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func dmTitle(_ name: String, _ count: Int) -> String {
        count <= 1 ? "New message from \(name)" : "\(count) new messages from \(name)"
    }

    /// Next count for a rolling row: keep counting while unread, restart at 1 once it was read.
    static func nextRollingCount(readAt: String?, count: Int?, exists: Bool) -> Int {
        if !exists || readAt != nil { return 1 }
        return max(1, count ?? 1) + 1
    }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        // "2026-01-02T03:04:05.123456+00:00" variants: drop the fraction and retry.
        let trimmed = s.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
        return f.date(from: trimmed)
    }

    /// Newest-first items under Today / Yesterday / date headings (local time of `now`).
    static func groupByDay<T>(_ items: [T], now: Date, calendar: Calendar = .current,
                              date: (T) -> Date) -> [(label: String, items: [T])] {
        var out: [(label: String, items: [T])] = []
        let today = calendar.startOfDay(for: now)
        for it in items {
            let d = date(it)
            let diff = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: today).day ?? 0
            let label: String
            if diff <= 0 { label = "Today" }
            else if diff == 1 { label = "Yesterday" }
            else {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US")
                f.calendar = calendar
                f.timeZone = calendar.timeZone
                f.dateFormat = calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "MMM d" : "MMM d, yyyy"
                label = f.string(from: d)
            }
            if let last = out.last, last.label == label { out[out.count - 1].items.append(it) }
            else { out.append((label, [it])) }
        }
        return out
    }

    enum NavTarget: Equatable { case connections, dm(String), taste, credits, tip(String) }

    /// Notification links -> in-app targets (same link strings the server writes).
    static func parseLink(_ link: String?) -> NavTarget? {
        guard let link else { return nil }
        if link.hasPrefix("/messages/") {
            let id = String(link.dropFirst("/messages/".count))
            if id.count == 36, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return .dm(id) }
            return nil
        }
        if link.hasPrefix("/tip/") { return .tip(String(link.dropFirst("/tip/".count))) }
        switch link {
        case "/connections": return .connections
        case "/taste": return .taste
        case "/credits": return .credits
        default: return nil
        }
    }

    static func timeAgo(_ d: Date, now: Date = Date()) -> String {
        let min = Int(now.timeIntervalSince(d) / 60)
        if min < 1 { return "just now" }
        if min < 60 { return "\(min)m" }
        let hr = min / 60
        return hr < 24 ? "\(hr)h" : "\(hr / 24)d"
    }

    static func badgeText(_ n: Int) -> String { n > 9 ? "9+" : "\(n)" }
}

// MARK: - One library per account

enum AccountSlots {
    /// Settings that belong to a person, not to the phone.
    static let personalKeys = [
        "ai_style_profile", "ai_engagement_playbook", "ai_rules", "dump_styles", "active_dump_style",
        "active_scrub_id", "ig_handle", "dumpster_ig_handle", "ig_handle_pushed_value", "ig_pending_day",
        "ig_pending_unsynced", "custom_labels", "label_health_v1", "cloud_pulled_ids", "cloud_dumps_agreed", "cloud_caps_agreed", "cloud_dumps_deleted", "cloud_first_merge_done", "cloud_twins_to_merge", "exifBackfillTried",
        "llm_caption_style", "dumpster_ai_consent", "tip_used_events",
    ]

    /// The account that was here before libraries were split keeps the original store.
    static func storeName(_ user: String?, home: String?) -> String {
        guard let user, let home, user != home else { return "default.store" }
        return "library-\(user).store"
    }

    /// Puts `old`'s settings away and brings `new`'s out.
    static func swapSettings(from old: String, to new: String, in d: UserDefaults) {
        for key in personalKeys {
            d.set(d.object(forKey: key), forKey: "acct.\(old).\(key)")
            d.set(d.object(forKey: "acct.\(new).\(key)"), forKey: key)
        }
    }
}

// MARK: - Tip how-tos (what a TIP in the bell opens; web TipSheet + lib/tipGuides)

struct TipGuide: Identifiable {
    let id: String          // matches the server's /tip/<id>
    let title: String
    let body: String
    let steps: [String]     // worded for the iPhone screens
    var canTry = false

    /// What Analytics records once you've done it.
    var event: String { id == "export" ? "dump_exported" : "feature_" + id }

    static let all: [TipGuide] = [
        TipGuide(id: "autogen", title: "Auto Gen builds a dump for you", body: "One tap turns your pool into a ready-to-post carousel.",
                 steps: ["Add photos to your pool.", "Tap Auto-Generate under your dumps.", "Pick how many photos or leave it on Auto, then generate. Not feeling it? Close without creating it and the credits come back."], canTry: true),
        TipGuide(id: "valet", title: "Ask Valet to rearrange a dump", body: "Tap \u{22EF} on a dump, pick Valet, and tell it what you want.",
                 steps: ["Tap the \u{22EF} button on a dump.", "Choose Valet.", "Type what you want: “move the car shot first”, “swap the 3rd photo”, “make it moodier”."]),
        TipGuide(id: "captions", title: "Get captions written for you", body: "Open any dump's \u{22EF} menu and generate captions in your style.",
                 steps: ["Tap the \u{22EF} button on a dump.", "Choose Generate Captions.", "Pick a tone and generate. Thumbs-up the ones you love in the Captions tab and the AI learns your voice."], canTry: true),
        TipGuide(id: "igscrub", title: "Borrow a style with Instagram Scrub", body: "Scrub any public account and save its style as a Dump Style.",
                 steps: ["Open the menu, then AI Tools.", "Tap Scrub Instagram and enter your account.", "Save its style as a Dump Style. It never adds photos to your pool."], canTry: true),
        TipGuide(id: "recycle", title: "Recycle swaps a photo", body: "Select a photo, tap \u{22EF}, then Recycle for a fresh one from your pool.",
                 steps: ["Tap a photo in a dump.", "Tap its \u{22EF} button.", "Choose Recycle. It swaps in a fresh photo from your pool, same spot."]),
        TipGuide(id: "export", title: "Export a dump as slides", body: "Download your dump ready to post, in order.",
                 steps: ["Tap the \u{22EF} button on a dump.", "Choose Export / Share.", "Save the slides in order, ready to post."]),
        TipGuide(id: "video", title: "Add videos to your Video Pool", body: "Videos stay on your device only, never uploaded.",
                 steps: ["Open the Videos tab in your pool.", "Add videos from your phone. They stay on your device and never upload.", "Tap one to trim it, then save or share the copy."]),
        TipGuide(id: "friends", title: "Add friends and peek at their dumps", body: "Open Friends to connect, comment and message.",
                 steps: ["Tap the Friends button at the top.", "Search a username and send a request.", "Once they accept you can see their public dumps, comment and message."], canTry: true),
    ]

    /// By link, or by title for tips sent before they carried a link.
    static func forNotification(type: String, title: String, link: String?) -> TipGuide? {
        if case .tip(let id) = SocialLogic.parseLink(link) { return all.first { $0.id == id } }
        guard type == "tip", link == nil else { return nil }
        return all.first { "TIP: " + $0.title == title }
    }
}

// MARK: - Daily tips (wording matches web shared/notifications.ts TIPS)

enum DailyTips {
    static let all: [(event: String, title: String, body: String)] = [
        ("feature_autogen", "Auto Gen builds a dump for you", "One tap turns your pool into a ready-to-post carousel."),
        ("feature_valet", "Ask Valet to rearrange a dump", "Tap \u{22EF} on a dump, pick Valet, and tell it what you want."),
        ("feature_captions", "Get captions written for you", "Open any dump's \u{22EF} menu and generate captions in your style."),
        ("feature_igscrub", "Borrow a style with Instagram Scrub", "Scrub any public account and save its style as a Dump Style."),
        ("feature_recycle", "Recycle swaps a photo", "Select a photo, tap \u{22EF}, then Recycle for a fresh one from your pool."),
        ("dump_exported", "Send a dump to Instagram", "Open a dump's menu to hand it off, in order, ready to post."),
        ("feature_video", "Add videos to your Video Pool", "Videos stay on your device only, never uploaded."),
        ("feature_friends", "Add friends and peek at their dumps", "Open Friends to connect, comment and message."),
    ]

    /// Moves on one tip each day among the features not tried yet. Once all are tried it
    /// rotates through everything again, so it never runs out.
    static func today(_ date: Date = Date(), calendar: Calendar = .current,
                      used: Set<String> = []) -> (event: String, title: String, body: String) {
        let unused = all.filter { !used.contains($0.event) }
        let tips = unused.isEmpty ? all : unused
        return tips[(calendar.ordinality(of: .day, in: .era, for: date) ?? 0) % tips.count]
    }
}
