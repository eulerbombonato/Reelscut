import AVKit
import AppKit
import SwiftUI
import CortadorReelsCore
import CortadorReelsViewModels

/// Ajustes do clipe, estilo de reenquadramento, destino e ação de exportar.
struct ExportSettingsView: View {
    @ObservedObject var viewModel: ExportViewModel
    @State private var durationUnit: ClipDurationUnit = .seconds
    @State private var previewPlayer: AVPlayer?
    @State private var previewTimeObserver: Any?
    @State private var playbackSeconds = 0.0
    @State private var isPreviewPlaying = false
    @State private var didMarkStart = false
    @State private var didMarkEnd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Personalize seu Reel", subtitle: "Escolha o enquadramento e o tamanho dos clipes.")

            ReelsCard {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Quantidade de Reels")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ReelsTheme.ink)
                            Text(!viewModel.isManualSelectionActive
                                 ? "\(viewModel.maximumAvailableReelCount) cabem neste vídeo"
                                 : "\(viewModel.manualSegments.count) corte(s) selecionado(s)")
                                .font(.system(size: 12))
                                .foregroundStyle(ReelsTheme.muted)
                        }

                        Spacer()

                        TextField("1", value: $viewModel.reelCount, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)
                            .multilineTextAlignment(.trailing)
                            .disabled(viewModel.isExporting || viewModel.isManualSelectionActive)
                        Stepper(value: $viewModel.reelCount,
                                in: 1...max(1, max(viewModel.maximumAvailableReelCount,
                                                  viewModel.manualSegments.count))) {
                            Text("Quantidade de Reels")
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(viewModel.isExporting || viewModel.isManualSelectionActive)
                    }

                    if !viewModel.isManualSelectionActive {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Duração de cada Reel")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(ReelsTheme.ink)
                                Text("\(viewModel.segments.count) Reel(s) selecionado(s)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(ReelsTheme.muted)
                            }

                            Spacer()

                            TextField("60", value: displayedDuration, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 72)
                                .multilineTextAlignment(.trailing)
                                .disabled(viewModel.isExporting)
                            Picker("Unidade da duração", selection: durationUnitBinding) {
                                ForEach(ClipDurationUnit.allCases) { unit in
                                    Text(unit.title).tag(unit)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 90)
                            .disabled(viewModel.isExporting)
                            Stepper(value: displayedDuration, in: displayedDurationRange) {
                                Text("Duração de cada Reel")
                            }
                            .labelsHidden()
                            .fixedSize()
                            .disabled(viewModel.isExporting)
                        }
                    }

                    if let message = viewModel.reelDurationError {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(ReelsTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider().overlay(ReelsTheme.border)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Enquadramento")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ReelsTheme.ink)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 10) {
                            ForEach(ReframeMode.allCases) { mode in
                                modeButton(mode)
                            }
                        }

                        Text(modeDescription)
                            .font(.system(size: 12))
                            .foregroundStyle(ReelsTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(ReelsTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Exportação em alta qualidade")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ReelsTheme.ink)
                            Text("H.264 · 4K \(viewModel.profile.outputWidth) × \(viewModel.profile.outputHeight) · alvo \(viewModel.profile.averageVideoBitRate / 1_000_000) Mbps")
                                .font(.system(size: 11))
                                .foregroundStyle(ReelsTheme.muted)
                            Text("A definição final também depende do vídeo original.")
                                .font(.system(size: 10))
                                .foregroundStyle(ReelsTheme.muted)
                        }
                        Spacer()
                        Text("9:16")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(ReelsTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(ReelsTheme.accentWash, in: Capsule())
                    }
                    .padding(12)
                    .background(ReelsTheme.canvas, in: RoundedRectangle(cornerRadius: 14))
                }
            }

            sectionHeading("Escolha seus trechos", subtitle: "Escolha como quer selecionar os pedaços do vídeo.")
            selectionMethodPicker
            if viewModel.isManualSelectionActive {
                manualSelectionCard
            } else {
                speechSuggestionsCard
            }

