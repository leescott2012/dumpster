import UIKit
import Vision

// MARK: - Models

struct AnalyzedPhoto {
    let image: UIImage
    let localURL: URL
    let filename: String
    let category: String
    let clusterKey: String
    let faceCount: Int
    /// Top Vision labels for this photo (used for caption generation).
    let labels: [String]
}

struct PhotoCluster {
    let title: String
    let category: String
    let photos: [AnalyzedPhoto]
    var fromAI = false   // server picked photos, order and title — keep them

    /// Aggregate all unique labels across photos in this cluster.
    var allLabels: [String] {
        let all = photos.flatMap { $0.labels }
        // Deduplicate while preserving order
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }
}

// MARK: - Photo Analyzer

class PhotoAnalyzer {

    // Map Vision labels → DUMPSTER categories (expanded for better matching)
    private static let categoryMap: [(keywords: [String], category: String, clusterKey: String)] = [
        (["car", "vehicle", "automobile", "truck", "motorcycle", "sports car", "racing",
          "lambo", "ferrari", "porsche", "rim", "wheel", "engine", "steering wheel",
          "dashboard", "sedan", "coupe", "convertible"],
         "AUTOMOTIVE", "automotive"),

        (["face", "person", "people", "man", "woman", "portrait", "selfie",
          "crowd", "human", "head", "smile", "hair"],
         "PORTRAIT", "portrait"),

        (["night", "dark", "bar", "club", "disco", "neon", "party", "drink",
          "alcohol", "cocktail", "beer", "wine", "concert", "stage", "light",
          "nightclub", "dance"],
         "NIGHTLIFE", "nightlife"),

        (["food", "meal", "restaurant", "pizza", "sushi", "dessert", "coffee",
          "dining", "plate", "table", "breakfast", "lunch", "dinner", "snack",
          "cuisine", "chef", "bakery"],
         "DINING", "dining"),

        (["gym", "fitness", "workout", "exercise", "sport", "running",
          "basketball", "training", "weights", "yoga", "athlete", "muscle"],
         "FITNESS", "fitness"),

        (["beach", "ocean", "sea", "travel", "vacation", "sunset", "mountain",
          "nature", "sky", "palm tree", "sand", "water", "landscape", "horizon",
          "tropical", "island", "coast", "lake", "forest"],
         "TRAVEL", "travel"),

        (["building", "architecture", "skyscraper", "hotel", "city", "urban",
          "interior", "house", "room", "design", "structure", "window",
          "bridge", "tower", "facade"],
         "ARCHITECTURE", "architecture"),

        (["art", "museum", "gallery", "painting", "sculpture", "exhibition",
          "drawing", "canvas", "creative", "mural", "graffiti"],
         "ART", "art"),

        (["fashion", "clothing", "outfit", "shoes", "style", "model", "dress",
          "shirt", "pants", "sneakers", "jewelry", "watch", "handbag",
          "sunglasses", "accessories"],
         "FASHION", "fashion"),

        (["studio", "music", "recording", "microphone", "concert", "instrument",
          "guitar", "piano", "drums", "audio", "headphones", "vinyl",
          "turntable", "speaker"],
         "STUDIO", "studio"),
    ]

    // MARK: - Analyze

    /// Analyze the pool and return AT MOST ONE cluster — web parity: auto-gen
    /// builds a single dump per run (web uses only clusters[0] and its offline
    /// fallback fills from the second-biggest category bucket to reach the
    /// target count; see dumpster-web offlineAutoGen.ts).
    ///
    /// `targetCount == nil` is AUTO mode (web: targetCount === null, "Claude
    /// will decide (2-20)") — instead of topping up from secondary category
    /// buckets to hit an exact count, the primary bucket's own natural size
    /// (clamped 2–20) decides how many photos land in the dump.
    static func analyze(images: [(UIImage, URL)], targetCount: Int?, completion: @escaping ([PhotoCluster]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            var analyzed: [AnalyzedPhoto] = []
            let group = DispatchGroup()
            let lock = NSLock()
            let semaphore = DispatchSemaphore(value: 2)

            for (image, url) in images {
                semaphore.wait()
                group.enter()

                analyzeImage(image: image, url: url) { result in
                    lock.lock()
                    analyzed.append(result)
                    lock.unlock()
                    semaphore.signal()
                    group.leave()
                }
            }

            group.wait()

            // Build clusters
            var clusters: [String: [AnalyzedPhoto]] = [:]
            for photo in analyzed {
                clusters[photo.clusterKey, default: []].append(photo)
            }

            // Largest category bucket = primary; fill from next-biggest
            // buckets if the primary is short of targetCount.
            let sorted = clusters.values.sorted { $0.count > $1.count }
            guard let primary = sorted.first, !primary.isEmpty else {
                DispatchQueue.main.async { completion([]) }
                return
            }

            var picked: [AnalyzedPhoto] = []
            if let targetCount {
                let cap = min(max(targetCount, 2), 20)
                for bucket in sorted {
                    if picked.count >= cap { break }
                    picked.append(contentsOf: bucket.prefix(cap - picked.count))
                }
            } else {
                // AUTO: primary bucket only, no cross-category top-up.
                let cap = min(max(primary.count, 2), 20)
                picked = Array(primary.prefix(cap))
            }

            let single = PhotoCluster(
                title: dumpTitle(for: primary[0].clusterKey, photos: picked),
                category: primary[0].category,
                photos: picked
            )

            DispatchQueue.main.async { completion([single]) }
        }
    }

