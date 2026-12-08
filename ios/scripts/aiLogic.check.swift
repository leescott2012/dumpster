// Run: swiftc -parse-as-library ios/DumpsterIOS/AILogic.swift ios/scripts/aiLogic.check.swift -o /tmp/al && /tmp/al
import Foundation

func check(_ c: Bool, _ m: String) { if !c { print("FAIL: \(m)"); exit(1) } }

@main struct Check {
    static func main() {
        let now = Date(timeIntervalSince1970: 1000)
        let payload = Data(#"{"exp":4600,"sub":"a?>"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        check(AILogic.secondsLeft("h.\(payload).s", now: now) == 3600, "reads exp")
        check(AILogic.secondsLeft("garbage", now: now) == 0, "unreadable renews")

        let ids = ["a", "b", "c", "d"], pool: Set<String> = ["x", "y"]
        func run(_ e: [AILogic.Edit]) -> [String] { AILogic.apply(e, to: ids, pool: pool) }
        check(run([.reorder(["c", "a"])]) == ["c", "a", "b", "d"], "partial reorder keeps the rest")
        check(run([.reorder(["d", "d", "zz", "a", "b", "c"])]) == ["d", "a", "b", "c"], "no dupes or strangers")
        check(run([.reorder([])]) == ids, "empty reorder")
        check(run([.swapOut(0), .swapOut(2)]) == ["b", "d"], "indexes mean the shown list")
        check(run([.swapOut(1), .swapIn("x", at: 1)]) == ["a", "x", "c", "d"], "swap")
        check(run([.swapIn("x", at: 0), .swapOut(0)]) == ["x", "b", "c", "d"], "swap, other order")
        check(run([.swapIn("x", at: nil), .reorder(["x", "a"])]) == ["x", "a", "b", "c", "d"], "new photo survives reorder")
        check(run([.swapIn("x", at: -3), .swapIn("x", at: 2), .swapIn("zz", at: 0), .swapOut(9)]) == ["x"] + ids, "bad input")
        let mixed = AILogic.apply([.swapOut(1), .reorder(["c", "a"])], to: ["a", "v", "b", "c"], pool: [], videos: ["v"])
        check(mixed == ["c", "v", "a"], "video keeps its slot and is not counted")
        let eight = (1...8).map { "p\($0)" }
        check(AILogic.mixVideos(eight, ["v1", "v2", "v3"]) == ["p1", "p2", "p3", "v1", "p4", "p5", "p6", "v2", "p7", "p8"], "videos spread evenly")
        check(AILogic.mixVideos(["p"], ["v"]) == ["p", "v"], "one of each")
        check(AILogic.mixVideos(eight, []) == eight, "no videos")
        check(AILogic.mixVideos((1...20).map { "\($0)" }, ["v"]).count == 20, "never past 20")
        print("aiLogic ok")
    }
}
