import Foundation
import SwiftData

/// A single carousel "dump" — an ordered set of up to ~20 photos with a title.
/// `photoIDs` references DumpPhoto.id values; resolution is done at the view layer.
@Model
final class PhotoDump {

    @Attribute(.unique) var id: String
    var num: Int
    var title: String
    // Ordered. Cap at 20 per Instagram carousel limit. Holds DumpPhoto ids and, for videos,
    // VideoItem ids. Videos are never DumpPhotos, so AI/upload code that resolves
    // photos from these ids cannot see them.
    var photoIDs: [String]
    var vibeBadge: String?        // nil or "mismatch"
    var liked: Bool
    var isAIGenerated: Bool       // true = created by AUTO-GENERATE
    var titleApproved: Bool?      // true = kept, false = rejected, nil = untouched
    var rating: String?           // "up" | "down" | nil — mirrors web Dump.rating
    var archived: Bool = false    // hidden from the main list, restorable (mirrors web archive)
    var vibe: String? = nil       // one-or-two-word caption vibe from the last Generate Captions (mirrors web Dump.vibe)
    var isPublic: Bool = false    // visible to accepted connections (mirrors web Dump.public); default private
    var createdAt: Date

    init(
        id: String = "d-\(Date.now.timeIntervalSince1970)",
        num: Int,
        title: String = "Untitled Dump",
        photoIDs: [String] = [],
        vibeBadge: String? = nil,
        liked: Bool = false,
        isAIGenerated: Bool = false,
        titleApproved: Bool? = nil,
        rating: String? = nil,
        archived: Bool = false
    ) {
        self.id = id
        self.num = num
        self.title = title
        self.photoIDs = photoIDs
        self.vibeBadge = vibeBadge
        self.liked = liked
        self.isAIGenerated = isAIGenerated
        self.titleApproved = titleApproved
        self.rating = rating
        self.archived = archived
        self.createdAt = Date()
    }
}

/// One slide of a dump, in carousel order.
enum DumpSlide: Identifiable {
    case photo(DumpPhoto)
    case video(VideoItem)   // device-only, never uploaded

    var id: String {
        switch self {
        case .photo(let p): return p.id
        case .video(let v): return v.id
        }
    }
}

extension PhotoDump {
    func slides(_ photos: [DumpPhoto], _ videos: [VideoItem]) -> [DumpSlide] {
        let p = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let v = Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return photoIDs.compactMap { id in p[id].map(DumpSlide.photo) ?? v[id].map(DumpSlide.video) }
    }
}
