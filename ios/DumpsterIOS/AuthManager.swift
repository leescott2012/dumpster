import Foundation
import SwiftUI
import Security
import AuthenticationServices
import CryptoKit

// MARK: - Auth Manager
//
// Manages Supabase sign-in via magic link (email OTP) and OAuth (Google).
// Stores the session in the iOS Keychain.
//
// Security rules (NATIVE_PORT.md §8):
// - userId is NEVER read from request bodies — always pulled from the stored JWT.
// - Password-based auth is PROHIBITED. Only magic link / OAuth / passwordless.
// - EXIF GPS data is never logged or sent to Sentry.

/// Anchors the system OAuth browser sheet to the app's key window.
private final class WebAuthContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

@MainActor
final class AuthManager: ObservableObject {

    // MARK: - Singleton
    static let shared = AuthManager()

    // MARK: - Published
    @Published private(set) var session: SupabaseSession?
    @Published var isSigningIn = false
    @Published var magicLinkSent = false
    @Published var authError: String?

    var isSignedIn: Bool { session != nil }
    var userId: String? { session?.userId }
    var userEmail: String? { session.flatMap { $0.email.isEmpty ? nil : $0.email } }
    /// What to call the account on screen: its email, else its phone number.
    var accountName: String? { userEmail ?? session?.phone.flatMap { $0.isEmpty ? nil : "+" + $0 } }
    var jwt: String? { session?.accessToken }

    // MARK: - Keychain keys
    private static let keychainService = "com.leescott.dumpster.ios.auth"
    private static let sessionKey = "supabase_session"

    // MARK: - OAuth
    private let webAuthContextProvider = WebAuthContextProvider()
    private var webAuthSession: ASWebAuthenticationSession?
    private var refreshTask: Task<Void, Never>?

    private init() {
        // Restore persisted session on launch
        session = loadSessionFromKeychain()
        // Access tokens expire after about an hour: renew at launch, then watch for it.
        // The sleep counts time spent in the background, so this also fires on return.
        Task {
            await silentRefresh()
            while true {
                try? await Task.sleep(for: .seconds(60))
                await refreshIfStale()
            }
        }
    }

    // MARK: - Magic Link Sign-In

    /// Step 1: request a magic link for `email`. Shows spinner while sending.
    func sendMagicLink(email: String) async {
        isSigningIn = true
        authError = nil
        defer { isSigningIn = false }
        do {
            try await SupabaseClient.shared.sendMagicLink(email: email)
            magicLinkSent = true
        } catch {
            authError = error.localizedDescription
        }
    }

    /// Step 2: called from onOpenURL when the app receives `dumpster://auth/callback?token_hash=...`.
    func handleCallback(url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let tokenHash = components.queryItems?.first(where: { $0.name == "token_hash" })?.value
        else { return }

        isSigningIn = true
        authError = nil
        defer { isSigningIn = false }

        do {
            let newSession = try await SupabaseClient.shared.verifyOTP(tokenHash: tokenHash)
            await completeSignIn(newSession)
        } catch {
            authError = error.localizedDescription
            CrashReporter.shared.capture(error, tags: ["action": "magic_link_callback"])
        }
    }

    /// Alternative to the deep-link callback: user types the 6-digit code from the
    /// email instead of tapping the link (mail apps often open links in an in-app
    /// browser instead of handing off to us, so the code is the reliable path).
    func verifyEmailCode(email: String, code: String) async {
        isSigningIn = true
        authError = nil
        defer { isSigningIn = false }

        do {
            let newSession = try await SupabaseClient.shared.verifyEmailOTP(email: email, token: code)
            await completeSignIn(newSession)
        } catch {
            authError = error.localizedDescription
            CrashReporter.shared.capture(error, tags: ["action": "email_code_verify"])
        }
    }

    // MARK: - Phone code (web: AuthContext.tsx)

