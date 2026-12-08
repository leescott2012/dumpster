// Run: swiftc -parse-as-library ios/DumpsterIOS/Utilities/CropGeometry.swift ios/scripts/crop.check.swift -o /tmp/cr && /tmp/cr
import Foundation

func check(_ c: Bool, _ m: String) { if !c { print("FAIL: \(m)"); exit(1) } }
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1 }

@main struct Check {
    static func main() {
        let g = CropGeometry(stage: CGSize(width: 300, height: 500), image: CGSize(width: 3000, height: 4000))
        let full = g.full
        check(near(full.width, 300) && near(full.height, 400) && near(full.minY, 50), "aspect fit")
        check(g.covered(full, angle: 0, zoom: 1) && near(g.neededZoom(full, angle: 0), 1), "full frame is covered")
        let z = g.neededZoom(full, angle: 10)
        check(z > 1 && g.covered(full, angle: 10, zoom: z) && !g.covered(full, angle: 10, zoom: 1), "straighten zooms to cover")
        let square = g.fitting(ratio: 1, angle: 0, zoom: 1)
        check(near(square.width, 300) && near(square.height, 300), "square")
        let tall = g.fitting(ratio: 9.0 / 16.0, angle: 20, zoom: 1)
        check(g.covered(tall, angle: 20, zoom: 1) && near(tall.width / tall.height * 100, 56.25), "ratio on a tilted picture")
        let corner = g.resize(.init(x: -1, y: -1), from: full, dx: 60, dy: 0, ratio: 0.75)
        check(near(corner.maxX, full.maxX) && near(corner.maxY, full.maxY) && near(corner.width, 240) && near(corner.height, 320), "locked corner")
        let edge = g.resize(.init(x: 1, y: 0), from: full, dx: -1000, dy: 0, ratio: nil)
        check(near(edge.width, CropGeometry.minEdge) && near(edge.height, full.height), "minimum size")
        let moved = g.slide(from: square, to: square.offsetBy(dx: 500, dy: 500), angle: 0, zoom: 1)
        check(g.covered(moved, angle: 0, zoom: 1) && moved.minY > square.minY, "drag stops at the picture edge")
        print("crop ok")
    }
}
