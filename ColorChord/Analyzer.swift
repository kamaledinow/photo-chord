import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Данные

struct Adjustments: Equatable {
    var hue: Float = 0          // градусы, -180...180
    var exposure: Float = 0     // EV, -2...2
    var highlights: Float = 0   // 0...1 (приглушить света)
    var contrast: Float = 1     // 0.6...1.6
    var saturation: Float = 1   // 0...2
}

struct Stats {
    var dist = [Float](repeating: 0, count: 12)  // доли 12 секторов цветового круга (сумма = 1)
    var luminance = [Float](repeating: 0, count: 8)
    var chroma = [Float](repeating: 0, count: 6)
    var luma: Float = 0.5
    var contrast: Float = 0.2
    var saturation: Float = 0.3
    var clipped: Float = 0
    var shadowClipped: Float = 0
}

struct MatchDistance {
    var total: Float
    var color: Float
    var light: Float
    var contrast: Float
    var saturation: Float
}

enum AdjustmentAxis: Int, CaseIterable {
    case hue, exposure, highlights, contrast, saturation

    var localizedName: String {
        switch self {
        case .hue: return String(localized: "Hue")
        case .exposure: return String(localized: "Exposure")
        case .highlights: return String(localized: "Highlights")
        case .contrast: return String(localized: "Contrast")
        case .saturation: return String(localized: "Saturation")
        }
    }
}

struct AdjustmentHint {
    var axis: AdjustmentAxis
    var increase: Bool

    var localizedText: String {
        let direction = increase ? String(localized: "Increase") : String(localized: "Decrease")
        return String.localizedStringWithFormat(NSLocalizedString("Try %@: %@", comment: "Suggested image adjustment"), axis.localizedName, direction)
    }
}

struct ReferenceAnalysis {
    var hint: AdjustmentHint?
    var bestReachableDistance: Float

    /// Эвристический предел качества для набора доступных регуляторов.
    var canMatchClosely: Bool { bestReachableDistance <= 0.16 }
}

/// Всё, что нужно синтезатору
struct Sound {
    var amp = [Float](repeating: 0, count: 12)    // громкость нот (аккорд из до 4 секторов)
    var rate = [Float](repeating: 0, count: 12)   // частота «биений» на ноте, Гц
    var depth = [Float](repeating: 0, count: 12)  // глубина биений 0...1
    var baseHz: Float = 196
    var harmonics: Float = 0.3
    var drive: Float = 1
    var cutoff: Float = 4000
    var mismatch: Float = 1                       // 0 = в строю, 1 = полностью расстроено
}

// MARK: - Анализ и Core Image

enum Analyzer {
    static let context = CIContext()

    static func downscaled(_ image: CIImage, maxSide: CGFloat) -> CIImage {
        let e = image.extent
        let s = min(1, maxSide / max(e.width, e.height))
        return image.transformed(by: CGAffineTransform(scaleX: s, y: s).translatedBy(x: -e.minX, y: -e.minY))
    }

    static func pipeline(_ input: CIImage, _ a: Adjustments) -> CIImage {
        var img = input

        let hue = CIFilter.hueAdjust()
        hue.inputImage = img
        hue.angle = a.hue * .pi / 180
        img = hue.outputImage ?? img

        let exposure = CIFilter.exposureAdjust()
        exposure.inputImage = img
        exposure.ev = a.exposure
        img = exposure.outputImage ?? img

        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = img
        hs.highlightAmount = 1 - a.highlights
        img = hs.outputImage ?? img

        let controls = CIFilter.colorControls()
        controls.inputImage = img
        controls.saturation = a.saturation
        controls.contrast = a.contrast
        img = controls.outputImage ?? img

        return img
    }

