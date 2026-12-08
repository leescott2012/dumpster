import SwiftUI

// MARK: - Targets + anchor plumbing
//
// Mirror of client/src/components/GuidedTour.tsx — keep step order and copy identical.
// Real controls are tagged with `.tourAnchor(.x)`; the overlay reads their frames
// through an anchor preference, dims everything else, and waits for the real tap.

enum TourTarget: String {
    case menuButton, cabinetAI, scrub, dumpStyles, cabinetBack, cabinetClose
    case dumpMenu, photoCard, photoDots, autoGen, newDump, pool, friends, yourStyle, credits
    case addPhotos, bell, settings, bug

    /// Where the home screen must scroll so this control is visible (nil = already on screen).
    var scrollID: String? {
        switch self {
        case .pool: return "poolTop"
        case .addPhotos: return "tourAddPhotos"
        case .autoGen, .newDump: return "tourNewDump"
        case .photoCard, .photoDots, .dumpMenu: return "tourDumps"
        case .menuButton, .friends, .bell, .settings, .credits: return "tourTop"
        default: return nil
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
    var chapter = ""
    /// nil = info-only step (no real control to ring on iOS, e.g. inside a sheet): card + Next.
    let target: TourTarget?
    let title: String
    let body: String
    /// true = the tour catches the tap (it would open a sheet / create something mid-tour).
    let swallow: Bool
}

// MARK: - View

struct SpotlightTutorialView: View {

    @Binding var isPresented: Bool
    let anchors: [TourTarget: Anchor<CGRect>]
    @EnvironmentObject private var appState: AppState

    @State private var step = -1 // -1 = welcome card
    @State private var missing = false
    @State private var showSignIn = false
    @ObservedObject private var auth = AuthManager.shared

    private let gold = Color(red: 0.784, green: 0.663, blue: 0.431)

    /// The app in the order you use it: add, build, edit, post, style, extras.
    private static let allSteps: [TourStep] = [
        TourStep(chapter: "ADD PHOTOS", target: .pool, title: "Your Pool",
                 body: "Everything you add waits down here, in three tabs: Photos, Captions and Videos.", swallow: true),
        TourStep(chapter: "ADD PHOTOS", target: .addPhotos, title: "Add your photos",
                 body: "Tap Import Photos (or the + tile) and pick from your phone. 20 or more gives the best results.", swallow: true),
        TourStep(chapter: "BUILD A DUMP", target: .autoGen, title: "Auto-Generate",
                 body: "The fastest way: AI picks your best shots and puts them in order. Choose how many, then create.", swallow: true),
        TourStep(chapter: "BUILD A DUMP", target: .newDump, title: "New Dump",
                 body: "Or start empty. Fill it with Add More (from your phone), Add Video, or drag photos up from the pool.", swallow: true),
        TourStep(chapter: "EDIT IT", target: .photoCard, title: "Arrange your shots",
                 body: "Tap a photo to select it. Press and hold to drag it: reorder, move it to another dump, or send it back to the pool. The first one is your cover.", swallow: false),
        TourStep(chapter: "EDIT IT", target: .photoDots, title: "Fix one photo",
                 body: "A selected photo has its own \u{22EF}. Recycle swaps it, Crop reframes it, Find in Photos shows you the original.", swallow: true),
        TourStep(chapter: "EDIT IT", target: .dumpMenu, title: "Everything for a dump",
                 body: "This \u{22EF} holds Valet, captions, posting and sharing. Here is what each one does.", swallow: true),
        TourStep(chapter: "EDIT IT", target: nil, title: "Valet, your assistant",
                 body: "Dump \u{22EF} \u{203A} Valet. Say what you want, like: put the car shots first.", swallow: false),
        TourStep(chapter: "EDIT IT", target: nil, title: "Captions",
                 body: "Dump \u{22EF} \u{203A} Generate Captions. A caption you copy moves to Used in the Captions tab, so you don't repeat yourself.", swallow: false),
        TourStep(chapter: "POST IT", target: nil, title: "Send to Instagram",
                 body: "Dump \u{22EF} \u{203A} Send to Instagram. Export / Share saves slides one by one or all at once. Remind me to post sets a nudge.", swallow: false),
        TourStep(chapter: "POST IT", target: nil, title: "After you post",
                 body: "Dump \u{22EF} \u{203A} Archive Dump tidies it away without deleting. Public shows it to friends. Save to my account keeps a private copy online.", swallow: false),
        TourStep(chapter: "YOUR STYLE", target: .menuButton, title: "Menu",
                 body: "Your style and AI tools live here. Tap it.", swallow: false),
        TourStep(chapter: "YOUR STYLE", target: .cabinetAI, title: "AI Tools",
                 body: "Tap to open.", swallow: false),
        TourStep(chapter: "YOUR STYLE", target: .yourStyle, title: "Your style",
                 body: "Tap Build to learn your style from your Instagram (free). Valet and every dump use it.", swallow: false),
        TourStep(chapter: "YOUR STYLE", target: .scrub, title: "Instagram Scrub",
                 body: "Learn the style of any public account, or add its posts to your pool.", swallow: true),
        TourStep(chapter: "YOUR STYLE", target: .dumpStyles, title: "Dump Styles",
                 body: "Styles you saved from scrubs. Turn one on and every new dump comes out that way.", swallow: false),
        TourStep(chapter: "YOUR STYLE", target: .cabinetBack, title: "Back",
                 body: "Tap the arrow to head back.", swallow: false),
        TourStep(chapter: "YOUR STYLE", target: .cabinetClose, title: "Close the menu",
                 body: "Tap the X to return home.", swallow: false),
        TourStep(chapter: "AROUND THE APP", target: .friends, title: "Friends",
                 body: "Find people by username, see their public dumps, comment and message.", swallow: true),
        TourStep(chapter: "AROUND THE APP", target: .bell, title: "Notifications",
                 body: "Daily tips and replies land here. Tap a tip to see exactly how to do it.", swallow: true),
        TourStep(chapter: "AROUND THE APP", target: .settings, title: "Settings",
                 body: "Your account, sign out, and AI settings.", swallow: true),
        TourStep(chapter: "AROUND THE APP", target: .credits, title: "Credits and invites",
                 body: "AI is free while you're testing. Your invite link is in here too.", swallow: true),
        TourStep(chapter: "AROUND THE APP", target: .bug, title: "Stuck? Tell us",
                 body: "Tap the bug any time something is broken or confusing.", swallow: true),
        TourStep(chapter: "YOU'RE SET", target: nil, title: "Start here",
                 body: "1. Import photos.  2. Tap Auto-Generate.  3. Send to Instagram.\nForgot something? Tap How do I\u{2026}? at the top of the home screen.", swallow: false),
    ]

    /// Signed out there is no Friends, bell or credits button to point at.
    private var steps: [TourStep] {
        Self.allSteps.filter { step in
            guard let t = step.target, [.friends, .bell, .credits].contains(t) else { return true }
            return auth.isSignedIn && (Features.social || t != .friends)
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if step < 0 {
                    welcome
                } else {
                    spotlight(geo: geo)
                }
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
                    .padding(.top, 60).padding(.trailing, 16)
                    Spacer()
                }
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: $showSignIn) { SignInView().presentationDetents([.large]) }
        .onReceive(NotificationCenter.default.publisher(for: .tourTapped)) { note in
            guard step >= 0, let raw = note.object as? String, raw == steps[step].target?.rawValue else { return }
            advanceSoon()
        }
        .task(id: step) {
            missing = false
            guard step >= 0 else { return }
            if steps[step].target == nil { missing = true; return }   // info-only step: Next right away
            if steps[step].target == .addPhotos { appState.activePoolTab = .photos }
            if let id = steps[step].target?.scrollID { appState.tourScroll = id }
            // Every step gets a Next after a moment: a target can be off screen or ignore the tap.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { missing = true }
        }
    }

    // MARK: Welcome

    private var welcome: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Welcome to Dumpstr")
                    .font(.system(size: 24, weight: .heavy)).foregroundColor(.white)
                Text("Here is the whole app, step by step, in about 3 minutes. Replay it any time from Menu \u{203A} About / Help.")
                    .font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                // Signed out: the account comes first. Signing in leads to setup, then back here.
                Button { if auth.isSignedIn { withAnimation { step = 0 } } else { showSignIn = true } } label: {
                    Text(auth.isSignedIn ? "Start the tour" : "Create your account")
                        .font(.system(size: 14, weight: .heavy)).foregroundColor(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(gold).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                // App Review 5.1.1(v): an account can't be forced for features that work without one.
                if !auth.isSignedIn {
                    Button("Not now, show me around") { withAnimation { step = 0 } }
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                }
            }
            .padding(28).frame(maxWidth: 340)
        }
    }

