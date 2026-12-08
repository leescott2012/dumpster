import Foundation
import UIKit
import Security

// MARK: - AI permission

/// App Review 5.1.2: ask before photos or text go to a third-party AI.
/// Every outgoing AI request calls `require()` first. Same wording idea as web aiConsent.ts.
@MainActor
enum AIConsent {
    private static let key = "dumpster_ai_consent"
    private static var pending: Task<Bool, Never>?
    private static var declinedAt: Date?
    /// Own window, so no sheet closing underneath can swallow the question.
    private static var window: UIWindow?

    struct Declined: LocalizedError {
        var errorDescription: String? { "AI is off until you allow it. Try again in a moment and tap Allow." }
    }

    struct SamplePhotos: LocalizedError {
        var errorDescription: String? { "These are demo photos. Sign in or upload your own to use AI." }
    }

    static func require() async throws {
        if Library.shared.isDemo { throw SamplePhotos() }
        if !(await ask()) { throw Declined() }
    }

    static func ask() async -> Bool {
        if Library.shared.isDemo { return false }   // sample photos never go to AI
        if UserDefaults.standard.bool(forKey: key) { return true }
        // A batch of requests right after "Not now" must not ask again for each one.
        if let d = declinedAt, Date().timeIntervalSince(d) < 30 { return false }
        if let pending { return await pending.value }
        let task = Task { @MainActor in await present() }
        pending = task
        let ok = await task.value
        pending = nil
        if ok { UserDefaults.standard.set(true, forKey: key) } else { declinedAt = Date() }
        return ok
    }

    private static func present() async -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return false }
        let host = UIWindow(windowScene: scene)
        host.windowLevel = .alert + 1
        host.rootViewController = UIViewController()
        host.makeKeyAndVisible()
        window = host
        let allowed = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(
                title: "Use AI features?",
                message: "To use AI, Dumpstr sends the photos and text involved (including each photo's date, time, camera and place name) to outside AI companies: Anthropic (Claude), with Google, OpenAI or OpenRouter as backups, or the provider whose key you add. Instagram scans also use Apify. Videos are never sent.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Not now", style: .cancel) { _ in c.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in c.resume(returning: true) })
            host.rootViewController?.present(alert, animated: true)
        }
        host.isHidden = true
        window = nil
        return allowed
    }
}

// MARK: - Unified Multi-Provider LLM Service

/// Routes AI requests to whichever LLM provider has a valid API key configured.
/// Supports OpenAI, Claude (Anthropic), Gemini (Google), OpenRouter, Manus, and Perplexity.

final class LLMService: ObservableObject {

    // MARK: - Singleton

    static let shared = LLMService()

    private init() { migrateAPIKeysToKeychain() }

    // MARK: - Published State

    @Published var isGenerating = false
    @Published var lastError: String?
    @Published var activeProvider: LLMProvider?

    // MARK: - Provider Definitions

    enum LLMProvider: String, CaseIterable, Identifiable, Codable {
        case openai     = "OpenAI"
        case claude     = "Claude"
        case gemini     = "Gemini"
        case openrouter = "OpenRouter"
        case manus      = "Manus"
        case perplexity = "Perplexity"

        var id: String { rawValue }
        var displayName: String { rawValue }

        var iconName: String {
            switch self {
            case .openai:     return "brain.head.profile"
            case .claude:     return "sparkle"
            case .gemini:     return "diamond"
            case .openrouter: return "arrow.triangle.branch"
            case .manus:      return "hand.raised"
            case .perplexity: return "magnifyingglass.circle"
            }
        }

        var defaultModel: String {
            switch self {
            case .openai:     return "gpt-4.1-mini"
            case .claude:     return "claude-opus-4-5"
            case .gemini:     return "gemini-2.5-flash"
            case .openrouter: return "google/gemini-2.5-flash"
            case .manus:      return "manus-1"
            case .perplexity: return "sonar"
            }
        }

        var availableModels: [String] {
            switch self {
            case .openai:
                return ["gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o", "gpt-4o-mini"]
            case .claude:
                return ["claude-opus-4-5", "claude-sonnet-4-5", "claude-3-5-sonnet-20241022", "claude-3-5-haiku-20241022"]
            case .gemini:
                return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash", "gemini-1.5-pro"]
            case .openrouter:
                return ["google/gemini-2.5-flash", "openai/gpt-4o-mini", "anthropic/claude-sonnet-4.5"]
            case .manus:
                return ["manus-1", "manus-lite"]
            case .perplexity:
                return ["sonar", "sonar-pro", "sonar-reasoning", "sonar-reasoning-pro"]
            }
        }

        var apiEndpoint: String {
            switch self {
            case .openai:     return "https://api.openai.com/v1/chat/completions"
            case .claude:     return "https://api.anthropic.com/v1/messages"
            case .gemini:     return "https://generativelanguage.googleapis.com/v1beta"
            case .openrouter: return "https://openrouter.ai/api/v1/chat/completions"
            case .manus:      return "https://api.manus.im/v1/chat/completions"
            case .perplexity: return "https://api.perplexity.ai/chat/completions"
            }
        }

        var keyPrefix: String {
            switch self {
            case .openai:     return "sk-"
            case .claude:     return "sk-ant-"
            case .gemini:     return "AI"
            case .openrouter: return "sk-or-"
            case .manus:      return ""
            case .perplexity: return "pplx-"
            }
        }

        var keyPlaceholder: String {
            switch self {
            case .openai:     return "sk-..."
            case .claude:     return "sk-ant-..."
            case .gemini:     return "AIza..."
            case .openrouter: return "sk-or-..."
            case .manus:      return "manus-..."
            case .perplexity: return "pplx-..."
            }
        }

        var storageKey: String { "llm_api_key_\(rawValue.lowercased())" }
        var modelStorageKey: String { "llm_model_\(rawValue.lowercased())" }
    }

