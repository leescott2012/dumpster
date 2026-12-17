import UIKit
import SwiftUI
import Photos
import SwiftData
import UserNotifications

// MARK: - Instagram handoff
//
// Nothing is uploaded: the dump's photos and videos go to the photo library, the caption to
// the clipboard, and Instagram is opened for the user to pick, paste and post.
// "Scheduling" is a local notification that leads back into the same handoff.

@MainActor
final class InstagramHandoff: NSObject, ObservableObject {

    static let shared = InstagramHandoff()

    struct Outcome {
        let title: String
        let message: String
        let canOpen: Bool
    }

    /// Shown as an alert by the root view.
    @Published var outcome: Outcome?
    /// Set when a "time to post" reminder is tapped.
    @Published var dueDumpID: String?

    private var sending = false

    // MARK: Send

    /// `slides` in dump order.
    func send(slides: [DumpSlide], caption: String?) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        // Let the menu sheet finish closing, or the alert below can be dropped.
        try? await Task.sleep(nanoseconds: 600_000_000)

        let wanted = Array(slides.prefix(20)) // Instagram's carousel limit
        let saved: [String]
        do {
            saved = try await DumpSaver.saveToPhotos(wanted)
        } catch DumpSaver.Problem.noAccess {
            outcome = Outcome(title: "Photos access is off", message: DumpSaver.Problem.noAccess.localizedDescription, canOpen: false)
            return
        } catch DumpSaver.Problem.nothing {
            outcome = Outcome(title: "Nothing to send", message: DumpSaver.Problem.nothing.localizedDescription, canOpen: false)
            return
        } catch {
            CrashReporter.shared.capture(error, tags: ["op": "instagram_handoff"])
            outcome = Outcome(title: "Couldn't save the photos", message: "Check your free space and try again.", canOpen: false)
            return
        }

        let text = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty { UIPasteboard.general.string = text }
        Analytics.track(.dumpExported, metadata: ["photo_count": saved.count])

        let hasVideo = wanted.contains { if case .video = $0 { return true } else { return false } }
        let noun = hasVideo ? "slide" : "photo"
        let count = saved.count == 1 ? "1 \(noun)" : "\(saved.count) \(noun)s"
        let pick = saved.count == 1
            ? "In Instagram tap +, choose Post and pick the newest \(noun)."
            : "In Instagram tap +, choose Post, turn on Select multiple, then tap them in order starting with the first (newest) one."
        let missed = wanted.count - saved.count
        outcome = Outcome(title: "Saved \(count)",
                          message: pick + (text.isEmpty ? "" : " Your caption is copied: paste it in.")
                            + (missed > 0 ? " \(missed) couldn't be saved." : ""),
                          canOpen: true)
    }

    func openInstagram() {
        guard let url = URL(string: "instagram://library") else { return }
        UIApplication.shared.open(url, options: [:]) { opened in
            guard !opened else { return }
            Task { @MainActor in
                self.outcome = Outcome(title: "Instagram isn't on this phone",
                                       message: "Your photos are saved. Install Instagram, then post them from your library.",
                                       canOpen: false)
            }
        }
    }

    // MARK: Reminder

    nonisolated static func reminderID(_ dumpID: String) -> String { "post-\(dumpID)" }

    /// Returns false if notifications are turned off.
    func remind(dumpID: String, title: String, at date: Date) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Time to post"
        content.body = "\(title) is ready. Tap to send it to Instagram."
        content.sound = .default
        content.userInfo = ["dumpID": dumpID]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let request = UNNotificationRequest(identifier: Self.reminderID(dumpID), content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        do { try await center.add(request) } catch { return false }
        return true
    }

    func reminderDate(dumpID: String) async -> Date? {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        let trigger = pending.first { $0.identifier == Self.reminderID(dumpID) }?.trigger as? UNCalendarNotificationTrigger
        return trigger?.nextTriggerDate()
    }

    func cancelReminder(dumpID: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.reminderID(dumpID)])
    }
}