    // MARK: - Single Image Analysis

    /// Classify one image on-device — the offline / no-credits fallback for the
    /// server AI labeler (LabelService). `analyzeImage`'s completion fires
    /// synchronously (VNImageRequestHandler.perform is blocking), so this
    /// returns directly.
    static func classifySingle(image: UIImage) -> (category: String, labels: [String]) {
        var result: (category: String, labels: [String]) = ("LIFESTYLE", [])
        analyzeImage(image: image, url: URL(fileURLWithPath: "/inline")) { analyzed in
            result = (analyzed.category, analyzed.labels)
        }
        return result
    }

    private static func analyzeImage(image: UIImage, url: URL, completion: @escaping (AnalyzedPhoto) -> Void) {
        // Use CGImage-based handler as fallback if URL fails (temp files can be tricky)
        guard let cgImage = image.cgImage else {
            completion(AnalyzedPhoto(
                image: image, localURL: url, filename: url.lastPathComponent,
                category: "LIFESTYLE", clusterKey: "lifestyle", faceCount: 0, labels: []
            ))
            return
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        var topCategory = "LIFESTYLE"
        var topClusterKey = "lifestyle"
        var faceCount = 0
        var collectedLabels: [String] = []

        let classifyRequest = VNClassifyImageRequest { request, error in
            if let error {
                print("[PhotoAnalyzer] Classification error: \(error.localizedDescription)")
                return
            }
            guard let observations = request.results as? [VNClassificationObservation] else { return }

            // Confidence threshold now driven by the user's sensitivity setting
            // (Settings > AI > Labeling Sensitivity) — it was a slider that changed
            // a stored value nothing downstream ever read, so dragging it did
            // literally nothing to classification behavior. Higher sensitivity =
            // lower threshold = more labels pass. At the default 0.5 this lands on
            // 0.10, preserving the previously-hardcoded behavior; 0.01 at max
            // (nearly everything passes, noisy) to 0.20 at min (strict, fewer labels).
            let sensitivity = LLMService.shared.labelingSensitivity
            let threshold = max(0.01, 0.20 - sensitivity * 0.19)
            let filtered = observations.filter { $0.confidence > Float(threshold) }
            let topLabels = filtered.prefix(15).map { $0.identifier.lowercased() }
            collectedLabels = Array(topLabels)

            for (keywords, category, clusterKey) in categoryMap {
                if topLabels.contains(where: { label in
                    keywords.contains(where: { keyword in label.contains(keyword) })
                }) {
                    topCategory = category
                    topClusterKey = clusterKey
                    break
                }
            }
        }

        let faceRequest = VNDetectFaceRectanglesRequest { request, _ in
            faceCount = (request.results as? [VNFaceObservation])?.count ?? 0
        }

        do {
            try handler.perform([classifyRequest, faceRequest])
        } catch {
            print("[PhotoAnalyzer] Vision error for \(url.lastPathComponent): \(error)")
        }

        // Prioritize Portrait if faces are detected and current category is generic
        if faceCount >= 1 && (topClusterKey == "lifestyle" || topClusterKey == "fashion") {
            topCategory = "PORTRAIT"
            topClusterKey = "portrait"
        }

        // Add face info to labels if relevant
        if faceCount > 0 && !collectedLabels.contains("face") {
            collectedLabels.insert("face", at: 0)
        }

        completion(AnalyzedPhoto(
            image: image,
            localURL: url,
            filename: url.lastPathComponent,
            category: topCategory,
            clusterKey: topClusterKey,
            faceCount: faceCount,
            labels: collectedLabels
        ))
    }

    // MARK: - Dump Titles

    private static func dumpTitle(for key: String, photos: [AnalyzedPhoto]) -> String {
        let count = photos.count
        switch key {
        case "automotive":   return count > 3 ? "Luxury Flex: Cars & Vibes" : "The Whips"
        case "portrait":     return count > 4 ? "The Crew" : "Portraits"
        case "nightlife":    return count > 3 ? "Night Out: After Dark" : "Night Vibes"
        case "dining":       return count > 2 ? "Good Eats & Drinks" : "Dining"
        case "fitness":      return "Grind Season"
        case "travel":       return count > 3 ? "On The Road" : "Scenic Views"
        case "architecture": return "Architecture & Space"
        case "art":          return "Art & Culture"
        case "fashion":      return "The Fits"
        case "studio":       return "Studio Session"
        default:             return "Lifestyle"
        }
    }
}

