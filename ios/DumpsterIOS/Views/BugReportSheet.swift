import SwiftUI
import PhotosUI
import SwiftData

// MARK: - Bug Report Sheet (NATIVE_PORT.md §2)
//
// iOS equivalent of BugReportButton.tsx on web.
// Sends feedback to Sentry via the Envelope API — no SPM package required.
//
// To upgrade to the full Sentry SDK later:
//   1. Add https://github.com/getsentry/sentry-cocoa via Xcode → Package Dependencies
//   2. In CrashReporter.start(), uncomment the SentrySDK.start block with the DSN below
//   3. Replace SentryFeedback.submit() here with SentrySDK.capture(userFeedback:)
//   4. Delete the sendViaEnvelope() helper below

// MARK: - Feedback floating button

struct BugReportButton: View {
    @State private var showSheet = false

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button {
                    showSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "ladybug")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Report")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.75))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                }
                .padding(.trailing, 12)
                .padding(.bottom, 44) // above home indicator
            }
        }
        .sheet(isPresented: $showSheet) {
            BugReportSheet(isPresented: $showSheet)
                .presentationDetents([.medium])
        }
    }
}

// MARK: - Valet pop-up button
//
// After a new dump is made, a small "Ask Valet" button slides in, bobs up and down and shakes.
// It leaves by itself after a few seconds, or when swiped away. Tap it to open Valet on that dump.

struct ValetNudge: View {
    @ObservedObject var appState: AppState
    @Query(sort: \PhotoDump.num) private var dumps: [PhotoDump]

    @State private var targetID: String?
    @State private var visible = false
    @State private var drag: CGSize = .zero
    @State private var angle = 0.0
    @State private var bob = false
    @State private var hideTask: Task<Void, Never>?

    private let gold = Color(red: 0.784, green: 0.663, blue: 0.431)
    private static let stayFor: UInt64 = 7_000_000_000

    /// Another screen is in charge: stay out of the way.
    private var busy: Bool {
        appState.showOnboarding || appState.showFileCabinet || appState.showAISuggest
            || appState.lightboxPhotoId != nil || appState.cropPhotoId != nil
    }

    var body: some View {
        VStack {
            Spacer()
            HStack {
                if visible && !busy {
                    Button(action: open) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles").font(.system(size: 13, weight: .bold))
                            Text("Ask Valet").font(.system(size: 13, weight: .heavy))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(gold)
                        .clipShape(Capsule())
                        .shadow(color: gold.opacity(0.6), radius: 10)
                    }
                    .rotationEffect(.degrees(angle))
                    .offset(x: drag.width, y: drag.height + (bob ? -8 : 8))
                    .gesture(
                        DragGesture(minimumDistance: 10)
                            .onChanged { drag = $0.translation; hideTask?.cancel() }
                            .onEnded { value in
                                if abs(value.translation.width) > 50 || abs(value.translation.height) > 60 {
                                    swipeAway(value.translation)
                                } else {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { drag = .zero }
                                    scheduleHide()
                                }
                            }
                    )
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .accessibilityLabel("Ask Valet to improve your new dump")
                }
                Spacer()
            }
            .padding(.leading, 12)
            .padding(.bottom, 44)   // same row as the Report button
        }
        .onChange(of: dumps.count) { old, new in
            // Exactly one new dump (not a sync bringing many).
            guard new == old + 1, !busy, let newest = dumps.max(by: { $0.createdAt < $1.createdAt }),
                  Date().timeIntervalSince(newest.createdAt) < 20, !newest.photoIDs.isEmpty else { return }
            present(newest.id)
        }
        .task(id: visible) {
            guard visible else { return }
            while !Task.isCancelled {
                HapticManager.shared.playTick()
                for a in [-9.0, 9, -7, 7, -4, 4, 0] {
                    withAnimation(.easeInOut(duration: 0.07)) { angle = a }
                    try? await Task.sleep(nanoseconds: 70_000_000)
                }
                try? await Task.sleep(nanoseconds: 1_700_000_000)
            }
        }
    }

    private func present(_ id: String) {
        targetID = id
        drag = .zero
        withAnimation(.spring(response: 0.5, dampingFraction: 0.65)) { visible = true }
        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { bob = true }
        HapticManager.shared.playAdded()
        scheduleHide()
    }

    /// Gone after a few seconds with no touch.
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: Self.stayFor)
            if !Task.isCancelled { await MainActor.run { withAnimation(.easeIn(duration: 0.3)) { visible = false } } }
        }
    }

    private func swipeAway(_ t: CGSize) {
        hideTask?.cancel()
        withAnimation(.easeIn(duration: 0.25)) {
            drag = CGSize(width: t.width * 6, height: t.height * 6)
            visible = false
        }
    }

    private func open() {
        hideTask?.cancel()
        appState.valetRequest = targetID
        withAnimation(.easeIn(duration: 0.2)) { visible = false }
    }
}

