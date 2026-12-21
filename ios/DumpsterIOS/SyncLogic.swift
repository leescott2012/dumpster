import Foundation
import CoreGraphics
import ImageIO

/// The rules behind CloudSync, free of SwiftData and UIKit so ios/scripts/sync.check.swift can run them.
enum SyncLogic {
    /// Two devices changed the same ordered list. Combine them against the last version both agreed
    /// on (`base`): additions from either side are kept, a removal on either side sticks, and the
    /// order comes from `mine` if it changed, else from `theirs`. With no base (first time they meet)
    /// everything from both is kept. Same rules as server/mergeOrder.ts on the web; keep in step.
    static func mergeOrder(base: [String]?, mine: [String], theirs: [String]) -> [String] {
        let m = unique(mine), t = unique(theirs)
        guard let base else { return unique(m + t) }
        let removed = Set(base.filter { !m.contains($0) || !t.contains($0) })
        let (lead, other) = m != base ? (m, t) : (t, m)
        var out = lead.filter { !removed.contains($0) }
        for (i, id) in other.enumerated() where !removed.contains(id) && !out.contains(id) {
            // Put it after the same neighbour it follows on the other device.
            let at = other[..<i].reversed().lazy.compactMap { out.firstIndex(of: $0) }.first.map { $0 + 1 } ?? 0
            out.insert(id, at: at)
        }
        return out
    }

    /// A dump's captions, same idea as mergeOrder: only one side changed since both agreed -> take that side;
    /// both changed (or first meeting) -> keep everything from both. Same rules as mergeCaps in workspaceSync.ts.
    static func mergeCaptions(last: [String]?, mine: [String], theirs: [String]) -> [String] {
        if mine == theirs { return mine }
        if let last { if mine == last { return theirs }; if theirs == last { return mine } }
        return unique(mine + theirs)
    }

    static func unique(_ a: [String]) -> [String] {
        var seen = Set<String>()
        return a.filter { seen.insert($0).inserted }
    }

    /// Videos stay on this iPhone, so the account's list has none: put them back where they were.
    static func weave(videosFrom old: [String], isVideo: (String) -> Bool, into photos: [String]) -> [String] {
        var out = photos
        for (i, id) in old.enumerated() where isVideo(id) { out.insert(id, at: min(i, out.count)) }
        return out
    }
}

/// Recognises two copies of the SAME picture (another size, another save), not merely similar ones.
struct PhotoTwin {
    let pixels: Int            // of the full picture, to keep the best copy
    private let ratio: Double
    private let bits: [UInt64] // 256 light/dark steps between neighbours
    private let small: [UInt8] // 16x16 colour

    init?(url: URL) {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let gray = Self.draw(thumb, 17, 16), let colour = Self.draw(thumb, 16, 16) else { return nil }
        pixels = w * h
        ratio = Double(thumb.width) / Double(max(1, thumb.height))
        func light(_ x: Int, _ y: Int) -> Int {
            let i = (y * 17 + x) * 4
            return 299 * Int(gray[i]) + 587 * Int(gray[i + 1]) + 114 * Int(gray[i + 2])
        }
        var b = [UInt64](repeating: 0, count: 4)
        for y in 0..<16 { for x in 0..<16 where light(x, y) > light(x + 1, y) {
            let n = y * 16 + x
            b[n / 64] |= 1 << UInt64(n % 64)
        } }
        bits = b
        small = colour
    }

    func matches(_ o: PhotoTwin) -> Bool {
        guard abs(ratio - o.ratio) / ratio < 0.02,
              zip(bits, o.bits).reduce(0, { $0 + ($1.0 ^ $1.1).nonzeroBitCount }) <= 14 else { return false }
        let off = zip(small, o.small).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(off) / Double(small.count) < 2.5
    }

    private static func draw(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return data
    }

    /// Groups of two or more ids that are the same picture, in the order given.
    static func groups(_ items: [(id: String, twin: PhotoTwin)]) -> [[String]] {
        var used = Set<String>(), out: [[String]] = []
        for (i, a) in items.enumerated() where !used.contains(a.id) {
            let same = items[(i + 1)...].filter { !used.contains($0.id) && a.twin.matches($0.twin) }.map(\.id)
            if !same.isEmpty { out.append([a.id] + same); used.formUnion(same) }
        }
        return out
    }
}