            sectionHeading("Salvar em", subtitle: "Escolha onde seus clipes finalizados serão gravados.")
            ReelsCard {
                HStack(spacing: 14) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(ReelsTheme.accent)
                        .frame(width: 42, height: 42)
                        .background(ReelsTheme.accentWash, in: RoundedRectangle(cornerRadius: 13))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.destinationName ?? "Pasta de destino")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ReelsTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(viewModel.destinationName == nil
                             ? "Você poderá escolher a pasta ao exportar."
                             : "Seus novos clipes serão salvos aqui.")
                            .font(.system(size: 12))
                            .foregroundStyle(ReelsTheme.muted)
                    }

                    Spacer(minLength: 8)

                    Button(viewModel.destinationName == nil ? "Escolher pasta…" : "Alterar") {
                        Task { await viewModel.alterarPasta() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isExporting)
                }

                if let message = viewModel.spaceMessage {
                    Label(message, systemImage: "externaldrive.badge.exclamationmark")
                        .font(.callout)
                        .foregroundStyle(Color.orange)
                        .padding(.top, 12)
                }
            }

            Button {
                Task { await viewModel.exportar() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                    Text("Criar \(viewModel.segments.count) Reel(s)")
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            .tint(ReelsTheme.accent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!viewModel.podeExportar)
            .opacity(viewModel.podeExportar ? 1 : 0.55)
        }
        .task(id: viewModel.validatedInput?.url) {
            configurePreview(url: viewModel.isManualSelectionActive ? viewModel.validatedInput?.url : nil)
        }
        .onDisappear(perform: stopPreview)
    }

    private var selectionMethodPicker: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
            selectionMethodButton(
                title: "Escolher no vídeo",
                subtitle: "Assista e marque cada trecho",
                icon: "hand.tap",
                selected: viewModel.isManualSelectionActive
            ) {
                startManualSelection()
            }

            selectionMethodButton(
                title: "Sugestões automáticas",
                subtitle: "Analisar fala e selecionar cortes",
                icon: "waveform",
                selected: !viewModel.isManualSelectionActive
            ) {
                viewModel.usarSugestoesAutomaticas()
                stopPreview()
            }
        }
    }

    private func selectionMethodButton(title: String,
                                       subtitle: String,
                                       icon: String,
                                       selected: Bool,
                                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selected ? ReelsTheme.accent : ReelsTheme.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ReelsTheme.ink)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(ReelsTheme.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.horizontal, 12)
            .background(selected ? ReelsTheme.accentWash : Color.white,
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? ReelsTheme.accent.opacity(0.55) : ReelsTheme.border)
            }
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isExporting || viewModel.validatedInput == nil)
    }

    private var manualSelectionCard: some View {
        ReelsCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Monte seus cortes")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ReelsTheme.ink)
                    Text("Reproduza ou avance o vídeo. Marque o início e o fim de cada pedaço que quer incluir.")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let previewPlayer {
                    PlayerLayerPreview(player: previewPlayer)
                        .frame(maxWidth: 640)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("Prévia do vídeo para escolher os trechos")

                    HStack(spacing: 10) {
                        Button(action: togglePreviewPlayback) {
                            Image(systemName: isPreviewPlaying ? "pause.fill" : "play.fill")
                                .frame(width: 24)
                        }
                        .buttonStyle(.bordered)
                        .help(isPreviewPlaying ? "Pausar vídeo" : "Reproduzir vídeo")

                        Slider(
                            value: Binding(
                                get: { playbackSeconds },
                                set: seekPreview(to:)
                            ),
                            in: 0...max(0.1, previewDurationSeconds)
                        )
                        .disabled(viewModel.isExporting)

                        Text("\(timeLabel(seconds: playbackSeconds)) / \(timeLabel(seconds: previewDurationSeconds))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(ReelsTheme.muted)
                            .fixedSize()
                    }
                } else {
                    Label("Carregando prévia do vídeo…", systemImage: "video")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.muted)
                        .frame(maxWidth: .infinity, minHeight: 160)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        markButton(title: "Marcar início",
                                   time: playbackSeconds,
                                   icon: "chevron.right.2",
                                   isEnabled: viewModel.manualSelectionStartRange.contains(playbackSeconds),
                                   action: markStart)
                        markButton(title: "Marcar fim",
                                   time: playbackSeconds,
                                   icon: "stop",
                                   isEnabled: didMarkStart && viewModel.manualSelectionEndRange.contains(playbackSeconds),
                                   action: markEnd)
                    }
                    VStack(spacing: 8) {
                        markButton(title: "Marcar início",
                                   time: playbackSeconds,
                                   icon: "chevron.right.2",
                                   isEnabled: viewModel.manualSelectionStartRange.contains(playbackSeconds),
                                   action: markStart)
                        markButton(title: "Marcar fim",
                                   time: playbackSeconds,
                                   icon: "stop",
                                   isEnabled: didMarkStart && viewModel.manualSelectionEndRange.contains(playbackSeconds),
                                   action: markEnd)
                    }
                }

                HStack(spacing: 10) {
                    Label("\(timeLabel(seconds: viewModel.manualSelectionStartSeconds)) – \(timeLabel(seconds: viewModel.manualSelectionEndSeconds))",
                          systemImage: "scissors")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(ReelsTheme.ink)
                    Text("· \(viewModel.profile.minClipDuration)–\(viewModel.profile.maxClipDuration) s")
                        .font(.system(size: 11))
                        .foregroundStyle(ReelsTheme.muted)
                    Spacer(minLength: 4)
                    Button(action: addManualCut) {
                        Label("Adicionar corte", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ReelsTheme.accent)
                    .disabled(viewModel.isExporting || !didMarkStart || !didMarkEnd
                              || !viewModel.canAddManualSegment)
                }

                if let message = viewModel.manualSelectionError {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.danger)
                }

                if !viewModel.manualSegments.isEmpty {
                    Divider().overlay(ReelsTheme.border)
                    HStack {
                        Text("Cortes escolhidos")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ReelsTheme.ink)
                        Spacer()
                        Button("Limpar tudo", role: .destructive) {
                            viewModel.clearManualSegments()
                        }
                        .buttonStyle(.borderless)
                        .disabled(viewModel.isExporting)
                    }
                    ForEach(viewModel.manualSegments.indices, id: \.self) { index in
                        let segment = viewModel.manualSegments[index]
                        HStack {
                            Text("Corte \(index + 1)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ReelsTheme.ink)
                            Text("\(timeLabel(frame: segment.frameStart)) – \(timeLabel(frame: segment.frameEnd))")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(ReelsTheme.muted)
                            Spacer()
                            Button(role: .destructive) {
                                viewModel.removeManualSegment(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remover corte")
                            .disabled(viewModel.isExporting)
                        }
                    }
                }
            }
        }
    }

    private func markButton(title: String,
                            time: Double,
                            icon: String,
                            isEnabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("\(title) · \(timeLabel(seconds: time))", systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .disabled(viewModel.isExporting || previewPlayer == nil || !isEnabled)
    }

    private func startManualSelection() {
        viewModel.escolherTrechosManualmente()
        didMarkStart = false
        didMarkEnd = false
        configurePreview(url: viewModel.validatedInput?.url)
    }

    private func markStart() {
        viewModel.setManualSelectionRange(start: playbackSeconds)
        didMarkStart = true
        didMarkEnd = false
    }

    private func markEnd() {
        viewModel.setManualSelectionRange(end: playbackSeconds)
        didMarkEnd = true
    }

    private func addManualCut() {
        viewModel.addManualSegment()
        didMarkStart = false
        didMarkEnd = false
    }

    private var speechSuggestionsCard: some View {
        ReelsCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sugestões por fala")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ReelsTheme.ink)
                        Text(viewModel.suggestedSegments == nil
                             ? "Opcional. A análise pode levar algum tempo; você pode exportar sem esperar."
                             : "\(viewModel.selectedSuggestedIndices.count) de \(viewModel.suggestedSegments?.count ?? 0) trechos selecionados")
                            .font(.system(size: 12))
                            .foregroundStyle(ReelsTheme.muted)
                    }
                    Spacer(minLength: 4)
                    if viewModel.isAnalyzingSpeech {
                        VStack(alignment: .trailing, spacing: 5) {
                            ProgressView(value: viewModel.speechAnalysisProgress)
                                .frame(width: 120)
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text("Decorrido \(viewModel.speechAnalysisElapsedText) · " +
                                     (viewModel.speechAnalysisRemainingText.map { "restante ~\($0)" }
                                      ?? "estimando tempo restante"))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(ReelsTheme.muted)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        Button {
                            Task { await viewModel.analisarMelhoresTrechos() }
                        } label: {
                            Label("Analisar fala", systemImage: "waveform")
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.validatedInput == nil || viewModel.isExporting)
                    }
                }

                if viewModel.isAnalyzingSpeech {
                    Text("\(Int(viewModel.speechAnalysisProgress * 100))% processado. A previsão é aproximada e se ajusta conforme o reconhecimento avança.")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.muted)
                }

                if let suggestions = viewModel.suggestedSegments, !suggestions.isEmpty {
                    Divider().overlay(ReelsTheme.border)
                    ForEach(suggestions.indices, id: \.self) { index in
                        let segment = suggestions[index]
                        Toggle(isOn: Binding(
                            get: { viewModel.selectedSuggestedIndices.contains(index) },
                            set: { viewModel.setSuggestionSelected(index, selected: $0) }
                        )) {
                            Text("Trecho \(index + 1) · \(timeLabel(frame: segment.frameStart)) – \(timeLabel(frame: segment.frameEnd))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ReelsTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(.checkbox)
                    }
                } else if viewModel.suggestedSegments != nil {
                    Text("Não foram encontrados trechos com fala suficiente. Os cortes regulares continuam disponíveis.")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.muted)
                }
            }
        }
    }

    private func configurePreview(url: URL?) {
        stopPreview()
        guard let url else { return }
        let player = AVPlayer(url: url)
        previewPlayer = player
        playbackSeconds = 0
        previewTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { time in
            let seconds = CMTimeGetSeconds(time)
            guard seconds.isFinite else { return }
            Task { @MainActor in
                playbackSeconds = min(max(0, seconds), previewDurationSeconds)
                if playbackSeconds >= previewDurationSeconds {
                    isPreviewPlaying = false
                }
            }
        }
    }

    private func stopPreview() {
        previewPlayer?.pause()
        if let previewTimeObserver, let previewPlayer {
            previewPlayer.removeTimeObserver(previewTimeObserver)
        }
        previewTimeObserver = nil
        previewPlayer = nil
        isPreviewPlaying = false
        playbackSeconds = 0
    }

    private var previewDurationSeconds: Double {
        guard let input = viewModel.validatedInput else { return 0 }
        return Double(input.totalFrames) / Double(viewModel.profile.framesPerSecond)
    }

    private func togglePreviewPlayback() {
        guard let previewPlayer else { return }
        if isPreviewPlaying {
            previewPlayer.pause()
            isPreviewPlaying = false
        } else {
            if playbackSeconds >= previewDurationSeconds {
                seekPreview(to: 0)
            }
            previewPlayer.play()
            isPreviewPlaying = true
        }
    }

    private func seekPreview(to seconds: Double) {
        guard let previewPlayer else { return }
        let target = min(max(0, seconds), previewDurationSeconds)
        playbackSeconds = target
        previewPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                           toleranceBefore: .zero,
                           toleranceAfter: .zero)
    }

    private var modeDescription: String {
        switch viewModel.mode {
        case .corteCentral:
            return "Preenche a tela com o centro do vídeo; as bordas podem ser cortadas."
        case .corteEsquerda:
            return "Prioriza o lado esquerdo do vídeo, ideal para manter sua webcam no enquadramento."
        case .fundoDesfocado:
            return "Mantém o quadro inteiro visível sobre um fundo desfocado."
        case .webcamCentralizada:
            return "Mantém o vídeo principal no centro e sobrepõe sua webcam em um recorte circular."
        }
    }

    private var displayedDuration: Binding<Int> {
        Binding(
            get: {
                durationUnit == .minutes
                    ? max(1, (viewModel.clipDuration + 59) / 60)
                    : viewModel.clipDuration
            },
            set: { value in
                viewModel.clipDuration = durationUnit == .minutes ? value * 60 : value
            }
        )
    }

    private var displayedDurationRange: ClosedRange<Int> {
        durationUnit == .minutes
            ? 1...max(1, viewModel.profile.maxClipDuration / 60)
            : viewModel.profile.clipDurationRange
    }

    private var durationUnitBinding: Binding<ClipDurationUnit> {
        Binding(
            get: { durationUnit },
            set: { unit in
                if unit == .minutes {
                    let roundedMinutes = max(1, (viewModel.clipDuration + 30) / 60)
                    let maximumMinutes = max(1, viewModel.profile.maxClipDuration / 60)
                    viewModel.clipDuration = min(roundedMinutes, maximumMinutes) * 60
                }
                durationUnit = unit
            }
        )
    }

    private func modeButton(_ mode: ReframeMode) -> some View {
        let selected = viewModel.mode == mode
        let icon: String
        switch mode {
        case .corteCentral: icon = "viewfinder"
        case .corteEsquerda: icon = "text.alignleft"
        case .fundoDesfocado: icon = "rectangle.portrait.on.rectangle.portrait"
        case .webcamCentralizada: icon = "person.crop.circle"
        }

        return Button {
            viewModel.mode = mode
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(mode.titulo)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? ReelsTheme.accent : ReelsTheme.muted)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .padding(.horizontal, 12)
            .background(selected ? ReelsTheme.accentWash : Color.white,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? ReelsTheme.accent.opacity(0.5) : ReelsTheme.border,
                                  lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isExporting)
    }

    private func sectionHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(ReelsTheme.ink)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(ReelsTheme.muted)
        }
    }

    private func timeLabel(frame: Int) -> String {
        let seconds = frame / viewModel.profile.framesPerSecond
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func timeLabel(seconds: Double) -> String {
        let totalSeconds = Int(seconds.rounded())
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

private enum ClipDurationUnit: String, CaseIterable, Identifiable {
    case seconds
    case minutes

    var id: String { rawValue }
    var title: String { self == .seconds ? "seg" : "min" }
}

private struct PlayerLayerPreview: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerPreviewView {
        PlayerPreviewView(player: player)
    }

    func updateNSView(_ view: PlayerPreviewView, context: Context) {
        view.setPlayer(player)
    }
}

private final class PlayerPreviewView: NSView {
    private let playerLayer = AVPlayerLayer()

    init(player: AVPlayer) {
        super.init(frame: .zero)
        configureLayer()
        setPlayer(player)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }

    func setPlayer(_ player: AVPlayer) {
        playerLayer.player = player
    }

    private func configureLayer() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }
}
