import UIKit
import SwiftUI
import Photos
import UserNotifications

// MARK: - Instagram handoff
//
// Nothing is uploaded: the dump's photos go to the photo library, the caption to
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

    /// `photos` in dump order. Videos are left out.
    func send(photos: [DumpPhoto], caption: String?) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        // Let the menu sheet finish closing, or the alert below can be dropped.
        try? await Task.sleep(nanoseconds: 600_000_000)

        let images: [Data] = photos
            .filter { !VideoStore.isVideoPath($0.localPath) }
            .prefix(20) // Instagram's carousel limit
            .compactMap { PhotoStorageManager.shared.loadImage(relativePath: $0.localPath)?.jpegData(compressionQuality: 0.95) }
        guard !images.isEmpty else {
            outcome = Outcome(title: "Nothing to send", message: "This dump has no photos that can be saved.", canOpen: false)
            return
        }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            outcome = Outcome(title: "Photos access is off",
                              message: "Allow Dumpstr to add photos: Settings > Dumpstr > Photos.", canOpen: false)
            return
        }

        do {
            try await Self.save(images)
        } catch {
            CrashReporter.shared.capture(error, tags: ["op": "instagram_handoff"])
            outcome = Outcome(title: "Couldn't save the photos", message: "Check your free space and try again.", canOpen: false)
            return
        }

        let text = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty { UIPasteboard.general.string = text }
        Analytics.track(.dumpExported, metadata: ["photo_count": images.count])

        let count = images.count == 1 ? "1 photo" : "\(images.count) photos"
        let pick = images.count == 1
            ? "In Instagram tap +, choose Post and pick the newest photo."
            : "In Instagram tap +, choose Post, turn on Select multiple, then tap them in order starting with the first (newest) one."
        outcome = Outcome(title: "Saved \(count)",
                          message: pick + (text.isEmpty ? "" : " Your caption is copied: paste it in."),
                          canOpen: true)
    }

    /// Saved last-to-first, one at a time, so photo 1 is the newest and shows first.
    nonisolated private static func save(_ images: [Data]) async throws {
        let start = Date()
        for (step, data) in images.reversed().enumerated() {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
                request.creationDate = start.addingTimeInterval(Double(step))
            }
        }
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
