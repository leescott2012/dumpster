import Foundation
import CoreGraphics

/// Crop-editor math, a port of web CropSheet.tsx. All in stage points, origin top-left.
/// The image is aspect-fitted and centered on the stage, then straightened (rotated about
/// the stage center) and zoomed so the crop frame never shows empty canvas.
/// Check: ios/scripts/crop.check.swift
struct CropGeometry {
    var stage: CGSize
    var image: CGSize      // working image, pixels

    static let minEdge: CGFloat = 48

    /// -1 / 0 / 1 per axis; (0, 0) moves the whole frame.
    struct Handle: Hashable { let x: Int; let y: Int }

    var fit: CGFloat { min(stage.width / max(image.width, 1), stage.height / max(image.height, 1)) }
    private var center: CGPoint { CGPoint(x: stage.width / 2, y: stage.height / 2) }

    var full: CGRect { centered(CGSize(width: image.width * fit, height: image.height * fit)) }

    private func centered(_ size: CGSize) -> CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Frame corners relative to the stage center, un-rotated by the straighten angle.
    private func cornerOffsets(_ r: CGRect, _ degrees: Double) -> [CGPoint] {
        let a = degrees * .pi / 180
        let c = CGFloat(cos(a)), s = CGFloat(sin(a))
        return [(r.minX, r.minY), (r.maxX, r.minY), (r.minX, r.maxY), (r.maxX, r.maxY)].map { x, y in
            let dx = x - center.x, dy = y - center.y
            return CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
        }
    }

    func neededZoom(_ r: CGRect, angle: Double) -> CGFloat {
        cornerOffsets(r, angle).reduce(1) {
            max($0, 2 * abs($1.x) / (image.width * fit), 2 * abs($1.y) / (image.height * fit))
        }
    }

    func covered(_ r: CGRect, angle: Double, zoom: CGFloat) -> Bool {
        cornerOffsets(r, angle).allSatisfy {
            abs($0.x) <= image.width * fit * zoom / 2 + 0.5 && abs($0.y) <= image.height * fit * zoom / 2 + 0.5
        }
    }

    /// The frame after dragging `handle` by (dx, dy) from `start`. `ratio` (w/h) holds the shape.
    func resize(_ handle: Handle, from start: CGRect, dx: CGFloat, dy: CGFloat, ratio: CGFloat?) -> CGRect {
        if handle.x == 0 && handle.y == 0 { return start.offsetBy(dx: dx, dy: dy) }
        let m = Self.minEdge
        var l = start.minX, t = start.minY, r = start.maxX, b = start.maxY
        guard let rr = ratio else {
            if handle.x < 0 { l = min(l + dx, r - m) }
            if handle.x > 0 { r = max(r + dx, l + m) }
            if handle.y < 0 { t = min(t + dy, b - m) }
            if handle.y > 0 { b = max(b + dy, t + m) }
            return CGRect(x: l, y: t, width: r - l, height: b - t)
        }
        let draggedW = handle.x < 0 ? r - (l + dx) : (r + dx) - l
        let draggedH = handle.y < 0 ? b - (t + dy) : (b + dy) - t
        if handle.x != 0 && handle.y != 0 {            // corner: opposite corner is the anchor
            let w = max(m, draggedW), h = w / rr
            return CGRect(x: handle.x < 0 ? r - w : l, y: handle.y < 0 ? b - h : t, width: w, height: h)
        }
        if handle.y != 0 {                             // top/bottom edge: centered across
            let h = max(m / rr, draggedH), w = h * rr
            return CGRect(x: start.midX - w / 2, y: handle.y < 0 ? b - h : t, width: w, height: h)
        }
        let w = max(m, draggedW), h = w / rr
        return CGRect(x: handle.x < 0 ? r - w : l, y: start.midY - h / 2, width: w, height: h)
    }

    /// Furthest valid frame on the way from `current` to `wanted`, so a drag slides instead of freezing.
    func slide(from current: CGRect, to wanted: CGRect, angle: Double, zoom: CGFloat) -> CGRect {
        if covered(wanted, angle: angle, zoom: zoom) { return wanted }
        // Moving the whole frame: one axis at a time, so it glides along an edge.
        if wanted.size == current.size && wanted.minX != current.minX && wanted.minY != current.minY {
            let across = slide(from: current, to: CGRect(origin: CGPoint(x: wanted.minX, y: current.minY), size: current.size), angle: angle, zoom: zoom)
            return slide(from: across, to: CGRect(origin: CGPoint(x: across.minX, y: wanted.minY), size: current.size), angle: angle, zoom: zoom)
        }
        func mix(_ t: CGFloat) -> CGRect {
            CGRect(x: current.minX + (wanted.minX - current.minX) * t,
                   y: current.minY + (wanted.minY - current.minY) * t,
                   width: current.width + (wanted.width - current.width) * t,
                   height: current.height + (wanted.height - current.height) * t)
        }
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<8 {
            let mid = (lo + hi) / 2
            if covered(mix(mid), angle: angle, zoom: zoom) { lo = mid } else { hi = mid }
        }
        return mix(lo)
    }

    /// Largest centered frame of this shape that still sits on the picture.
    func fitting(ratio: CGFloat, angle: Double, zoom: CGFloat) -> CGRect {
        let w = min(image.width * fit * zoom, image.height * fit * zoom * ratio)
        var r = centered(CGSize(width: w, height: w / ratio))
        for _ in 0..<80 where !covered(r, angle: angle, zoom: zoom) {
            r = centered(CGSize(width: r.width * 0.97, height: r.height * 0.97))
        }
        return r
    }
}
