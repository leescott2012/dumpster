import SwiftUI
import SwiftData
import PhotosUI

// MARK: - Targets + anchor plumbing
//
// A short hands-on tour: add photos, make a dump, post it. Everything else is in HelpView.
// Real controls are tagged with `.tourAnchor(.x)`; the overlay reads their frames
// through an anchor preference and dims everything else.

enum TourTarget: String {
    case addPhotos, autoGen, photoCard, dumpMenu, menuButton, help

    /// Where the home screen must scroll so this control is visible.
    var scrollID: String {
        switch self {
        case .addPhotos: return "tourAddPhotos"
        case .autoGen: return "tourNewDump"
        case .photoCard, .dumpMenu: return "tourDumps"
        case .menuButton, .help: return "tourTop"
        }
    }
}

struct TourAnchorKey: PreferenceKey {
    static var defaultValue: [TourTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourTarget: Anchor<CGRect>], nextValue: () -> [TourTarget: Anchor<CGRect>]) {
        value.merge(nextValue()) { first, _ in first }
    }
}

extension Notification.Name {
    static let tourTapped = Notification.Name("dumpster.tourTapped")
}

extension View {
    /// Tags a real control for the tour and reports taps on it (without blocking them).
    func tourAnchor(_ target: TourTarget) -> some View {
        self
            .anchorPreference(key: TourAnchorKey.self, value: .bounds) { [target: $0] }
            .simultaneousGesture(TapGesture().onEnded {
                NotificationCenter.default.post(name: .tourTapped, object: target.rawValue)
            })
    }
}

// MARK: - Steps

private struct TourStep {
    /// A step the user really does: the tour moves on when the photos or the dump show up.
    enum Action { case addPhotos, autoGen }

    let chapter: String
    let target: TourTarget
    let title: String
    let body: String
    var action: Action? = nil
    /// true = the tour catches the tap (the control would open something mid-tour).
    var swallow = false
}

// MARK: - View

struct SpotlightTutorialView: View {

    @Binding var isPresented: Bool
    let anchors: [TourTarget: Anchor<CGRect>]
    @EnvironmentObject private var appState: AppState

    /// Importing the first photo leaves the sample library, which rebuilds the whole screen:
    /// the place in the tour has to outlive this view.
    private static var savedStep = -1
    private static var savedBaseline = (step: -1, count: 0)

    @State private var step = SpotlightTutorialView.savedStep // -1 = welcome card
    @State private var showSignIn = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var pickerOpen = false
    @State private var pulse = false
    @State private var cheer: String?     // shown on the card while a finished step is celebrated
    @State private var confetti = 0
    @ObservedObject private var auth = AuthManager.shared
    @Environment(\.modelContext) private var modelContext
    @Query private var photos: [DumpPhoto]
    @Query private var dumps: [PhotoDump]

    private let gold = Color(red: 0.784, green: 0.663, blue: 0.431)