// MARK: - Report sheet

struct BugReportSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject private var auth = AuthManager.shared
    @State private var message = ""
    @State private var email = ""
    @State private var isSending = false
    @State private var sent = false
    @State private var sendError: String?
    @State private var screenshotItem: PhotosPickerItem?
    @State private var screenshotData: Data?

    private let maxMessage = 1000
    private let maxScreenshotBytes = 5 * 1024 * 1024
    private var isSignedIn: Bool { auth.isSignedIn }
    private var userId: String? { auth.userId }

    var body: some View {
        NavigationStack {
            ZStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("What's going wrong?")
                    .font(.headline)
                    .padding(.top, 4)

                TextEditor(text: $message)
                    .frame(minHeight: 100)
                    .padding(8)
                    .background(Color(.systemGray6))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        Group {
                            if message.isEmpty {
                                Text("Describe the issue...")
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 12)
                                    .padding(.top, 14)
                                    .allowsHitTesting(false)
                            }
                        },
                        alignment: .topLeading
                    )

                PhotosPicker(selection: $screenshotItem, matching: .images) {
                    HStack(spacing: 6) {
                        Image(systemName: "paperclip")
                        Text(screenshotData == nil ? "Attach a screenshot" : "Screenshot attached")
                        if screenshotData != nil {
                            Spacer()
                            Button {
                                screenshotItem = nil
                                screenshotData = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(screenshotData == nil ? .secondary : .primary)
                    .padding(10)
                    .background(Color(.systemGray6))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .onChange(of: screenshotItem) { _, item in
                    Task {
                        guard let item, let data = try? await item.loadTransferable(type: Data.self),
                              data.count <= maxScreenshotBytes else {
                            await MainActor.run { screenshotData = nil }
                            return
                        }
                        await MainActor.run { screenshotData = data }
                    }
                }

                if !auth.isSignedIn {
                    TextField("Email (optional — for follow-up)", text: $email)
                        .keyboardType(.emailAddress)
                        .autocapitalization(.none)
                        .padding(10)
                        .background(Color(.systemGray6))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if let err = sendError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                }

                Button(action: submit) {
                    HStack {
                        if isSending {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .scaleEffect(0.8)
                        } else {
                            Text(sent ? "Sent ✓" : "Send Report")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(sent ? Color.green : Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .disabled(message.trimmingCharacters(in: .whitespaces).isEmpty || isSending || sent)

                Spacer()
            }
            .padding()
            .navigationTitle("Report a Bug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isPresented = false }
                }
            }

            // Centered confirmation — the "Sent ✓" button label alone was easy
            // to miss before the sheet auto-dismissed a moment later.
            if sent {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 40))
                        .foregroundColor(.green)
                    Text("Sent")
                        .font(.headline)
                }
                .padding(24)
                .background(.thickMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 12)
                .transition(.scale.combined(with: .opacity))
            }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: sent)
    }

    private func submit() {
        let trimmed = message.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        isSending = true
        sendError = nil

        Task {
            do {
                try await SentryFeedback.submit(
                    message: trimmed,
                    email: auth.isSignedIn ? (auth.userEmail ?? "") : email,
                    userId: userId,
                    tags: [
                        "source": "in-app-bug-button",
                        "signed_in": isSignedIn ? "true" : "false",
                        "platform": "ios",
                        "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
                    ],
                    screenshot: screenshotData
                )
                // Also mirror to Supabase bug_reports so it shows up in /admin's
                // Bug Inventory -- Sentry alone leaves native reports invisible
                // there, same gap web's BugReportButton.tsx closed. Fire-and-forget:
                // the sheet's confirmation doesn't depend on this succeeding.
                SupabaseBugMirror.mirror(
                    message: trimmed,
                    email: auth.isSignedIn ? auth.userEmail : (email.isEmpty ? nil : email),
                    jwt: auth.jwt,
                    screenshot: screenshotData
                )
                await MainActor.run {
                    isSending = false
                    sent = true
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await MainActor.run { isPresented = false }
            } catch {
                await MainActor.run {
                    isSending = false
                    sendError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Sentry Envelope helper (SDK-free)
//
// Posts to Sentry's Envelope ingestion endpoint using the DSN key directly.
// This is what the JS SDK does under the hood.
// DSN: https://cac00263ad517cfa1ab22990dff35fc2@o4511424233013248.ingest.us.sentry.io/4511424250576896

enum SentryFeedback {

    private static let dsn = "https://cac00263ad517cfa1ab22990dff35fc2@o4511424233013248.ingest.us.sentry.io/4511424250576896"
    private static let projectId = "4511424250576896"
    private static let publicKey = "cac00263ad517cfa1ab22990dff35fc2"

    static func submit(
        message: String,
        email: String = "",
        userId: String? = nil,
        tags: [String: String] = [:],
        screenshot: Data? = nil
    ) async throws {
        let eventId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let timestamp = ISO8601DateFormatter().string(from: Date())

        // Sentry User Feedback event payload
        var feedbackPayload: [String: Any] = [
            "event_id": eventId,
            "timestamp": timestamp,
            "message": message,
            "level": "info",
            "platform": "cocoa",
            "sdk": ["name": "dumpster.ios.manual", "version": "1.0.0"],
        ]
        if !email.isEmpty { feedbackPayload["email"] = email }
        if let uid = userId { feedbackPayload["user"] = ["id": uid, "email": email] }
        if !tags.isEmpty { feedbackPayload["tags"] = tags.map { ["key": $0.key, "value": $0.value] } }

        guard let feedbackData = try? JSONSerialization.data(withJSONObject: feedbackPayload) else {
            throw URLError(.cannotDecodeContentData)
        }

        // Envelope header
        let envelopeHeader: [String: Any] = [
            "event_id": eventId,
            "dsn": dsn,
            "sdk": ["name": "dumpster.ios.manual", "version": "1.0.0"],
        ]
        guard let headerData = try? JSONSerialization.data(withJSONObject: envelopeHeader) else {
            throw URLError(.cannotDecodeContentData)
        }

        // Item header
        let itemHeader: [String: Any] = ["type": "event", "length": feedbackData.count]
        guard let itemHeaderData = try? JSONSerialization.data(withJSONObject: itemHeader) else {
            throw URLError(.cannotDecodeContentData)
        }

        // Assemble envelope: headerLine\nitemHeaderLine\npayloadLine
        var envelope = Data()
        envelope.append(headerData)
        envelope.append(Data("\n".utf8))
        envelope.append(itemHeaderData)
        envelope.append(Data("\n".utf8))
        envelope.append(feedbackData)

        // Optional screenshot — a second envelope item, per
        // https://develop.sentry.dev/sdk/envelopes/#attachment
        // PhotosPicker's Data transferable returns whatever format the source
        // asset actually is (JPEG/PNG/HEIC) — sniff it rather than guessing,
        // same lesson as the web MIME-mismatch bug (JAVASCRIPT-REACT-X).
        if let screenshot {
            let (ext, contentType) = sniffImageFormat(screenshot)
            let attachmentHeader: [String: Any] = [
                "type": "attachment", "length": screenshot.count,
                "filename": "screenshot.\(ext)", "content_type": contentType,
            ]
            if let attachmentHeaderData = try? JSONSerialization.data(withJSONObject: attachmentHeader) {
                envelope.append(Data("\n".utf8))
                envelope.append(attachmentHeaderData)
                envelope.append(Data("\n".utf8))
                envelope.append(screenshot)
            }
        }

        let endpoint = "https://o4511424233013248.ingest.us.sentry.io/api/\(projectId)/envelope/"
        guard let url = URL(string: endpoint) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
        req.setValue("Sentry sentry_version=7, sentry_key=\(publicKey)", forHTTPHeaderField: "X-Sentry-Auth")
        req.httpBody = envelope

        let (_, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
    }

    static func sniffImageFormat(_ data: Data) -> (ext: String, contentType: String) {
        var bytes = [UInt8](repeating: 0, count: min(12, data.count))
        data.copyBytes(to: &bytes, count: bytes.count)
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return ("jpg", "image/jpeg") }
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return ("png", "image/png") }
        if bytes.count >= 12, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return ("heic", "image/heic") }
        return ("bin", "application/octet-stream")
    }
}

// MARK: - Supabase bug_reports mirror
//
// iOS equivalent of BugReportButton.tsx's "also mirror to Supabase" call.
// Sentry has its own attachment storage; this is what makes a native bug
// report show up in /admin's Bug Inventory at all.

enum SupabaseBugMirror {

    private static let baseURL: URL = {
        if let override = Bundle.main.object(forInfoDictionaryKey: "DumpsterAPIBaseURL") as? String,
           let u = URL(string: override) {
            return u
        }
        return URL(string: "https://dumpster-web-manus.vercel.app")!
    }()

    static func mirror(message: String, email: String?, jwt: String?, screenshot: Data?) {
        Task {
            let context: [String: Any] = [
                "reporter_email": email ?? NSNull(),
                "platform": "ios",
                "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            ]
            var body: [String: Any] = [
                "source": "user-bug-button",
                "message": message,
                "context": context,
            ]
            if let screenshot {
                body["screenshot_base64"] = screenshot.base64EncodedString()
                body["screenshot_content_type"] = SentryFeedback.sniffImageFormat(screenshot).contentType
            }
            guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return }

            var req = URLRequest(url: baseURL.appendingPathComponent("api/bug-report"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let jwt { req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization") }
            req.httpBody = payload
            _ = try? await URLSession.shared.data(for: req)
        }
    }
}
