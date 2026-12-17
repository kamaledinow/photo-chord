import Vision

struct AestheticResult {
    var score: Float      // -1...1, выше = лучше
    var isUtility: Bool   // скриншот, документ, чек и т.п.
}

enum Aesthetics {
    /// Встроенная on-device модель Apple (Vision, iOS 18+). В симуляторе не работает.
    static func score(_ image: CGImage) -> AestheticResult? {
        let request = VNCalculateImageAestheticsScoresRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let obs = request.results?.first as? VNImageAestheticsScoresObservation else { return nil }
        return AestheticResult(score: obs.overallScore, isUtility: obs.isUtility)
    }
}
