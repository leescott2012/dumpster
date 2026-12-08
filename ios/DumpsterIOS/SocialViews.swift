import SwiftUI
import SwiftData

// MARK: - Feature switches

/// TestFlight: everything is on. Before the App Store build, set `beta` to false.
enum Features {
    static let social = true   // Report and Block cover App Review 1.2
    static let beta = true     // no credit, Pro or monthly limits (server: x-dumpstr-beta)
}

extension URLRequest {
    /// Testers aren't charged for AI; see server/creditGate.ts.
    mutating func markBeta() {
        if Features.beta { setValue("ios", forHTTPHeaderField: "x-dumpstr-beta") }
    }
}

/// Sends a report about a person or comment to the same inbox as bug reports.
@MainActor
func reportContent(_ what: String) {
    SupabaseBugMirror.mirror(message: "REPORT: " + what, email: AuthManager.shared.userEmail,
                             jwt: AuthManager.shared.jwt, screenshot: nil)
}

// MARK: - Bell (header) + notifications panel. Mirrors web NotificationBell.

struct NotificationBellButton: View {
    @ObservedObject private var social = SocialStore.shared
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) private var cs
    @State private var showPanel = false
    @State private var tryTip: String?
    @State private var showCaptions = false

    var body: some View {
        Button { showPanel = true } label: {
            Image(systemName: "bell")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.text(appState.colorMode, cs))
                .frame(width: 32, height: 32)
                .background(Theme.bg2(appState.colorMode, cs))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if social.unreadCount > 0 {
                        Text(SocialLogic.badgeText(social.unreadCount))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color(red: 0.94, green: 0.27, blue: 0.27))
                            .clipShape(Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
        }
        .accessibilityLabel(social.unreadCount > 0 ? "Notifications, \(social.unreadCount) unread" : "Notifications")
        .sheet(isPresented: $showPanel, onDismiss: runTryIt) {
            NotificationsPanel(isPresented: $showPanel, tryTip: $tryTip)
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showCaptions) { TipCaptionSheet().environmentObject(appState) }
    }

    /// A tip's "Try it", run once the panel is gone so the next screen can open.
    private func runTryIt() {
        switch tryTip {
        case "autogen": appState.showAISuggest = true
        case "captions": showCaptions = true
        case "igscrub":
            appState.fileCabinetInitialTab = 0   // AI Tools
            appState.showFileCabinet = true
        case "friends": social.openFriends = true
        default: break
        }
        tryTip = nil
    }
}

/// The caption writer, opened from a tip on the dump you're working on.
private struct TipCaptionSheet: View {
    @EnvironmentObject var appState: AppState
    @Query(sort: \PhotoDump.num) private var dumps: [PhotoDump]
    @Query private var photos: [DumpPhoto]
    @Query private var taste: [AITasteExample]

    var body: some View {
        let open = dumps.filter { !$0.archived }
        let dump = open.first { $0.id == appState.activeDumpId } ?? open.first
        CaptionSheetView(initialDumpID: dump?.id ?? "", allPhotos: photos, tasteExamples: taste)
    }
}

