import AVFoundation
import SwiftUI
import CortadorReelsCore
import CortadorReelsViewModels

struct WebcamCutoutEditor: View {
    @ObservedObject var viewModel: ExportViewModel
    @State private var previewFrame: CGImage?
    @State private var previewError: String?
    @State private var isLoadingPreview = false

    var body: some View {
        ReelsCard {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Recorte da webcam")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ReelsTheme.ink)
                    Text("A prévia mostra o primeiro quadro. Selecione a webcam à esquerda e arraste a sobreposição no Reel para definir posição e tamanho.")
                        .font(.system(size: 12))
                        .foregroundStyle(ReelsTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Text("Formato do recorte")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ReelsTheme.ink)
                    Spacer()
                    ForEach(WebcamCutoutShape.allCases) { shape in
                        Button {
                            setShape(shape)
                        } label: {
                            Label(shape.title, systemImage: shape.symbolName)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(viewModel.webcamCutout.shape == shape
                                                 ? ReelsTheme.accent : ReelsTheme.muted)
                                .background(viewModel.webcamCutout.shape == shape
                                            ? ReelsTheme.accentWash : Color.white,
                                            in: RoundedRectangle(cornerRadius: 10))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(viewModel.webcamCutout.shape == shape
                                                      ? ReelsTheme.accent.opacity(0.5) : ReelsTheme.border)
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isExporting)
                    }
                }

                if let previewFrame {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("1. Selecione a webcam")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ReelsTheme.muted)
                            WebcamFrameSelector(frame: previewFrame, cutout: $viewModel.webcamCutout)
                                .frame(height: 270)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("2. Posição no Reel")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ReelsTheme.muted)
                            WebcamOutputPreview(frame: previewFrame, cutout: $viewModel.webcamCutout)
                                .frame(width: 152, height: 270)
                        }
                    }

                    if let warning = WebcamFrameSelector.overlapMessage(frame: previewFrame,
                                                                         cutout: viewModel.webcamCutout) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label("A bolha está fora do corte principal.", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ReelsTheme.success)
                    }

                    VStack(spacing: 12) {
                        sliderRow(
                            title: "Tamanho do recorte",
                            value: $viewModel.webcamCutout.sourceDiameterFraction,
                            range: 0.10...0.65,
                            valueText: "\(Int(viewModel.webcamCutout.sourceDiameterFraction * 100))%"
                        )
                        sliderRow(
                            title: "Tamanho no Reel",
                            value: $viewModel.webcamCutout.outputDiameterFraction,
                            range: 0.25...0.70,
                            valueText: "\(Int(viewModel.webcamCutout.outputDiameterFraction * 100))%"
                        )
                    }
                    .disabled(viewModel.isExporting)

                    Toggle("Adicionar borda branca à webcam",
                           isOn: $viewModel.webcamCutout.borderEnabled)
                        .font(.system(size: 12, weight: .medium))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(viewModel.isExporting)

                    HStack {
                        Text("O ajuste fica salvo para os próximos vídeos.")
                            .font(.system(size: 11))
                            .foregroundStyle(ReelsTheme.muted)
                        Spacer()
                        Button("Restaurar ajuste") {
                            viewModel.webcamCutout = .default
                        }
                        .buttonStyle(.borderless)
                        .disabled(viewModel.isExporting)
                    }
                } else if let previewError {
                    Label(previewError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(ReelsTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(isLoadingPreview ? "Preparando prévia do vídeo…" : "Aguardando vídeo…")
                            .font(.system(size: 12))
                            .foregroundStyle(ReelsTheme.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                }
            }
        }
        .task(id: viewModel.validatedInput?.url) {
            await loadPreview()
        }
    }

    private func sliderRow(title: String,
                           value: Binding<Double>,
                           range: ClosedRange<Double>,
                           valueText: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ReelsTheme.ink)
                .frame(width: 170, alignment: .leading)
            Slider(value: value, in: range)
                .tint(ReelsTheme.accent)
            Text(valueText)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ReelsTheme.muted)
                .frame(width: 42, alignment: .trailing)
        }
    }

    private func setShape(_ shape: WebcamCutoutShape) {
        var cutout = viewModel.webcamCutout
        cutout.shape = shape
        viewModel.webcamCutout = cutout
    }

    @MainActor
    private func loadPreview() async {
        guard let input = viewModel.validatedInput else {
            previewFrame = nil
            previewError = nil
            return
        }

        isLoadingPreview = true
        previewError = nil
        defer { isLoadingPreview = false }

        let asset = AVURLAsset(url: input.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 900)
        let time = input.facts.timeRange.start

        do {
            let (image, _) = try await generator.image(at: time)
            guard !Task.isCancelled else { return }
            previewFrame = image
        } catch {
            if !Task.isCancelled {
                previewError = "Não foi possível gerar a prévia: \(error.localizedDescription)"
            }
        }
    }
}