    // MARK: - Task Types

    enum TaskType: String {
        case caption    = "caption"
        case title      = "title"
        case label      = "label"
        case categorize = "categorize"
    }

    // MARK: - Request / Response Models

    struct LLMRequest {
        let systemPrompt: String
        let userPrompt: String
        let temperature: Double
        let maxTokens: Int
        /// Base64 JPEGs + media type — set for vision requests (classification, captions).
        var imagesBase64: [String] = []
        var imageMediaType: String = "image/jpeg"
    }

    struct CaptionResult: Identifiable, Codable {
        let id: String
        let dumpTitle: String
        let captions: [String]
        let vibe: String

        init(dumpTitle: String, captions: [String], vibe: String) {
            self.id = UUID().uuidString
            self.dumpTitle = dumpTitle
            self.captions = captions
            self.vibe = vibe
        }
    }

    struct CaptionRequest {
        let dumpTitle: String
        let category: String
        let labels: [String]
        let photoCount: Int
    }

    struct TitleResult: Codable {
        let title: String
        let subtitle: String?
    }

    struct LabelResult: Codable {
        let labels: [String]
        let category: String
        let confidence: Double
    }

    // MARK: - API Key Management

    // BYO keys live in the Keychain (same generic-password pattern as AuthManager).
    private static let keychainService = "com.leescott.dumpster.ios.llm"

