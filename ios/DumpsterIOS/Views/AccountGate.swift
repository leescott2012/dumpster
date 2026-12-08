import SwiftUI
import Combine

// Native mirror of client/src/components/PhoneGate.tsx and PinGate.tsx.
//
// Shown in its own window so it covers every sheet and full-screen page underneath.
// Every screen here has a way out (skip or sign out).

@MainActor
final class AccountGate: ObservableObject {
    static let shared = AccountGate()

    enum Screen { case locked, phone, choosePin }

    @Published private(set) var screen: Screen?
    private var window: UIWindow?
    private var unlocked = false        // lasts until the app closes, or 5 minutes in the background
    private var leaving = false
    private var hiddenAt: Date?
    private var watching: Set<AnyCancellable> = []

    private static let relockAfter: TimeInterval = 5 * 60
    static func phoneSkipKey(_ uid: String) -> String { "dumpster_phone_skip_\(uid)" }
    static func pinDismissKey(_ uid: String) -> String { "dumpster_pin_setup_dismissed_\(uid)" }

    func start() {
        guard watching.isEmpty else { return }
        let center = NotificationCenter.default
        AuthManager.shared.$session.map { _ in () }
            .merge(with: center.publisher(for: UserDefaults.didChangeNotification).map { _ in () },
                   center.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &watching)
        center.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.hiddenAt = Date() }
            .store(in: &watching)
        center.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                guard let self, let hidden = self.hiddenAt else { return }
                if Date().timeIntervalSince(hidden) > Self.relockAfter { self.unlocked = false }
                self.hiddenAt = nil
                self.refresh()
            }
            .store(in: &watching)
        refresh()
    }

    private func wanted() -> Screen? {
        guard !leaving, let session = AuthManager.shared.session, let phone = session.phone else { return nil }
        let uid = session.userId
        let d = UserDefaults.standard
        if !phone.isEmpty && PinLock.hasPin(uid) { return unlocked ? nil : .locked }
        // Offers wait until first-run setup is finished (same key ContentView writes).
        guard d.bool(forKey: "dumpster_onboarding_completed_\(uid)") else { return nil }
        if phone.isEmpty { return d.bool(forKey: Self.phoneSkipKey(uid)) ? nil : .phone }
        return d.bool(forKey: Self.pinDismissKey(uid)) ? nil : .choosePin
    }

    private func refresh() {
        let next = wanted()
        if next == nil {
            guard let w = window else { screen = nil; return }
            w.isHidden = true
            window = nil
            screen = nil
            w.windowScene?.windows.first { $0 !== w && !$0.isHidden }?.makeKey()
            return
        }
        if window == nil {
            // No scene yet at very early launch: didBecomeActive calls back.
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert
            w.overrideUserInterfaceStyle = .dark
            w.rootViewController = UIHostingController(rootView: AccountGateView())
            w.makeKeyAndVisible()
            window = w
        }
        if screen != next { screen = next }
    }

    func didUnlock() {
        unlocked = true
        refresh()
    }

    /// "Forgot PIN" and 5 wrong tries: drop the PIN and go back to a full code sign-in.
    func signOut(forgettingPinFor uid: String? = nil) {
        leaving = true
        if let uid { PinLock.remove(uid) }
        refresh()
        Task {
            await AuthManager.shared.signOut()
            leaving = false
            refresh()
        }
    }
}

private struct AccountGateView: View {
    @ObservedObject private var gate = AccountGate.shared

    var body: some View {
        switch gate.screen {
        case .locked: PinUnlockView()
        case .phone: PhoneGateView()
        case .choosePin: PinSetupView()
        case nil: Color.clear
        }
    }
}

// MARK: - Verify your phone (optional)

private struct PhoneGateView: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.9).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text("Verify your phone").font(.system(size: 18, weight: .heavy)).foregroundColor(.white)
                        Text("OPTIONAL").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.gold)
                    }
                    Text("Optional: add a phone number to keep your account secure. We'll text you a 6-digit code. You can skip this and use the app without it.")
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: "#8A8A8A"))
                    PhoneCodeForm(adding: true, lockedHint: "Sign out below and sign in a different way, or try again later.", dark: true)
                    Button {
                        if let uid = AuthManager.shared.userId {
                            UserDefaults.standard.set(true, forKey: AccountGate.phoneSkipKey(uid))
                        }
                    } label: {
                        Text("Skip for now")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(hex: "#E8E8E8"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color(hex: "#1A1A1A"))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: "#2A2A2A")))
                    }
                    Button("Sign out") { AccountGate.shared.signOut() }
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: "#8A8A8A"))
                        .frame(maxWidth: .infinity)
                }
                .padding(24)
                .background(Color(hex: "#0E0E0E"))
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color(hex: "#2A2A2A")))
                .frame(maxWidth: 380)
                .padding(24)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical, alignment: .center)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

