import XCTest
import UniformTypeIdentifiers
import CoreMedia
@testable import CortadorReelsCore
@testable import CortadorReelsViewModels

/// Critérios 15, 16 e 34: regras puras sobre InputMetadata e, ponta a ponta,
/// AssetInspector + ExportViewModel + fixtures de rejeição e de fronteira.
final class InputValidationTests: XCTestCase {
    private var temp: TempDirectory!
    private let validator = InputValidator()
    private let h264 = InputValidator.fourCC("avc1")

    override func setUpWithError() throws {
        temp = try TempDirectory()
    }

    override func tearDown() {
        temp.remove()
        temp = nil
    }

    // MARK: Regras puras (ordem da tabela 6.1)

    private func metadata(type: UTType? = .quickTimeMovie, video: Bool = true, codec: UInt32? = nil,
                          height: Double = 1080, duration: Double = 10,
                          maxDimension: Double = 1920) -> InputMetadata {
        InputMetadata(contentType: type, hasReadableVideoTrack: video, videoCodec: codec ?? h264,
                      displayHeight: height, referenceDuration: duration, maxDimension: maxDimension)
    }

    func testRegrasNaOrdemDaTabela() {
        XCTAssertThrowsError(try validator.validate(metadata(type: UTType(filenameExtension: "m4a")))) {
            XCTAssertEqual($0 as? InputError, .conteinerNaoSuportado)
        }
        XCTAssertThrowsError(try validator.validate(metadata(type: .avi))) {
            XCTAssertEqual($0 as? InputError, .conteinerNaoSuportado)
        }
        // Primeira regra violada vence: sem vídeo E altura baixa → semFaixaDeVideo.
        XCTAssertThrowsError(try validator.validate(metadata(video: false, height: 100))) {
            XCTAssertEqual($0 as? InputError, .semFaixaDeVideo)
        }
        XCTAssertThrowsError(try validator.validate(metadata(codec: InputValidator.fourCC("apcn"), height: 100))) {
            XCTAssertEqual($0 as? InputError, .codecNaoSuportado)
        }
        XCTAssertThrowsError(try validator.validate(metadata(height: 718, duration: 1))) {
            XCTAssertEqual($0 as? InputError, .alturaInsuficiente)
        }
        XCTAssertThrowsError(try validator.validate(metadata(duration: 2.9))) {
            XCTAssertEqual($0 as? InputError, .duracaoInsuficiente)
        }
    }

    func testFronteirasAceitasNaRegraPura() {
        XCTAssertNoThrow(try validator.validate(metadata(height: 720, duration: 3.0)))
        XCTAssertNoThrow(try validator.validate(metadata(type: .mpeg4Movie, codec: InputValidator.fourCC("hvc1"))))
    }

    func testMensagensEmPortugues() {
        XCTAssertEqual(InputError.conteinerNaoSuportado.errorDescription,
                       "Formato de arquivo não suportado. Escolha um vídeo MP4 ou MOV.")
        XCTAssertTrue(InputError.alturaInsuficiente.errorDescription?.contains("720") ?? false)
        XCTAssertTrue(InputError.duracaoInsuficiente.errorDescription?.contains("3 segundos") ?? false)
    }

    // MARK: Ponta a ponta (critério 15)

    private func assertRejected(_ url: URL, _ expected: InputError,
                                file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await AssetInspector().validate(url: url)
            XCTFail("Esperava \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? InputError, expected, file: file, line: line)
        }
    }