    /// Codes are requested through the website's /api/otp-send so its 3-per-hour limit holds.
    /// `adding` attaches the number to the signed-in account. Returns an error message, or nil.
    func sendPhoneCode(_ phone: String, adding: Bool) async -> String? {
        var req = URLRequest(url: LLMService.ServerAI.baseURL.appendingPathComponent("api/otp-send"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if adding {
            await refreshIfStale()
            guard let jwt else { return "Please sign in again." }
            req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["channel": "phone", "identifier": phone, "mode": adding ? "add" : "signin"])
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return "Network error. Try again." }
        if (resp as? HTTPURLResponse)?.statusCode == 200 { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? "Could not send the code."
    }

    /// false = the code didn't work.
    func verifyPhoneCode(_ phone: String, code: String, adding: Bool) async -> Bool {
        authError = nil
        do {
            let new = try await SupabaseClient.shared.verifyPhoneOTP(phone: phone, token: code, type: adding ? "phone_change" : "sms")
            if !adding {
                await completeSignIn(new)
            } else if new.userId == userId {
                session = new
                saveSessionToKeychain(new)
            }
            return true
        } catch {
            return false
        }
    }

    private func completeSignIn(_ newSession: SupabaseSession) async {
        Library.shared.activate(newSession.userId)   // before anything reads or syncs
        session = newSession
        saveSessionToKeychain(newSession)
        magicLinkSent = false

        await AIProfileSync.shared.syncOnSignIn(userId: newSession.userId,
                                                jwt: newSession.accessToken)
        CrashReporter.shared.setUser(id: newSession.userId)
        Analytics.track(.sessionStart)
    }

    // MARK: - Sign in with Apple (App Review 4.8: required alongside Google)

    /// A fresh random value per attempt; Apple gets its hash, Supabase gets the original.
    static func newNonce() -> String { UUID().uuidString + UUID().uuidString }
    static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func signInWithApple(_ result: Result<ASAuthorization, Error>, nonce: String) async {
        authError = nil
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            authError = "Apple sign-in didn't finish. Try again."
            CrashReporter.shared.capture(error, tags: ["action": "apple_sign_in"])
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken,
                  let token = String(data: data, encoding: .utf8) else {
                authError = "Apple sign-in didn't return a token. Try again."
                return
            }
            isSigningIn = true
            defer { isSigningIn = false }
            do {
                await completeSignIn(try await SupabaseClient.shared.signInWithIdToken(provider: "apple", idToken: token, nonce: nonce))
            } catch {
                authError = error.localizedDescription
                CrashReporter.shared.capture(error, tags: ["action": "apple_sign_in"])
            }
        }
    }

    // MARK: - Google Sign-In (OAuth via system browser sheet)

    /// Opens Google's sign-in page in a system browser sheet, then completes the
    /// same way handleCallback does for magic link. No Google SDK / client ID
    /// needed on our end — Supabase already brokers Google OAuth (same config
    /// web's AuthContext.tsx uses).
    func signInWithGoogle() async {
        guard let authorizeURL = SupabaseClient.shared.oauthAuthorizeURL(provider: "google") else {
            authError = "Could not build Google sign-in URL."
            return
        }

        isSigningIn = true
        authError = nil
        defer { isSigningIn = false }

        do {
            let callbackURL = try await startWebAuth(url: authorizeURL)
            let newSession = try await SupabaseClient.shared.session(fromOAuthCallback: callbackURL)
            await completeSignIn(newSession)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // User dismissed the sheet — not a real error, stay quiet.
        } catch {
            authError = error.localizedDescription
            CrashReporter.shared.capture(error, tags: ["action": "google_oauth"])
        }
    }

    private func startWebAuth(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: "dumpster") { [weak self] callbackURL, error in
                self?.webAuthSession = nil
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else {
                    continuation.resume(throwing: error ?? SupabaseClient.SupabaseError.decodeFailed("No callback URL."))
                }
            }
            authSession.presentationContextProvider = webAuthContextProvider
            authSession.prefersEphemeralWebBrowserSession = false
            webAuthSession = authSession
            authSession.start()
        }
    }

    // MARK: - Sign Out

    func signOut() async {
        let token = jwt
        // This phone first: a bad connection must never keep someone stuck signed in (PIN lock's way out).
        session = nil
        deleteSessionFromKeychain()
        CrashReporter.shared.setUser(id: nil)
        if let token { await SupabaseClient.shared.signOut(jwt: token) }
    }

    // MARK: - Token Refresh

    /// Renews the sign-in when it has under 5 minutes left. Safe to call often.
    func refreshIfStale() async {
        guard let token = session?.accessToken, AILogic.secondsLeft(token) < 300 else { return }
        await silentRefresh()
    }

    /// Silently refresh using the stored refresh token.
    func silentRefresh() async {
        // One at a time: each refresh token works only once.
        if let refreshTask { return await refreshTask.value }
        guard let stored = session else { return }
        let task = Task {
            do {
                let refreshed = try await SupabaseClient.shared.refreshSession(refreshToken: stored.refreshToken)
                guard session?.refreshToken == stored.refreshToken else { return }   // signed out meanwhile
                session = refreshed
                saveSessionToKeychain(refreshed)
            } catch SupabaseClient.SupabaseError.httpError(let code, _) where [400, 401, 403].contains(code) {
                // The server rejected the sign-in itself, so it is dead.
                guard session?.refreshToken == stored.refreshToken else { return }
                session = nil
                deleteSessionFromKeychain()
            } catch {
                // Offline or server trouble: stay signed in and try again later.
            }
        }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    // MARK: - Keychain persistence

    private func saveSessionToKeychain(_ s: SupabaseSession) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.sessionKey,
        ]
        SecItemDelete(query as CFDictionary)
        let attrs = query.merging([kSecValueData: data]) { $1 }
        SecItemAdd(attrs as CFDictionary, nil)
    }

    private func loadSessionFromKeychain() -> SupabaseSession? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.sessionKey,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let session = try? JSONDecoder().decode(SupabaseSession.self, from: data)
        else { return nil }
        return session
    }

    private func deleteSessionFromKeychain() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.sessionKey,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
