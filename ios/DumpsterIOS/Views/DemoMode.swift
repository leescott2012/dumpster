import SwiftUI
import SwiftData
import PhotosUI

// Visitors who have never signed in (and have no photos of their own) get sample content, a welcome
// and a "demo" banner. Native mirror of web photoData.ts STOCK_*, WelcomeOverlay.tsx, DemoBanner.tsx.
//
// The samples live in a separate in-memory library (Library.startDemo), so they can't mix with a real
// account, sync, or survive sign-in. AIConsent refuses every AI request while they're showing.

@MainActor
enum DemoContent {
    private static let folder = "demo"   // under Documents
    private static var folderURL: URL { URL.documentsDirectory.appendingPathComponent(folder, isDirectory: true) }

    private struct Sample { let id, unsplash, category, alt: String }

    private static func s(_ id: String, _ unsplash: String, _ category: String, _ alt: String) -> Sample {
        Sample(id: "stock-" + id, unsplash: unsplash, category: category, alt: alt)
    }

    private static let dumps: [(id: String, title: String, photos: [Sample])] = [
        ("demo-dump-1", "Golden Hour", [
            s("01", "1534528741775-53994a69daeb", "PORTRAIT", "Woman at golden hour, city backdrop"),
            s("02", "1477959858617-67f85cf4f1df", "ARCHITECTURE", "City skyline at sunset"),
            s("03", "1524758631624-e2822e304c36", "ARCHITECTURE", "Minimalist interior design"),
            s("04", "1506794778202-cad84cf45f1d", "PORTRAIT", "Portrait, warm natural light"),
            s("05", "1519681393784-d120267933ba", "TRAVEL", "Mountain range, golden light"),
        ]),
        ("demo-dump-2", "Weekend Vibes", [
            s("06", "1495474472287-4d71bcdd2085", "LIFESTYLE", "Latte art, cafe table"),
            s("07", "1414235077428-338989a2e8c0", "NIGHTLIFE", "Aerial city streets at night"),
            s("08", "1504674900247-0877df9cc836", "FOOD", "Plated fine dining dish"),
            s("09", "1470071459604-3b5ec3a7fe05", "TRAVEL", "Ocean waves, aerial shot"),
            s("10", "1517248135467-4c7edcad34c4", "NIGHTLIFE", "Neon signs, city at night"),
        ]),
        ("demo-dump-3", "Studio Session", [
            s("11", "1485579149621-3123dd979885", "STUDIO", "Vinyl record player closeup"),
            s("12", "1511671782779-c97d3d27a1d4", "NIGHTLIFE", "Concert crowd, stage lights"),
            s("13", "1511379938547-c1f69419868d", "STUDIO", "Headphones on mixing desk"),
            s("14", "1493225457124-a3eb161ffa5f", "ABSTRACT", "Abstract light painting, long exposure"),
            s("15", "1501612780327-45045538702b", "FITNESS", "Gym weights, dark moody lighting"),
        ]),
    ]

    private static let pool: [Sample] = [
        s("p01", "1507003211169-0a1dd7228f2d", "PORTRAIT", "Man smiling, casual portrait"),
        s("p02", "1492684223066-81342ee5ff30", "TRAVEL", "Tropical beach, palm trees"),
        s("p03", "1515886657613-9f3515b0c78f", "FASHION", "Sneakers on concrete, street style"),
        s("p04", "1533090161767-e6ffed986c88", "ARCHITECTURE", "Minimalist apartment interior"),
        s("p05", "1551218808-94e220e084d2", "LIFESTYLE", "Coffee and laptop, flat lay"),
        s("p06", "1542751371-adc38448a05e", "TRAVEL", "Drone shot of winding road"),
        s("p07", "1494790108377-be9c29b29330", "PORTRAIT", "Woman portrait, natural light"),
        s("p08", "1545093149-618ce3bcf49d", "NIGHTLIFE", "Neon Tokyo alley at night"),
        s("p09", "1526256262350-7da7584cf5eb", "AUTOMOTIVE", "Vintage car, chrome detail"),
        s("p10", "1555939594-58d7cb561ad1", "FOOD", "Plated dessert, fine dining"),
        s("p11", "1519389950473-47ba0277781c", "ARCHITECTURE", "Modern office, glass walls"),
        s("p12", "1534438327276-14e5300c3a48", "FITNESS", "Gym equipment, moody light"),
    ]

    /// Fetches the website's sample photos and fills the demo library. Offline: it stays empty.
    // ponytail: fetched like the website does, not bundled; bundle them if an offline first open matters.
    static func seed(into context: ModelContext) {
        let all = dumps.flatMap(\.photos) + pool
        Task {
            let data = await withTaskGroup(of: (String, Data?).self) { group in
                for sample in all {
                    group.addTask {
                        let url = URL(string: "https://images.unsplash.com/photo-\(sample.unsplash)?w=400&h=500&fit=crop&q=80")!
                        guard let (data, resp) = try? await URLSession.shared.data(from: url),
                              (resp as? HTTPURLResponse)?.statusCode == 200,
                              UIImage(data: data) != nil else { return (sample.id, nil) }
                        return (sample.id, data)
                    }
                }
                var got: [String: Data] = [:]
                for await (id, data) in group { got[id] = data }
                return got
            }
            guard Library.shared.isDemo else { return }   // signed in while downloading
            try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            var have = Set<String>()
            for sample in all {
                let name = sample.id + ".jpg"
                guard let bytes = data[sample.id], (try? bytes.write(to: folderURL.appendingPathComponent(name))) != nil else { continue }
                context.insert(DumpPhoto(id: sample.id, localPath: "\(folder)/\(name)", filename: name,
                                         category: sample.category, labels: [sample.alt]))
                have.insert(sample.id)
            }
            for (index, dump) in dumps.enumerated() {
                let ids = dump.photos.map(\.id).filter(have.contains)
                if !ids.isEmpty {
                    context.insert(PhotoDump(id: dump.id, num: index + 1, title: dump.title, photoIDs: ids))
                }
            }
            try? context.save()
        }
    }

