import SwiftUI
import CortadorReelsCore
import CortadorReelsViewModels

/// Progresso por clipe e geral, Cancelar, "Tentar de novo" e "Abrir pasta no Finder".
struct ExportProgressView: View {
    @ObservedObject var viewModel: ExportViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Progresso geral")
                ProgressView(value: viewModel.overallProgress)
                Text(viewModel.overallProgress, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }

            // 6.7: tempo restante estimado (média móvel); some quando não há estimativa.
            if viewModel.isExporting {
                Text(viewModel.remainingTimeText.map { "Tempo restante: cerca de \($0)" }
                     ?? "Tempo restante: calculando…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            List(viewModel.clips) { clip in
                ClipRow(clip: clip,
                        canRetry: !viewModel.isExporting,
                        retry: { Task { await viewModel.tentarDeNovo(clip.id) } })
            }
            .frame(minHeight: 160)

            HStack {
                if viewModel.isExporting {
                    Button("Cancelar", role: .cancel) { viewModel.cancelar() }
                }
                Spacer()
                if viewModel.terminou && viewModel.algumPronto {
                    Button("Abrir pasta no Finder") { viewModel.abrirNoFinder() }
                }
            }
        }
    }
}

private struct ClipRow: View {
    let clip: ClipJob
    let canRetry: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("Clipe \(clip.id + 1)")
                .monospacedDigit()
                .frame(width: 70, alignment: .leading)

            switch clip.state {
            case .processando:
                ProgressView(value: clip.progress)
            case .falhou(let message):
                Text(message)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                Spacer()
                Button("Tentar de novo", action: retry)
                    .disabled(!canRetry)
            default:
                Spacer()
            }

            Text(clip.state.titulo)
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
        }
    }
}
