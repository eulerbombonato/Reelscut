import SwiftUI
import CortadorReelsCore
import CortadorReelsViewModels

/// Cartão de importação por arrastar ou pelo seletor nativo de arquivos.
struct FileDropView: View {
    @ObservedObject var viewModel: ExportViewModel
    @State private var isTargeted = false

    var body: some View {
        ReelsCard {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: viewModel.validatedInput == nil ? "arrow.down.doc.fill" : "film.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(ReelsTheme.accent)
                        .frame(width: 52, height: 52)
                        .background(ReelsTheme.accentWash, in: RoundedRectangle(cornerRadius: 16))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(viewModel.validatedInput == nil
                             ? (viewModel.selectedFileName ?? "Adicione um vídeo")
                             : viewModel.selectedFileName ?? "Vídeo pronto")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(ReelsTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(viewModel.isInspecting
                             ? "Lendo as informações do vídeo…"
                             : viewModel.validatedInput == nil
                                ? "Arraste e solte aqui ou selecione um arquivo no Mac."
                             : "Arquivo validado e pronto para configurar.")
                            .font(.system(size: 13))
                            .foregroundStyle(ReelsTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    if viewModel.validatedInput != nil {
                        Label("Pronto", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ReelsTheme.success)
                    }
                }

                HStack(spacing: 12) {
                    Button(viewModel.validatedInput == nil ? "Selecionar vídeo" : "Trocar vídeo") {
                        Task { await viewModel.escolherVideo() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ReelsTheme.accent)
                    .controlSize(.large)
                    .disabled(viewModel.isExporting || viewModel.isInspecting || viewModel.isAnalyzingSpeech)

                    Text("MP4 ou MOV · seus arquivos permanecem no dispositivo")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.muted)

                    Spacer(minLength: 0)

                    if viewModel.isInspecting {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let message = viewModel.inputErrorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(ReelsTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isTargeted ? ReelsTheme.accent : ReelsTheme.border,
                              style: StrokeStyle(lineWidth: isTargeted ? 2 : 1,
                                                 dash: isTargeted ? [] : [7, 5]))
                .padding(1)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !viewModel.isExporting,
                  !viewModel.isInspecting, !viewModel.isAnalyzingSpeech else { return false }
            Task { await viewModel.selecionarArquivo(url) }
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }
}
