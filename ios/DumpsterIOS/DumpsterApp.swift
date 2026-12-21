import SwiftUI
import SwiftData
import UserNotifications

@main
struct DumpsterApp: App {

    @State private var showRecoveryAlert = false
    @ObservedObject private var credits = CreditManager.shared
    @ObservedObject private var auth = AuthManager.shared
    @ObservedObject private var library: Library

    init() {
        CrashReporter.shared.start()
        // Set before launch finishes, so a reminder that opens the app is delivered.
        UNUserNotificationCenter.current().delegate = InstagramHandoff.shared
        _library = ObservedObject(wrappedValue: Library.shared)
    }

    var body: some Scene {
        WindowGroup {
            // Nothing in the app works without an account: signed out people see only the sign-up screen.
            Group {
                if auth.isSignedIn { ContentView() } else { SignedOutWall() }
            }
                .ignoresSafeArea()
                .environmentObject(AuthManager.shared)
                .modelContainer(library.container)
                .id(ObjectIdentifier(library.container))   // another account: rebuild the screen on its library
                // Handle Supabase magic link deep link:
                // dumpster://auth/callback?token_hash=...&type=magiclink
                .onOpenURL { url in
                    ReferralManager.shared.capture(url: url)
                    if url.scheme == "dumpster", url.host == "auth" {
                        Task { await AuthManager.shared.handleCallback(url: url) }
                    }
                }
                // Seed default captions on first install (deterministic IDs — no duplicates)
                .sheet(isPresented: $credits.showOutOfCredits) { PaywallView().presentationDetents([.large]) }
                .alert("Local data was reset", isPresented: $showRecoveryAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Your on-device library couldn't be opened after an update. If you're signed in, your synced data will come back from your account.")
                }
                // Runs at launch when signed in, and again whenever the account changes.
                .task(id: auth.userId) {
                    if let userId = auth.userId {
                        await CloudLibrary.pull(userId: userId, context: library.container.mainContext)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    TapHaptics.shared.install()
                    CloudSync.shared.kick()
                }
                .task {
                    CloudSync.shared.start()   // photos and dumps match the account, so the website shows the same
                    TapHaptics.shared.install()
                    AccountGate.shared.start()   // optional phone step + PIN lock
                    showRecoveryAlert = library.didRecoverStore
                    AIProfileSync.shared.seedIfNeeded(context: library.container.mainContext)
                    // Dashboard DAU — fire once per launch when already signed in
                    // (fresh sign-ins fire from AuthManager.handleCallback instead).
                    if AuthManager.shared.isSignedIn { Analytics.track(.sessionStart) }
                    // Pull the AI profile now, so a later save here can't overwrite newer cloud data.
                    await AuthManager.shared.refreshIfStale()
                    if let userId = AuthManager.shared.userId, let jwt = AuthManager.shared.jwt {
                        await AIProfileSync.shared.syncOnSignIn(userId: userId, jwt: jwt)
                    }
                }
        }
        .modelContainer(library.container)
    }
}
