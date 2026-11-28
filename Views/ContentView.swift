import SwiftUI
import CortadorReelsCore
import CortadorReelsViewModels

/// Janela principal: importação, configuração e acompanhamento da exportação.
struct ContentView: View {
    @ObservedObject var viewModel: ExportViewModel

    var body: some View {
        ZStack {
            ReelsTheme.canvas.ignoresSafeArea()

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    introduction
                    FileDropView(viewModel: viewModel)

                    if viewModel.validatedInput != nil {
                        if viewModel.mode == .webcamCentralizada {
                            WebcamCutoutEditor(viewModel: viewModel)
                        }
                        ExportSettingsView(viewModel: viewModel)
                    } else if viewModel.clips.isEmpty {
                        quickSteps
                    }
                    if let message = viewModel.generalError {
                        ReelsCard {
                            Label(message, systemImage: "exclamationmark.octagon.fill")
                                .font(.callout)
                                .foregroundStyle(ReelsTheme.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if !viewModel.clips.isEmpty {
                        ExportProgressView(viewModel: viewModel)
                    }
                }
                .frame(maxWidth: 1120, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
        }
        .preferredColorScheme(.light)
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "scissors")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ReelsTheme.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("Reels Cut")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ReelsTheme.ink)
                Text("Editor de vídeo")
                    .font(.system(size: 11))
                    .foregroundStyle(ReelsTheme.muted)
            }

            Spacer()

            Label("Edição privada", systemImage: "lock.shield.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ReelsTheme.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white.opacity(0.78), in: Capsule())
                .overlay(Capsule().strokeBorder(ReelsTheme.border, lineWidth: 1))
        }
    }

    private var introduction: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Transforme seu vídeo em Reels")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(ReelsTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Selecione o vídeo, ajuste os trechos e exporte.")
                    .font(.system(size: 13))
                    .foregroundStyle(ReelsTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var quickSteps: some View {
        ReelsCard {
            HStack(alignment: .top, spacing: 18) {
                step(number: "01", title: "Escolha", detail: "Adicione seu vídeo.", icon: "video")
                step(number: "02", title: "Ajuste", detail: "Defina o corte e a duração.", icon: "slider.horizontal.3")
                step(number: "03", title: "Exporte", detail: "Salve seus Reels no Mac.", icon: "arrow.up.right.video")
            }
        }
    }

    private func step(number: String, title: String, detail: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .foregroundStyle(ReelsTheme.accent)
                Text(number)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(ReelsTheme.muted)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ReelsTheme.ink)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(ReelsTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
