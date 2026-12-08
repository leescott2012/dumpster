import Foundation

// Pure sign-in and Valet rules.
// Check: swiftc -parse-as-library ios/DumpsterIOS/AILogic.swift ios/scripts/aiLogic.check.swift -o /tmp/al && /tmp/al

enum AILogic {
    /// Seconds until a sign-in token's `exp`. Unreadable = 0, so it gets renewed.
    static func secondsLeft(_ jwt: String, now: Date = Date()) -> TimeInterval {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return 0 }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let data = Data(base64Encoded: b64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = json["exp"] as? Double else { return 0 }
        return exp - now.timeIntervalSince1970
    }

    /// Auto Gen: spread device-only videos through a finished dump (web mixVideos). About one per
    /// four photos, never past 20 slides. Runs after the AI call, so no video reaches the server.
    static func mixVideos(_ photos: [String], _ videos: [String]) -> [String] {
        let n = min(videos.count, max(1, Int((Double(photos.count) / 4).rounded())), max(0, 20 - photos.count))
        guard n > 0, !photos.isEmpty else { return photos }
        let gap = Int((Double(photos.count) / Double(n + 1)).rounded(.up))
        var out: [String] = []
        var v = 0
        for (i, id) in photos.enumerated() {
            out.append(id)
            if v < n, (i + 1) % gap == 0, i + 1 < photos.count { out.append(videos[v]); v += 1 }
        }
        return out + videos[v..<n]
    }

    enum Edit {
        case reorder([String])
        case swapIn(String, at: Int?)
        case swapOut(Int)
    }

    /// A dump's photo order after the Valet's edits. Photos leave only through swapOut.
    /// `videos` ids are hidden from the Valet: it never moves or counts them, and they keep their slots.
    static func apply(_ edits: [Edit], to all: [String], pool: Set<String>, videos: Set<String> = []) -> [String] {
        let ids = all.filter { !videos.contains($0) }
        let videoCount = all.count - ids.count
        var out = ids
        for edit in edits {
            switch edit {
            case .reorder(let wanted):
                // Listed photos first, in the Valet's order; anything it left out stays, after them.
                var seen = Set<String>()
                out = (wanted.filter(Set(out).contains) + out).filter { seen.insert($0).inserted }
            case .swapIn(let id, let at):
                guard pool.contains(id), !out.contains(id), out.count + videoCount < 20 else { continue }
                out.insert(id, at: min(max(at ?? out.count, 0), out.count))
            case .swapOut(let i):
                // The Valet counts positions in the list it was shown, not the half-edited one.
                guard ids.indices.contains(i) else { continue }
                out.removeAll { $0 == ids[i] }
            }
        }
        for (i, id) in all.enumerated() where videos.contains(id) { out.insert(id, at: min(i, out.count)) }
        return out
    }
}
