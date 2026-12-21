// Run: swiftc -parse-as-library ios/DumpsterIOS/SyncLogic.swift ios/scripts/sync.check.swift -o /tmp/syc && /tmp/syc [folder of photos]
import Foundation

func check(_ c: Bool, _ m: String) { if !c { print("FAIL: \(m)"); exit(1) } }
func M(_ b: String?, _ m: String, _ t: String) -> String {
    SyncLogic.mergeOrder(base: b.map { $0.map(String.init) }, mine: m.map(String.init), theirs: t.map(String.init)).joined()
}

@main struct Check {
    static func main() {
        // Same cases as the web's server/dumpSync.check.ts.
        check(M(nil, "abc", "cbd") == "abcd", "first meeting keeps both")
        check(M("abc", "abc", "cab") == "cab", "their reorder")
        check(M("abc", "cba", "abc") == "cba", "my reorder")
        check(M("abc", "ab", "abc") == "ab", "my removal sticks")
        check(M("abc", "abc", "bc") == "bc", "their removal sticks")
        check(M("abc", "abcx", "aybc") == "aybcx", "both additions")
        check(M("abc", "bca", "zabc") == "zbca", "new cover from the other side")
        check(M("", "ab", "ab") == "ab", "empty base")
        let v: (String) -> Bool = { $0.hasPrefix("v") }
        check(SyncLogic.weave(videosFrom: ["a", "v1", "b"], isVideo: v, into: ["b", "c"]) == ["b", "v1", "c"], "video keeps its place")
        check(SyncLogic.weave(videosFrom: ["a", "b", "v1"], isVideo: v, into: ["a"]) == ["a", "v1"], "video at the end")
        check(SyncLogic.mergeCaptions(last: ["a"], mine: ["a"], theirs: ["a", "b"]) == ["a", "b"], "web added a caption")
        check(SyncLogic.mergeCaptions(last: ["a", "b"], mine: ["a"], theirs: ["a", "b"]) == ["a"], "phone removed one")
        check(SyncLogic.mergeCaptions(last: ["a"], mine: ["a", "c"], theirs: ["a", "b"]) == ["a", "c", "b"], "both added")
        check(SyncLogic.mergeCaptions(last: nil, mine: ["x"], theirs: []) == ["x"], "first meeting keeps the phone's")
        if let folder = CommandLine.arguments.dropFirst().first {
            let files = try! FileManager.default.contentsOfDirectory(atPath: folder).sorted()
            let items = files.compactMap { f in PhotoTwin(url: URL(fileURLWithPath: folder + "/" + f)).map { (id: f, twin: $0) } }
            print("\(items.count) of \(files.count) photos read")
            PhotoTwin.groups(items).forEach { print("same:", $0.joined(separator: "  ")) }
        }
        print("sync ok")
    }
}
