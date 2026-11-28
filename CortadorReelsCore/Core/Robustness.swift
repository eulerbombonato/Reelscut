import Foundation

// Robustez para arquivos grandes e resoluções variadas (IDEIA.md v8, 6.7).
// Tudo aqui é LÓGICA PURA (só Foundation), testável sem AVFoundation.

// MARK: - Paralelismo adaptativo

/// Quantos clipes podem rodar em paralelo, em função da área codificada da
/// entrada e do estado térmico. Reavaliado pela ExportQueue antes de cada clipe.
public enum ConcurrencyPolicy {

    /// - 2 por padrão (`profile.maxConcurrentClips`);
    /// - 1 quando a área for maior que 3840 × 2160 ou o estado térmico for
    ///   `.serious` ou `.critical`.
    /// - Parameter pixelArea: área do quadro codificado; nil = desconhecida
    ///   (não reduz).
    public static func maxConcurrentClips(pixelArea: Int?,
                                          thermalState: ProcessInfo.ThermalState,
                                          profile: ExportProfile = .reels) -> Int {
        let base = max(1, profile.maxConcurrentClips)
        let reduced = max(1, min(profile.reducedConcurrentClips, base))
        if let pixelArea, pixelArea > profile.reducedConcurrencyPixelArea { return reduced }
        if isHot(thermalState) { return reduced }
        return base
    }

    /// `.serious` ou `.critical`. Comparação pelo rawValue (o enum não é
    /// Comparable): nominal 0, fair 1, serious 2, critical 3.
    public static func isHot(_ state: ProcessInfo.ThermalState) -> Bool {
        state.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }
}

// MARK: - Tempo restante

/// Estimativa do tempo restante por média móvel da taxa de quadros
/// processados (janela de 20 s), a partir de 2 s de amostras (6.7).
/// Valor (struct) alimentado pelo view model a cada atualização da fila.
public struct RemainingTimeEstimator: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        public let time: TimeInterval
        public let doneFrames: Double
    }

    public let window: TimeInterval
    public let minimumSpan: TimeInterval
    public private(set) var samples: [Sample] = []
    private var remainingFrames: Double = 0

    public init(profile: ExportProfile = .reels) {
        self.window = profile.remainingTimeWindow
        self.minimumSpan = profile.remainingTimeMinimumSpan
    }

    public init(window: TimeInterval, minimumSpan: TimeInterval) {
        self.window = window
        self.minimumSpan = minimumSpan
    }

    public mutating func reset() {
        samples = []
        remainingFrames = 0
    }

    /// Registra o trabalho feito (quadros) e o restante no instante `time`
    /// (segundos, relógio monotônico qualquer). Trabalho que diminui (nova
    /// rodada) reinicia a estimativa.
    public mutating func add(time: TimeInterval, doneFrames: Double, remainingFrames: Double) {
        if let last = samples.last, doneFrames < last.doneFrames || time < last.time {
            reset()
        }
        samples.append(Sample(time: time, doneFrames: doneFrames))
        self.remainingFrames = max(0, remainingFrames)
        // Mantém só a janela (e a amostra imediatamente anterior a ela, para
        // que a janela fique inteira).
        while samples.count > 2, let second = samples.dropFirst().first, time - second.time >= window {
            samples.removeFirst()
        }
    }

    /// Quadros por segundo na janela; nil se não houver amostras suficientes.
    public var rate: Double? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let span = last.time - first.time
        guard span >= minimumSpan else { return nil }
        let r = (last.doneFrames - first.doneFrames) / span
        return r > 0 && r.isFinite ? r : nil
    }

    /// Segundos restantes estimados; nil sem estimativa.
    public var remainingSeconds: Double? {
        if remainingFrames <= 0, !samples.isEmpty, rate != nil { return 0 }
        guard let rate else { return nil }
        return remainingFrames / rate
    }

    /// "42 s", "1 min 15 s", "1 h 2 min".
    public static func format(seconds value: Double) -> String {
        let total = max(0, Int(value.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return "\(h) h \(m) min" }
        if m > 0 { return "\(m) min \(s) s" }
        return "\(s) s"
    }
}

// MARK: - Trabalho da fila (para o tempo restante)

public extension QueueSnapshot {
    /// Quadros já processados: prontos inteiros; em andamento, falhos e
    /// cancelados pela fração feita.
    var doneFrames: Double {
        clips.reduce(0) { sum, job in
            switch job.state {
            case .pronto: return sum + Double(job.segment.frameCount)
            case .naFila: return sum
            case .processando, .falhou, .cancelado:
                return sum + Double(job.segment.frameCount) * job.progress
            }
        }
    }

    /// Quadros que ainda serão processados nesta rodada.
    var remainingFrames: Double {
        clips.reduce(0) { sum, job in
            switch job.state {
            case .naFila: return sum + Double(job.segment.frameCount)
            case .processando: return sum + Double(job.segment.frameCount) * (1 - job.progress)
            case .pronto, .falhou, .cancelado: return sum
            }
        }
    }
}

// MARK: - Clipe completo (N1)

public enum ClipCompletion {
    /// Antes de `finishWriting`: exatamente `expectedFrames` quadros gravados
    /// e o áudio completo. Senão, `clipeIncompleto` (o parcial não é promovido).
    public static func verify(expectedFrames: Int, writtenFrames: Int, audioComplete: Bool) throws {
        guard writtenFrames == expectedFrames, audioComplete else {
            throw ClipExportError.clipeIncompleto(esperado: expectedFrames, gravado: writtenFrames)
        }
    }
}

// MARK: - Classificação de erros de E/S

public enum IOErrorClassifier {
    /// Domínio de erro do AVFoundation (evita importar AVFoundation aqui).
    static let avFoundationDomain = "AVFoundationErrorDomain"
    /// `AVError.diskFull` (AVErrorDiskFull = -11807).
    /// INCERTEZA: valor do código conferido pela documentação, não por compilação.
    static let avDiskFullCode = -11807

    /// Disco cheio: ENOSPC/EDQUOT (POSIX), NSFileWriteOutOfSpaceError (Cocoa)
    /// ou AVError.diskFull, inclusive como NSUnderlyingErrorKey (até 4 níveis).
    public static func isOutOfSpace(_ error: Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .ENOSPC || posix.code == .EDQUOT {
            return true
        }
        var current: NSError? = error as NSError
        var depth = 0
        while let e = current, depth < 4 {
            switch e.domain {
            case NSPOSIXErrorDomain where e.code == Int(POSIXErrorCode.ENOSPC.rawValue)
                                       || e.code == Int(POSIXErrorCode.EDQUOT.rawValue):
                return true
            case NSCocoaErrorDomain where e.code == NSFileWriteOutOfSpaceError:
                return true
            case avFoundationDomain where e.code == avDiskFullCode:
                return true
            default:
                break
            }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}