private struct WebcamFrameSelector: View {
    let frame: CGImage
    @Binding var cutout: WebcamCutout
    @State private var dragStartCenter: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let layout = CameraPreviewLayout(frame: frame, container: proxy.size)
            let diameter = CGFloat(cutout.sourceDiameterFraction) * min(layout.imageSize.width, layout.imageSize.height)
            let selection = CGRect(x: layout.imageOrigin.x + CGFloat(cutout.centerX) * layout.imageSize.width - diameter / 2,
                                   y: layout.imageOrigin.y + CGFloat(cutout.centerY) * layout.imageSize.height - diameter / 2,
                                   width: diameter,
                                   height: diameter)
            let centerCrop = layout.centerCropRect

            ZStack(alignment: .topLeading) {
                ReelsTheme.ink

                Image(decorative: frame, scale: 1)
                    .resizable()
                    .frame(width: layout.imageSize.width, height: layout.imageSize.height)
                    .position(x: layout.imageOrigin.x + layout.imageSize.width / 2,
                              y: layout.imageOrigin.y + layout.imageSize.height / 2)

                Rectangle()
                    .fill(ReelsTheme.accent.opacity(0.12))
                    .overlay {
                        Rectangle().strokeBorder(.white.opacity(0.95), lineWidth: 1.5)
                    }
                    .frame(width: centerCrop.width, height: centerCrop.height)
                    .position(x: centerCrop.midX, y: centerCrop.midY)
                    .allowsHitTesting(false)

                selectionShape
                    .frame(width: diameter, height: diameter)
                    .position(x: selection.midX, y: selection.midY)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("webcam-preview"))
                            .onChanged { value in
                                if dragStartCenter == nil {
                                    dragStartCenter = CGPoint(
                                        x: layout.imageOrigin.x + CGFloat(cutout.centerX) * layout.imageSize.width,
                                        y: layout.imageOrigin.y + CGFloat(cutout.centerY) * layout.imageSize.height)
                                }
                                guard let dragStartCenter else { return }
                                updateCutout(at: CGPoint(x: dragStartCenter.x + value.translation.width,
                                                         y: dragStartCenter.y + value.translation.height),
                                             layout: layout)
                            }
                            .onEnded { _ in dragStartCenter = nil }
                    )
            }
            .coordinateSpace(name: "webcam-preview")
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    @ViewBuilder
    private var selectionShape: some View {
        if cutout.shape == .circular {
            Circle()
                .fill(ReelsTheme.accent.opacity(0.12))
                .overlay {
                    Circle()
                        .strokeBorder(.white, lineWidth: 3)
                        .padding(1)
                        .overlay {
                            Circle().strokeBorder(ReelsTheme.accent, lineWidth: 1.5)
                        }
                }
        } else {
            Rectangle()
                .fill(ReelsTheme.accent.opacity(0.12))
                .overlay {
                    Rectangle()
                        .strokeBorder(.white, lineWidth: 3)
                        .padding(1)
                        .overlay {
                            Rectangle().strokeBorder(ReelsTheme.accent, lineWidth: 1.5)
                        }
                }
        }
    }

    private func updateCutout(at point: CGPoint, layout: CameraPreviewLayout) {
        let diameter = CGFloat(cutout.sourceDiameterFraction) * min(layout.imageSize.width, layout.imageSize.height)
        let radiusX = diameter / (2 * layout.imageSize.width)
        let radiusY = diameter / (2 * layout.imageSize.height)
        let x = min(max((point.x - layout.imageOrigin.x) / layout.imageSize.width, radiusX), 1 - radiusX)
        let y = min(max((point.y - layout.imageOrigin.y) / layout.imageSize.height, radiusY), 1 - radiusY)
        cutout.centerX = Double(x)
        cutout.centerY = Double(y)
    }

    static func overlapMessage(frame: CGImage, cutout: WebcamCutout) -> String? {
        let layout = CameraPreviewLayout(frame: frame, container: CGSize(width: 1000, height: 600))
        let diameter = CGFloat(cutout.sourceDiameterFraction) * min(layout.imageSize.width, layout.imageSize.height)
        let selection = CGRect(x: layout.imageOrigin.x + CGFloat(cutout.centerX) * layout.imageSize.width - diameter / 2,
                               y: layout.imageOrigin.y + CGFloat(cutout.centerY) * layout.imageSize.height - diameter / 2,
                               width: diameter,
                               height: diameter)
        guard selection.intersects(layout.centerCropRect) else { return nil }
        return "A webcam cruza o corte central; mova o círculo até ficar fora do retângulo azul."
    }
}

