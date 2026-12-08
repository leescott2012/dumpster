import SwiftUI
import SwiftData

// MARK: - App State (Observable)

/// Centralized app state shared across native views.
@MainActor
final class AppState: ObservableObject {

    // ── Overlay toggles ──
    @Published var showAISuggest = false
    @Published var showSettings = false
    @Published var showFileCabinet = false
    @Published var fileCabinetInitialTab: Int? = nil

    // ── Dynamic Island ──
    @Published var statusText: String = "DUMPSTR"
    @Published var dumpCount: Int = 0
    @Published var isAnalyzing = false

    // ── AI results ──
    @Published var captionResults: [LLMService.CaptionResult] = []

    // ── Onboarding ──
    @Published var showOnboarding: Bool = false

    // ── Native UI state ──
    @Published var activeDumpId: String?
    // ColorMode is defined in Models/AppEnums.swift (cases: dark, day, system)
    @Published var colorMode: ColorMode = .dark {
        didSet { UserDefaults.standard.set(colorMode.rawValue, forKey: "dumpster_colorMode") }
    }
    // PoolSize is defined in Models/AppEnums.swift (cases: small, medium, large)
    @Published var poolSize: PoolSize = .medium {
        didSet { UserDefaults.standard.set(poolSize.rawValue, forKey: "dumpster_poolSize") }
    }
    @Published var activeFilters: Set<FilterType> = []
    @Published var poolSearchQuery: String = ""
    @Published var lightboxPhotoId: String?
    @Published var cropPhotoId: String?
    @Published var addingToDumpId: String?
    /// Photo/video being dragged between the pool and dumps. Not published: only drop delegates read it.
    var draggingItemId: String?
    /// Bumped whenever a dump export/share completes — ConfettiView observes this.
    @Published var confettiTrigger: Int = 0
    @Published var activePoolTab: PoolTab = .photos

    // ── Accent color ──
    @Published var accentColorName: String = "gold" {
        didSet { UserDefaults.standard.set(accentColorName, forKey: "dumpster_accentColor") }
    }

    var accentColor: Color {
        switch accentColorName {
        case "silver":   return Color(hex: "#B0B0B0")
        case "grey":     return Color(hex: "#7A7A7A")
        case "rose":     return Color(hex: "#C8787E")
        case "emerald":  return Color(hex: "#6EC8A0")
        case "sapphire": return Color(hex: "#6E8EC8")
        case "lavender": return Color(hex: "#A06EC8")
        default:         return Color(hex: "#C8A96E") // gold
        }
    }

    // ── Pool scroll trigger ──
    @Published var scrollToPool: UUID? = nil
    @Published var tourScroll: String? = nil
    @Published var showHelp = false

    // MARK: - Init

    init() {
        if let cm = UserDefaults.standard.string(forKey: "dumpster_colorMode"),
           let mode = ColorMode(rawValue: cm) {
            colorMode = mode
        }
        if let ps = UserDefaults.standard.string(forKey: "dumpster_poolSize"),
           let size = PoolSize(rawValue: ps) {
            poolSize = size
        }
        if let ac = UserDefaults.standard.string(forKey: "dumpster_accentColor") {
            accentColorName = ac
        }
    }

    // MARK: - Status helper

    func showStatus(_ text: String, duration: TimeInterval = 3.0) {
        statusText = text
        let captured = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            if self.statusText == captured { self.statusText = "DUMPSTR" }
        }
    }
}

// MARK: - Root View

struct ContentView: View {
    @StateObject private var appState = AppState()
    @StateObject private var undoManager = DumpsterUndoManager()