extension InstagramHandoff: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["dumpID"] as? String
        Task { @MainActor in self.dueDumpID = id }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

// MARK: - Daily tip notifications

enum TipScheduler {
    /// Queues the next 30 days at 11:00. Re-run on each open; same ids, so nothing doubles.
    static func schedule() async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let calendar = Calendar.current
        for offset in 1...30 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: Date()) else { continue }
            let tip = DailyTips.today(date, calendar: calendar, used: Analytics.usedFeatures)
            let content = UNMutableNotificationContent()
            content.title = "Dumpstr tip: " + tip.title
            content.body = tip.body
            var parts = calendar.dateComponents([.year, .month, .day], from: date)
            parts.hour = 11
            try? await center.add(UNNotificationRequest(
                identifier: "tip-\(offset)", content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }
}

// MARK: - "Remind me to post" sheet

struct PostReminderSheet: View {
    let dumpID: String
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var date = Date().addingTimeInterval(3600)
    @State private var current: Date?
    @State private var problem: String?
    private let gold = Color(hex: "#C8A96E")

    var body: some View {
        VStack(spacing: 16) {
            Text("REMIND ME TO POST").font(.system(size: 11, weight: .heavy)).tracking(2).foregroundColor(gold)
            DatePicker("When", selection: $date, in: Date().addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                .foregroundColor(.white)
            if let current {
                HStack {
                    Text("Set for \(current.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 13)).foregroundColor(.white.opacity(0.6))
                    Spacer()
                    Button("Cancel it", role: .destructive) {
                        InstagramHandoff.shared.cancelReminder(dumpID: dumpID)
                        self.current = nil
                    }
                    .font(.system(size: 13, weight: .semibold))
                }
            }
            if let problem { Text(problem).font(.system(size: 13)).foregroundColor(.red) }
            Button {
                Task {
                    if await InstagramHandoff.shared.remind(dumpID: dumpID, title: title, at: date) { dismiss() }
                    else { problem = "Turn on notifications: Settings > Dumpstr > Notifications." }
                }
            } label: {
                Text("Set reminder").font(.system(size: 15, weight: .black)).foregroundColor(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 14).background(gold).clipShape(Capsule())
            }
            Text("Your phone reminds you; tapping it gets the dump ready for Instagram.")
                .font(.system(size: 12)).foregroundColor(.white.opacity(0.5)).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { current = await InstagramHandoff.shared.reminderDate(dumpID: dumpID) }
    }
}

// MARK: - Saving slides (all on the device: Photos library or share sheet)

enum DumpSaver {

    enum Problem: LocalizedError {
        case noAccess, nothing
        var errorDescription: String? {
            switch self {
            case .noAccess: return "Allow Dumpstr to add photos: Settings > Dumpstr > Photos."
            case .nothing:  return "This dump has no photos or videos that can be saved."
            }
        }
    }

    enum File: Sendable {
        case photo(Data)
        case video(URL, temporary: Bool)

        func cleanUp() {
            if case .video(let url, true) = self { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// A slide ready to save or share. A trimmed video becomes a temporary trimmed copy.
    @MainActor
    static func file(for slide: DumpSlide) async -> File? {
        switch slide {
        case .photo(let p):
            return PhotoStorageManager.shared.loadImage(relativePath: p.localPath)?
                .jpegData(compressionQuality: 0.95).map(File.photo)
        case .video(let v):
            guard FileManager.default.fileExists(atPath: v.fileURL.path) else { return nil }
            guard v.isTrimmed else { return .video(v.fileURL, temporary: false) }
            guard let cut = try? await VideoStore.exportTrimmed(source: v.fileURL, start: v.range.start,
                                                                end: v.range.end, onProgress: { _ in }) else { return nil }
            return .video(cut.url, temporary: true)
        }
    }

    /// Saves in reverse, so slide 1 is the newest and shows first. Returns the ids saved.
    @MainActor
    static func saveToPhotos(_ slides: [DumpSlide]) async throws -> [String] {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Problem.noAccess }
        let start = Date()
        var saved: [String] = []
        // One at a time, so only one photo is held in memory.
        for (step, slide) in slides.reversed().enumerated() {
            guard let file = await file(for: slide) else { continue }
            defer { file.cleanUp() }
            try await add(file, date: start.addingTimeInterval(Double(step)))
            saved.append(slide.id)
        }
        guard !saved.isEmpty else { throw Problem.nothing }
        return saved
    }

    nonisolated private static func add(_ file: File, date: Date) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            switch file {
            case .photo(let data):    request.addResource(with: .photo, data: data, options: nil)
            case .video(let url, _):  request.addResource(with: .video, fileURL: url, options: nil)
            }
            request.creationDate = date
        }
    }
}

// MARK: - Export screen (mirror of web DumpShareSheet)

struct DumpExportSheet: View {
    let dump: PhotoDump
    let slides: [DumpSlide]

    @EnvironmentObject var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var saved: Set<String> = []
    @State private var busy = false
    @State private var problem: String?
    @State private var captions: [String] = []
    @State private var copied: Int?

    private var gold: Color { appState.accentColor }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("Carousel Order · \(slides.count) slides")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                        ForEach(Array(slides.enumerated()), id: \.element.id) { index, slide in
                            tile(slide, number: index + 1)
                        }
                    }
                    Button { Task { await save(slides) } } label: {
                        wideLabel(busy ? "Preparing..." : "Save All \(slides.count) to Photos",
                                  symbol: "arrow.down.to.line", tint: gold)
                    }
                    .disabled(busy)
                    if let problem { Text(problem).font(.system(size: 12)).foregroundColor(.red) }

                    // Once something is saved. Archiving hides the dump; nothing is deleted.
                    if !saved.isEmpty && !dump.archived {
                        Button {
                            dump.archived = true
                            try? modelContext.save()
                            appState.showStatus("Dump archived")
                            dismiss()
                        } label: {
                            wideLabel("Saved — Archive this dump", symbol: "archivebox", tint: .green)
                        }
                        .disabled(busy)
                    }

                    captionList

                    Button(action: sendToInstagram) {
                        Label("Send to Instagram", systemImage: "camera.on.rectangle")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(gold).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .disabled(busy)
                    Button { Task { await share() } } label: {
                        wideLabel("Share…", symbol: "square.and.arrow.up", tint: .white)
                    }
                    .disabled(busy)
                }
                .padding(20)
            }
        }
        .background(Color(hex: "#0E0E0E").ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .onAppear(perform: loadCaptions)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(dump.title).font(.system(size: 16, weight: .bold)).foregroundColor(.white).lineLimit(1)
                Text("\(slides.count) slides · Export for Instagram").font(.system(size: 11)).foregroundColor(.gray)
            }
            Spacer()
            Button { dismiss() } label: { Image(systemName: "xmark").foregroundColor(.gray).padding(8) }
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 4)
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.4).foregroundColor(.gray)
    }

    private func wideLabel(_ title: String, symbol: String, tint: Color) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(tint)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Color(white: 0.1))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(white: 0.17), lineWidth: 1))
    }

    /// Tap a slide to save just that one.
    private func tile(_ slide: DumpSlide, number: Int) -> some View {
        let done = saved.contains(slide.id)
        return Button { Task { await save([slide]) } } label: {
            Color(white: 0.1)
                .aspectRatio(4.0 / 5.0, contentMode: .fit)
                .overlay {
                    switch slide {
                    case .photo(let p):
                        if let img = PhotoStorageManager.shared.thumbnail(relativePath: p.localPath, maxPixel: 330) {
                            Image(uiImage: img).resizable().scaledToFill()
                        }
                    case .video(let v):
                        VideoThumb(url: v.thumbURL)
                            .overlay(Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundStyle(.white, .black.opacity(0.5)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(done ? Color.green : .clear, lineWidth: 2))
                .overlay(alignment: .topLeading) {
                    Text("\(number)").font(.system(size: 11, weight: .heavy)).foregroundColor(.black)
                        .frame(width: 20, height: 20).background(Circle().fill(gold)).padding(4)
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: done ? "checkmark" : "arrow.down.to.line")
                        .font(.system(size: 10, weight: .bold)).foregroundColor(done ? .green : .white)
                        .frame(width: 20, height: 20).background(Color.black.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 4)).padding(4)
                }
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel("Save slide \(number)\(done ? ", saved" : "")")
    }

    @ViewBuilder
    private var captionList: some View {
        if captions.isEmpty {
            Text("No captions yet. Use Generate Captions in the dump menu to create them.")
                .font(.system(size: 12)).foregroundColor(.gray)
        } else {
            section(dump.vibe.map { "Captions · \($0)" } ?? "Captions")
            ForEach(Array(captions.enumerated()), id: \.offset) { i, text in
                HStack(alignment: .top, spacing: 10) {
                    Text(text).font(.system(size: 13)).foregroundColor(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        UIPasteboard.general.string = text
                        HapticManager.shared.playTick()
                        copied = i
                    } label: {
                        Image(systemName: copied == i ? "checkmark" : "doc.on.doc")
                            .foregroundColor(copied == i ? .green : .gray).padding(4)
                    }
                    .accessibilityLabel("Copy caption")
                }
                .padding(12)
                .background(Color(white: 0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: Actions

    /// Favourites first, the same pick as `DumpCaption.forPosting`.
    private func loadCaptions() {
        let id: String? = dump.id
        let all = (try? modelContext.fetch(FetchDescriptor<DumpCaption>(
            predicate: #Predicate { $0.dumpId == id && !$0.deleted && !$0.banned && !$0.archived },
            sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        captions = (all.filter(\.favorited) + all.filter { !$0.favorited }).map(\.text)
    }

    private func save(_ wanted: [DumpSlide]) async {
        busy = true
        defer { busy = false }
        problem = nil
        do {
            let ids = try await DumpSaver.saveToPhotos(wanted)
            saved.formUnion(ids)
            HapticManager.shared.playSuccess()
            if ids.count < wanted.count { problem = "\(wanted.count - ids.count) couldn't be saved." }
            if wanted.count > 1 { Analytics.track(.dumpExported, metadata: ["photo_count": ids.count]) }
        } catch DumpSaver.Problem.noAccess {
            problem = DumpSaver.Problem.noAccess.localizedDescription
        } catch {
            CrashReporter.shared.capture(error, tags: ["op": "dump_export"])
            problem = "Couldn't save. Check your free space and try again."
        }
    }

    /// The alert that follows lives on the root view, so this screen closes first.
    private func sendToInstagram() {
        let slides = slides
        let caption = DumpCaption.forPosting(dumpID: dump.id, in: modelContext)
        dismiss()
        Task { await InstagramHandoff.shared.send(slides: slides, caption: caption) }
    }

    private func share() async {
        busy = true
        defer { busy = false }
        var files: [DumpSaver.File] = []
        for slide in slides {
            if let file = await DumpSaver.file(for: slide) { files.append(file) }
        }
        let items: [Any] = files.compactMap { file -> Any? in
            switch file {
            case .photo(let data):   return UIImage(data: data)
            case .video(let url, _): return url
            }
        }
        // The share sheet goes on whatever is on top: this screen.
        var top = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard !items.isEmpty, let top else { files.forEach { $0.cleanUp() }; return }
        let av = UIActivityViewController(activityItems: items, applicationActivities: nil)
        av.popoverPresentationController?.sourceView = top.view
        av.completionWithItemsHandler = { _, completed, _, _ in
            files.forEach { $0.cleanUp() }
            guard completed else { return }
            DispatchQueue.main.async { appState.confettiTrigger += 1 }
        }
        top.present(av, animated: true)
        Analytics.track(.dumpExported, metadata: ["photo_count": items.count])
    }
}
