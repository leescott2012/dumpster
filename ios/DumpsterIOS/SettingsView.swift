import SwiftUI
import SwiftData

// MARK: - Settings View (Legacy — Redirects to File Cabinet)

/// This view is kept for backward compatibility with the existing fullScreenCover presentation.
/// It now serves as a lightweight redirect that opens the File Cabinet menu.
/// The actual settings UI lives in FileCabinetMenuView → AISettingsTabView.

struct SettingsView: View {
    @Binding var isPresented: Bool
    @State private var apiKeyInput: String = ""
    @State private var isKeyVisible = false
    @State private var showSavedConfirmation = false

    @ObservedObject private var llmService = LLMService.shared
    @ObservedObject private var auth = AuthManager.shared
    @Environment(\.modelContext) private var modelContext
    @State private var showDeleteConfirm = false
    @AppStorage("dumpster_ai_consent") private var aiConsent = false
    @ObservedObject private var sync = CloudSync.shared
    @State private var syncOn = false
    @State private var isDeleting = false
    @State private var deleteError: String?

    private let gold = Color(red: 200/255, green: 169/255, blue: 110/255)

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {

                    // Header
                    HStack {
                        Text("SETTINGS")
                            .font(.system(size: 12, weight: .black))
                            .tracking(3)
                            .foregroundColor(gold)
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 60)
                    .padding(.bottom, 28)

                    if let uid = auth.userId {
                        sectionHeader("SYNC")
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Keep my photos and dumps on my account", isOn: $syncOn)
                                .font(.system(size: 14, weight: .semibold)).foregroundColor(.white).tint(gold)
                                .onChange(of: syncOn) { _, on in CloudSync.setChoice(on, for: uid) }
                            Text("Syncs on Wi-Fi, so the same photos and dumps show on the website and other phones. Videos never leave this iPhone. \(sync.status)")
                                .font(.system(size: 12)).foregroundColor(.white.opacity(0.4))
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 32)
                        .onAppear { syncOn = CloudSync.isOn(uid) }
                    }

                    sectionHeader("AI FEATURES")
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Allow AI features", isOn: $aiConsent)
                            .font(.system(size: 14, weight: .semibold)).foregroundColor(.white).tint(gold)
                        Text("When off, Dumpstr asks before sending anything to an AI company. Your own API keys are in the menu, under Your AI Keys.")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.4))
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 32)

                    // Account Section (Apple 5.1.1(v): in-app account deletion)
                    if auth.isSignedIn {
                        sectionHeader("ACCOUNT")

                        VStack(alignment: .leading, spacing: 12) {
                            Text(auth.accountName ?? "")
                                .font(.system(size: 13))
                                .foregroundColor(.white.opacity(0.4))

                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Text(isDeleting ? "DELETING..." : "DELETE ACCOUNT")
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(2)
                                    .foregroundColor(.red)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 12)
                                    .background(Color.red.opacity(0.08))
                                    .cornerRadius(8)
                            }
                            .disabled(isDeleting)
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 32)
                    }

                    // About Section
                    sectionHeader("ABOUT")

                    VStack(alignment: .leading, spacing: 8) {
                        infoRow("Version", value: "1.0.0")
                        infoRow("Build", value: "2025.05")
                        infoRow("Vision AI", value: "Apple VNClassifyImageRequest")
                        infoRow("AI Provider", value: llmService.preferredProvider()?.displayName ?? "Local fallback")
                        if let provider = llmService.preferredProvider() {
                            infoRow("Model", value: llmService.selectedModel(for: provider))
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 32)

                    // Cache Section
                    sectionHeader("CACHE")

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Clear temporary AI analysis files to free up storage.")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.4))
                            .lineSpacing(4)

                        Button {
                            clearAICache()
                        } label: {
                            Text("CLEAR AI CACHE")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(2)
                                .foregroundColor(.white.opacity(0.7))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(Color.white.opacity(0.06))
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                                )
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 60)
                }
            }

            // Close Button
            Button {
                isPresented = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white.opacity(0.6))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .padding(.trailing, 24)
            .padding(.top, 50)
        }
        .preferredColorScheme(.dark)
        .alert("Delete Account?", isPresented: $showDeleteConfirm) {
            Button("Delete Forever", role: .destructive) { Task { await deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All your photos, dumps, credits and profile will be permanently deleted. This can't be undone.\n\nIf you have an Apple subscription, deleting your account does NOT stop billing. Cancel it in iPhone Settings > Subscriptions.")
        }
        .alert("Couldn't delete account", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
        .onAppear {
            let currentKey = llmService.apiKey(for: .openai)
            if !currentKey.isEmpty {
                apiKeyInput = currentKey
            }
        }
    }

    // MARK: - Account deletion

    private static let apiBaseURL: URL = {
        if let override = Bundle.main.object(forInfoDictionaryKey: "DumpsterAPIBaseURL") as? String,
           let u = URL(string: override) {
            return u
        }
        return URL(string: "https://dumpster-web-manus.vercel.app")!
    }()

    private func deleteAccount() async {
        guard let jwt = auth.jwt else { deleteError = "Please sign in again."; return }
        isDeleting = true
        defer { isDeleting = false }
        var req = URLRequest(url: Self.apiBaseURL.appendingPathComponent("api/delete-account"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["confirm": "DELETE"])
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                deleteError = msg ?? "Something went wrong. Please try again."
                return
            }
            llmService.deleteAllAPIKeys()
            // Files first, then rows. Not container.deleteAllData(): Library and live @Query views still hold it.
            for p in (try? modelContext.fetch(FetchDescriptor<DumpPhoto>())) ?? [] {
                [p.localPath, p.originalPath].compactMap { $0 }.forEach(PhotoStorageManager.shared.deleteImage(relativePath:))
            }
            ((try? modelContext.fetch(FetchDescriptor<VideoItem>())) ?? []).forEach(VideoStore.deleteFiles)
            try? modelContext.delete(model: DumpPhoto.self)
            try? modelContext.delete(model: PhotoDump.self)
            try? modelContext.delete(model: DumpCaption.self)
            try? modelContext.delete(model: AITasteExample.self)
            try? modelContext.delete(model: SavedScrub.self)
            try? modelContext.delete(model: DumpChatMessage.self)
            try? modelContext.delete(model: VideoItem.self)
            try? modelContext.save()
            Library.shared.forgetSettings()
            await auth.signOut()
            isPresented = false
        } catch {
            deleteError = error.localizedDescription
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .tracking(2)
            .foregroundColor(.white.opacity(0.25))
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.4))
            Spacer()
            Text(value)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(.white.opacity(0.6))
        }
        .padding(.vertical, 4)
    }

    private func clearAICache() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dumpster_ai")
        try? FileManager.default.removeItem(at: tempDir)
    }
}