    /// Fluxo ponta a ponta (validação → segmentação → ExportQueue) com a pasta
    /// de destino do harness: a validação precisa recusar ANTES de qualquer
    /// exportação, e a pasta de destino usada pelo fluxo continua vazia.
    private func assertFlowRejectsWithoutClips(_ url: URL, _ expected: InputError,
                                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let exporter = WritingClipExporter()
        let h = try QueueHarness(exporter: exporter)
        defer { h.tearDown() }
        do {
            _ = try await RealExport.run(source: url, clipSeconds: 60, mode: .corteCentral, harness: h)
            XCTFail("Esperava \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? InputError, expected, file: file, line: line)
        }
        XCTAssertTrue(exporter.recorder.indices.isEmpty, "Nenhum clipe começou", file: file, line: line)
        let snapshot = await h.queue.snapshot()
        XCTAssertTrue(snapshot.clips.isEmpty, "Fila não recebeu clipes", file: file, line: line)
        XCTAssertEqual(try h.filesInFolder(), [], "Pasta de destino do fluxo vazia", file: file, line: line)
    }

    /// N2: o MESMO caso pelo ExportViewModel real (com dublês de painel e
    /// Finder, fila e pasta do harness já autorizada): a mensagem em português
    /// aparece, `podeExportar == false`, e `exportar()` não gera nenhum clipe
    /// nem pede pasta.
    @MainActor
    private func assertViewModelRejects(_ url: URL, _ expected: InputError,
                                        file: StaticString = #filePath, line: UInt = #line) async throws {
        let exporter = WritingClipExporter()
        let h = try QueueHarness(exporter: exporter)
        defer { h.tearDown() }
        let env = try ViewModelEnvironment(harness: h)
        let vm = env.viewModel

        await vm.selecionarArquivo(url)
        XCTAssertEqual(vm.inputErrorMessage, expected.errorDescription, file: file, line: line)
        XCTAssertNil(vm.validatedInput, file: file, line: line)
        XCTAssertTrue(vm.segments.isEmpty, file: file, line: line)
        XCTAssertFalse(vm.podeExportar, file: file, line: line)
        XCTAssertFalse(vm.isInspecting, file: file, line: line)

        await vm.exportar()
        XCTAssertFalse(vm.isExporting, file: file, line: line)
        XCTAssertTrue(vm.clips.isEmpty, "View model sem clipes", file: file, line: line)
        XCTAssertEqual(env.folderPicker.calls, 0, "Nem pediu pasta", file: file, line: line)
        XCTAssertTrue(exporter.recorder.indices.isEmpty, "Nenhum clipe começou", file: file, line: line)
        let snapshot = await h.queue.snapshot()
        XCTAssertTrue(snapshot.clips.isEmpty, "Fila não recebeu clipes", file: file, line: line)
        XCTAssertEqual(try h.filesInFolder(), [], "Pasta de destino vazia", file: file, line: line)
    }

    @MainActor
    func testCriterio15_cadaRegraGeraOErroENenhumClipe() async throws {
        let dir = try temp.subdirectory("rejeicao")

        let m4a = try await RejectionFixtures.m4a(in: dir)
        let avi = try RejectionFixtures.avi(in: dir)
        let text = try RejectionFixtures.textRenamedAsMP4(in: dir)
        let proRes = try await RejectionFixtures.proRes(in: dir)
        let h718 = try await RejectionFixtures.h264(width: 1280, height: 718, frames: 120, in: dir, name: "h718")
        let d29 = try await RejectionFixtures.h264(width: 1920, height: 1080, frames: 87, in: dir, name: "d29")

        let cases: [(URL, InputError)] = [
            (m4a, .conteinerNaoSuportado),
            (avi, .conteinerNaoSuportado),
            (text, .semFaixaDeVideo),
            (proRes, .codecNaoSuportado),
            (h718, .alturaInsuficiente),
            (d29, .duracaoInsuficiente)
        ]
        for (url, expected) in cases {
            await assertRejected(url, expected)
            // Nenhum clipe: verificado na pasta de destino que o fluxo usa.
            try await assertFlowRejectsWithoutClips(url, expected)
            // N2: pelo ExportViewModel.
            try await assertViewModelRejects(url, expected)
        }
    }

    // MARK: Fronteiras (critério 16)

    func testCriterio16_altura720EDuracao3sAceitas() async throws {
        let dir = try temp.subdirectory("fronteira")
        let h720 = try await RejectionFixtures.h264(width: 1280, height: 720, frames: 120, in: dir, name: "h720")
        let d3 = try await RejectionFixtures.h264(width: 1920, height: 1080, frames: 90, in: dir, name: "d30")

        let a = try await AssetInspector().validate(url: h720)
        XCTAssertEqual(a.metadata.displayHeight, 720)
        let b = try await AssetInspector().validate(url: d3)
        XCTAssertEqual(b.metadata.referenceDuration, 3.0, accuracy: 1e-6)
        XCTAssertEqual(b.totalFrames, 90)
    }

    // MARK: Resolução não suportada (critério 34, por metadados)

    func testCriterio34_resolucaoAcimaDe8192Recusada() {
        // 8193 em qualquer dimensão → resolucaoNaoSuportada; 8192 → aceito.
        XCTAssertThrowsError(try validator.validate(metadata(maxDimension: 8193))) {
            XCTAssertEqual($0 as? InputError, .resolucaoNaoSuportada)
        }
        XCTAssertNoThrow(try validator.validate(metadata(maxDimension: 8192)))

        // Ordem da tabela: codec antes da resolução; resolução antes da altura.
        XCTAssertThrowsError(try validator.validate(metadata(codec: InputValidator.fourCC("apcn"), maxDimension: 9000))) {
            XCTAssertEqual($0 as? InputError, .codecNaoSuportado)
        }
        XCTAssertThrowsError(try validator.validate(metadata(height: 700, maxDimension: 9000))) {
            XCTAssertEqual($0 as? InputError, .resolucaoNaoSuportada)
        }

        // Sem limite de duração: 100 h é aceito.
        XCTAssertNoThrow(try validator.validate(metadata(duration: 100 * 3600)))

        let message = InputError.resolucaoNaoSuportada.errorDescription ?? ""
        XCTAssertTrue(message.contains("8192"), message)
        XCTAssertTrue(message.contains("Resolução não suportada"), message)
    }

    /// A dimensão usada pela regra é a maior entre codificada e de exibição
    /// (fatos de faixa montados à mão, sem vídeo).
    func testCriterio34_maiorDimensaoCodificadaOuDeExibicao() {
        let tenSeconds = CMTimeRange(start: .zero, duration: CMTime(value: 10, timescale: 1))
        let wide = VideoTrackFacts(encodedSize: CGSize(width: 8193, height: 4320),
                                   preferredTransform: .identity, pixelAspect: .square, codec: h264,
                                   timeRange: tenSeconds)
        XCTAssertEqual(wide.maxDimension, 8193)
        // PAR 2:1 sobre 4100 codificados → 8200 de exibição.
        let anamorphic = VideoTrackFacts(encodedSize: CGSize(width: 4100, height: 2160),
                                         preferredTransform: .identity,
                                         pixelAspect: PixelAspect(horizontalSpacing: 2, verticalSpacing: 1),
                                         codec: h264,
                                         timeRange: tenSeconds)
        XCTAssertEqual(anamorphic.maxDimension, 8200)
        XCTAssertEqual(anamorphic.encodedPixelArea, 4100 * 2160)
    }
}