    private let steps: [TourStep] = [
        TourStep(chapter: "ADD", target: .addPhotos, title: "Feed me photos \u{1F4F8}",
                 body: "Pick the shots you want to choose from. 20 or more works best. They land in your Pool, at the bottom of the home screen.",
                 action: .addPhotos),
        TourStep(chapter: "MAKE", target: .autoGen, title: "Now let the AI cook \u{1F9D1}\u{200D}\u{1F373}",
                 body: "Tap Auto-Generate, then the gold button, then Create Dump.", action: .autoGen),
        TourStep(chapter: "ARRANGE", target: .photoCard, title: "You\u{2019}re the boss \u{1F451}",
                 body: "The first photo is your cover. Press and hold any photo to drag it to a new spot.", swallow: true),
        TourStep(chapter: "POST", target: .dumpMenu, title: "Send it \u{1F680}",
                 body: "This \u{22EF} has Send to Instagram, captions, and Valet, your AI helper. Open it, or tap Next to post later."),
        TourStep(chapter: "YOUR STYLE", target: .menuButton, title: "Sound like you \u{1F3A4}",
                 body: "In this menu, AI Tools learns your style from your Instagram, so every dump comes out like you.", swallow: true),
        TourStep(chapter: "DONE", target: .help, title: "You\u{2019}re a dump pro \u{1F3C6}",
                 body: "Everything else is in How do I\u{2026}?, step by step. Something broken? Tap the bug.", swallow: true),
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if step < 0 {
                    welcome
                } else {
                    spotlight(geo: geo)
                }
                ConfettiView(trigger: confetti).allowsHitTesting(false)
                VStack {
                    HStack {
                        Spacer()
                        Button { dismiss() } label: {
                            Text("Skip ✕")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white.opacity(0.8))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(Capsule().fill(Color(white: 0.1)))
                                .overlay(Capsule().stroke(Color.white.opacity(0.15)))
                        }
                    }
                    .padding(.top, ScreenInsets.top + 8).padding(.trailing, 16)
                    Spacer()
                }
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: $showSignIn) { SignInView().presentationDetents([.large]) }
        .onReceive(NotificationCenter.default.publisher(for: .tourTapped)) { note in
            guard step >= 0, note.object as? String == steps[step].target.rawValue else { return }
            SoundFX.pop()   // you tapped the glowing control
            guard steps[step].action == nil else { return }
            advanceSoon()
        }
        .task(id: step) {
            guard step >= 0 else { return }
            HapticManager.shared.playAdded()   // every new card lands with a double tap
            Self.savedStep = step
            if Self.savedBaseline.step != step {
                // Sample photos don't count: the first real one is progress.
                let have = steps[step].action == .autoGen ? dumps.count : (Library.shared.isDemo ? 0 : photos.count)
                Self.savedBaseline = (step, have)
            }
            if steps[step].action == .addPhotos { appState.activePoolTab = .photos }
            appState.tourScroll = steps[step].target.scrollID
            moveOnIfDone()
        }
        .photosPicker(isPresented: $pickerOpen, selection: $picks, selectionBehavior: .ordered, matching: .images)
        .onChange(of: appState.showAISuggest) { _, _ in moveOnIfDone() }
        .onChange(of: photos.count) { _, _ in moveOnIfDone() }
        .onChange(of: dumps.count) { _, _ in moveOnIfDone() }
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            let context = modelContext
            picks = []
            Task { await importPickedPhotoItems(items, into: context) }
        }
    }

    // MARK: Welcome

    private var welcome: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("\u{1F525}").font(.system(size: 54))
                    .scaleEffect(pulse ? 1.15 : 0.9)
                    .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true } }
                Text("Let\u{2019}s make your first dump")
                    .font(.system(size: 24, weight: .heavy)).foregroundColor(.white)
                Text("A dump is a pile of photos you post as one Instagram carousel. Dumpstr picks the best ones and puts them in order. Takes about a minute, and you'll really make one.")
                    .font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                // Signed out: the account comes first. Signing in leads to setup, then back here.
                Button { if auth.isSignedIn { withAnimation { step = 0 } } else { showSignIn = true } } label: {
                    Text(auth.isSignedIn ? "Let\u{2019}s go \u{1F680}" : "Create your account")
                        .font(.system(size: 14, weight: .heavy)).foregroundColor(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(gold).clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(28).frame(maxWidth: 340)
        }
    }

    // MARK: Spotlight

    @ViewBuilder
    private func spotlight(geo: GeometryProxy) -> some View {
        let s = steps[step]
        let r = anchors[s.target].map { geo[$0].insetBy(dx: -8, dy: -8) }
        let upper = r.map { $0.midY < geo.size.height / 2 } ?? true
        ZStack {
            if let r {
                // Four dim pieces so the hole passes taps to the real control.
                dim(CGRect(x: 0, y: 0, width: geo.size.width, height: max(0, r.minY)))
                dim(CGRect(x: 0, y: r.maxY, width: geo.size.width, height: max(0, geo.size.height - r.maxY)))
                dim(CGRect(x: 0, y: r.minY, width: max(0, r.minX), height: r.height))
                dim(CGRect(x: r.maxX, y: r.minY, width: max(0, geo.size.width - r.maxX), height: r.height))

                if s.swallow {
                    Color.clear.contentShape(Rectangle())
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .onTapGesture { SoundFX.pop(); advanceSoon() }
                }

                // Gold glow with an expanding ring, and an arrow bobbing toward the target.
                // Re-keyed per step so each one starts its own animation.
                TourGlowRing(size: r.size, corner: min(r.width, r.height) > 60 ? 16 : r.height / 2, gold: gold,
                             quiet: pickerOpen || appState.showAISuggest)
                    .id("ring-\(step)")
                    .position(x: r.midX, y: r.midY)
                    .allowsHitTesting(false)

                TourBobArrow(systemName: upper ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill",
                             toward: upper ? -1 : 1, gold: gold)
                    .id("arrow-\(step)")
                    .position(x: r.midX, y: upper ? r.maxY + 22 : r.minY - 22)
                    .allowsHitTesting(false)
            } else {
                // The control isn't on screen: the card's own button still does the step.
                Color.black.opacity(0.8).ignoresSafeArea()
            }

            card(s)
                .id(step)
                .transition(.asymmetric(insertion: .scale(scale: 0.9).combined(with: .opacity), removal: .opacity))
                .frame(maxWidth: 360)
                .padding(.horizontal, 16)
                .padding(.top, 110).padding(.bottom, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: upper ? .bottom : .top)
        }
    }

    private func dim(_ rect: CGRect) -> some View {
        Color.black.opacity(0.8)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    private func card(_ s: TourStep) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                ForEach(0..<steps.count, id: \.self) { i in
                    Capsule().fill(i <= step ? gold : Color.white.opacity(0.15)).frame(height: 3)
                }
            }
            .padding(.bottom, 6)
            Text("\(s.chapter)  \u{00B7}  \(step + 1) OF \(steps.count)")
                .font(.system(size: 10, weight: .bold)).tracking(1.5).foregroundColor(.white.opacity(0.4))
            Text(s.title).font(.system(size: 17, weight: .heavy)).foregroundColor(.white)
            Text(cheer ?? s.body)
                .font(.system(size: cheer == nil ? 13 : 16, weight: cheer == nil ? .regular : .heavy))
                .foregroundColor(cheer == nil ? .white.opacity(0.7) : gold)
                .fixedSize(horizontal: false, vertical: true)
            if cheer == nil {
            HStack(spacing: 16) {
                switch s.action {
                case .addPhotos:
                    Button { SoundFX.pop(); pickerOpen = true } label: { gold("Choose photos") }
                case .autoGen:
                    Button { SoundFX.pop(); appState.showAISuggest = true } label: { gold("Auto-Generate") }
                case nil:
                    Button { SoundFX.pop(); advance() } label: { gold(step == steps.count - 1 ? "Let\u{2019}s go! \u{1F389}" : "Next") }
                }
                if s.action != nil {
                    Button("Skip this step") { advance() }
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                }
            }
            .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(Color(white: 0.08))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.12)))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.6), radius: 24)
    }

    private func gold(_ label: String) -> some View {
        Text(label).font(.system(size: 12, weight: .heavy)).foregroundColor(.black)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(gold).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Actions

    private func moveOnIfDone() {
        guard step >= 0, cheer == nil, Self.savedBaseline.step == step else { return }
        switch steps[step].action {
        case .addPhotos:
            if !Library.shared.isDemo && photos.count > Self.savedBaseline.count { celebrate("\u{1F525} Photos are landing in your Pool!") }
        case .autoGen:
            // The Auto-Generate screen covers this one; cheer once it closes.
            if dumps.count > Self.savedBaseline.count && !appState.showAISuggest { celebrate("\u{1F389} Your first dump is ready!") }
        case nil: break
        }
    }

    /// Confetti, a rising buzz and a big message, then on to the next card.
    private func celebrate(_ message: String) {
        let current = step
        cheer = message
        confetti += 1
        HapticManager.shared.playSuccess()
        SoundFX.chime()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            cheer = nil
            guard step == current else { return }
            advance()
        }
    }

    private func advanceSoon() {
        let current = step
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if step == current { advance() }
        }
    }

    private func advance() {
        if step >= steps.count - 1 {
            appState.confettiTrigger += 1   // the finale: confetti lands as the tour fades
            HapticManager.shared.playSuccess()
            SoundFX.chime()
            dismiss()
        } else {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) { step += 1 }
        }
    }

    private func dismiss() {
        Self.savedStep = -1
        Self.savedBaseline = (-1, 0)
        withAnimation(.easeOut(duration: 0.2)) { isPresented = false }
    }
}

