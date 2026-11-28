import Foundation

/// Nomes de saída, sufixos, parciais e estimativa de espaço (6.5). Lógica pura.
public enum OutputNaming {

    static let reelMarker = "_reel_"
    static let partialSuffix = ".partial"

    /// Largura do número: dígitos do total, mínimo 2 (1–99 → 2; 100–999 → 3).
    public static func digitWidth(total: Int) -> Int {
        max(2, String(max(total, 1)).count)
    }

    /// `<nome-original>_reel_<n>` sem extensão. `index` é base 1.
    public static func baseName(original: String, index: Int, total: Int) -> String {
        let width = digitWidth(total: total)
        let number = String(index)
        let padded = String(repeating: "0", count: max(0, width - number.count)) + number
        return original + reelMarker + padded
    }

    /// Nome final; `attempt` 0 é o nome sem sufixo, 1 → " (1)", 2 → " (2)"…
    public static func finalName(original: String, index: Int, total: Int,
                                 attempt: Int = 0,
                                 profile: ExportProfile = .reels) -> String {
        candidate(base: baseName(original: original, index: index, total: total),
                  attempt: attempt, profile: profile)
    }

    public static func candidate(base: String, attempt: Int, profile: ExportProfile = .reels) -> String {
        let suffix = attempt > 0 ? " (\(attempt))" : ""
        return base + suffix + "." + profile.fileExtension
    }

    /// `.<nome-final>.partial.mp4` (oculto), a partir do nome-base sem extensão.
    public static func partialName(forBase base: String, profile: ExportProfile = .reels) -> String {
        "." + base + partialSuffix + "." + profile.fileExtension
    }

    /// Padrão de varredura: `.*.partial.mp4`.
    public static func isPartialFileName(_ name: String, profile: ExportProfile = .reels) -> Bool {
        let tail = partialSuffix + "." + profile.fileExtension
        return name.hasPrefix(".") && name.hasSuffix(tail) && name.count > tail.count + 1
    }

    // MARK: Estimativa de espaço

    /// `(teto de vídeo + áudio) / 8 × soma das durações × 1,10`, em bytes,
    /// com aritmética inteira exata e arredondamento para cima.
    /// 10 clipes de 60 s → 1.990.560.000 bytes.
    public static func estimatedBytes(totalFrames: Int, profile: ExportProfile = .reels) -> Int64 {
        let bitsPerSecond = Int64(profile.maxAcceptedVideoBitRate + profile.audioBitRate)
        let numerator = bitsPerSecond * Int64(max(totalFrames, 0)) * Int64(profile.spaceSafetyPercent)
        let denominator = Int64(8) * Int64(profile.framesPerSecond) * 100
        return (numerator + denominator - 1) / denominator
    }

    /// Trechos sobrepostos contam integralmente.
    public static func estimatedBytes(for segments: [ClipSegment], profile: ExportProfile = .reels) -> Int64 {
        estimatedBytes(totalFrames: segments.reduce(0) { $0 + $1.frameCount }, profile: profile)
    }

    /// Variante em segundos inteiros por clipe.
    public static func estimatedBytes(clipDurationsInSeconds: [Int], profile: ExportProfile = .reels) -> Int64 {
        estimatedBytes(totalFrames: clipDurationsInSeconds.reduce(0, +) * profile.framesPerSecond,
                       profile: profile)
    }

    public static func hasEnoughSpace(required: Int64, available: Int64) -> Bool {
        available >= required
    }
}