    // MARK: Spotlight

    @ViewBuilder
    private func spotlight(geo: GeometryProxy) -> some View {
        let s = steps[step]
        if let t = s.target, let anchor = anchors[t] {
            let r = geo[anchor].insetBy(dx: -8, dy: -8)
            let upper = r.midY < geo.size.height / 2
            ZStack {
                // Four dim pieces so the hole passes taps to the real control.
                dim(CGRect(x: 0, y: 0, width: geo.size.width, height: max(0, r.minY)))
                dim(CGRect(x: 0, y: r.maxY, width: geo.size.width, height: max(0, geo.size.height - r.maxY)))
                dim(CGRect(x: 0, y: r.minY, width: max(0, r.minX), height: r.height))
                dim(CGRect(x: r.maxX, y: r.minY, width: max(0, geo.size.width - r.maxX), height: r.height))

                if s.swallow {
                    Color.clear.contentShape(Rectangle())
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .onTapGesture { advanceSoon() }
                }

                // Web parity (GuidedTour.tsx tourPulse/tourBob): steady gold glow + an expanding, fading ring every 1.6s,
                // and an arrow that bobs toward the target. Each has its OWN animation started on appear (re-keyed per step) —
                // a single shared `pulse` flag flipped once at tour start never animated rings that appear later.
                TourGlowRing(size: r.size, corner: min(r.width, r.height) > 60 ? 16 : r.height / 2, gold: gold)
                    .id("ring-\(step)")
                    .position(x: r.midX, y: r.midY)
                    .allowsHitTesting(false)

                TourBobArrow(systemName: upper ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill",
                             toward: upper ? -1 : 1, gold: gold)
                    .id("arrow-\(step)")
                    .position(x: r.midX, y: upper ? r.maxY + 22 : r.minY - 22)
                    .allowsHitTesting(false)

                card(s)
                    .frame(maxWidth: 360)
                    .padding(.horizontal, 16)
                    .position(x: geo.size.width / 2, y: upper ? geo.size.height - 120 : 150)
            }
        } else {
            ZStack {
                Color.black.opacity(0.8).ignoresSafeArea()
                card(s).frame(maxWidth: 360).padding(.horizontal, 16)
                    .position(x: geo.size.width / 2, y: geo.size.height - 120)
            }
        }
    }