// MARK: - Glow + bounce (mirrors web GuidedTour keyframes)

/// Gold ring with a constant glow and a second ring that expands and fades every 1.6s (web `tourPulse`).
private struct TourGlowRing: View {
    let size: CGSize
    let corner: CGFloat
    let gold: Color
    var quiet = false     // a screen is covering the tour: stay still
    @State private var go = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner)
                .strokeBorder(gold.opacity(go ? 0 : 0.7), lineWidth: 2)
                .scaleEffect(go ? 1.0 + 36 / max(size.width, size.height) : 1.0)
            RoundedRectangle(cornerRadius: corner)
                .strokeBorder(gold, lineWidth: 2)
                .shadow(color: gold.opacity(0.55), radius: 9)
        }
        .frame(width: size.width, height: size.height)
        .onAppear {
            go = false
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { go = true }
            if !quiet { HapticManager.shared.playPulse() }
        }
        // A soft heartbeat in time with every ring.
        .onReceive(Timer.publish(every: 1.6, on: .main, in: .common).autoconnect()) { _ in
            if !quiet { HapticManager.shared.playPulse() }
        }
    }
}

/// Arrow that bobs 7pt toward the target, 1s cycle (web `tourBob`).
private struct TourBobArrow: View {
    let systemName: String
    let toward: CGFloat   // -1 = up, +1 = down
    let gold: Color
    @State private var bob = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 22)).foregroundColor(gold)
            .shadow(color: gold.opacity(0.8), radius: 6)
            .offset(y: bob ? 7 * toward : 0)
            .onAppear {
                bob = false
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) { bob = true }
            }
    }
}