    static func removeFiles() { try? FileManager.default.removeItem(at: folderURL) }
}

// MARK: - Welcome + banner

struct DemoOverlay: ViewModifier {
    @ObservedObject var appState: AppState
    @ObservedObject private var library = Library.shared
    @AppStorage("dumpster_welcome_seen_v1") private var welcomeSeen = false
    @AppStorage("dumpster_demo_banner_dismissed_v1") private var bannerDismissed = false
    @Environment(\.modelContext) private var modelContext
    @State private var picks: [PhotosPickerItem] = []

    private var bannerShows: Bool {
        library.isDemo && welcomeSeen && !bannerDismissed && !appState.showOnboarding && !appState.showFileCabinet
            && appState.lightboxPhotoId == nil && appState.cropPhotoId == nil
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) { if bannerShows { banner.padding(.bottom, 92) } }
            .overlay { if library.isDemo && !welcomeSeen { welcome } }
            .onChange(of: picks) { _, items in
                guard !items.isEmpty else { return }
                welcomeSeen = true
                let context = modelContext
                // The import moves to the visitor's own library, which ends the demo.
                Task { await importPickedPhotoItems(items, into: context) }
            }
    }

    private var banner: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.gold).frame(width: 6, height: 6)
            Text("Demo photos").font(.system(size: 11, weight: .semibold)).foregroundColor(Color(hex: "#999999"))
            Rectangle().fill(Color(hex: "#2A2A2A")).frame(width: 1, height: 14)
            PhotosPicker(selection: $picks, matching: .images) {
                Label("Upload yours", systemImage: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Theme.gold)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Theme.goldDim))
            }
            Button { bannerDismissed = true } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(hex: "#8A8A8A"))
                    .frame(width: 30, height: 30)
            }
            .accessibilityLabel("Dismiss demo banner")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
        .background(Capsule().fill(Color(hex: "#0E0E0E").opacity(0.95)))
        .overlay(Capsule().stroke(Color(hex: "#2A2A2A")))
        .fixedSize()
    }

    private var welcome: some View {
        let features: [(icon: String, title: String, desc: String)] = [
            ("sparkles", "Auto Gen", "Auto-group your photos into the strongest carousels — works offline too"),
            ("bell", "Valet", "Chat to reorder, swap shots, and set the vibe"),
            ("textformat", "Smart Captions", "Generate captions that match your vibe and voice"),
            ("arrow.3.trianglepath", "AI Recycle", "Find better substitutes from your pool with one tap"),
            ("arrow.up.arrow.down", "Drag & Reorder", "Manually arrange your carousel by dragging photos"),
        ]
        return ZStack {
            Color.black.opacity(0.9).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("DEMO MODE", systemImage: "sparkles")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.5)
                            .foregroundColor(Theme.gold)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.goldDim))
                        Spacer()
                        Button { welcomeSeen = true } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(hex: "#C8C8C8"))
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Color(hex: "#1C1C1C")))
                        }
                        .accessibilityLabel("Close")
                    }
                    (Text("Build your perfect ").foregroundColor(.white) + Text("Instagram carousel").foregroundColor(Theme.gold))
                        .font(.system(size: 26, weight: .heavy))
                    Text("Dumpstr helps you sequence photos, generate captions, and craft carousels that tell a story. Explore with demo photos below.")
                        .font(.system(size: 14))
                        .foregroundColor(Color(hex: "#8A8A8A"))
                        .padding(.bottom, 8)
                    ForEach(features, id: \.title) { f in
                        HStack(spacing: 12) {
                            Image(systemName: f.icon)
                                .foregroundColor(Theme.gold)
                                .frame(width: 36, height: 36)
                                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.goldDim))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.title).font(.system(size: 13, weight: .bold)).foregroundColor(Color(hex: "#E8E8E8"))
                                Text(f.desc).font(.system(size: 11)).foregroundColor(Color(hex: "#8A8A8A"))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: "#141414")))
                    }
                    PhotosPicker(selection: $picks, matching: .images) {
                        Label("Upload Your Photos", systemImage: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.gold))
                    }
                    .padding(.top, 10)
                    // The tour is already waiting underneath, starting with "Create your account".
                    Button { welcomeSeen = true; appState.showOnboarding = true } label: {
                        Text("Take a Quick Tour  ›")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color(hex: "#E8E8E8"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hex: "#2A2A2A")))
                    }
                    Button { welcomeSeen = true; appState.showOnboarding = false } label: {
                        Text("Explore on My Own")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color(hex: "#8A8A8A"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                }
                .padding(24)
                .background(Color(hex: "#0E0E0E"))
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color(hex: "#1E1E1E")))
                .frame(maxWidth: 420)
                .padding(.horizontal, 20)
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity)
            }
        }
    }
}