    private func dim(_ rect: CGRect) -> some View {
        Color.black.opacity(0.8)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    private func card(_ s: TourStep) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(s.chapter)  \u{00B7}  \(step + 1) OF \(steps.count)")
                .font(.system(size: 10, weight: .bold)).tracking(1.5).foregroundColor(.white.opacity(0.4))
            Text(s.title).font(.system(size: 17, weight: .heavy)).foregroundColor(.white)
            Text(s.body).font(.system(size: 13)).foregroundColor(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            if missing {
                Button { advance() } label: {
                    Text("Next").font(.system(size: 12, weight: .heavy)).foregroundColor(.black)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(gold).clipShape(RoundedRectangle(cornerRadius: 10))
                }.padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(Color(white: 0.08))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.12)))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.6), radius: 24)
    }

    // MARK: Actions

    private func advanceSoon() {
        let current = step
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if step == current { advance() }
        }
    }

    private func advance() {
        if step >= steps.count - 1 {
            dismiss()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { step += 1 }
            // Skipping ahead with Next must not leave the menu covering the next target.
            let inMenu: [TourTarget] = [.cabinetAI, .yourStyle, .scrub, .dumpStyles, .cabinetBack, .cabinetClose]
            if let t = steps[step].target, !inMenu.contains(t) { appState.showFileCabinet = false }
        }
    }

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.2)) { isPresented = false }
    }
}

// MARK: - Glow + bounce (mirrors web GuidedTour keyframes)

/// Gold ring with a constant glow and a second ring that expands and fades every 1.6s (web `tourPulse`).
private struct TourGlowRing: View {
    let size: CGSize
    let corner: CGFloat
    let gold: Color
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
    ("Add photos", ["Scroll to the pool at the bottom of the home screen.", "On the Photos tab, tap Import Photos or the + tile.", "Pick as many as you like."]),
    ("Make a dump", ["Tap Auto-Generate to have AI build it.", "Or tap New Dump, then Add More or drag photos in from the pool."]),
    ("Reorder or move photos", ["Press and hold a photo.", "Drag it within the dump, onto another dump, or back to the pool."]),
    ("Crop a photo", ["Tap the photo, then its \u{22EF}, then Crop.", "Revert to original brings the full photo back."]),
    ("Post to Instagram", ["Tap \u{22EF} on the dump.", "Choose Send to Instagram, or Export / Share to save the slides."]),
    ("Share a dump with friends", ["Tap \u{22EF} on the dump.", "Turn on Public. Its photos are uploaded; videos never are."]),
    ("Hide or bring back a dump", ["Dump \u{22EF}, then Archive Dump.", "Find it under Archived below your dumps."]),
    ("Delete several photos", ["Go to the Photos tab in the pool.", "Tap Select to Delete, pick them, confirm."]),
    ("Replay the tour", ["Open the menu at the top right of the home screen.", "Tap About / Help, then Replay the tour."]),
]

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(basicGuides, id: \.title) { row($0.title, $0.steps) }
                ForEach(TipGuide.all) { row($0.title, $0.steps) }
            }
            .navigationTitle("How do I\u{2026}?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ steps: [String]) -> some View {
        DisclosureGroup(title) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                Text("\(i + 1). \(step)").font(.system(size: 14)).foregroundColor(.secondary)
            }
        }
    }
}