// MARK: - "How do I…?"

private let basicGuides: [(title: String, steps: [String])] = [
    ("What is a dump?", ["A set of photos you post as one Instagram carousel.", "The first photo is the cover."]),
    ("What are Pool, Valet and Scrub?", ["Pool: your photos, videos and captions, at the bottom of the home screen.", "Valet: your AI helper. Tap \u{22EF} on a dump, then Valet.", "Scrub: learns the style of an Instagram account. Menu, then AI Tools."]),
    ("Make a dump", ["Tap Auto-Generate to have AI build it.", "Or tap New Dump, then Add More or drag photos in from the pool."]),
    ("Reorder or move photos", ["Press and hold a photo.", "Drag it within the dump, onto another dump, or back to the pool."]),
    ("Crop a photo", ["Tap the photo, then its \u{22EF}, then Crop.", "Revert to original brings the full photo back."]),
    ("Post to Instagram", ["Tap \u{22EF} on the dump.", "Choose Send to Instagram, or Export / Share to save the slides."]),
    ("Share a dump with friends", ["Tap \u{22EF} on the dump.", "Turn on Public. Its photos are uploaded; videos never are."]),
    ("Hide or bring back a dump", ["Dump \u{22EF}, then Archive Dump.", "Find it under Archived below your dumps."]),
    ("Delete several photos", ["Go to the Photos tab in the pool.", "Tap Select to Delete, pick them, confirm."]),
    ("Favorite, rate or delete a dump", ["Tap \u{22EF} on the dump.", "Favorite keeps it, the thumbs teach the AI what you like, Delete Dump removes it."]),
    ("Undo a change", ["Tap the curved back arrow on the home screen.", "The forward arrow brings the change back."]),
    ("Preview a dump in 3D", ["Tap \u{22EF} on the dump.", "Choose Preview in 3D."]),
    ("Get reminded to post", ["Tap \u{22EF} on the dump.", "Choose Remind me to post and pick a time."]),
    ("Find a photo", ["In the pool, tap the magnifying glass.", "Search by label, category or file name."]),
    ("See a photo full screen or save it", ["Tap the photo, then its \u{22EF}.", "Choose Lightbox to see it big, or Save to Photos."]),
    ("Teach it your style", ["Open the menu, then AI Tools.", "Under Your style, tap Build to learn it from your Instagram."]),
    ("Change the look of the app", ["Open the menu, then Appearance.", "Pick light, dark and your accent color."]),
    ("Use your own AI key", ["Open the menu, then Your AI Keys.", "Add the key for the provider you use."]),
    ("Replay the tour", ["Open the menu at the top right of the home screen.", "Tap About / Help, then Replay the tour."]),
]

