import SwiftUI
import SwiftData

/// Caption library view with style chips, auto-generate, custom entry, and filter tabs.
struct CaptionPoolView: View {

    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var cs

    // Tombstones included so a just-deleted caption can hold its place with an Undo button.
    @Query(sort: \DumpCaption.createdAt, order: .reverse) private var rows: [DumpCaption]

    @State private var selectedStyle: String = "all"
    @State private var customText: String = ""
    @State private var captionTab: CaptionTab = .all
    @State private var undo: Undo?
    @State private var copiedID: String?

    enum CaptionTab: String, CaseIterable, Identifiable {
        case all, favorites, banned, used
        var id: String { rawValue }
    }

    /// The flags a caption had before it was deleted.
    private struct Undo: Equatable { let id: String; let favorited: Bool; let banned: Bool }

    private let styles: [(key: String, label: String)] = [
        ("all",          "All"),
        ("storytelling", "Storytelling"),
        ("emoji",        "Emoji"),
        ("clean",        "Clean"),
        ("numbered",     "Numbered"),
        ("ai",           "AI"),
        ("custom",       "Custom")
    ]

    // Same banks as web CaptionPool.tsx STYLE_BANKS.
    static let templateBanks: [String: [String]] = [
        "storytelling": [
            "the kind of night you tell stories about",
            "we didn't plan this, it just happened",
            "somewhere between the chaos and the calm",
            "a collection of moments I refuse to forget",
            "the unfiltered version of last week",
            "I have receipts but no explanation",
            "real ones know"
        ],
        "emoji": ["📸✨🔥", "🌙💫🖤", "🏎💨✨", "🍸🌃🤍", "👁️🌹🖤"],
        "clean": ["recent.", "documented.", "filed under: good times", "no notes.", "lately."],
        "numbered": ["1. showed up  2. showed out", "1/10 of why this week hit different", "ten out of ten times"]
    ]

    private var allCaptions: [DumpCaption] { rows.filter { !$0.deleted } }

    /// "Used" shows only used captions; every other tab hides them (web CaptionPool).
    private func inTab(_ tab: CaptionTab, archived: Bool, favorited: Bool, banned: Bool) -> Bool {
        switch tab {
        case .used:      return archived
        case .all:       return !archived
        case .favorites: return !archived && favorited
        case .banned:    return !archived && banned
        }
    }

    private var filteredCaptions: [DumpCaption] {
        rows.filter { cap in
            let was = undo?.id == cap.id ? undo : nil
            guard !cap.deleted || was != nil else { return false }
            guard selectedStyle == "all" || cap.style == selectedStyle else { return false }
            return inTab(captionTab, archived: cap.archived,
                         favorited: was?.favorited ?? cap.favorited, banned: was?.banned ?? cap.banned)
        }
    }

