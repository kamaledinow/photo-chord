import AVFoundation

/// Синтезатор: 12 голосов по числу цветовых секторов.
/// Параметры пишутся с главного потока и читаются в аудиопотоке (для демки этого достаточно).
final class Synth {
    private let sr: Float
    let target = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    let tremRate = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    let tremDepth = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    let params = UnsafeMutablePointer<Float>.allocate(capacity: 4)   // baseHz, harmonics, drive, cutoff
    private let phase = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    private let trem = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    private let amp = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    private var base: Float = 196
    private var lp: Float = 0

    init(sampleRate: Float) {
        sr = sampleRate
        for p in [target, tremRate, tremDepth, phase, trem, amp] { p.initialize(repeating: 0, count: 12) }
        params.initialize(repeating: 0, count: 4)
        params[0] = 196; params[1] = 0.3; params[2] = 1; params[3] = 4000
    }

    deinit {
        for p in [target, tremRate, tremDepth, phase, trem, amp, params] { p.deallocate() }
    }

    func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) {
        guard buffers.count > 0, let raw = buffers[0].mData else { return }
        let out = raw.assumingMemoryBound(to: Float.self)
        let twoPi = Float.pi * 2
        let dt = 1 / sr
        let alpha = 1 - expf(-twoPi * params[3] / sr)
        let harm = params[1]
        let drive = max(1, params[2])
        let norm = tanhf(drive)
        let baseTarget = params[0]

        for n in 0..<frames {
            base += (baseTarget - base) * 0.0004
            var s: Float = 0
            for k in 0..<12 {
                amp[k] += (target[k] - amp[k]) * 0.0006
                if amp[k] < 0.0001 { continue }
                // Сектор k -> нота на квинтовом круге.
                let f = base * exp2f(Float((k * 7) % 12) / 12)
                phase[k] += twoPi * f * dt
                if phase[k] > twoPi { phase[k] -= twoPi }
                trem[k] += twoPi * tremRate[k] * dt
                if trem[k] > twoPi { trem[k] -= twoPi }
                let gain = 1 - tremDepth[k] * 0.5 * (1 - cosf(trem[k]))
                let p = phase[k]
                s += amp[k] * gain * (sinf(p) + harm * 0.5 * sinf(2 * p) + harm * 0.25 * sinf(3 * p))
            }
            s = tanhf(s * drive) / norm      // мягкий клиппинг
            lp += alpha * (s - lp)           // фильтр: низкий контраст = глухой звук
            out[n] = lp * 0.35
        }

        if buffers.count > 1 {
            for b in 1..<buffers.count {
                if let d = buffers[b].mData { memcpy(d, raw, frames * MemoryLayout<Float>.size) }
            }
        }
    }
}

final class ToneEngine {
    private let engine = AVAudioEngine()
    private let synth = Synth(sampleRate: 44100)

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let node = AVAudioSourceNode(format: format) { [synth] _, _, frameCount, abl -> OSStatus in
            synth.render(frames: Int(frameCount), buffers: UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func start() {
        guard !engine.isRunning else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
    }

    func stop() { engine.stop() }

    func apply(_ s: Sound) {
        for k in 0..<12 {
            synth.target[k] = s.amp[k]
            synth.tremRate[k] = s.rate[k]
            synth.tremDepth[k] = s.depth[k]
        }
        synth.params[0] = s.baseHz
        synth.params[1] = s.harmonics
        synth.params[2] = s.drive
        synth.params[3] = s.cutoff
    }
}