/// The checklist: every main feature, ticked once you've used it.
enum Learned {
    private static let addPhotos = (event: "photo_uploaded", title: "Add your photos",
        steps: ["Scroll to the pool at the bottom of the home screen.", "On the Photos tab, tap Import Photos or the + tile.", "Pick as many as you like."])
    static var items: [(event: String, title: String, steps: [String])] {
        [addPhotos] + TipGuide.all.map { ($0.event, $0.title, $0.steps) }
    }
    static var done: Int {
        let used = Analytics.usedFeatures
        return items.filter { used.contains($0.event) }.count
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let used = Analytics.usedFeatures
        NavigationStack {
            List {
                Section("Your checklist \u{00B7} \(Learned.done) of \(Learned.items.count)") {
                    ForEach(Learned.items, id: \.event) { row($0.title, $0.steps, done: used.contains($0.event)) }
                }
                Section("Everything else") {
                    ForEach(basicGuides, id: \.title) { row($0.title, $0.steps) }
                }
            }
            .navigationTitle("How do I\u{2026}?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ steps: [String], done: Bool? = nil) -> some View {
        DisclosureGroup {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                Text("\(i + 1). \(step)").font(.system(size: 14)).foregroundColor(.secondary)
            }
        } label: {
            HStack(spacing: 10) {
                if let done {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(done ? Theme.gold : .secondary)
                        .accessibilityLabel(done ? "Done" : "Not tried yet")
                }
                Text(title)
            }
        }
    }
}

// MARK: - First-time hints

private struct FirstTimeHint: ViewModifier {
    @AppStorage private var seen: Bool
    private let text: String

    init(_ key: String, _ text: String) {
        _seen = AppStorage(wrappedValue: false, "hint_" + key)
        self.text = text
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 8) {
            if !seen {
                HStack(spacing: 10) {
                    Text(text).font(.system(size: 12)).foregroundColor(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Got it") { withAnimation { seen = true } }
                        .font(.system(size: 12, weight: .heavy)).foregroundColor(Theme.gold)
                }
                .padding(12)
                .background(Color(white: 0.1))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.gold.opacity(0.4)))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 14)
            }
        }
    }
}

extension View {
    /// One line the first time a screen is opened, until dismissed.
    func firstTimeHint(_ key: String, _ text: String) -> some View { modifier(FirstTimeHint(key, text)) }
}