    private func keychainQuery(_ provider: LLMProvider) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: Self.keychainService,
         kSecAttrAccount: provider.storageKey]
    }

    private func keychainRead(_ provider: LLMProvider) -> String? {
        var q = keychainQuery(provider)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private func keychainWrite(_ key: String, _ provider: LLMProvider) -> Bool {
        let q = keychainQuery(provider)
        SecItemDelete(q as CFDictionary)
        if key.isEmpty { return true }
        let attrs = q.merging([kSecValueData: Data(key.utf8),
                               kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    /// One-time: UserDefaults → Keychain. Old value is removed only after a verified readback.
    func migrateAPIKeysToKeychain() {
        for p in LLMProvider.allCases {
            guard let old = UserDefaults.standard.string(forKey: p.storageKey) else { continue }
            if old.isEmpty || (keychainWrite(old, p) && keychainRead(p) == old) {
                UserDefaults.standard.removeObject(forKey: p.storageKey)
            }
        }
    }

    /// Account deletion: wipe every stored key (Keychain + any un-migrated UserDefaults copy).
    func deleteAllAPIKeys() {
        for p in LLMProvider.allCases {
            keychainWrite("", p)
            UserDefaults.standard.removeObject(forKey: p.storageKey)
        }
        objectWillChange.send()
    }

    func apiKey(for provider: LLMProvider) -> String {
        keychainRead(provider) ?? ""
    }

    func setAPIKey(_ key: String, for provider: LLMProvider) {
        keychainWrite(key, provider)
        objectWillChange.send()
    }

    func hasAPIKey(for provider: LLMProvider) -> Bool {
        !apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasAnyAPIKey: Bool {
        LLMProvider.allCases.contains { hasAPIKey(for: $0) }
    }

    // MARK: - Model Selection

    func selectedModel(for provider: LLMProvider) -> String {
        UserDefaults.standard.string(forKey: provider.modelStorageKey) ?? provider.defaultModel
    }

    func setSelectedModel(_ model: String, for provider: LLMProvider) {
        UserDefaults.standard.set(model, forKey: provider.modelStorageKey)
    }

    // MARK: - Settings

    var labelingSensitivity: Double {
        get {
            let val = UserDefaults.standard.double(forKey: "llm_labeling_sensitivity")
            return val == 0 ? 0.5 : val
        }
        set { UserDefaults.standard.set(newValue, forKey: "llm_labeling_sensitivity") }
    }

    enum CaptionStyle: String, CaseIterable, Identifiable, Codable {
        case casual    = "Casual"
        case aesthetic = "Aesthetic"
        case minimal   = "Minimal"
        case witty     = "Witty"
        case poetic    = "Poetic"

        var id: String { rawValue }

        var promptModifier: String {
            switch self {
            case .casual:    return "Write in a casual, conversational tone. Use lowercase aesthetic."
            case .aesthetic: return "Write in a dreamy, aesthetic style. Use soft language and lowercase."
            case .minimal:   return "Write extremely short, minimal captions. One line max."
            case .witty:     return "Write clever, witty captions with wordplay."
            case .poetic:    return "Write poetic, evocative captions with imagery."
            }
        }
    }

    var captionStyle: CaptionStyle {
        get {
            let raw = UserDefaults.standard.string(forKey: "llm_caption_style") ?? CaptionStyle.casual.rawValue
            return CaptionStyle(rawValue: raw) ?? .casual
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "llm_caption_style") }
    }

    enum IntelligenceLevel: String, CaseIterable, Identifiable, Codable {
        case conservative = "Conservative"
        case balanced     = "Balanced"
        case aggressive   = "Aggressive"

        var id: String { rawValue }

        var description: String {
            switch self {
            case .conservative: return "Fewer, tighter groups"
            case .balanced:     return "Smart grouping"
            case .aggressive:   return "More creative clusters"
            }
        }
    }

    var intelligenceLevel: IntelligenceLevel {
        get {
            let raw = UserDefaults.standard.string(forKey: "llm_intelligence_level") ?? IntelligenceLevel.balanced.rawValue
            return IntelligenceLevel(rawValue: raw) ?? .balanced
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "llm_intelligence_level") }
    }

    // MARK: - Provider Selection

    func preferredProvider() -> LLMProvider? {
        let priority: [LLMProvider] = [.claude, .manus, .openai, .gemini, .openrouter, .perplexity]
        return priority.first { hasAPIKey(for: $0) }
    }

    // MARK: - Unified Generation

    func generate(request: LLMRequest, provider: LLMProvider? = nil, modelOverride: String? = nil) async throws -> String {
        let selectedProvider = provider ?? preferredProvider()
        guard let provider = selectedProvider else { throw LLMError.noAPIKey }
        guard hasAPIKey(for: provider) else { throw LLMError.noAPIKey }

        await MainActor.run {
            isGenerating = true
            lastError = nil
            activeProvider = provider
        }
        defer {
            Task { @MainActor in
                isGenerating = false
                activeProvider = nil
            }
        }

        let key = apiKey(for: provider)
        let model = modelOverride ?? selectedModel(for: provider)

        switch provider {
        case .openai, .openrouter, .manus, .perplexity:
            return try await callOpenAICompatible(endpoint: provider.apiEndpoint, apiKey: key, model: model, request: request)
        case .claude:
            return try await callClaude(apiKey: key, model: model, request: request)
        case .gemini:
            return try await callGemini(apiKey: key, model: model, request: request)
        }
    }

    // MARK: - Photo Classification (vision) — user's own configured provider
    //
    // Priority for photo scanning is: 1) LabelService (signed-in → Dumpstr's
    // server, Claude Vision, server-side key — see PhotoPoolView.rescanAll),
    // 2) this — the user's OWN configured provider, when LabelService is
    // unavailable (signed out / offline / out of credits / server error),
    // 3) on-device Apple Vision (PhotoAnalyzer) as the last resort only when
    // neither of the above is available. Taxonomy mirrors server/aiLabel.ts
    // exactly so `photo.category` stays consistent regardless of which tier
    // actually answered.

    private static let classificationCategories = [
        "AUTOMOTIVE", "SELFIE", "NIGHTLIFE", "DINING", "FITNESS", "TRAVEL",
        "ARCHITECTURE", "ART", "FASHION", "STUDIO", "CULTURE", "LIFESTYLE",
    ]

    struct PhotoClassification { let category: String; let label: String }

    /// Classify one photo via the user's configured provider. Throws if no
    /// key is configured or the call/parse fails — caller falls back to Vision.
    func classifyPhoto(image: UIImage, sensitivity: Double = 0.5) async throws -> PhotoClassification {
        guard hasAnyAPIKey else { throw LLMError.noAPIKey }
        guard let jpeg = image.jpegData(compressionQuality: 0.7) else { throw LLMError.encodingFailed }

        // Same sensitivity scale as PhotoAnalyzer's Vision threshold and
        // server/aiLabel.ts's prompt-scaled instruction (see JAVASCRIPT-REACT-12):
        // higher sensitivity = more willing to commit to a specific/niche
        // category over the LIFESTYLE fallback.
        let commitInstruction = sensitivity > 0.66
            ? "Commit to a specific category even on a weak/ambiguous signal — avoid LIFESTYLE unless nothing else is even plausible."
            : sensitivity < 0.33
            ? "Only pick a specific category when clearly confident — default to LIFESTYLE more readily when uncertain."
            : "Only use LIFESTYLE when it genuinely doesn't fit any specific category — don't default to it out of uncertainty."

        let system = """
        You are an expert photo classifier. Look at the photo, decide what it is PRIMARILY about, \
        then pick the single best category and write a precise 2-5 word label naming the specific subject.

        Categories (use the UPPERCASE name exactly): \(Self.classificationCategories.joined(separator: ", "))

        \(commitInstruction)

        Label rules: name the actual subject with identifying detail (make/model, dish name, landmark, \
        color + object). Banned as labels: "photo", "image", "picture", "scene", generic one-word nouns.

        Respond ONLY with valid JSON, no markdown: {"category":"<CATEGORY>","label":"<short label>"}
        """

        let request = LLMRequest(
            systemPrompt: system,
            userPrompt: "Classify this photo.",
            temperature: 0.3,
            maxTokens: 150,
            imagesBase64: [jpeg.base64EncodedString()],
            imageMediaType: "image/jpeg"
        )
        // Scanning/classification always uses Sonnet when Claude is the active
        // provider -- cheaper and plenty capable for labeling, independent of
        // whatever model the user picked for chat/captions in Settings. Matches
        // server/aiLabel.ts (the primary, server-side scanning path).
        guard let activeProvider = preferredProvider() else { throw LLMError.noAPIKey }
        let modelOverride = activeProvider == .claude ? "claude-sonnet-4-5" : nil
        let raw = try await generate(request: request, provider: activeProvider, modelOverride: modelOverride)

        guard let json = Self.parseModelJSON(raw),
              let label = json["label"] as? String
        else { throw LLMError.parseFailed }
        let category = (json["category"] as? String)?.uppercased() ?? "LIFESTYLE"
        let validCategory = Self.classificationCategories.contains(category) ? category : "LIFESTYLE"
        return PhotoClassification(category: validCategory, label: label)
    }

    // MARK: - Generate Caption for a single dump (called from DumpCardView)
    //
    // Accepts an array of DumpPhoto objects and derives the title/category from them.

    func generateCaption(for photos: [DumpPhoto]) async throws -> CaptionResult {
        let title = photos.isEmpty ? "Photo Dump" : FormulaEngine.generateDumpTitle(for: photos)
        let category = photos.first?.category ?? "LIFESTYLE"
        return try await generateCaption(for: title, category: category)
    }

    // MARK: - User Context Block (style profile + rules + taste examples)

    /// Builds the personalization block injected into every AI request.
    /// `tasteBlock` is optional and should come from `AITasteExample.promptBlock(from:)`.
    func userContextBlock(tasteBlock: String = "") -> String {
        let profile  = UserDefaults.standard.string(forKey: "ai_style_profile") ?? ""
        let playbook = UserDefaults.standard.string(forKey: "ai_engagement_playbook") ?? ""
        let rules    = UserDefaults.standard.string(forKey: "ai_rules") ?? ""

        var parts: [String] = []
        if !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("User's aesthetic style: \(profile.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !playbook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Engagement playbook (what wins for this creator's audience — apply this when shaping hooks and structure):\n\(playbook.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        // Style first, rules AFTER: a Dump Style must never override the user's rules (parity with web #82).
        if let styleBlock = DumpStyle.activeBlock() {
            parts.append(styleBlock + "\n(The rules below override this style if they conflict.)")
        }
        if !rules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Rules you MUST follow:\n\(rules.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !tasteBlock.isEmpty {
            parts.append(tasteBlock)
        }
        guard !parts.isEmpty else { return "" }
        return "\n\n---\n" + parts.joined(separator: "\n\n")
    }

    // MARK: - Generate Caption by title + category

    func generateCaption(for dumpTitle: String, category: String, tasteBlock: String = "", labels: [String] = [],
                         tone: CaptionTone? = nil, about: String = "", photos: [SuggestPhoto] = []) async throws -> CaptionResult {
        // No own key: use Dumpstr's server AI (signed-in users, credit-charged by the server).
        if !hasAnyAPIKey {
            guard await ServerAI.isAvailable else { return LLMService.fallbackCaptions(for: category, title: dumpTitle) }
            return try await serverCaption(title: dumpTitle, category: category, tasteBlock: tasteBlock, labels: labels, tone: tone, about: about, photos: photos)
        }

        let context = userContextBlock(tasteBlock: tasteBlock)
        let system = "You are an AI photo dump curator. Write 3 aesthetic captions for a photo dump. Respond with JSON: {\"captions\":[\"...\",\"...\",\"...\"],\"vibe\":\"...\"}\(context)"
        let styleLine = tone.map { "Style: \($0.label)\n\($0.promptModifier)" }
            ?? "Style: \(captionStyle.rawValue)\n\(captionStyle.promptModifier)"
        var user = "Title: \(dumpTitle)\nCategory: \(category)\n\(styleLine)"
        if !labels.isEmpty {
            user += "\nWhat's actually in these photos (use this, not just the category, to make captions specific): \(labels.joined(separator: "; "))"
        }
        let aboutText = about.trimmingCharacters(in: .whitespacesAndNewlines)
        if !aboutText.isEmpty { user += "\nUser instructions (follow these carefully):\n\(aboutText)" }

        // ponytail: Manus and Perplexity stay text-only (image support unconfirmed).
        let seesPhotos = preferredProvider().map { [.claude, .openai, .gemini, .openrouter].contains($0) } ?? false
        let images = seesPhotos ? photos.compactMap { $0.dataURL.components(separatedBy: ",").last } : []
        if !images.isEmpty { user += "\nThe photos are attached. Let what you see guide the captions." }

        let request = LLMRequest(systemPrompt: system, userPrompt: user, temperature: 0.8, maxTokens: 500, imagesBase64: images)
        let response = try await generate(request: request)
        return parseCaptionResponse(response, dumpTitle: dumpTitle)
    }

    // MARK: - Generate Captions for multiple dumps (called from AISuggestView)

    func generateCaptions(for requests: [CaptionRequest], tasteBlock: String = "") async throws -> [CaptionResult] {
        let serverOK = await ServerAI.isAvailable
        guard hasAnyAPIKey || serverOK else {
            return requests.map { LLMService.fallbackCaptions(for: $0.category, title: $0.dumpTitle) }
        }

        var results: [CaptionResult] = []
        for req in requests {
            let result = try await generateCaption(for: req.dumpTitle, category: req.category, tasteBlock: tasteBlock)
            results.append(result)
        }
        return results
    }

    // MARK: - OpenAI Compatible API

    private func callOpenAICompatible(endpoint: String, apiKey: String, model: String, request: LLMRequest) async throws -> String {
        try await AIConsent.require()
        // Vision (OpenAI-compatible format): user content becomes an array of
        // text + image_url parts instead of a plain string.
        let userContent: Any
        if !request.imagesBase64.isEmpty {
            let text: [String: Any] = ["type": "text", "text": request.userPrompt]
            userContent = [text] + request.imagesBase64.map { b64 -> [String: Any] in
                ["type": "image_url", "image_url": ["url": "data:\(request.imageMediaType);base64,\(b64)"]]
            }
        } else {
            userContent = request.userPrompt
        }

        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": request.systemPrompt],
                ["role": "user", "content": userContent]
            ],
            "temperature": request.temperature,
            "max_tokens": request.maxTokens
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { throw LLMError.encodingFailed }

        var urlRequest = URLRequest(url: URL(string: endpoint)!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = jsonData
        urlRequest.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
        guard httpResponse.statusCode == 200 else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            await MainActor.run { lastError = "API \(httpResponse.statusCode): \(errorBody)" }
            throw LLMError.apiError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? String else { throw LLMError.parseFailed }

        return content
    }

    // MARK: - Claude (Anthropic) API

    private func callClaude(apiKey: String, model: String, request: LLMRequest) async throws -> String {
        try await AIConsent.require()
        let userContent: Any
        if !request.imagesBase64.isEmpty {
            let text: [String: Any] = ["type": "text", "text": request.userPrompt]
            userContent = request.imagesBase64.map { b64 -> [String: Any] in
                ["type": "image", "source": ["type": "base64", "media_type": request.imageMediaType, "data": b64]]
            } + [text]
        } else {
            userContent = request.userPrompt
        }

        let body: [String: Any] = [
            "model": model,
            "max_tokens": request.maxTokens,
            "system": request.systemPrompt,
            "messages": [["role": "user", "content": userContent]]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { throw LLMError.encodingFailed }

        var urlRequest = URLRequest(url: URL(string: LLMProvider.claude.apiEndpoint)!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = jsonData
        urlRequest.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
        guard httpResponse.statusCode == 200 else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            await MainActor.run { lastError = "Claude \(httpResponse.statusCode): \(errorBody)" }
            throw LLMError.apiError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contentArray = json["content"] as? [[String: Any]],
              let firstContent = contentArray.first,
              let text = firstContent["text"] as? String else { throw LLMError.parseFailed }

        return text
    }

    // MARK: - Gemini (Google) API

    private func callGemini(apiKey: String, model: String, request: LLMRequest) async throws -> String {
        try await AIConsent.require()
        let endpoint = "\(LLMProvider.gemini.apiEndpoint)/models/\(model):generateContent?key=\(apiKey)"
        var parts: [[String: Any]] = [["text": "\(request.systemPrompt)\n\n\(request.userPrompt)"]]
        for b64 in request.imagesBase64 {
            parts.append(["inline_data": ["mime_type": request.imageMediaType, "data": b64]])
        }
        let body: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": ["temperature": request.temperature, "maxOutputTokens": request.maxTokens]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { throw LLMError.encodingFailed }

        var urlRequest = URLRequest(url: URL(string: endpoint)!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = jsonData
        urlRequest.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
        guard httpResponse.statusCode == 200 else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            await MainActor.run { lastError = "Gemini \(httpResponse.statusCode): \(errorBody)" }
            throw LLMError.apiError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let firstPart = parts.first,
              let text = firstPart["text"] as? String else { throw LLMError.parseFailed }

        return text
    }

    // MARK: - Tolerant model JSON

    /// Parses a JSON object from model text. Models sometimes wrap JSON in ``` fences, add prose, or "self-correct"
    /// with a second block (web ai-caption 502'd in prod on exactly that). Tries the whole text, then the first
    /// balanced {...} that parses. Parity with web server/parseModelJson.ts.
    static func parseModelJSON(_ raw: String) -> [String: Any]? {
        let stripped = raw
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        func obj(_ s: String) -> [String: Any]? {
            guard let d = s.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        }
        if let o = obj(stripped) { return o }
        let chars = Array(stripped)
        var start = 0
        while start < chars.count {
            guard let s = chars[start...].firstIndex(of: "{") else { break }
            var depth = 0, inStr = false, esc = false
            var i = s
            while i < chars.count {
                let c = chars[i]
                if inStr {
                    if esc { esc = false } else if c == "\\" { esc = true } else if c == "\"" { inStr = false }
                } else if c == "\"" { inStr = true }
                else if c == "{" { depth += 1 }
                else if c == "}" {
                    depth -= 1
                    if depth == 0 {
                        if let o = obj(String(chars[s...i])) { return o }
                        break
                    }
                }
                i += 1
            }
            start = s + 1
        }
        return nil
    }

    // MARK: - Response Parsing

    private func parseCaptionResponse(_ content: String, dumpTitle: String) -> CaptionResult {
        guard let parsed = Self.parseModelJSON(content),
              let captions = parsed["captions"] as? [String] else {
            return CaptionResult(dumpTitle: dumpTitle, captions: [content.trimmingCharacters(in: .whitespacesAndNewlines)], vibe: "creative")
        }

        return CaptionResult(dumpTitle: dumpTitle, captions: captions, vibe: (parsed["vibe"] as? String) ?? "curated")
    }

    // MARK: - Fallback Captions (No API Key)

    static func fallbackCaptions(for category: String, title: String) -> CaptionResult {
        let pool: [String: [String]] = [
            "AUTOMOTIVE": ["the whips don't miss", "horsepower therapy", "parked and posted", "vroom with a view", "keys to the good life"],
            "PORTRAIT":   ["main character energy", "no caption needed", "face card never declines", "the crew assembled", "we don't take bad photos"],
            "NIGHTLIFE":  ["after dark hits different", "the night is still young", "neon state of mind", "last night was a movie", "dark mode activated"],
            "DINING":     ["ate and left no crumbs", "the table is set", "fork yeah", "good food good mood", "culinary cinema"],
            "TRAVEL":     ["somewhere between here and paradise", "wanderlust dump", "out of office forever", "new places same me", "the world is the vibe"],
            "FASHION":    ["the fits don't miss", "drip check passed", "styled not styled", "closet chronicles", "outfit of the era"],
            "FITNESS":    ["grind don't stop", "built not bought", "sweat equity", "the work speaks", "iron therapy"],
            "ART":        ["art is the answer", "gallery hours", "curated chaos", "visual therapy", "the culture dump"],
            "STUDIO":     ["in the lab", "studio magic", "sounds and scenes", "behind the boards", "creating something"]
        ]

        let captions = pool[category] ?? ["photo dump loading...", "a curated mess", "no context needed", "the dump speaks for itself", "vibes only"]
        return CaptionResult(dumpTitle: title, captions: captions, vibe: "curated")
    }

    // MARK: - Backward Compatibility

    var hasAPIKey: Bool { hasAnyAPIKey }

    // MARK: - Dump Chat

    struct ChatPhoto {
        let id: String
        let category: String
        let labels: [String]
    }

    struct ChatHistoryMessage {
        let role: String   // "user" or "assistant"
        let text: String
    }

    struct ChatAction: Codable {
        let type: String
        var photoIds: [String]?
        var photoId: String?
        var position: Int?
        var index: Int?
        var vibe: String?
        var preference: String?
        var items: [MissingItem]?

        struct MissingItem: Codable {
            let description: String
            let reason: String
            let inPool: Bool
        }
    }

    struct DumpChatResponse {
        let reply: String
        let actions: [ChatAction]
    }

    func chatWithDump(
        dumpTitle: String,
        dumpPhotos: [ChatPhoto],
        poolPhotos: [ChatPhoto],
        history: [ChatHistoryMessage],
        message: String,
        vibe: String?,
        tasteBlock: String = ""
    ) async throws -> DumpChatResponse {
        // Like the web: a verified key goes to the server with the request. Signed out, or a
        // key the server can't use (Manus, Perplexity, rejected) → straight to that provider.
        let serverUsesKey = await ServerAI.ownKey() != nil
        if serverUsesKey || !hasAnyAPIKey {
            guard await ServerAI.isAvailable else { throw LLMError.noAPIKey }
            return try await serverChat(dumpTitle: dumpTitle, dumpPhotos: dumpPhotos, poolPhotos: poolPhotos,
                                        history: history, message: message, vibe: vibe, tasteBlock: tasteBlock)
        }

        let dumpDesc = dumpPhotos.enumerated().map { i, p in
            "  \(i + 1). [\(p.id)] \(p.category) — \(p.labels.prefix(3).joined(separator: ", "))"
        }.joined(separator: "\n")

        let poolCapped = Array(poolPhotos.prefix(30))
        let poolDesc = poolCapped.map { p in
            "  [\(p.id)] \(p.category) — \(p.labels.prefix(3).joined(separator: ", "))"
        }.joined(separator: "\n")

        let context = userContextBlock(tasteBlock: tasteBlock)
        let vibeSection = vibe.map { "\nCurrent vibe tag: \"\($0)\"" } ?? ""

        let systemPrompt = """
        You are the Valet, the AI assistant inside Dumpstr, an Instagram carousel sequencing app. \
        The user is chatting with you about a specific dump (carousel). You can:
        1. REORDER photos in the dump
        2. SWAP IN photos from the pool into the dump
        3. SWAP OUT photos from the dump back to the pool
        4. UPDATE the dump's vibe tag
        5. REMEMBER taste preferences for future sessions
        6. SUGGEST MISSING shots the dump needs to complete its aesthetic

        CURRENT DUMP: "\(dumpTitle)"\(vibeSection)
        Photos in dump (in order):
        \(dumpDesc.isEmpty ? "  (empty)" : dumpDesc)

        AVAILABLE POOL PHOTOS:
        \(poolDesc.isEmpty ? "  (none)" : poolDesc)
        \(context)

        RULES:
        - Be concise and conversational. Sound like a creative director, not a robot.
        - When you take actions, explain what you did and why in 1-2 sentences.
        - If the user is just chatting or asking questions, respond naturally — don't force actions.
        - When you do take actions, ALSO include taste_update actions to remember preferences.
        - Dump max is 20 photos.
        - POSITIONS ARE 0-BASED: the photo list above is numbered from 1 for reading, but "position" (swap_in) and "index" (swap_out) count from 0. First photo = 0, second = 1. To lead with a photo use position 0; to remove the photo numbered N in the list use index N-1.
        - When the dump's aesthetic has gaps, use ONE suggest_missing action listing the shots it \
        still needs (e.g. a wide establishing shot, a golden-hour closer). Check the pool first: \
        if a shot that fills the gap ALREADY EXISTS in the pool, use swap_in for it instead of \
        listing it — suggest_missing with "inPool": false is for shots the user doesn't have \
        anywhere and should shoot or find. Give each item a short description and a one-line \
        reason tied to the dump's vibe.

        RESPONSE FORMAT — respond ONLY with valid JSON, no markdown, no code fences:
        {"reply": "Your conversational response", "actions": [{"type": "reorder", "photoIds": ["id1", "id2", ...]}, {"type": "swap_in", "photoId": "pool-photo-id", "position": 2}, {"type": "swap_out", "index": 3}, {"type": "update_vibe", "vibe": "new vibe text"}, {"type": "taste_update", "preference": "prefers nightlife-heavy openers"}, {"type": "suggest_missing", "items": [{"description": "wide establishing shot of the venue", "reason": "grounds the nightlife story before the close-ups", "inPool": false}]}]}
        "actions" can be empty [] if no changes are needed.
        """

        var userPrompt = ""
        for msg in history {
            userPrompt += "[\(msg.role)]: \(msg.text)\n"
        }
        userPrompt += "[user]: \(message)"

        let request = LLMRequest(systemPrompt: systemPrompt, userPrompt: userPrompt, temperature: 0.7, maxTokens: 1024)
        let raw = try await generate(request: request)
        return parseChatResponse(raw)
    }

    private func parseChatResponse(_ content: String) -> DumpChatResponse {
        guard let json = Self.parseModelJSON(content) else {
            return DumpChatResponse(reply: content.trimmingCharacters(in: .whitespacesAndNewlines), actions: [])
        }

        let reply = (json["reply"] as? String) ?? content
        var validActions: [ChatAction] = []

        if let rawActions = json["actions"] as? [[String: Any]] {
            for raw in rawActions {
                guard let type = raw["type"] as? String else { continue }
                switch type {
                case "reorder":
                    if let ids = raw["photoIds"] as? [String] {
                        validActions.append(ChatAction(type: type, photoIds: ids))
                    }
                case "swap_in":
                    if let pid = raw["photoId"] as? String {
                        let pos = raw["position"] as? Int
                        validActions.append(ChatAction(type: type, photoId: pid, position: pos))
                    }
                case "swap_out":
                    if let idx = raw["index"] as? Int {
                        validActions.append(ChatAction(type: type, index: idx))
                    }
                case "update_vibe":
                    if let v = raw["vibe"] as? String {
                        validActions.append(ChatAction(type: type, vibe: v))
                    }
                case "taste_update":
                    if let pref = raw["preference"] as? String {
                        validActions.append(ChatAction(type: type, preference: pref))
                    }
                case "suggest_missing":
                    if let rawItems = raw["items"] as? [[String: Any]] {
                        let items = rawItems.compactMap { item -> ChatAction.MissingItem? in
                            guard let desc = item["description"] as? String,
                                  let reason = item["reason"] as? String else { return nil }
                            return ChatAction.MissingItem(
                                description: desc,
                                reason: reason,
                                inPool: (item["inPool"] as? Bool) ?? false
                            )
                        }
                        if !items.isEmpty {
                            validActions.append(ChatAction(type: type, items: items))
                        }
                    }
                default:
                    break
                }
            }
        }

        return DumpChatResponse(reply: reply, actions: validActions)
    }

    // MARK: - Dumpstr server AI (/api/ai-*) — default path, no user key needed
    //
    // Same endpoints and request shapes as the web client. The server verifies the
    // Supabase JWT, applies the rate/budget/credit checks and does ALL charging; the
    // client sends nothing that influences cost. 402 = out of credits.

    enum ServerAI {
        static let baseURL: URL = {
            if let o = Bundle.main.object(forInfoDictionaryKey: "DumpsterAPIBaseURL") as? String, let u = URL(string: o) { return u }
            return URL(string: "https://dumpster-web-manus.vercel.app")!
        }()

        @MainActor static var isAvailable: Bool { AuthManager.shared.jwt != nil }

        /// Single-use refund token the server sends with a charged ai-suggest (X-Refund-Token).
        /// Spent via refundSuggest() if the user discards the dump instead of creating it.
        @MainActor static var lastSuggestRefundToken: String?

        /// The user's own key, picked like web getAiHeaders: Claude, Gemini, OpenAI, OpenRouter,
        /// and only once /api/api-key-test says it is verified. Formats mirror server/userKey.ts.
        /// nil when signed out, so the key is never sent without an account to use it.
        @MainActor static func ownKey() async -> (provider: String, key: String)? {
            let order: [(String, LLMProvider, String)] = [
                ("anthropic", .claude, "^sk-ant-[A-Za-z0-9_-]{20,300}$"),
                ("gemini", .gemini, "^AIza[A-Za-z0-9_-]{30,100}$"),
                ("openai", .openai, "^sk-(?!ant-|or-)[A-Za-z0-9_-]{20,300}$"),
                ("openrouter", .openrouter, "^sk-or-[A-Za-z0-9_-]{20,300}$"),
            ]
            for (name, provider, format) in order {
                let key = LLMService.shared.apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
                guard key.range(of: format, options: .regularExpression) != nil else { continue }
                if await isVerified(name, key) { return (name, key) }
            }
            return nil
        }

        @MainActor private static var checkedKeys: [String: Bool] = [:]   // memory only, never saved

        @MainActor private static func isVerified(_ provider: String, _ key: String) async -> Bool {
            if let known = checkedKeys[key] { return known }
            await AuthManager.shared.refreshIfStale()
            guard let jwt = AuthManager.shared.jwt else { return false }
            var req = URLRequest(url: baseURL.appendingPathComponent("api/api-key-test"))
            req.httpMethod = "POST"
            req.timeoutInterval = 12
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["provider": provider, "key": key])
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let status = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["status"] as? String,
                  status != "unreachable" else { return false }   // not cached: try again next time
            checkedKeys[key] = status == "verified"
            return status == "verified"
        }

        static func refundSuggest(_ token: String) async {
            _ = try? await post("ai-suggest-refund", ["token": token], timeout: 20)
        }

        /// POST JSON to `api/<path>` with the user's JWT. Returns the 200 body.
        static func post(_ path: String, _ body: [String: Any], timeout: TimeInterval = 60) async throws -> Data {
            try await AIConsent.require()
            await AuthManager.shared.refreshIfStale()
            guard let jwt = await AuthManager.shared.jwt else {
                throw LLMError.providerUnavailable("Sign in to use AI")
            }
            var req = URLRequest(url: baseURL.appendingPathComponent("api/" + path))
            req.httpMethod = "POST"
            req.timeoutInterval = timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
            req.markBeta()
            // Auto Gen and Valet run on the user's own key when they have one (no credits charged).
            if path == "ai-suggest" || path == "ai-chat", let own = await ownKey() {
                req.setValue(own.key, forHTTPHeaderField: "x-api-key")
                req.setValue(own.provider, forHTTPHeaderField: "x-api-provider")
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let data: Data, response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: req)
            } catch {
                await CreditManager.shared.noteAIResponse(nil)   // may have been charged; re-read
                throw error
            }
            guard let http = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
            await CreditManager.shared.noteAIResponse(http)
            if path == "ai-suggest", http.statusCode == 200 {
                let t = http.value(forHTTPHeaderField: "X-Refund-Token")
                await MainActor.run { lastSuggestRefundToken = t }
            }
            if http.statusCode == 402 { throw LLMError.insufficientCredits }
            guard http.statusCode == 200 else {
                let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                throw LLMError.apiError(statusCode: http.statusCode, message: msg ?? "Server error")
            }
            return data
        }
    }

    private func serverCaption(title: String, category: String, tasteBlock: String, labels: [String],
                               tone: CaptionTone?, about: String, photos: [SuggestPhoto]) async throws -> CaptionResult {
        await MainActor.run { isGenerating = true; lastError = nil }
        defer { Task { @MainActor in isGenerating = false } }
        var body: [String: Any] = ["dumpTitle": title, "category": category]
        if !photos.isEmpty { body["photos"] = photos.map(\.json) }
        let aboutText = about.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tone {
            // Same fields the web sends: tone + tasteBlock (profile, style, rules, taste) + userPrompt (about text).
            body["tone"] = tone.serverValue
            var prompt = aboutText
            if !labels.isEmpty { prompt += (prompt.isEmpty ? "" : "\n") + "What's in the photos: \(labels.joined(separator: "; "))" }
            if !prompt.isEmpty { body["userPrompt"] = prompt }
            let ctx = userContextBlock(tasteBlock: tasteBlock).replacingOccurrences(of: "\n\n---\n", with: "", options: .anchored)
            if !ctx.isEmpty { body["tasteBlock"] = ctx }
        } else {
            var prompt = "Style: \(captionStyle.rawValue). \(captionStyle.promptModifier)"
            if !labels.isEmpty { prompt += "\nWhat's in the photos: \(labels.joined(separator: "; "))" }
            prompt += userContextBlock(tasteBlock: tasteBlock)
            body["userPrompt"] = prompt
        }
        let data = try await ServerAI.post("ai-caption", body)
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let caps = j["captions"] as? [String], !caps.isEmpty else { throw LLMError.parseFailed }
        return CaptionResult(dumpTitle: title, captions: caps, vibe: (j["vibe"] as? String) ?? "curated")
    }

    private func serverChat(dumpTitle: String, dumpPhotos: [ChatPhoto], poolPhotos: [ChatPhoto],
                            history: [ChatHistoryMessage], message: String, vibe: String?, tasteBlock: String) async throws -> DumpChatResponse {
        await MainActor.run { isGenerating = true; lastError = nil }
        defer { Task { @MainActor in isGenerating = false } }
        func enc(_ p: ChatPhoto) -> [String: String] {
            ["id": p.id, "url": "", "category": p.category, "alt": p.labels.prefix(3).joined(separator: ", ")]
        }
        let data = try await ServerAI.post("ai-chat", [
            "dumpId": "",
            "dumpTitle": dumpTitle,
            "dumpPhotos": dumpPhotos.map(enc),
            "poolPhotos": poolPhotos.prefix(30).map(enc),
            "history": history.map { ["role": $0.role, "text": $0.text] },
            "message": message,
            "tasteProfile": userContextBlock(tasteBlock: tasteBlock),
            "vibe": vibe ?? "",
        ])
        return parseChatResponse(String(data: data, encoding: .utf8) ?? "")
    }

    /// /api/ai-suggest — Claude Vision picks the best carousel from pool photos (the server charges
    /// for it). Photos carry downscaled JPEG data URLs. Returns clusters as photo-id lists.
    struct SuggestPhoto {
        let id: String; var dataURL: String; let category: String; let alt: String
        var takenAt: Date? = nil   // wall-clock as UTC, which is how the server prints it
        var camera: String? = nil

        init(id: String, dataURL: String, photo p: DumpPhoto?) {
            self.id = id
            self.dataURL = dataURL
            category = p?.category ?? "LIFESTYLE"
            alt = ((p?.labels ?? []).prefix(3) + [p?.placeName].compactMap { $0.map { "at \($0)" } }).joined(separator: ", ")
            takenAt = p?.takenAt
            camera = p?.camera
        }

        var json: [String: Any] { ["id": id, "url": dataURL, "category": category, "alt": alt, "meta": meta] }

        /// Date and camera for the server's photo line. GPS coordinates are never sent.
        var meta: [String: Any] {
            var m: [String: Any] = [:]
            if let takenAt { m["takenAt"] = Int(takenAt.timeIntervalSince1970 * 1000) }
            if let camera { m["camera"] = camera }
            return m
        }
    }

    /// The dump's first 12 still photos (the server's cap) for a caption request.
    /// 768px keeps all 12 well under the server's 4.5 MB limit. Videos never leave the device.
    @MainActor
    static func captionPhotos(_ photos: [DumpPhoto]) async -> [SuggestPhoto] {
        let stills = photos.filter { !VideoStore.isVideoPath($0.localPath) }.prefix(12)
            .map { (path: $0.localPath, info: SuggestPhoto(id: $0.id, dataURL: "", photo: $0)) }
        return await Task.detached {
            stills.compactMap { still -> SuggestPhoto? in
                guard let url = LabelService.jpegDataURL(relativePath: still.path, maxDim: 768, quality: 0.6) else { return nil }
                var out = still.info
                out.dataURL = url
                return out
            }
        }.value
    }

    struct SuggestCluster { let name: String; let subtitle: String; let photoIds: [String] }

    func serverSuggest(photos: [SuggestPhoto], targetCount: Int?, tasteBlock: String, variation: Int = 0, avoidIds: [String] = []) async throws -> [SuggestCluster] {
        var body: [String: Any] = [
            "photos": photos.prefix(20).map(\.json),
            "variation": variation,
            "avoidIds": avoidIds,
            "tasteBlock": userContextBlock(tasteBlock: tasteBlock),
        ]
        if let targetCount { body["targetCount"] = targetCount }
        let data = try await ServerAI.post("ai-suggest", body, timeout: 90)
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = j["clusters"] as? [[String: Any]] else { throw LLMError.parseFailed }
        return arr.compactMap { c in
            guard let ids = c["photoIds"] as? [String], !ids.isEmpty else { return nil }
            return SuggestCluster(name: (c["name"] as? String) ?? "Dump", subtitle: (c["subtitle"] as? String) ?? "", photoIds: ids)
        }
    }

    // MARK: - Errors

    enum LLMError: LocalizedError {
        case noAPIKey
        case insufficientCredits
        case encodingFailed
        case invalidResponse
        case parseFailed
        case apiError(statusCode: Int, message: String)
        case providerUnavailable(String)

        var errorDescription: String? {
            switch self {
            case .noAPIKey:                  return "Sign in to use Dumpstr AI, or add your own API key in AI Settings."
            case .insufficientCredits:       return "You're out of credits. Get more to keep using AI."
            case .encodingFailed:            return "Failed to encode the request."
            case .invalidResponse:           return "Received an invalid response from the API."
            case .parseFailed:               return "Failed to parse the AI response."
            case .apiError(let code, let m):
                // 400/401/403 from a provider is almost always a bad/missing/expired
                // key, not a transient failure — surface that plainly instead of the
                // raw provider error text (feedback: users hit this and had no idea
                // what to do next). Other codes keep the raw message for debugging.
                if code == 400 || code == 401 || code == 403 {
                    return "Your AI provider rejected the request — check the API key in Settings (brain icon)."
                }
                return "API error (\(code)): \(m)"
            case .providerUnavailable(let n):return "\(n) is not available. Check your API key."
            }
        }
    }
}