    @State private var isExpanded = false
    @AppStorage("dumpster_tour_seen_build") private var tourSeenBuild = ""
    private var appBuild: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }
    private var tourSeen: Bool { tourSeenBuild == appBuild }
    @AppStorage("dumpster_tip_day") private var tipDay = ""
    @State private var showTip = false
    /// Blocking first-run flow state: nil = not decided yet, else (has username).
    @State private var onboardingHasUsername: Bool?
    @State private var showFirstRun = false
    /// "Group them for me" opens Auto Gen first; the tour starts when it closes.
    @State private var tourAfterAutoGen = false
    @ObservedObject private var auth = AuthManager.shared
    @ObservedObject private var social = SocialStore.shared
    @ObservedObject private var handoff = InstagramHandoff.shared
    @Query private var allPhotos: [DumpPhoto]
    @Query private var allDumps: [PhotoDump]
    @Environment(\.modelContext) private var modelContext
    private let impact = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        ZStack(alignment: .top) {
            MainAppView()
                .environmentObject(appState)
                .environmentObject(undoManager)

            dynamicIslandView
                .padding(.top, isExpanded ? 0 : 11)
                .ignoresSafeArea(.all)
                .animation(.spring(response: 0.55, dampingFraction: 0.82), value: isExpanded)
                .onTapGesture {
                    impact.impactOccurred()
                    withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) {
                        isExpanded.toggle()
                    }
                }
                .onLongPressGesture(minimumDuration: 0.5) {
                    impact.impactOccurred()
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        appState.showFileCabinet = true
                    }
                }

            if appState.showFileCabinet {
                FileCabinetMenuView(
                    isPresented: $appState.showFileCabinet,
                    appState: appState
                )
                .zIndex(20)
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }

            if appState.lightboxPhotoId != nil {
                LightboxView()
                    .environmentObject(appState)
                    .zIndex(30)
            }

            if appState.cropPhotoId != nil {
                PhotoCropView()
                    .environmentObject(appState)
                    .zIndex(31)
            }

            if showFirstRun {
                OnboardingView(hasUsername: onboardingHasUsername ?? false,
                               poolCount: allPhotos.filter { !VideoStore.isVideoPath($0.localPath) }.count,
                               onFinish: finishFirstRun)
                    .environmentObject(appState)
                    .zIndex(41)
                    .transition(.opacity)
            }

            ConfettiView(trigger: appState.confettiTrigger)
                .allowsHitTesting(false)
                .zIndex(45)

            // Floating bug report button (NATIVE_PORT.md §2)
            BugReportButton()
                .zIndex(50)
                .allowsHitTesting(true)
        }
        .background(Color.black)
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            if appState.showOnboarding && !showFirstRun {
                SpotlightTutorialView(isPresented: $appState.showOnboarding, anchors: anchors)
                    .environmentObject(appState)
                    .transition(.opacity)
            }
        }
        .modifier(DemoOverlay(appState: appState))   // sample-content welcome + banner
        .onAppear {
            isExpanded = true
        }
        .onAppear { if auth.isSignedIn { social.startPolling() } }
        .task(id: auth.userId) { await decideFirstRun() }
        .onChange(of: auth.isSignedIn) { _, on in if on { social.startPolling() } else { social.stopPolling() } }
        .onChange(of: appState.showAISuggest) { _, open in
            if !open && tourAfterAutoGen { tourAfterAutoGen = false; appState.showOnboarding = true }
        }
        .sheet(isPresented: $social.openFriends) {
            FriendsView(isPresented: $social.openFriends).environmentObject(appState)
        }
        .onChange(of: social.openTasteProfile) { _, on in
            if on { social.openTasteProfile = false; appState.showFileCabinet = true }   // Scrub/Taste lives in the file cabinet
        }
        .onChange(of: social.openCredits) { _, on in
            if on { social.openCredits = false; CreditManager.shared.showOutOfCredits = true }
        }
        .alert(handoff.outcome?.title ?? "", isPresented: Binding(
            get: { handoff.outcome != nil }, set: { if !$0 { handoff.outcome = nil } }),
            presenting: handoff.outcome) { outcome in
            if outcome.canOpen {
                Button("Open Instagram") { handoff.openInstagram() }
                Button("Later", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { outcome in Text(outcome.message) }
        .modifier(DailyTipAlert(isPresented: $showTip, onReturn: showTipIfDue))
        .alert("Time to post", isPresented: Binding(
            get: { handoff.dueDumpID != nil && allDumps.contains { $0.id == handoff.dueDumpID } },
            set: { if !$0 { handoff.dueDumpID = nil } })) {
            Button("Send to Instagram") { sendDueDump(handoff.dueDumpID) }
            Button("Not now", role: .cancel) {}
        } message: {
            Text(allDumps.first { $0.id == handoff.dueDumpID }?.title ?? "")
        }
        .fullScreenCover(isPresented: $appState.showSettings) {
            SettingsView(isPresented: $appState.showSettings)
        }
        .fullScreenCover(isPresented: $appState.showAISuggest) {
            AISuggestView(isPresented: $appState.showAISuggest, appState: appState)
        }
        .onChange(of: appState.showOnboarding) { _, showing in
            guard !showing else { return }
            tourSeenBuild = appBuild
            tipDay = SocialLogic.localDay()             // the tour is today's lesson
            Task { await TipScheduler.schedule() }      // asks to send the daily tip
        }
    }

    /// A tapped reminder: gather that dump's photos and caption, then hand off.
    private func sendDueDump(_ id: String?) {
        guard let dump = allDumps.first(where: { $0.id == id }) else { return }
        let slides = dump.slides(allPhotos, (try? modelContext.fetch(FetchDescriptor<VideoItem>())) ?? [])
        let caption = DumpCaption.forPosting(dumpID: dump.id, in: modelContext)
        Task { await handoff.send(slides: slides, caption: caption) }
    }

    // MARK: - First-run onboarding (mirror of web Home.tsx `onboardingOpen`)

    private func doneKey(_ uid: String) -> String { "dumpster_onboarding_completed_\(uid)" }

    /// Show the flow for a signed-in user whose profile has no onboarding_completed_at.
    private func decideFirstRun() async {
        guard let uid = auth.userId else { showFirstRun = false; startTourIfNew(); return }
        if UserDefaults.standard.bool(forKey: doneKey(uid)) { startTourIfNew(); return }   // setup already finished here
        guard let p = await OnboardingGate.load() else { return }        // can't tell: never trap the user
        if p.completed { UserDefaults.standard.set(true, forKey: doneKey(uid)); startTourIfNew(); return }
        onboardingHasUsername = p.hasUsername
        withAnimation { showFirstRun = true }
    }

    /// Everyone sees the tour once on this phone, signed in or not.
    private func startTourIfNew() {
        if !tourSeen && !tourAfterAutoGen { appState.showOnboarding = true } else { showTipIfDue() }
    }

    /// One tip per day on open; the notifications cover days the app isn't opened.
    private func showTipIfDue() {
        guard tourSeen, !showFirstRun, !appState.showOnboarding, tipDay != SocialLogic.localDay() else { return }
        tipDay = SocialLogic.localDay()
        showTip = true
        Task { await TipScheduler.schedule() }
    }

    /// Web: save taste, start Auto Gen or an empty dump, stamp onboarding_completed_at, claim referral, then the tour.
    /// The optional phone step follows (AccountGate), on top of the tour.
    private func finishFirstRun(useAI: Bool) {
        if let uid = auth.userId { UserDefaults.standard.set(true, forKey: doneKey(uid)) }
        Task { await ReferralManager.shared.claimAfterOnboarding() }   // sets profiles.onboarding_completed_at, then claims
        withAnimation { showFirstRun = false }
        if useAI {
            tourAfterAutoGen = !tourSeen
            appState.showAISuggest = true
        } else {
            let nextNum = (allDumps.map { $0.num }.max() ?? 0) + 1
            let dump = PhotoDump(num: nextNum, title: "New Dump", photoIDs: [], isAIGenerated: false)
            modelContext.insert(dump)
            try? modelContext.save()
            appState.activeDumpId = dump.id
            startTourIfNew()
        }
    }

    private var dynamicIslandView: some View {
        let screenW = UIScreen.main.bounds.width
        let pillW: CGFloat = isExpanded ? screenW : 126
        let pillH: CGFloat = isExpanded ? 54 : 37
        return Capsule()
            .fill(Color.black)
            .frame(width: pillW, height: pillH)
    }
}

/// Kept out of ContentView's body, which is already at the compiler's limit.
private struct DailyTipAlert: ViewModifier {
    @Binding var isPresented: Bool
    let onReturn: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let tip = DailyTips.today(used: Analytics.usedFeatures)
        content
            .onChange(of: scenePhase) { _, phase in if phase == .active { onReturn() } }
            .alert("Tip of the day", isPresented: $isPresented) { Button("Got it", role: .cancel) {} } message: {
                Text(tip.title + "\n" + tip.body)
            }
    }
}

