import SwiftUI
import AuthenticationServices

// MARK: - Sign-In View
//
// Passwordless sign-in: email code, text code, Apple, or Google (NATIVE_PORT.md §8).
// Password-based auth is PROHIBITED.

struct SignInView: View {
    @ObservedObject private var auth = AuthManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var code = ""
    @State private var appleNonce = ""
    @State private var usePhone = false
    @FocusState private var emailFocused: Bool
    @FocusState private var codeFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            ZStack {
                HStack {
                    Button(action: { dismiss() }) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.black)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.black.opacity(0.05)))
                    }
                    Spacer()
                }
                Text("Log in")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.black)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            ScrollView {
                if auth.magicLinkSent {
                    // Code entry — the email link often opens in the mail app's own
                    // browser instead of handing off to us, so the 6-digit code from
                    // the same email is the reliable way to finish signing in.
                    VStack(spacing: 16) {
                        Image(systemName: "envelope.badge.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.black.opacity(0.6))
                        Text("Check your email")
                            .font(.headline)
                            .foregroundColor(.black)
                        Text("Enter the 6-digit code we sent to\n\(email)")
                            .font(.subheadline)
                            .foregroundColor(.black.opacity(0.55))
                            .multilineTextAlignment(.center)
                        Text("Can't find it? Check your spam or junk folder.")
                            .font(.footnote)
                            .foregroundColor(.black.opacity(0.55))
                            .multilineTextAlignment(.center)

                        TextField("123456", text: $code)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .focused($codeFocused)
                            .font(.system(size: 28, weight: .semibold, design: .monospaced))
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(.black)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.black.opacity(0.15), lineWidth: 1)
                            )
                            .onChange(of: code) { _, newValue in
                                let digits = newValue.filter(\.isNumber)
                                code = String(digits.prefix(6))
                                if code.count == 6 { verifyCode() }
                            }

                        if let err = auth.authError {
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.red)
                        }

                        if auth.isSigningIn {
                            ProgressView().progressViewStyle(.circular)
                        }

                        Button("Use a different email") {
                            auth.magicLinkSent = false
                            auth.authError = nil
                            email = ""
                            code = ""
                        }
                        .font(.footnote)
                        .foregroundColor(.black.opacity(0.45))
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 40)
                    .onAppear { codeFocused = true }
                } else if usePhone {
                    VStack(spacing: 14) {
                        PhoneCodeForm(adding: false, lockedHint: "Or go back and continue with Google or Apple.")
                        Button("Use email, Apple or Google instead") { usePhone = false }
                            .font(.footnote)
                            .foregroundColor(.black.opacity(0.5))
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Email")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.black)

                        TextField("your@email.com", text: $email)
                            .keyboardType(.emailAddress)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .focused($emailFocused)
                            .padding()
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(.black)
                            .font(.system(size: 16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.black.opacity(0.15), lineWidth: 1)
                            )

                        Text("We'll email you a code to sign in.")
                            .font(.system(size: 13))
                            .foregroundColor(.black.opacity(0.5))

                        if let err = auth.authError {
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.red)
                        }

                        Button(action: sendLink) {
                            HStack {
                                if auth.isSigningIn {
                                    ProgressView()
                                        .progressViewStyle(.circular)
                                        .scaleEffect(0.85)
                                        .tint(.white)
                                } else {
                                    Text("Continue")
                                        .font(.system(size: 16, weight: .semibold))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(isValidEmail ? Color.black : Color.black.opacity(0.15))
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .disabled(!isValidEmail || auth.isSigningIn)
                        .padding(.top, 20)

                        HStack {
                            Rectangle().fill(Color.black.opacity(0.1)).frame(height: 1)
                            Text("Or").font(.system(size: 14)).foregroundColor(.black.opacity(0.4))
                            Rectangle().fill(Color.black.opacity(0.1)).frame(height: 1)
                        }
                        .padding(.vertical, 20)

                        SignInWithAppleButton(.continue) { request in
                            emailFocused = false
                            appleNonce = AuthManager.newNonce()
                            request.requestedScopes = [.email]
                            request.nonce = AuthManager.sha256(appleNonce)
                        } onCompletion: { result in
                            Task { await auth.signInWithApple(result, nonce: appleNonce) }
                        }
                        .signInWithAppleButtonStyle(.black)
                        .frame(height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.bottom, 10)
                        .disabled(auth.isSigningIn)

                        Button(action: signInWithGoogle) {
                            HStack(spacing: 10) {
                                Text("G")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(.black)
                                Text("Continue with Google")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.black)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.black.opacity(0.15), lineWidth: 1)
                            )
                        }
                        .disabled(auth.isSigningIn)

                        Button { auth.authError = nil; usePhone = true } label: {
                            Label("Continue with phone", systemImage: "phone.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.black.opacity(0.15), lineWidth: 1))
                        }
                        .padding(.top, 2)
                        .disabled(auth.isSigningIn)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
                }
            }

            Spacer()

            VStack(spacing: 2) {
                Text("By continuing you agree to Dumpstr's")
                    .foregroundColor(.black.opacity(0.4))
                HStack(spacing: 4) {
                    Link("Terms of Service", destination: URL(string: "https://dumpstr.chamillioncollective.com/terms")!)
                    Text("and").foregroundColor(.black.opacity(0.4))
                    Link("Privacy Policy", destination: URL(string: "https://dumpstr.chamillioncollective.com/privacy")!)
                }
            }
            .font(.caption2)
            .multilineTextAlignment(.center)
            .padding(.bottom, 24)
        }
        .background(Color(white: 0.97).ignoresSafeArea())
        .onAppear { emailFocused = true }
        .onChange(of: auth.isSignedIn) { _, signedIn in
            if signedIn { dismiss() }
        }
    }

    private var isValidEmail: Bool {
        let e = email.trimmingCharacters(in: .whitespaces)
        return e.contains("@") && e.contains(".")
    }

    private func sendLink() {
        let trimmed = email.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        emailFocused = false
        Task { await auth.sendMagicLink(email: trimmed) }
    }

    private func signInWithGoogle() {
        emailFocused = false
        Task { await auth.signInWithGoogle() }
    }

    private func verifyCode() {
        codeFocused = false
        Task { await auth.verifyEmailCode(email: email, code: code) }
    }
}


// MARK: - Signed-out screen
//
// Lee's rule: nothing happens until the person makes an account (no demo library to add photos to).

struct SignedOutWall: View {
    @State private var showSignIn = false
    private let gold = Color(red: 0.784, green: 0.663, blue: 0.431)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Spacer()
                Text("DUMPSTR")
                    .font(.system(size: 34, weight: .black)).tracking(8).foregroundColor(gold)
                Text("Turn your camera roll into Instagram photo dumps.")
                    .font(.system(size: 15)).foregroundColor(.white.opacity(0.7))
                    .multilineTextAlignment(.center).padding(.horizontal, 40)
                Spacer()
                Button { showSignIn = true } label: {
                    Text("Create your account")
                        .font(.system(size: 16, weight: .heavy)).foregroundColor(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(gold).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Button("I already have an account") { showSignIn = true }
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                    .padding(.top, 4)
                Text("Your account keeps your photos, dumps and AI in one place.")
                    .font(.system(size: 11)).foregroundColor(.white.opacity(0.35))
                    .multilineTextAlignment(.center).padding(.top, 6).padding(.bottom, 24)
            }
            .padding(.horizontal, 28)
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showSignIn) { SignInView() }
    }
}