    static func render(_ image: CIImage, extent: CGRect) -> UIImage? {
        guard let cg = context.createCGImage(image, from: extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Компактный вектор цветового и тонального характера изображения.
    static func stats(of image: CIImage, extent: CGRect) -> Stats {
        let r = extent.integral
        let w = Int(r.width), h = Int(r.height)
        guard w > 0, h > 0 else { return Stats() }

        var px = [UInt8](repeating: 0, count: w * h * 4)
        context.render(image, toBitmap: &px, rowBytes: w * 4, bounds: r,
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))

        var sumL: Float = 0, sumL2: Float = 0, sumS: Float = 0, hot: Float = 0, dark: Float = 0
        var bins = [Float](repeating: 0, count: 12)   // сектор 0 центрирован на красном
        var lumaBins = [Float](repeating: 0, count: 8)
        var chromaBins = [Float](repeating: 0, count: 6)

        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Float(px[i]) / 255, g = Float(px[i + 1]) / 255, b = Float(px[i + 2]) / 255
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let (hue, sat, val) = hsv(r, g, b)
            sumL += l; sumL2 += l * l; sumS += sat
            if l > 0.97 { hot += 1 }
            if l < 0.03 { dark += 1 }
            lumaBins[min(lumaBins.count - 1, Int(l * Float(lumaBins.count)))] += 1
            chromaBins[min(chromaBins.count - 1, Int(sat * Float(chromaBins.count)))] += 1
            let shifted = (hue + 15).truncatingRemainder(dividingBy: 360)
            bins[min(11, Int(shifted / 30))] += sat * val
        }

        let n = Float(w * h)
        let meanL = sumL / n
        let total = bins.reduce(0, +)
        return Stats(
            dist: total > 0.0001 ? bins.map { $0 / total } : bins.map { _ in 0 },
            luminance: lumaBins.map { $0 / n },
            chroma: chromaBins.map { $0 / n },
            luma: meanL,
            contrast: max(0, sumL2 / n - meanL * meanL).squareRoot(),
            saturation: sumS / n,
            clipped: hot / n,
            shadowClipped: dark / n
        )
    }

    /// Взвешенная дистанция между векторами. Гистограммы описывают распределения,
    /// а дополнительные компоненты помогают отличать похожие палитры с разной тональностью.
    static func distance(_ a: Stats, _ b: Stats) -> MatchDistance {
        let color = min(1, circularEarthMover(a.dist, b.dist))
        let light = min(1, 0.65 * earthMover(a.luminance, b.luminance)
                         + 0.20 * min(1, abs(a.luma - b.luma) / 0.5)
                         + 0.15 * min(1, (abs(a.clipped - b.clipped) + abs(a.shadowClipped - b.shadowClipped)) / 0.12))
        let contrast = min(1, abs(a.contrast - b.contrast) / 0.25)
        let saturation = min(1, 0.75 * earthMover(a.chroma, b.chroma)
                              + 0.25 * min(1, abs(a.saturation - b.saturation) / 0.5))
        let total = 0.34 * color + 0.34 * light + 0.14 * contrast + 0.18 * saturation
        return MatchDistance(total: min(1, total), color: color, light: light,
                             contrast: contrast, saturation: saturation)
    }

    /// Ищет ближайший достижимый вектор в пределах текущих регуляторов.
    /// Два прохода координатного поиска позволяют учитывать взаимодействие настроек.
    static func analyzeReference(input: CIImage, current: Adjustments, target: Stats) -> ReferenceAnalysis {
        var best = current
        var bestDistance = distance(stats(of: pipeline(input, best), extent: input.extent), target).total
        let initial = current
        var gains = [Float](repeating: 0, count: AdjustmentAxis.allCases.count)

        for _ in 0..<2 {
            for axis in AdjustmentAxis.allCases {
                let before = bestDistance
                for value in candidates(for: axis) {
                    let candidate = setting(axis, to: value, in: best)
                    let score = distance(stats(of: pipeline(input, candidate), extent: input.extent), target).total
                    if score < bestDistance {
                        best = candidate
                        bestDistance = score
                    }
                }
                gains[axis.rawValue] += before - bestDistance
            }
        }

        let changes: [(AdjustmentAxis, Float, Float)] = [
            (.hue, initial.hue, best.hue),
            (.exposure, initial.exposure, best.exposure),
            (.highlights, initial.highlights, best.highlights),
            (.contrast, initial.contrast, best.contrast),
            (.saturation, initial.saturation, best.saturation)
        ]
        let hint = changes
            .filter { abs($0.1 - $0.2) > 0.001 }
            .max { gains[$0.0.rawValue] < gains[$1.0.rawValue] }
            .map { AdjustmentHint(axis: $0.0, increase: $0.2 > $0.1) }
        return ReferenceAnalysis(hint: hint, bestReachableDistance: bestDistance)
    }

