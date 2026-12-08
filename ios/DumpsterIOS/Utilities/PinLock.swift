import Foundation
import Security
import CommonCrypto

/// 4-digit PIN that unlocks the app on THIS iPhone after a normal sign-in.
/// Same mechanism as the website (client/src/lib/pinLock.ts): only a salted PBKDF2-SHA256
/// hash (150k rounds) is kept on the device, never sent anywhere. Wrong PINs:
/// 3 fails -> 30s wait, 4 -> 60s, 5 -> PIN wiped and sign in again with a code.
enum PinLock {
    static var store = UserDefaults.standard
    static let maxFails = 5

    private struct Record: Codable { var salt: String; var hash: String; var fails: Int; var lockedUntil: Double }

    enum Result: Equatable {
        case ok
        case wrong(remaining: Int, waitSeconds: Int)
        case signOut
    }

    private static func key(_ uid: String) -> String { "dumpster_pin_v1_\(uid)" }

    private static func read(_ uid: String) -> Record? {
        store.data(forKey: key(uid)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    private static func write(_ uid: String, _ r: Record) {
        store.set(try? JSONEncoder().encode(r), forKey: key(uid))
    }

    static func hasPin(_ uid: String) -> Bool { read(uid) != nil }
    static func remove(_ uid: String) { store.removeObject(forKey: key(uid)) }

    static func set(_ pin: String, for uid: String) {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess,
              let hash = derive(pin, salt: bytes) else { return }
        write(uid, Record(salt: hex(bytes), hash: hash, fails: 0, lockedUntil: 0))
    }

    static func verify(_ pin: String, for uid: String, now: Date = Date()) -> Result {
        guard var r = read(uid) else { return .signOut }
        let wait = Int((r.lockedUntil - now.timeIntervalSince1970).rounded(.up))
        if wait > 0 { return .wrong(remaining: maxFails - r.fails, waitSeconds: wait) }
        let salt = stride(from: 0, to: r.salt.count - 1, by: 2).compactMap { i in
            UInt8(r.salt.dropFirst(i).prefix(2), radix: 16)
        }
        if derive(pin, salt: salt) == r.hash {
            r.fails = 0; r.lockedUntil = 0
            write(uid, r)
            return .ok
        }
        r.fails += 1
        if r.fails >= maxFails { remove(uid); return .signOut }
        let seconds = r.fails >= 4 ? 60 : r.fails >= 3 ? 30 : 0
        r.lockedUntil = seconds > 0 ? now.timeIntervalSince1970 + Double(seconds) : 0
        write(uid, r)
        return .wrong(remaining: maxFails - r.fails, waitSeconds: seconds)
    }

    private static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    static func derive(_ pin: String, salt: [UInt8]) -> String? {
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pin, pin.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 150_000, &out, out.count)
        return status == kCCSuccess ? hex(out) : nil
    }
}
