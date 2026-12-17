import CoreHaptics

@MainActor
final class Haptics {
    static var isSupported: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    private var engine: CHHapticEngine?

    func start() {
        guard Self.isSupported else { return }
        if engine == nil {
            guard let e = try? CHHapticEngine() else { return }
            e.playsHapticsOnly = true          // не трогаем аудиосессию, её держит AVAudioEngine
            e.isAutoShutdownEnabled = false
            e.resetHandler = { [weak self] in
                Task { @MainActor in try? self?.engine?.start() }
            }
            engine = e
        }
        try? engine?.start()
    }

    func stop() { engine?.stop() }

    func tap(intensity: Float, sharpness: Float) {
        play([(0, intensity, sharpness)])
    }

    func success() {
        play([(0, 0.9, 0.6), (0.12, 1.0, 0.8)])
    }

    private func play(_ taps: [(time: TimeInterval, intensity: Float, sharpness: Float)]) {
        guard let engine else { return }
        let events = taps.map { t in
            CHHapticEvent(eventType: .hapticTransient,
                          parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: t.intensity),
                                       CHHapticEventParameter(parameterID: .hapticSharpness, value: t.sharpness)],
                          relativeTime: t.time)
        }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
        } catch {}
    }
}
