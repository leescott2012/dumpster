// Run: swiftc -parse-as-library ios/DumpsterIOS/Utilities/PinLock.swift ios/scripts/pinLock.check.swift -o /tmp/pl && /tmp/pl
import Foundation

func check(_ c: Bool, _ m: String) { if !c { print("FAIL: \(m)"); exit(1) } }

@main struct Check {
    static func main() {
        let suite = "pinLock.check"
        PinLock.store = UserDefaults(suiteName: suite)!
        PinLock.store.removePersistentDomain(forName: suite)
        // Same bytes as the website: PBKDF2-SHA256, 150k rounds, salt 00..0f, PIN "1234".
        check(PinLock.derive("1234", salt: (0..<16).map { UInt8($0) }) == "c2d2538e0b8c6b7b651f8e426c254556b512e9f0744e0a8e9422946fa153b845", "web hash")
        let t = Date(timeIntervalSince1970: 1000)
        check(PinLock.verify("1234", for: "u", now: t) == .signOut, "no pin")
        PinLock.set("1234", for: "u")
        check(PinLock.hasPin("u") && !PinLock.hasPin("v"), "per account")
        check(PinLock.verify("1234", for: "u", now: t) == .ok, "right pin")
        check(PinLock.verify("0000", for: "u", now: t) == .wrong(remaining: 4, waitSeconds: 0), "1st")
        check(PinLock.verify("0000", for: "u", now: t) == .wrong(remaining: 3, waitSeconds: 0), "2nd")
        check(PinLock.verify("0000", for: "u", now: t) == .wrong(remaining: 2, waitSeconds: 30), "3rd")
        check(PinLock.verify("1234", for: "u", now: t) == .wrong(remaining: 2, waitSeconds: 30), "waits even if right")
        check(PinLock.verify("0000", for: "u", now: t + 31) == .wrong(remaining: 1, waitSeconds: 60), "4th")
        check(PinLock.verify("0000", for: "u", now: t + 100) == .signOut && !PinLock.hasPin("u"), "5th wipes")
        PinLock.store.removePersistentDomain(forName: suite)
        print("pinLock ok")
    }
}
