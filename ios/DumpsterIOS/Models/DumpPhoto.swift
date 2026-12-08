import Foundation
import SwiftData

/// A single photo in the user's pool. Persisted as a SwiftData entity.
/// The image bytes live on disk under Documents/photos/<localPath>.
@Model
final class DumpPhoto {

    @Attribute(.unique) var id: String
    var localPath: String        // Relative path within app's Documents/photos/
    var filename: String
    var category: String         // e.g. "AUTOMOTIVE", "PORTRAIT", "NIGHTLIFE"
    var labels: [String]         // Free-text labels (Vision output, multiple per photo)
    var starred: Bool
    var isHuji: Bool
    var createdAt: Date
    var dupeDismissed: Bool = false   // true once user marks a flagged possible-duplicate as "not actually a duplicate"
    var originalPath: String? = nil   // pre-crop file, kept so a crop can be reverted

    // MARK: - EXIF / Photo metadata (NATIVE_PORT.md §5)
    // Extract via PHAsset / ImageIO BEFORE any downsample — downsampling strips EXIF.
    // Persisted so subsequent sessions still have it without re-reading from the asset.
    var takenAt: Date?           // EXIF DateTimeOriginal: camera wall-clock time stored as UTC (read it via localTakenAt)
    var lat: Double?             // GPS latitude
    var lng: Double?             // GPS longitude
    var camera: String?          // e.g. "iPhone 14 Pro"
    var lens: String?            // e.g. "iPhone 14 Pro back triple camera 6.86mm f/2.8"
    var iso: Int?
    var focalLength: Double?     // mm
    var fStop: Double?           // e.g. 2.8
    var shutterSpeed: Double?    // seconds (e.g. 0.00025)
    var imageFormat: String?     // "HEIF", "JPEG", "PNG", etc.
    var orientation: Int?        // EXIF orientation 1–8
    var pixelWidth: Int?
    var pixelHeight: Int?
    var fileSize: Int?           // bytes
    /// On-device reverse-geocoded place TEXT (e.g. "Nikki Beach, Miami"). Derived locally
    /// from lat/lng by PlaceNamer; coordinates themselves are never sent anywhere.
    var placeName: String?

    /// `takenAt` as the same clock time in the device's zone — use for display and filters.
    var localTakenAt: Date? { takenAt.map { Self.wallClockToLocal($0) } }

    static func wallClockToLocal(_ wall: Date, zone: TimeZone = .current) -> Date {
        wall.addingTimeInterval(-Double(zone.secondsFromGMT(for: wall)))
    }

    /// Computed: full URL to the image file inside the app sandbox.
    var imageURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(localPath)
    }

    /// Labels plus the place text (never coordinates) for AI caption/Valet context.
    var promptLabels: [String] {
        guard let place = placeName, !place.isEmpty else { return labels }
        return ["taken at \(place)"] + labels
    }

    /// One-line summary injected into AI prompts, matching web's metaLine() format.
    /// e.g. "[taken 2024-09-12 14:32 · iPhone 14 Pro · Nikki Beach, Miami]"
    var metaLine: String? {
        var parts: [String] = []
        if let d = takenAt {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm"
            parts.append("taken \(fmt.string(from: d))")
        }
        if let cam = camera { parts.append(cam) }
        // Place text only; raw coordinates must never reach a prompt (privacy rule).
        if let place = placeName, !place.isEmpty { parts.append(place) }
        guard !parts.isEmpty else { return nil }
        return "[" + parts.joined(separator: " · ") + "]"
    }

    init(
        id: String = "p-\(Int(Date.now.timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))",
        localPath: String,
        filename: String,
        category: String = "LIFESTYLE",
        labels: [String] = [],
        starred: Bool = false,
        isHuji: Bool = false
    ) {
        self.id = id
        self.localPath = localPath
        self.filename = filename
        self.category = category
        self.labels = labels
        self.starred = starred
        self.isHuji = isHuji
        self.createdAt = Date()
    }
}
