import SwiftUI

// Native mirror of client/src/components/PhoneCodeForm.tsx — phone number + texted code,
// shared by sign-in and the verify step. Limits (per phone, 1 hour): 3 codes sent,
// 30s between sends, 3 wrong guesses per code. The server limits sends too.

struct PhoneCodeForm: View {
    /// true = attach the number to the signed-in account; false = sign in with it.
    let adding: Bool
    /// What else the person can do when the send limit is hit.
    let lockedHint: String
    var dark = false

    private static let maxSends = 3, window: TimeInterval = 3600, cooldownSeconds = 30, maxWrong = 3
    private static let sendsKey = "dumpster_otp_sends"

    @State private var phone = ""
    @State private var code = ""
    @State private var onCodeStep = false
    @State private var busy = false
    @State private var error: String?
    @State private var cooldown = 0
    @State private var wrong = 0
    @State private var sends = PhoneCodeForm.recentSends()
    // Adding a number that another account already owns.
    @State private var inUse = false
    @State private var reported = false

    private var locked: Bool { sends.count >= Self.maxSends }
    private var ink: Color { dark ? Color(hex: "#E8E8E8") : .black }
    private var fieldFill: Color { dark ? Color(hex: "#141414") : .white }
    private var line: Color { dark ? Color(hex: "#2A2A2A") : Color.black.opacity(0.15) }

    /// US numbers by default: 10 digits -> +1XXXXXXXXXX; anything starting with + is used as typed.
    private static func e164(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let d = t.filter { $0.isASCII && $0.isNumber }
        if t.hasPrefix("+") { return "+" + d }
        if d.count == 11 && d.hasPrefix("1") { return "+" + d }
        return d.count == 10 ? "+1" + d : nil
    }

    private static func recentSends() -> [Double] {
        let all = UserDefaults.standard.array(forKey: sendsKey) as? [Double] ?? []
        return all.filter { Date().timeIntervalSince1970 - $0 < window }
    }

    var body: some View {
        VStack(spacing: 10) {
            if inUse {
                inUseNotice
            } else if locked && !onCodeStep {
                note("Too many codes requested. Try again in about \(minutesLeft) min. \(lockedHint)")
            } else {
                form
            }
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .task(id: cooldown) {
            guard cooldown > 0 else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { cooldown -= 1 }
        }
    }

    private var minutesLeft: Int {
        max(1, Int(((sends.first ?? 0) + Self.window - Date().timeIntervalSince1970) / 60 + 0.99))
    }

    @ViewBuilder
    private var form: some View {
        field("Phone number", text: $phone)
            .keyboardType(.phonePad)
            .textContentType(.telephoneNumber)
            .disabled(onCodeStep || busy)
        if onCodeStep {
            field("6-digit code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .disabled(busy)
                .onChange(of: code) { _, v in code = String(v.filter(\.isNumber).prefix(6)) }
        }
        primary(onCodeStep ? "Verify code" : "Text me a code",
                enabled: onCodeStep ? code.count == 6 : phone.trimmingCharacters(in: .whitespaces).count >= 10) {
            Task { if onCodeStep { await verify() } else { await send() } }
        }
        if !onCodeStep {
            VStack(spacing: 3) {
                Text("By tapping Text me a code you agree to receive a one-time security code by text from Chamillion Collective. Standard message and data rates may apply. Reply STOP to opt out, HELP for help.")
                HStack(spacing: 4) {
                    Link("Terms", destination: URL(string: "https://dumpstr.chamillioncollective.com/terms")!)
                    Text("and")
                    Link("Privacy Policy", destination: URL(string: "https://dumpstr.chamillioncollective.com/privacy")!)
                }
            }
            .font(.system(size: 11))
            .foregroundColor(ink.opacity(0.55))
            .multilineTextAlignment(.center)
        } else {
            HStack {
                linkButton(cooldown > 0 ? "Resend code in \(cooldown)s" : locked ? "No more resends" : "Resend code") {
                    Task { await send() }
                }
                .disabled(busy || cooldown > 0 || locked)
                .opacity(cooldown > 0 || locked ? 0.5 : 1)
                Spacer()
                linkButton("Wrong number? Change it") { onCodeStep = false; code = ""; error = nil }
            }
            if locked {
                Text("Code limit reached. \(lockedHint)").font(.system(size: 12)).foregroundColor(ink.opacity(0.55))
            }
        }
        if let error {
            Text(error).font(.system(size: 12)).foregroundColor(.red).multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var inUseNotice: some View {
        note("That number is already linked to another Dumpstr account. If it's yours, send this to us and we'll match it to this account.")
        primary(reported ? "Sent. We'll sort it out." : "This is my number: send to support", enabled: !reported) {
            SupabaseBugMirror.mirror(
                message: "Can't verify phone: number already used by another account. Number: \(Self.e164(phone) ?? phone). User says it is theirs; link or free it for their signed-in account.",
                email: AuthManager.shared.userEmail, jwt: AuthManager.shared.jwt, screenshot: nil)
            reported = true
        }
        linkButton("Use a different number") { inUse = false; onCodeStep = false; phone = ""; error = nil }
    }

    private func send() async {
        error = nil
        guard let number = Self.e164(phone) else { error = "Enter a valid phone number, like 404 555 1234."; return }
        sends = Self.recentSends()
        guard !locked else { return }
        busy = true
        let failure = await AuthManager.shared.sendPhoneCode(number, adding: adding)
        busy = false
        if let failure {
            if adding && failure.range(of: "already|registered|exists|in use|taken", options: [.regularExpression, .caseInsensitive]) != nil {
                inUse = true
            } else {
                error = failure
            }
            return
        }
        sends = Self.recentSends() + [Date().timeIntervalSince1970]
        UserDefaults.standard.set(sends, forKey: Self.sendsKey)
        code = ""
        wrong = 0
        cooldown = Self.cooldownSeconds
        onCodeStep = true
    }

    private func verify() async {
        guard let number = Self.e164(phone) else { return }
        error = nil
        busy = true
        let ok = await AuthManager.shared.verifyPhoneCode(number, code: code, adding: adding)
        busy = false
        if ok { return }   // the session change closes whatever is showing this form
        wrong += 1
        code = ""
        if wrong >= Self.maxWrong {
            onCodeStep = false
            error = "Too many wrong codes. Request a new code."
        } else {
            error = "That code didn't work (\(Self.maxWrong - wrong) tries left)."
        }
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.system(size: 16))
            .foregroundColor(ink)
            .padding()
            .background(fieldFill)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(line, lineWidth: 1))
    }

    private func primary(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(dark ? .black : .white) }
                Text(title).font(.system(size: 15, weight: .bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(dark ? Theme.gold : .black)
            .foregroundColor(dark ? .black : .white)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .opacity(enabled && !busy ? 1 : 0.4)
        }
        .disabled(!enabled || busy)
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.system(size: 12)).foregroundColor(ink.opacity(0.55))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(ink.opacity(0.85))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fieldFill)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(line, lineWidth: 1))
    }
}
