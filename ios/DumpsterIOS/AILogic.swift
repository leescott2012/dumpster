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

    enum Edit {
        case reorder([String])
        case swapIn(String, at: Int?)
        case swapOut(Int)
    }

    /// A dump's photo order after the Valet's edits. Photos leave only through swapOut.
    static func apply(_ edits: [Edit], to ids: [String], pool: Set<String>) -> [String] {
        var out = ids
        for edit in edits {
            switch edit {
            case .reorder(let wanted):
                // Listed photos first, in the Valet's order; anything it left out stays, after them.
                var seen = Set<String>()
                out = (wanted.filter(Set(out).contains) + out).filter { seen.insert($0).inserted }
            case .swapIn(let id, let at):
                guard pool.contains(id), !out.contains(id), out.count < 20 else { continue }
                out.insert(id, at: min(max(at ?? out.count, 0), out.count))
            case .swapOut(let i):
                // The Valet counts positions in the list it was shown, not the half-edited one.
                guard ids.indices.contains(i) else { continue }
                out.removeAll { $0 == ids[i] }
            }
        }
        return out
    }
}