    /// AI and Custom have no preset bank.
    private var canAutoGenerate: Bool { selectedStyle != "ai" && selectedStyle != "custom" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            styleChips
            actionRow
            customEntry
            tabRow
            captionList
        }
        .firstTimeHint("captions", "A caption you copy moves to Used, so you don't repeat yourself.")
        .background(Theme.bg(appState.colorMode, cs).ignoresSafeArea())
        .task(id: undo) {
            guard undo != nil else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { undo = nil }
        }
    }

    private var header: some View {
        HStack {
            Text("CAPTION POOL")
                .font(.system(size: 11, weight: .heavy))
                .tracking(2.0)
                .foregroundColor(appState.accentColor)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }

    private var styleChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(styles, id: \.key) { style in
                    let isSel = style.key == selectedStyle
                    Text(style.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isSel ? .black : Theme.text(appState.colorMode, cs))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(isSel ? appState.accentColor : Theme.bg2(appState.colorMode, cs))
                        .clipShape(Capsule())
                        .onTapGesture { selectedStyle = style.key }
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private var actionRow: some View {
        HStack {
            Button(action: autoGenerate) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text("Auto-Generate")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(canAutoGenerate ? .black : Theme.text3(appState.colorMode, cs))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(canAutoGenerate ? appState.accentColor : Theme.bg2(appState.colorMode, cs))
                .clipShape(Capsule())
            }
            .disabled(!canAutoGenerate)
            .accessibilityHint(canAutoGenerate ? "Adds 3 captions" : "Pick a preset style or All")
            Spacer()
        }
        .padding(.horizontal, 12)
    }

    private func autoGenerate() {
        // "All" draws from every bank; 3 new captions, each tagged with its own style (web).
        let existing = Set(allCaptions.map { $0.text.lowercased() })
        let picks = Self.templateBanks
            .filter { selectedStyle == "all" || $0.key == selectedStyle }
            .flatMap { style, texts in texts.map { (style: style, text: $0) } }
            .filter { !existing.contains($0.text.lowercased()) }
            .shuffled()
            .prefix(3)
        guard !picks.isEmpty else { return }
        for pick in picks {
            modelContext.insert(DumpCaption(text: pick.text, style: pick.style, dumpId: appState.activeDumpId))
        }
        captionTab = .all   // so the new captions are on screen
        try? modelContext.save()
        scheduleCloudSync()
    }

    private var customEntry: some View {
        HStack {
            TextField("Add your own caption...", text: $customText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(Theme.text(appState.colorMode, cs))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.bg2(appState.colorMode, cs))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Button {
                let trimmed = customText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let cap = DumpCaption(text: trimmed, style: "custom", dumpId: appState.activeDumpId)
                modelContext.insert(cap)
                try? modelContext.save()
                scheduleCloudSync()
                customText = ""
                // Show it, whatever was selected.
                captionTab = .all
                if selectedStyle != "all" { selectedStyle = "custom" }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(appState.accentColor)
            }
        }
        .padding(.horizontal, 12)
    }

    private var tabRow: some View {
        HStack(spacing: 4) {
            ForEach(CaptionTab.allCases) { tab in
                let isSel = tab == captionTab
                let count = allCaptions.filter {
                    inTab(tab, archived: $0.archived, favorited: $0.favorited, banned: $0.banned)
                }.count
                Text("\(tab.rawValue.capitalized) \(count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isSel ? appState.accentColor : Theme.text2(appState.colorMode, cs))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .overlay(
                        Rectangle()
                            .fill(isSel ? appState.accentColor : Color.clear)
                            .frame(height: 1.5)
                            .offset(y: 10)
                    )
                    .onTapGesture { captionTab = tab }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
    }

    private var captionList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(filteredCaptions) { cap in
                    if cap.deleted { undoCard(cap) } else { captionCard(cap) }
                }
                if filteredCaptions.isEmpty {
                    Text(emptyMessage)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.text3(appState.colorMode, cs))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 40)
        }
    }

    private var emptyMessage: String {
        switch captionTab {
        case .favorites: return "No favorites yet — thumbs-up captions you love."
        case .banned:    return "Nothing banned."
        case .used:      return "Nothing used yet. Captions you copy land here."
        case .all:       return "No captions in this style. Pick another or auto-generate."
        }
    }

    /// Copying uses a caption: it moves to Used, after a beat so the checkmark is seen.
    private func copy(_ cap: DumpCaption) {
        UIPasteboard.general.string = cap.text
        Analytics.learnCaption(.learnCaptionCopy, cap.text)
        copiedID = cap.id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            setUsed(cap, true)
            try? await Task.sleep(nanoseconds: 800_000_000)
            if copiedID == cap.id { copiedID = nil }
        }
    }

    private func setUsed(_ cap: DumpCaption, _ used: Bool) {
        cap.archived = used
        if used { cap.usedAt = Date().timeIntervalSince1970 * 1000 }
        try? modelContext.save()
        scheduleCloudSync()
    }

    private func undoCard(_ cap: DumpCaption) -> some View {
        HStack {
            Text("Caption deleted")
                .font(.system(size: 13))
                .foregroundColor(Theme.text2(appState.colorMode, cs))
            Spacer()
            Button("Undo") {
                guard let was = undo else { return }
                cap.deleted = false
                cap.favorited = was.favorited
                cap.banned = was.banned
                undo = nil
                try? modelContext.save()
                scheduleCloudSync()
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(appState.accentColor)
        }
        .padding(12)
        .background(Theme.bg2(appState.colorMode, cs))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func captionCard(_ cap: DumpCaption) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(cap.text)
                .font(.system(size: 14))
                .foregroundColor(cap.banned ? Theme.removeText : Theme.text(appState.colorMode, cs))
                .strikethrough(cap.banned)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                if cap.banned {
                    Text("NEVER USE")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.removeText)
                        .cornerRadius(3)
                }
                Text(cap.style.uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.0)
                    .foregroundColor(Theme.text3(appState.colorMode, cs))
                Spacer()
                if cap.archived {
                    actionButton("arrow.counterclockwise", tint: appState.accentColor) { setUsed(cap, false) }
                        .accessibilityLabel("Restore to active list")
                }
                actionButton(copiedID == cap.id ? "checkmark" : "doc.on.doc",
                             tint: copiedID == cap.id ? .green : nil) { copy(cap) }
                    .accessibilityLabel(cap.archived ? "Copy" : "Copy and mark used")
                actionButton(cap.favorited ? "hand.thumbsup.fill" : "hand.thumbsup",
                             tint: cap.favorited ? appState.accentColor : nil) {
                    cap.favorited.toggle()
                    if cap.favorited { cap.banned = false; Analytics.learnCaption(.learnCaptionFav, cap.text) }
                    try? modelContext.save()
                    scheduleCloudSync()
                }
                actionButton(cap.banned ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                             tint: cap.banned ? Theme.removeText : nil) {
                    cap.banned.toggle()
                    if cap.banned { cap.favorited = false; Analytics.learnCaption(.learnCaptionBan, cap.text) }
                    try? modelContext.save()
                    scheduleCloudSync()
                }
                actionButton("trash") {
                    // Tombstone rather than hard-delete: AIProfileSync merges captions by
                    // id across devices, and a hard-deleted row would just reappear on the
                    // next sign-in sync pulling the still-live cloud copy.
                    // Also mark banned — deleting a caption you didn't like IS a
                    // "never write like this again" signal, not just hide-from-view
                    // (feedback: delete and never-use should do the same thing).
                    undo = Undo(id: cap.id, favorited: cap.favorited, banned: cap.banned)
                    cap.deleted = true
                    cap.banned = true
                    cap.favorited = false
                    try? modelContext.save()
                    scheduleCloudSync()
                }
            }
        }
        .padding(12)
        .background(cap.banned ? Theme.removeText.opacity(0.08) : Theme.bg2(appState.colorMode, cs))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func actionButton(_ symbol: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundColor(tint ?? Theme.text2(appState.colorMode, cs))
                .frame(width: 26, height: 26)
        }
    }

    /// Push caption_pool to Supabase so favorite/ban/delete survive across devices.
    /// No-ops without a signed-in session.
    private func scheduleCloudSync() {
        guard let userId = AuthManager.shared.userId, let jwt = AuthManager.shared.jwt else { return }
        AIProfileSync.shared.scheduleSave(userId: userId, jwt: jwt)
    }
}
