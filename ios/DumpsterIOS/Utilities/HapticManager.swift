import AVFoundation
import CoreHaptics
import UIKit

final class HapticManager {

    static let shared = HapticManager()

    private var engine: CHHapticEngine?
    private var engineReady = false

    private init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            engine = try CHHapticEngine()
            engine?.stoppedHandler = { [weak self] _ in self?.engineReady = false }
            engine?.resetHandler = { [weak self] in self?.startEngine() }
            startEngine()
        } catch {
            // Haptics unavailable on this device
        }
    }

    private func startEngine() {
        try? engine?.start()
        engineReady = true
    }

    // MARK: - Public Patterns

    /// Light tick — drag hover, selection toggle, filter tap
    func playTick() {
        play([
            event(.hapticTransient, intensity: 0.45, sharpness: 0.9, at: 0),
        ])
    }

    /// Double tap — photo added to dump, title approved
    func playAdded() {
        play([
            event(.hapticTransient, intensity: 0.5,  sharpness: 0.7, at: 0),
            event(.hapticTransient, intensity: 0.75, sharpness: 0.8, at: 0.09),
        ])
    }

    /// Triple ascending — captions generated, batch import complete, peak zone reached
    func playSuccess() {
        play([
            event(.hapticTransient, intensity: 0.4, sharpness: 0.5, at: 0),
            event(.hapticTransient, intensity: 0.65, sharpness: 0.65, at: 0.1),
            event(.hapticTransient, intensity: 0.9, sharpness: 0.8, at: 0.2),
        ])
    }

    /// Soft thud + short buzz — remove photo from dump
    func playRemove() {
        play([
            event(.hapticTransient,  intensity: 0.7, sharpness: 0.3, at: 0),
            event(.hapticContinuous, intensity: 0.3, sharpness: 0.1, at: 0.04, duration: 0.1),
        ])
    }

    /// Strong impact + sustained rumble — delete dump
    func playDelete() {
        play([
            event(.hapticTransient,  intensity: 1.0, sharpness: 0.2, at: 0),
            event(.hapticContinuous, intensity: 0.6, sharpness: 0.15, at: 0.04, duration: 0.18),
        ])
    }

    /// Bouncing decay — drag-and-drop complete
    func playDrop() {
        let timings: [(Double, Float)] = [(0.0, 1.0), (0.1, 0.65), (0.18, 0.4), (0.24, 0.2)]
        play(timings.map { event(.hapticTransient, intensity: $0.1, sharpness: 0.9, at: $0.0) })
    }

    /// Soft "lub-dub" — the tour's glow ring, once per pulse
    func playPulse() {
        play([
            event(.hapticTransient, intensity: 0.35, sharpness: 0.2, at: 0),
            event(.hapticTransient, intensity: 0.2,  sharpness: 0.2, at: 0.14),
        ])
    }

    /// Three soft pulses — warning / vibe mismatch
    func playWarning() {
        play([
            event(.hapticContinuous, intensity: 0.45, sharpness: 0.5, at: 0.0,  duration: 0.12),
            event(.hapticContinuous, intensity: 0.60, sharpness: 0.5, at: 0.2,  duration: 0.12),
            event(.hapticContinuous, intensity: 0.75, sharpness: 0.5, at: 0.4,  duration: 0.12),
        ])
    }

    // MARK: - Private helpers

    private func event(
        _ type: CHHapticEvent.EventType,
        intensity: Float,
        sharpness: Float,
        at time: TimeInterval,
        duration: TimeInterval = 0
    ) -> CHHapticEvent {
        let params = [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ]
        if type == .hapticContinuous {
            return CHHapticEvent(eventType: type, parameters: params, relativeTime: time, duration: duration)
        }
        return CHHapticEvent(eventType: type, parameters: params, relativeTime: time)
    }

    private func play(_ events: [CHHapticEvent]) {
        guard engineReady, let engine else {
            // Fallback to UIKit for devices without CoreHaptics
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            return
        }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player  = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Silently degrade
        }
    }
}


/// A light buzz on every tap anywhere in the app (buttons, tiles, menus, sheets).
/// One recognizer per window: it never blocks or delays the tap it listens to.
final class TapHaptics: NSObject, UIGestureRecognizerDelegate {
    static let shared = TapHaptics()
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    func install() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where !(window.gestureRecognizers ?? []).contains(where: { $0.delegate === self }) {
                let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = self
                window.addGestureRecognizer(tap)
            }
        }
        feedback.prepare()
    }

    @objc private func tapped() {
        feedback.impactOccurred(intensity: 0.7)
        feedback.prepare()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}


/// Small, quiet sounds for the tour. Made in code (no audio files), and silent when the
/// phone's ring/silent switch is on, because the session is "ambient".
enum SoundFX {
    private static var cache: [String: AVAudioPlayer] = [:]
    private static var ready = false

    /// The glowing control was tapped.
    static func pop() { play("pop", [(784, 0.09)]) }
    /// A step finished, or the tour did.
    static func chime() { play("chime", [(523, 0.1), (659, 0.1), (784, 0.1), (1047, 0.24)]) }

    private static func play(_ name: String, _ notes: [(Double, Double)]) {
        if !ready {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            ready = true
        }
        if cache[name] == nil, let p = try? AVAudioPlayer(data: wav(notes)) {
            p.volume = 0.5
            p.prepareToPlay()
            cache[name] = p
        }
        guard let p = cache[name] else { return }
        p.currentTime = 0
        p.play()
    }

    /// Soft sine notes, one after another, as WAV bytes.
    private static func wav(_ notes: [(Double, Double)]) -> Data {
        let rate = 44100.0
        var samples: [Int16] = []
        for (freq, length) in notes {
            for i in 0..<Int(rate * length) {
                let t = Double(i) / rate
                let envelope = min(1, t / 0.004) * exp(-t * 9 / length)   // quick start, soft fade
                samples.append(Int16(sin(2 * .pi * freq * t) * envelope * 0.45 * 32767))
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(Data("RIFF".utf8)); u32(UInt32(36 + samples.count * 2)); d.append(Data("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(UInt32(samples.count * 2))
        samples.forEach { u16(UInt16(bitPattern: $0)) }
        return d
    }
}