    private static func candidates(for axis: AdjustmentAxis) -> [Float] {
        switch axis {
        case .hue: return Array(stride(from: Float(-180), through: Float(180), by: Float(15)))
        case .exposure: return Array(stride(from: Float(-2), through: Float(2), by: Float(0.5)))
        case .highlights: return Array(stride(from: Float(0), through: Float(1), by: Float(0.2)))
        case .contrast: return Array(stride(from: Float(0.7), through: Float(1.4), by: Float(0.1)))
        case .saturation: return Array(stride(from: Float(0.4), through: Float(1.5), by: Float(0.1)))
        }
    }

    private static func setting(_ axis: AdjustmentAxis, to value: Float, in original: Adjustments) -> Adjustments {
        var result = original
        switch axis {
        case .hue: result.hue = value
        case .exposure: result.exposure = value
        case .highlights: result.highlights = value
        case .contrast: result.contrast = value
        case .saturation: result.saturation = value
        }
        return result
    }

    private static func l1(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
    }

    /// Нормированное расстояние переноса: соседние уровни яркости/насыщенности стоят дешевле.
    private static func earthMover(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, a.count > 1 else { return 0 }
        var cumulative: Float = 0
        var sum: Float = 0
        for i in 0..<(a.count - 1) {
            cumulative += a[i] - b[i]
            sum += abs(cumulative)
        }
        return min(1, sum / Float(a.count - 1))
    }

    /// Расстояние по цветовому кругу: красный и соседний по кругу оттенок ближе,
    /// чем красный и бирюзовый. Центрируем поток так, чтобы разрешить перенос через границу круга.
    private static func circularEarthMover(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, a.count > 1 else { return 0 }
        var cumulative: Float = 0
        var flows: [Float] = []
        for i in 0..<a.count {
            cumulative += a[i] - b[i]
            flows.append(cumulative)
        }
        let sorted = flows.sorted()
        let center = sorted[sorted.count / 2]
        let cost = flows.reduce(Float(0)) { $0 + abs($1 - center) }
        return min(1, 2 * cost / Float(a.count))
    }

    private static func hsv(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h: Float = 0
        if d > 0 {
            if mx == r { h = (g - b) / d; if h < 0 { h += 6 } }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h *= 60
        }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }
}

// MARK: - Цвет -> звук

enum Sonifier {
    /// target != nil: режим референса, каждая нота расходится с целью по-своему.
    /// wobble != nil: нейро-режим, «плавает» весь аккорд (0 = чисто, 1 = сильно расстроено).
    static func make(stats st: Stats, target: Stats?, wobble: Float?) -> Sound {
        var s = Sound()

        // Тембр кадра
        s.baseHz = 196 * exp2f((st.luma - 0.5) * 2)                              // светлее = выше
        s.harmonics = min(1, 0.1 + 0.8 * st.saturation)                          // насыщеннее = богаче
        s.drive = min(8, 1 + st.clipped * 40 + max(0, st.saturation - 0.55) * 6) // пересвет и перенасыщение = хрип
        s.cutoff = 500 * powf(12, min(1, st.contrast / 0.3))                     // плоский контраст = глухо

        // Аккорд: до 4 самых весомых секторов (кадр + цель)
        let d = st.dist
        let t = target?.dist ?? [Float](repeating: 0, count: 12)
        let totalMismatch = target.map { Analyzer.distance(st, $0).total }
        var order = Array((0..<12)
            .sorted { d[$0] + t[$0] > d[$1] + t[$1] }
            .prefix(4)
            .filter { d[$0] + t[$0] > 0.04 })
        // Для почти монохромных фото нет цветовых нот; оставляем тихий опорный голос,
        // чтобы можно было услышать расхождение по свету и контрасту.
        if order.isEmpty, target != nil, (totalMismatch ?? 0) > 0.01 { order = [0] }
        let sum = order.reduce(Float(0)) { $0 + d[$1] + t[$1] }

        for k in order {
            let c = d[k] + t[k]
            s.amp[k] = sum > 0 ? c / sum : 0.22
            if target != nil {
                let delta = abs(d[k] - t[k]) / max(c, 0.0001)
                let wholeImageDelta = totalMismatch ?? 0
                s.rate[k] = max(delta, wholeImageDelta * 0.65) * 7
                s.depth[k] = min(1, max(delta * 1.2, wholeImageDelta * 0.75))
            } else if let w = wobble {
                s.rate[k] = w * 7
                s.depth[k] = min(1, w * 1.2)
            }
        }

        if let totalMismatch {
            s.mismatch = totalMismatch
        } else {
            s.mismatch = wobble ?? 1
        }
        return s
    }

}
