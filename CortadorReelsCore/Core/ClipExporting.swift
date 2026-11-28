import Foundation

/// Exportador de UM clipe (6.4). Contrato:
/// - escreve SOMENTE em `partialURL` (o ciclo de vida do arquivo — registrar,
///   finalizar, apagar — é exclusivo da ExportQueue);
/// - respeita o cancelamento da Task (interrompe a gravação com `cancelWriting`
///   e lança `CancellationError`);
/// - reporta progresso entre 0 e 1.
///
/// Em arquivo próprio para que a ExportQueue não dependa do ClipExporter concreto
/// e os testes injetem exportadores falsos.
public protocol ClipExporting: Sendable {
    func export(source: URL,
                segment: ClipSegment,
                mode: ReframeMode,
                webcamCutout: WebcamCutout,
                captionSettings: CaptionSettings,
                captionCues: [CaptionCue],
                to partialURL: URL,
                progress: @escaping @Sendable (Double) -> Void) async throws
}
