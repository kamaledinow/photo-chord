import SwiftUI
import PhotosUI
import CoreImage

@MainActor @Observable
final class Model {
    enum Mode: Hashable { case neural, reference }

    var adj = Adjustments()
    var mode: Mode = .neural
    var preview: UIImage?
    var refImage: UIImage?
    var photoDist = [Float](repeating: 0, count: 12)
    var targetDist = [Float](repeating: 0, count: 12)
    var mismatch: Float = 1
    var matchDetail: MatchDistance?
    var referenceAnalysis: ReferenceAnalysis?
    var isPlaying = false
    var pulse = 0                    // счётчик ударов: по нему анимируется индикатор на экране

    // Нейро-оценка (Apple Vision)
    var score: Float?                // оценка текущей правки
    var baseline: Float?             // оценка исходника
    var isUtility = false
    var scoreUnavailable = false

    let tunedThreshold: Float = 0.08
    let hapticsSupported = Haptics.isSupported

    private var big: CIImage?
    private var small: CIImage?
    private var refStats: Stats?
    private var lastStats: Stats?
    private var generation = 0
    private let tone = ToneEngine()
    private let haptics = Haptics()
    private var pulseTask: Task<Void, Never>?
    private var scoreTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private var hintRequest = 0
    private var wasTuned = false

    var delta: Float? {
        guard let score, let baseline else { return nil }
        return score - baseline
    }

    /// 0 = лучше исходника на заметную величину, 1 = заметно хуже. Шкала относительная: ±0.17 к исходной оценке.
    private var wobble: Float? {
        guard let delta else { return nil }
        return 1 - min(1, max(0, 0.5 + 3 * delta))
    }

    var hasTarget: Bool {
        mode == .neural ? wobble != nil : refStats != nil
    }

    // MARK: Загрузка

    func loadPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let full = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return }
        generation += 1
        let gen = generation
        let b = Analyzer.downscaled(full, maxSide: 1000)
        big = b
        small = Analyzer.downscaled(full, maxSide: 96)
        adj = Adjustments()
        referenceAnalysis = nil
        score = nil
        baseline = nil
        scoreUnavailable = false
        refresh()

        // Оценка исходника — точка отсчёта для нейро-режима
        if let cg = Analyzer.render(b, extent: b.extent)?.cgImage {
            Task { [weak self] in
                let r = await Task.detached(priority: .userInitiated) { Aesthetics.score(cg) }.value
                self?.applyBaseline(r, generation: gen)
            }
        }
    }

    func loadReference(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let full = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return }
        let s = Analyzer.downscaled(full, maxSide: 96)
        refStats = Analyzer.stats(of: s, extent: s.extent)
        referenceAnalysis = nil
        let thumb = Analyzer.downscaled(full, maxSide: 200)
        refImage = Analyzer.render(thumb, extent: thumb.extent)
        mode = .reference
        refresh()
    }

    // MARK: Пересчёт

    func refresh() {
        guard let big, let small else { return }
        preview = Analyzer.render(Analyzer.pipeline(big, adj), extent: big.extent)
        let st = Analyzer.stats(of: Analyzer.pipeline(small, adj), extent: small.extent)
        lastStats = st
        photoDist = st.dist
        updateSound()
        if mode == .reference { scheduleHint() }
        if mode == .neural { scheduleScore() }
    }

    private func updateSound() {
        guard let st = lastStats else { return }
        let target: Stats? = mode == .reference ? refStats : nil
        let sound = Sonifier.make(stats: st, target: target, wobble: mode == .neural ? wobble : nil)
        targetDist = target?.dist ?? [Float](repeating: 0, count: 12)
        mismatch = sound.mismatch
        matchDetail = target.map { Analyzer.distance(st, $0) }
        tone.apply(sound)

        let tuned = hasTarget && sound.mismatch < tunedThreshold
        if tuned && !wasTuned && isPlaying { haptics.success() }
        wasTuned = tuned
    }

    /// Подбирает одно следующее действие, проверяя небольшие шаги по каждому регулятору.
    private func scheduleHint() {
        hintTask?.cancel()
        hintRequest += 1
        let request = hintRequest
        guard let small, let refStats, mode == .reference else {
            referenceAnalysis = nil
            return
        }
        let current = adj
        let gen = generation
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let analysis = await Task.detached(priority: .utility) {
                Analyzer.analyzeReference(input: small, current: current, target: refStats)
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.generation == gen,
                  self.hintRequest == request,
                  self.adj == current else { return }
            self.referenceAnalysis = analysis
            self.updateSound()
        }
    }

    // MARK: Нейро-оценка

    private func scheduleScore() {
        scoreTask?.cancel()
        guard let cg = preview?.cgImage else { return }
        let gen = generation
        scoreTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))   // не считаем на каждый тик слайдера
            if Task.isCancelled { return }
            let r = await Task.detached(priority: .userInitiated) { Aesthetics.score(cg) }.value
            if Task.isCancelled { return }
            self?.applyScore(r, generation: gen)
        }
    }

    private func applyScore(_ r: AestheticResult?, generation gen: Int) {
        guard gen == generation else { return }
        guard let r else { scoreUnavailable = true; return }
        scoreUnavailable = false
        score = r.score
        isUtility = r.isUtility
        updateSound()
    }

    private func applyBaseline(_ r: AestheticResult?, generation gen: Int) {
        guard gen == generation else { return }
        guard let r else { scoreUnavailable = true; return }
        scoreUnavailable = false
        baseline = r.score
        if score == nil { score = r.score }
        isUtility = r.isUtility
        updateSound()
    }

    // MARK: Звук и тактильный отклик

    func togglePlay() {
        isPlaying.toggle()
        if isPlaying {
            tone.start()
            haptics.start()
            refresh()
            startPulse()
        } else {
            tone.stop()
            haptics.stop()
            pulseTask?.cancel()
        }
    }

    /// Пульс замедляется по мере приближения к строю и замолкает, когда кадр «настроен»
    private func startPulse() {
        pulseTask?.cancel()
        pulseTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let m = self.mismatch
                let active = self.hasTarget && m > self.tunedThreshold
                if active {
                    self.pulse += 1
                    self.haptics.tap(intensity: 0.3 + 0.7 * m, sharpness: 0.3 + 0.4 * m)
                }
                let interval = active ? 0.12 + Double(1 - m) * 0.6 : 0.25
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }
}