private struct WebcamOutputPreview: View {
    let frame: CGImage
    @Binding var cutout: WebcamCutout
    @State private var dragStartCenter: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let diameter = CGFloat(cutout.outputDiameterFraction) * size.width
            let center = CGPoint(x: CGFloat(cutout.outputCenterX) * size.width,
                                 y: CGFloat(cutout.outputCenterY) * size.height)

            ZStack(alignment: .topLeading) {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()

                cameraOverlay(diameter: diameter)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("webcam-output-preview"))
                            .onChanged { value in
                                if dragStartCenter == nil { dragStartCenter = center }
                                guard let dragStartCenter else { return }
                                updatePosition(at: CGPoint(x: dragStartCenter.x + value.translation.width,
                                                           y: dragStartCenter.y + value.translation.height),
                                               in: size, diameter: diameter)
                            }
                            .onEnded { _ in dragStartCenter = nil }
                    )
            }
            .coordinateSpace(name: "webcam-output-preview")
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(ReelsTheme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func cameraOverlay(diameter: CGFloat) -> some View {
        if cutout.shape == .circular {
            cameraImage(diameter: diameter)
                .clipShape(Circle())
                .overlay {
                    if cutout.borderEnabled {
                        Circle().strokeBorder(.white, lineWidth: 1.5)
                    }
                }
        } else {
            cameraImage(diameter: diameter)
                .clipShape(Rectangle())
                .overlay {
                    if cutout.borderEnabled {
                        Rectangle().strokeBorder(.white, lineWidth: 1.5)
                    }
                }
        }
    }

    private func cameraImage(diameter: CGFloat) -> some View {
        let sourceDiameter = CGFloat(cutout.sourceDiameterFraction) * CGFloat(min(frame.width, frame.height))
        let scale = diameter / sourceDiameter
        let imageWidth = CGFloat(frame.width) * scale
        let imageHeight = CGFloat(frame.height) * scale
        let offsetX = (0.5 - CGFloat(cutout.centerX)) * imageWidth
        let offsetY = (0.5 - CGFloat(cutout.centerY)) * imageHeight

        return Image(decorative: frame, scale: 1)
            .resizable()
            .frame(width: imageWidth, height: imageHeight)
            .offset(x: offsetX, y: offsetY)
            .frame(width: diameter, height: diameter)
            .clipped()
    }

    private func updatePosition(at point: CGPoint, in size: CGSize, diameter: CGFloat) {
        let halfWidth = diameter / (2 * size.width)
        let halfHeight = diameter / (2 * size.height)
        cutout.outputCenterX = Double(min(max(point.x / size.width, halfWidth), 1 - halfWidth))
        cutout.outputCenterY = Double(min(max(point.y / size.height, halfHeight), 1 - halfHeight))
    }
}

private struct CameraPreviewLayout {
    let imageSize: CGSize
    let imageOrigin: CGPoint
    let centerCropRect: CGRect

    init(frame: CGImage, container: CGSize) {
        let image = CGSize(width: CGFloat(frame.width), height: CGFloat(frame.height))
        let scale = min(container.width / image.width, container.height / image.height)
        imageSize = CGSize(width: image.width * scale, height: image.height * scale)
        imageOrigin = CGPoint(x: (container.width - imageSize.width) / 2,
                              y: (container.height - imageSize.height) / 2)

        let aspect = 9.0 / 16.0
        if image.width / image.height > aspect {
            let width = imageSize.height * aspect
            centerCropRect = CGRect(x: imageOrigin.x + (imageSize.width - width) / 2,
                                    y: imageOrigin.y,
                                    width: width,
                                    height: imageSize.height)
        } else {
            let height = imageSize.width / aspect
            centerCropRect = CGRect(x: imageOrigin.x,
                                    y: imageOrigin.y + (imageSize.height - height) / 2,
                                    width: imageSize.width,
                                    height: height)
        }
    }
}