/// The how-to a TIP opens (web TipSheet).
private struct TipSheetView: View {
    let guide: TipGuide
    let onTry: () -> Void
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("TIP").font(.system(size: 10, weight: .bold)).tracking(1.6).foregroundColor(appState.accentColor)
                Text(guide.title).font(.system(size: 18, weight: .bold)).foregroundColor(.white)
                Text(guide.body).font(.system(size: 13)).foregroundColor(.white.opacity(0.6))
                ForEach(Array(guide.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(i + 1)").font(.system(size: 12, weight: .heavy)).foregroundColor(.black)
                            .frame(width: 22, height: 22).background(appState.accentColor).clipShape(Circle())
                        Text(step).font(.system(size: 14)).foregroundColor(.white.opacity(0.9))
                    }
                }
                HStack(spacing: 8) {
                    button("Got it", fill: Color(white: 0.12), text: .white.opacity(0.8)) { dismiss() }
                    if guide.canTry { button("Try it", fill: appState.accentColor, text: .black, action: onTry) }
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Color(white: 0.055).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func button(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .bold)).foregroundColor(text)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(fill).clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct NotificationsPanel: View {
    @Binding var isPresented: Bool
    @Binding var tryTip: String?
    @State private var tip: TipGuide?
    @ObservedObject private var social = SocialStore.shared
    @EnvironmentObject var appState: AppState

    var body: some View {
        let groups = SocialLogic.groupByDay(social.notifications, now: Date()) { $0.createdAt }
        VStack(spacing: 0) {
            HStack {
                Text("Notifications").font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                Spacer()
                if social.unreadCount > 0 {
                    Button("Mark all read") { Task { await social.markAllRead() } }
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(appState.accentColor)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            Divider().background(Color.white.opacity(0.1))
            if social.notifications.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundColor(.white.opacity(0.3))
                    Text("Nothing yet").font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                }.frame(maxWidth: .infinity).padding(.top, 40)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.label) { g in
                            Text(g.label.uppercased())
                                .font(.system(size: 10, weight: .bold)).tracking(0.8)
                                .foregroundColor(.white.opacity(0.4))
                                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
                            ForEach(g.items) { n in row(n) }
                        }
                    }
                }
            }
        }
        .background(Color(white: 0.055).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await social.refresh() }
        .sheet(item: $tip) { guide in
            TipSheetView(guide: guide) {
                tryTip = guide.id
                tip = nil
                isPresented = false
            }
            .environmentObject(appState)
        }
    }

    private func row(_ n: AppNotification) -> some View {
        Button {
            // A tip opens over the panel; everything else closes it first.
            if let guide = TipGuide.forNotification(type: n.type, title: n.title, link: n.link) { tip = guide }
            else { isPresented = false }
            Task { await social.open(n) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: n.symbol)
                    .font(.system(size: 12))
                    .foregroundColor(n.isRead ? .white.opacity(0.5) : appState.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color(white: 0.1)).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(n.title)
                        .font(.system(size: 12.5, weight: n.isRead ? .medium : .bold))
                        .foregroundColor(.white.opacity(0.92)).multilineTextAlignment(.leading)
                    if let b = n.body, !b.isEmpty {
                        Text(b).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.5)).lineLimit(1)
                    }
                    Text(SocialLogic.timeAgo(n.createdAt)).font(.system(size: 10)).foregroundColor(.white.opacity(0.4)).padding(.top, 1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(n.isRead ? Color.clear : appState.accentColor.opacity(0.06))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Friends screen (requests, add friend, Messages list). Mirrors web ConnectionsPanel messages section.

struct FriendsView: View {
    @Binding var isPresented: Bool
    @ObservedObject private var social = SocialStore.shared
    @EnvironmentObject var appState: AppState
    @State private var thread: SocialProfile?
    @State private var profileOf: SocialProfile?
    @State private var query = ""
    @State private var results: [SocialProfile] = []
    @State private var fuzzy = false
    @State private var searched = ""          // the query `results` belong to
    @State private var sentTo: Set<String> = []
    @State private var addError: String?

    private var term: String {
        String(query.trimmingCharacters(in: .whitespaces).drop { $0 == "@" })
    }

    private func search() async {
        let q = term
        addError = nil
        guard !q.isEmpty else { results = []; searched = ""; return }
        try? await Task.sleep(nanoseconds: 200_000_000)   // wait for typing to pause
        if Task.isCancelled { return }
        do {
            let found = try await social.searchUsers(q)
            if Task.isCancelled { return }
            results = found.results; fuzzy = found.fuzzy; searched = q
        } catch {
            if !Task.isCancelled { results = []; searched = ""; addError = error.localizedDescription }
        }
    }

    private var searchSection: some View {
        Section {
            TextField("Search by username", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .foregroundColor(.white)
            if !searched.isEmpty && searched == term {
                if results.isEmpty {
                    Text("No one found for @\(searched). Check the spelling — try fewer letters.")
                        .font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                } else if fuzzy {
                    Text("No exact match for @\(searched) — did you mean:")
                        .font(.system(size: 11)).foregroundColor(.white.opacity(0.5))
                }
            }
            ForEach(results) { p in
                let already = sentTo.contains(p.id) || social.friends.contains { $0.other.id == p.id }
                HStack(spacing: 10) {
                    AvatarView(icon: p.avatarIcon, colorHex: p.avatarColor, initial: p.initial, size: 32)
                    Text(p.handle).foregroundColor(.white)
                    Spacer()
                    Button(already ? "Sent" : "Add") { add(p) }
                        .disabled(already)
                        .foregroundColor(already ? .white.opacity(0.4) : appState.accentColor)
                        .buttonStyle(.borderless)
                }
            }
            if let addError { Text(addError).font(.system(size: 11.5)).foregroundColor(.red.opacity(0.9)) }
        }
    }

    private func add(_ p: SocialProfile) {
        guard let name = p.username else { return }
        sentTo.insert(p.id)
        Task {
            do { try await social.addFriend(username: name); addError = nil }
            catch { sentTo.remove(p.id); addError = error.localizedDescription }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                searchSection
                let incoming = social.friends.filter { $0.status == "pending" && $0.incoming }
                if !incoming.isEmpty {
                    Section("Requests") {
                        ForEach(incoming) { r in
                            HStack(spacing: 10) {
                                AvatarView(icon: r.other.avatarIcon, colorHex: r.other.avatarColor, initial: r.other.initial, size: 32)
                                Text(r.other.handle).foregroundColor(.white)
                                Spacer()
                                Button("Accept") { Task { await social.respond(r, accept: true) } }
                                    .foregroundColor(appState.accentColor).buttonStyle(.borderless)
                                Button("Decline") { Task { await social.respond(r, accept: false) } }
                                    .foregroundColor(.white.opacity(0.5)).buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Section("Messages") {
                    if social.conversations.isEmpty {
                        Text("No messages yet. Tap a friend below to say hi.")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                    }
                    ForEach(social.conversations) { c in
                        Button { thread = c.other } label: {
                            HStack(spacing: 10) {
                                AvatarView(icon: c.other.avatarIcon, colorHex: c.other.avatarColor, initial: c.other.initial, size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.other.handle).font(.system(size: 14, weight: c.unread > 0 ? .bold : .medium)).foregroundColor(.white)
                                    Text((c.mine ? "You: " : "") + c.lastBody)
                                        .font(.system(size: 12)).foregroundColor(.white.opacity(0.5)).lineLimit(1)
                                }
                                Spacer()
                                if c.unread > 0 {
                                    Text("\(c.unread)").font(.system(size: 11, weight: .bold)).foregroundColor(.black)
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(appState.accentColor).clipShape(Capsule())
                                }
                            }
                        }
                    }
                }
                Section("Friends") {
                    let accepted = social.friends.filter { $0.status == "accepted" }
                    if accepted.isEmpty {
                        Text("No friends yet — search above to find people.").font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                    }
                    ForEach(accepted) { f in
                        HStack(spacing: 12) {
                            Button { thread = f.other } label: {
                                HStack(spacing: 10) {
                                    AvatarView(icon: f.other.avatarIcon, colorHex: f.other.avatarColor, initial: f.other.initial, size: 32)
                                    Text(f.other.handle).foregroundColor(.white)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            Button("View profile") { profileOf = f.other }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(appState.accentColor).buttonStyle(.borderless)
                            Button { thread = f.other } label: {
                                Image(systemName: "bubble.left").foregroundColor(appState.accentColor)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Message \(f.other.handle)")
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(white: 0.055).ignoresSafeArea())
            .firstTimeHint("friends", "Search a username to add a friend. They see only the dumps you make Public.")
            .navigationTitle("Friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { isPresented = false }.foregroundColor(appState.accentColor) } }
            .navigationDestination(item: $thread) { p in DMThreadView(other: p).environmentObject(appState) }
            .sheet(item: $profileOf) { p in FriendProfileSheet(person: p).environmentObject(appState) }
            .task(id: query) { await search() }
        }
        .preferredColorScheme(.dark)
        .task {
            Analytics.track(.featureFriends)
            await social.loadFriends()
            await social.refresh()
            if let id = social.openThreadWith {
                social.openThreadWith = nil
                thread = social.conversations.first { $0.id == id }?.other
                    ?? social.friends.first { $0.other.id == id }?.other
                    ?? SocialProfile(id: id, username: nil)
            }
        }
        .task(id: "poll") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                await social.loadFriends()
            }
        }
    }
}


// MARK: - Thread. Mirrors web DMSheet: 2000-char cap, send, block/unblock, polls ~15s.

struct DMThreadView: View {
    let other: SocialProfile
    @EnvironmentObject var appState: AppState
    @ObservedObject private var auth = AuthManager.shared
    @ObservedObject private var social = SocialStore.shared
    @State private var reported = false
    @State private var thread = SocialStore.Thread(messages: [], blockingAvailable: false, blockedByMe: false, blockedByThem: false)
    @State private var draft = ""
    @State private var sending = false
    @State private var error: String?
    @State private var confirmBlock = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if thread.messages.isEmpty {
                            Text("Say hi to \(other.handle)").font(.system(size: 12)).foregroundColor(.white.opacity(0.35)).padding(.top, 40)
                        }
                        ForEach(thread.messages) { m in
                            let mine = m.senderId == auth.userId
                            HStack {
                                if mine { Spacer(minLength: 50) }
                                Text(m.body)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(mine ? Color(white: 0.055) : .white.opacity(0.92))
                                    .padding(.horizontal, 13).padding(.vertical, 9)
                                    .background(mine ? appState.accentColor : Color(white: 0.1))
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                if !mine { Spacer(minLength: 50) }
                            }.id(m.id)
                        }
                    }.padding(16)
                }
                .onChange(of: thread.messages.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            if let error { Text(error).font(.system(size: 11.5)).foregroundColor(.red.opacity(0.9)).padding(.horizontal, 16) }
            if thread.blockedByMe || thread.blockedByThem {
                Text(thread.blockedByMe ? "You blocked this person." : "You can't message this person.")
                    .font(.system(size: 11.5)).foregroundColor(.white.opacity(0.5)).padding(.horizontal, 16).padding(.top, 6)
            }
            HStack(spacing: 8) {
                TextField("Message", text: $draft)
                    .foregroundColor(.white).padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Color(white: 0.08)).clipShape(Capsule())
                    .disabled(thread.blockedByMe || thread.blockedByThem)
                    .onChange(of: draft) { _, v in if v.count > SocialLogic.dmMaxLen { draft = String(v.prefix(SocialLogic.dmMaxLen)) } }
                    .onSubmit { send() }
                Button { send() } label: {
                    Image(systemName: "paperplane.fill").foregroundColor(canSend ? Color(white: 0.055) : .white.opacity(0.3))
                        .frame(width: 40, height: 40)
                        .background(canSend ? appState.accentColor : Color(white: 0.1)).clipShape(Circle())
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(Color(white: 0.055).ignoresSafeArea())
        .navigationTitle(other.handle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Report") {
                    reportContent("messages from \(other.handle) (user \(other.id))")
                    reported = true
                }.foregroundColor(.white.opacity(0.6))
            }
            if thread.blockingAvailable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(thread.blockedByMe ? "Unblock" : "Block") {
                        if thread.blockedByMe { toggleBlock(false) } else { confirmBlock = true }
                    }.foregroundColor(thread.blockedByMe ? appState.accentColor : .white.opacity(0.6))
                }
            }
        }
        .alert("Report sent", isPresented: $reported) { Button("OK", role: .cancel) {} } message: {
            Text("Thanks. We'll look at it. You can also block this person.")
        }
        .alert("Block \(other.handle)?", isPresented: $confirmBlock) {
            Button("Block", role: .destructive) { toggleBlock(true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Neither of you can message the other until you unblock.") }
        .task { await load() }
        .task(id: "poll") {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                await load()
            }
        }
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending && !thread.blockedByMe && !thread.blockedByThem
    }

    private func load() async {
        if let t = try? await social.thread(with: other.id) { thread = t }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        sending = true; error = nil; draft = ""
        Task {
            do { try await social.send(to: other.id, text: text); await load() }
            catch { draft = text; self.error = error.localizedDescription }   // keep what they typed
            sending = false
        }
    }

    private func toggleBlock(_ block: Bool) {
        Task {
            do { try await social.setBlocked(block, with: other.id); thread.blockedByMe = block }
            catch { self.error = "Blocking isn't available yet." }
        }
    }
}


// MARK: - Public / Private row for the dump options sheet. Mirrors web DumpActionSheet's toggle row:
// optimistic flip, reverted if the server refuses. Self-contained so DumpMenuSheet only needs one line.

/// Friends see the account's copy. A dump made here is uploaded first (photos only, after a
/// confirmation); "Save to my account" does the same upload and leaves it private.
struct DumpPublicToggleRow: View {
    let dump: PhotoDump

    @ObservedObject private var auth = AuthManager.shared
    @State private var checked = false
    @State private var inAccount = false
    @State private var busy = false
    @State private var confirm = false
    @State private var progress: String?
    @State private var note: String?
    @State private var error: String?

    private var isPublic: Bool { inAccount && dump.isPublic }
    private var signedIn: Bool { auth.userId != nil }

    private var status: String {
        error ?? progress ?? note ?? (!inAccount ? "Stays on this device" : isPublic ? "Visible to your connections" : "Only you can see this")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: isPublic ? "globe" : "lock")
                    .font(.system(size: 16))
                    .foregroundColor(isPublic ? .green : .white)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isPublic ? "Public" : "Private").font(.system(size: 16)).foregroundColor(.white)
                    Text(status)
                        .font(.system(size: 12)).foregroundColor(error == nil ? .white.opacity(0.5) : .red)
                }
                Spacer()
                if busy { ProgressView().tint(.white) }
                if Features.social && signedIn && checked {
                    Toggle("Public", isOn: Binding(get: { isPublic }, set: { on in
                        if on { confirm = true } else { set(false) }
                    }))
                    .labelsHidden()
                    .disabled(busy)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)

            if signedIn && checked && !inAccount {
                Button { save(thenPublic: false) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "icloud.and.arrow.up").font(.system(size: 16)).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Save to my account").font(.system(size: 16))
                            Text("Uploads its photos. Videos stay on this iPhone.")
                                .font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                        }
                        Spacer()
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 24).padding(.vertical, 12)
                }
                .disabled(busy)
            }
        }
        .interactiveDismissDisabled(busy)   // keeps progress and errors on screen
        .task {
            if let current = await SocialStore.shared.cloudVisibility(dumpId: dump.id) {
                dump.isPublic = current
                inAccount = true
            }
            checked = true
        }
        .alert("Make this dump public?", isPresented: $confirm) {
            Button(inAccount ? "Make public" : "Upload and make public") {
                if inAccount { set(true) } else { save(thenPublic: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(inAccount
                 ? "Your connections will see the copy saved in your Dumpstr account. Changes made only on this iPhone are not uploaded, so they won't show."
                 : "Its photos will be uploaded to your Dumpstr account and your connections will be able to see them. Location and camera details are removed. Videos stay on this iPhone. Deleting it here later won't delete the account copy.")
        }
    }

    private func save(thenPublic: Bool) {
        guard let userId = auth.userId else { return }
        busy = true
        error = nil
        note = nil
        progress = "Uploading…"
        Task {
            do {
                let existed = try await CloudLibrary.upload(dump, userId: userId) { n, of in
                    progress = "Uploading photo \(n) of \(of)…"
                }
                inAccount = true
                progress = nil
                if existed {
                    // The account copy may differ from this one, so don't publish it unasked.
                    note = thenPublic ? "Already in your account. Switch again to share that copy." : "Already in your account"
                    busy = false
                } else if thenPublic && dump.modelContext != nil {
                    set(true)
                } else {
                    dump.isPublic = false
                    note = "Saved to your account. Only you can see it."
                    busy = false
                }
            } catch {
                progress = nil
                self.error = error.localizedDescription
                busy = false
            }
        }
    }

    private func set(_ on: Bool) {
        busy = true
        error = nil
        note = nil
        dump.isPublic = on
        Task {
            do { try await SocialStore.shared.setDumpPublic(dumpId: dump.id, isPublic: on) }
            catch { dump.isPublic = !on; self.error = error.localizedDescription }
            busy = false
        }
    }
}

// MARK: - Friend profile. Mirrors web FriendProfileSheet: hero + stats, public dumps, tap one for the
// big photo carousel + "Ideas & comments". No photo numbers anywhere.

struct FriendProfileSheet: View {
    let person: SocialProfile
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var social = SocialStore.shared
    @State private var profile: SocialStore.FriendProfile?
    @State private var error: String?
    @State private var open: SocialStore.FriendDump?
    @State private var comments: [SocialStore.DumpComment] = []
    @State private var commentsError: String?
    @State private var draft = ""
    @State private var sending = false
    @State private var sendError: String?

    private var initial: String { String((person.username ?? "?").prefix(1)).uppercased() }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().background(Color.white.opacity(0.1))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let open { detail(open) } else { list }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            if open != nil { composer }
        }
        .background(Color(white: 0.055).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .task { await loadProfile() }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: 10) {
            if open != nil {
                Button { open = nil } label: { Image(systemName: "chevron.left").foregroundColor(.white.opacity(0.6)) }
                    .accessibilityLabel("Back")
            }
            AvatarView(icon: person.avatarIcon, colorHex: person.avatarColor, initial: initial, size: 32)
            Text(open?.title ?? person.handle)
                .font(.system(size: 15, weight: .bold)).foregroundColor(.white).lineLimit(1)
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                    .frame(width: 30, height: 30).background(Color(white: 0.1)).clipShape(Circle())
            }
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    @ViewBuilder private var list: some View {
        VStack(spacing: 4) {
            AvatarView(icon: person.avatarIcon, colorHex: person.avatarColor, initial: initial, size: 84, fallbackColor: "#C8A96E")
                .overlay(Circle().strokeBorder(appState.accentColor, lineWidth: 2))
                .padding(.bottom, 8)
            Text(person.handle).font(.system(size: 20, weight: .heavy)).foregroundColor(.white)
            if let n = profile?.displayName, !n.isEmpty {
                Text(n).font(.system(size: 13)).foregroundColor(.white.opacity(0.55))
            }
            if let p = profile {
                HStack(spacing: 28) {
                    stat(p.dumps.count, "Dumps")
                    stat(p.dumps.reduce(0) { $0 + $1.photos.count }, "Photos")
                    stat(p.dumps.reduce(0) { $0 + $1.commentCount }, "Comments")
                }.padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity).padding(.bottom, 22)

        if let error {
            Text(error).font(.system(size: 13)).foregroundColor(.white.opacity(0.6))
        } else if let p = profile {
            if p.dumps.isEmpty {
                Text("\(person.handle) hasn't shared any dumps yet.").font(.system(size: 13)).foregroundColor(.white.opacity(0.5))
            }
            ForEach(p.dumps) { d in dumpCard(d) }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.system(size: 18, weight: .heavy)).foregroundColor(.white)
            Text(label.uppercased()).font(.system(size: 10)).tracking(0.8).foregroundColor(.white.opacity(0.45))
        }
    }

    private func dumpCard(_ d: SocialStore.FriendDump) -> some View {
        Button { openDump(d) } label: {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(d.photos.prefix(6)) { p in photo(p.url).frame(width: 168, height: 216).clipShape(RoundedRectangle(cornerRadius: 12)) }
                    }
                }
                .padding(.bottom, 12)
                Text(d.title).font(.system(size: 17, weight: .heavy)).foregroundColor(.white)
                if let sub = d.subtitle { Text(sub).font(.system(size: 13)).foregroundColor(.white.opacity(0.55)).padding(.top, 2) }
                Text("\(d.photos.count) photos · " + (d.commentCount > 0 ? "\(d.commentCount) comment\(d.commentCount == 1 ? "" : "s")" : "Tap to comment"))
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(appState.accentColor).padding(.top, 8)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.08))
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.bottom, 14)
    }

    private func photo(_ url: URL?) -> some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { Color(white: 0.12).overlay(phase.error != nil ? Image(systemName: "photo").foregroundColor(.white.opacity(0.25)) : nil) }
        }
    }

    @ViewBuilder private func detail(_ d: SocialStore.FriendDump) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(d.photos) { p in
                    photo(p.url)
                        .containerRelativeFrame(.horizontal) { w, _ in min(w * 0.82, 420) }
                        .aspectRatio(4.0 / 5.0, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.horizontal, -20).contentMargins(.horizontal, 20, for: .scrollContent)
        .padding(.bottom, 18)

        Text("IDEAS & COMMENTS").font(.system(size: 10, weight: .bold)).tracking(1).foregroundColor(.white.opacity(0.5)).padding(.bottom, 8)
        if let commentsError {
            Text(commentsError).font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
        } else if comments.isEmpty {
            Text("No comments yet — leave the first idea.").font(.system(size: 12)).foregroundColor(.white.opacity(0.4))
        }
        ForEach(comments) { c in
            (Text(c.mine ? "You" : "@" + (c.username ?? "someone")).fontWeight(.bold)
                .foregroundColor(c.mine ? appState.accentColor : .white)
             + Text("  " + c.body).foregroundColor(.white.opacity(0.9)))
                .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10)
                .contextMenu {
                    if !c.mine {
                        Button("Report comment", role: .destructive) {
                            reportContent("comment by @\(c.username ?? "someone"): \(c.body)")
                        }
                    }
                }
        }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending }

    private var composer: some View {
        VStack(spacing: 6) {
            if let sendError { Text(sendError).font(.system(size: 11.5)).foregroundColor(.red.opacity(0.9)) }
            HStack(spacing: 8) {
                TextField("Leave an idea for this dump…", text: $draft)
                    .foregroundColor(.white).padding(.horizontal, 14).padding(.vertical, 11)
                    .background(Color(white: 0.08)).clipShape(RoundedRectangle(cornerRadius: 12))
                    .onChange(of: draft) { _, v in if v.count > 500 { draft = String(v.prefix(500)) } }
                    .onSubmit { send() }
                Button { send() } label: {
                    Image(systemName: "paperplane.fill").foregroundColor(canSend ? Color.black : .white.opacity(0.3))
                        .frame(width: 44, height: 44)
                        .background(canSend ? appState.accentColor : Color(white: 0.1)).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send comment")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Color(white: 0.055))
        .overlay(alignment: .top) { Divider().background(Color.white.opacity(0.1)) }
    }

    // MARK: Actions

    private func loadProfile() async {
        do { profile = try await social.profile(of: person.id); error = nil }
        catch { self.error = "Couldn't load this profile." + ((error as? SocialError).map { " " + $0.message } ?? "") }
    }

    private func openDump(_ d: SocialStore.FriendDump) {
        open = d; comments = []; draft = ""; sendError = nil; commentsError = nil
        Task { await loadComments(d.id) }
    }

    private func loadComments(_ dumpId: String) async {
        do { comments = try await social.comments(on: dumpId); commentsError = nil }
        catch { commentsError = "Couldn't load comments." }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, let d = open else { return }
        sending = true; sendError = nil; draft = ""
        Task {
            do {
                try await social.postComment(on: d.id, body: text)
                await loadComments(d.id)
                if let i = profile?.dumps.firstIndex(where: { $0.id == d.id }) { profile?.dumps[i].commentCount = comments.count }
            } catch {
                draft = text   // keep what they typed
                sendError = (error as? SocialError)?.message ?? "Couldn't post your comment."
            }
            sending = false
        }
    }
}