// MARK: - PIN

private struct PinPad<Footer: View>: View {
    let title: String
    var subtitle: String?
    let error: String?
    var disabled = false
    let onDigits: (String) -> Void
    @ViewBuilder let footer: Footer

    @State private var digits = ""

    var body: some View {
        ZStack {
            Color(hex: "#0A0A0A").ignoresSafeArea()
            VStack(spacing: 18) {
                Text(title).font(.system(size: 20, weight: .heavy)).foregroundColor(.white)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: "#8A8A8A"))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                }
                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { i in
                        Circle()
                            .fill(i < digits.count ? Theme.gold : .clear)
                            .overlay(Circle().stroke(Theme.gold, lineWidth: 1.5))
                            .frame(width: 14, height: 14)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("\(digits.count) of 4 digits entered")
                Text(error ?? " ").font(.system(size: 12)).foregroundColor(.red).frame(minHeight: 18)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(72), spacing: 14), count: 3), spacing: 14) {
                    ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"], id: \.self) { key in
                        if key.isEmpty {
                            Color.clear.frame(width: 72, height: 72)
                        } else {
                            Button { press(key) } label: {
                                Text(key)
                                    .font(.system(size: key == "⌫" ? 20 : 26))
                                    .foregroundColor(.white)
                                    .frame(width: 72, height: 72)
                                    .background(Circle().fill(Color(hex: "#141414")))
                                    .overlay(Circle().stroke(Color(hex: "#2A2A2A")))
                            }
                            .accessibilityLabel(key == "⌫" ? "Delete" : key)
                        }
                    }
                }
                .opacity(disabled ? 0.4 : 1)
                .disabled(disabled)
                footer
            }
            .padding(24)
        }
    }

    private func press(_ key: String) {
        if key == "⌫" { digits = String(digits.dropLast()); return }
        digits += key
        guard digits.count == 4 else { return }
        let entered = digits
        digits = ""
        onDigits(entered)
    }
}

private struct PinUnlockView: View {
    @State private var error: String?
    @State private var wait = 0

    var body: some View {
        PinPad(title: "Enter your PIN",
               error: wait > 0 ? "Too many tries. Wait \(wait)s." : error,
               disabled: wait > 0,
               onDigits: check) {
            Button("Forgot PIN? Sign in with a code") {
                AccountGate.shared.signOut(forgettingPinFor: AuthManager.shared.userId)
            }
            .font(.system(size: 12))
            .foregroundColor(Color(hex: "#8A8A8A"))
            .padding(.top, 8)
        }
        .task(id: wait) {
            guard wait > 0 else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { wait -= 1 }
        }
    }

    private func check(_ pin: String) {
        guard let uid = AuthManager.shared.userId else { return }
        switch PinLock.verify(pin, for: uid) {
        case .ok:
            AccountGate.shared.didUnlock()
        case .signOut:
            AccountGate.shared.signOut(forgettingPinFor: uid)
        case .wrong(let remaining, let seconds):
            wait = seconds
            error = "Wrong PIN. \(remaining) tries left."
        }
    }
}

private struct PinSetupView: View {
    @State private var first: String?
    @State private var error: String?

    var body: some View {
        PinPad(title: first == nil ? "Set a 4-digit PIN" : "Confirm your PIN",
               subtitle: first == nil ? "Unlock Dumpstr quickly on this device. You'll still use a code to sign in on a new device." : nil,
               error: error,
               onDigits: entered) {
            Button("Not now") {
                if let uid = AuthManager.shared.userId {
                    UserDefaults.standard.set(true, forKey: AccountGate.pinDismissKey(uid))
                }
            }
            .font(.system(size: 12))
            .foregroundColor(Color(hex: "#8A8A8A"))
            .padding(.top, 8)
        }
    }

    private func entered(_ pin: String) {
        guard let chosen = first else { first = pin; error = nil; return }
        guard pin == chosen else { first = nil; error = "PINs didn't match. Try again."; return }
        guard let uid = AuthManager.shared.userId else { return }
        AccountGate.shared.didUnlock()   // before saving, so the new PIN doesn't lock straight away
        PinLock.set(pin, for: uid)
    }
}