// MARK: - Color Extension

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - Slidable Segmented Control

/// A custom slidable segmented control for the Dumpstr app.
/// Supports real-time finger tracking and snapping on release.
struct SlidableSegmentedControl: View {
    @Binding var selectedOption: String
    let options: [String]
    let selectionColor: Color
    let unselectionColor: Color
    let textColor: Color

    @State private var buttonWidth: CGFloat = 0
    @State private var currentOffset: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging: Bool = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                // Background Track
                RoundedRectangle(cornerRadius: 12)
                    .fill(unselectionColor)
                    .frame(height: 40)

                // The Pill (Real-time tracking)
                RoundedRectangle(cornerRadius: 10)
                    .fill(selectionColor)
                    .frame(width: buttonWidth - 4, height: 36)
                    .offset(x: currentOffset + dragOffset + 2)
                    // This ensures 1:1 tracking during drag, and spring snapping on release
                    .animation(isDragging ? .interactiveSpring(response: 0.15, dampingFraction: 0.86) : .interactiveSpring(response: 0.3, dampingFraction: 0.7), value: currentOffset + dragOffset)

                // Labels
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { option in
                        Text(option)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(textColor.opacity(selectedOption == option ? 1.0 : 0.4))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.interactiveSpring(response: 0.3, dampingFraction: 0.7)) {
                                    selectedOption = option
                                    updateOffset()
                                }
                            }
                    }
                }
            }
            .frame(height: 40)
            .onAppear {
                buttonWidth = geometry.size.width / CGFloat(options.count)
                updateOffset()
            }
            // THE FIX: Use highPriorityGesture to override parent ScrollViews/Lists
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        dragOffset = value.translation.width
                    }
                    .onEnded { value in
                        isDragging = false
                        let totalOffset = currentOffset + value.translation.width
                        let targetIndex = Int(round(totalOffset / buttonWidth))
                        let clampedIndex = min(max(targetIndex, 0), options.count - 1)
                        
                        withAnimation(.interactiveSpring(response: 0.3, dampingFraction: 0.7)) {
                            selectedOption = options[clampedIndex]
                            dragOffset = 0
                            updateOffset()
                        }
                    }
            )
        }
        .frame(height: 40)
        .onChange(of: selectedOption) { _ in updateOffset() }
    }

    private func updateOffset() {
        if let index = options.firstIndex(of: selectedOption) {
            currentOffset = CGFloat(index) * buttonWidth
        }
    }
}
