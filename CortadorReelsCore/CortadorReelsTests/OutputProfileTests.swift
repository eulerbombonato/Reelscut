import XCTest
import AVFoundation
import CoreMedia
@testable import CortadorReelsCore

/// Verificação do perfil completo da seção 5 (critério 1), reutilizada por outros testes.
enum ReelsProfileAssertions {

    static func assertProfile(_ url: URL, file: StaticString = #filePath, line: UInt = #line) async throws {
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let video = videoTracks.first else { return XCTFail("Sem faixa de vídeo", file: file, line: line) }
        guard let audio = audioTracks.first else { return XCTFail("Sem faixa de áudio", file: file, line: line) }

        // H.264 High (profile_idc 100), 8 bits 4:2:0, 4K vertical
        let formats = try await video.load(.formatDescriptions)
        guard let desc = formats.first else { return XCTFail("Sem format description", file: file, line: line) }
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(desc), kCMVideoCodecType_H264, file: file, line: line)
        let dims = CMVideoFormatDescriptionGetDimensions(desc)
        XCTAssertEqual(dims.width, Int32(ExportProfile.reels.outputWidth), file: file, line: line)
        XCTAssertEqual(dims.height, Int32(ExportProfile.reels.outputHeight), file: file, line: line)

        let atoms = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        guard let avcC = atoms?["avcC"] as? Data else { return XCTFail("Sem avcC", file: file, line: line) }
        let info = parseAvcC([UInt8](avcC))
        XCTAssertEqual(info.profileIdc, 100, "profile_idc", file: file, line: line)
        // chroma_format_idc e bit_depth_luma vêm do SPS (exp-Golomb); a
        // extensão High do avcC (opcional) só é usada se o SPS não puder ser lido.
        XCTAssertEqual(info.chromaFormatIdc, 1, "4:2:0 (fonte: \(info.source))", file: file, line: line)
        XCTAssertEqual(info.bitDepthLuma, 8, "8 bits (fonte: \(info.source))", file: file, line: line)

        // Sem pasp ou pasp 1:1
        if let pasp = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Any] {
            let h = (pasp[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber)?.intValue
            let v = (pasp[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber)?.intValue
            XCTAssertEqual(h, v, "pasp diferente de 1:1", file: file, line: line)
        }

        // Cor ITU-R 709
        XCTAssertEqual(CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String,
                       kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String, file: file, line: line)
        XCTAssertEqual(CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
                       kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String, file: file, line: line)
        XCTAssertEqual(CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String,
                       kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String, file: file, line: line)

        // Intervalos de 1/30 s (±1 tick) e quadros-chave a cada ≤ 60
        let compressed = try await FrameProbe.readCompressedVideo(url)
        assertConstant30fps(compressed.presentationTimes, file: file, line: line)
        var sinceKey = 0
        for isSync in compressed.syncFlags {
            if isSync { sinceKey = 0 } else { sinceKey += 1 }
            XCTAssertLessThan(sinceKey, 60, "Intervalo entre quadros-chave > 60", file: file, line: line)
            if sinceKey >= 60 { break }
        }
        XCTAssertEqual(compressed.syncFlags.first, true, file: file, line: line)

        // moov antes de mdat
        let top = try FrameProbe.topLevelAtoms(url)
        guard let moov = top.firstIndex(of: "moov"), let mdat = top.firstIndex(of: "mdat") else {
            return XCTFail("Átomos de topo: \(top)", file: file, line: line)
        }
        XCTAssertLessThan(moov, mdat, "moov depois de mdat", file: file, line: line)

        // Taxa de bits média de vídeo ≤ o teto do perfil; duração ≤ 180 s
        let range = try await video.load(.timeRange)
        let seconds = CMTimeGetSeconds(range.duration)
        XCTAssertLessThanOrEqual(seconds, 180, file: file, line: line)
        let bitrate = Double(compressed.totalBytes) * 8 / seconds
        XCTAssertLessThanOrEqual(bitrate, Double(ExportProfile.reels.maxAcceptedVideoBitRate), file: file, line: line)

        // AAC-LC 48 kHz, 2 canais
        let audioFormats = try await audio.load(.formatDescriptions)
        guard let aDesc = audioFormats.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(aDesc)?.pointee else {
            return XCTFail("Sem formato de áudio", file: file, line: line)
        }
        XCTAssertEqual(asbd.mFormatID, kAudioFormatMPEG4AAC, file: file, line: line)
        // AAC-LC pelo AudioSpecificConfig (magic cookie → esds → audioObjectType = 2),
        // não por mFormatFlags (que costuma vir 0 em AAC lido de MP4).
        if let aot = audioObjectType(aDesc) {
            XCTAssertEqual(aot, 2, "AAC-LC (audioObjectType)", file: file, line: line)
        } else {
            XCTFail("Sem AudioSpecificConfig no magic cookie", file: file, line: line)
        }
        XCTAssertEqual(asbd.mSampleRate, 48_000, file: file, line: line)
        XCTAssertEqual(asbd.mChannelsPerFrame, 2, file: file, line: line)
    }

    static func assertConstant30fps(_ times: [CMTime], file: StaticString = #filePath, line: UInt = #line) {
        let sorted = times.sorted { CMTimeCompare($0, $1) < 0 }
        guard sorted.count > 1 else { return }
        let expected = 1.0 / 30
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            let tick = 1.0 / Double(max(b.timescale, a.timescale))
            let delta = CMTimeGetSeconds(CMTimeSubtract(b, a))
            if abs(delta - expected) > tick + 1e-9 {
                XCTFail("Intervalo de \(delta) s (esperado 1/30)", file: file, line: line)
                return
            }
        }
    }

    struct AvcCInfo {
        var profileIdc = 0
        var chromaFormatIdc = -1
        var bitDepthLuma = -1
        /// "SPS", "avcC" ou "nenhuma" (para a mensagem de falha).
        var source = "nenhuma"
    }

    /// avcC: versão, profile, compat, level, tamanho NAL, SPS…, PPS…, e —
    /// OPCIONALMENTE nos perfis High — chroma_format_idc e bit depths.
    /// chroma_format_idc e bit_depth_luma vêm do SPS; a extensão é só fallback.
    static func parseAvcC(_ b: [UInt8]) -> AvcCInfo {
        var info = AvcCInfo()
        guard b.count >= 6 else { return info }
        info.profileIdc = Int(b[1])
        var i = 5
        let numSPS = Int(b[i] & 0x1F); i += 1
        var firstSPS: [UInt8]?
        for _ in 0..<numSPS {
            guard i + 2 <= b.count else { return info }
            let len = Int(b[i]) << 8 | Int(b[i + 1]); i += 2
            guard i + len <= b.count else { return info }
            if firstSPS == nil { firstSPS = Array(b[i..<(i + len)]) }
            i += len
        }

        if let sps = firstSPS, let parsed = parseSPS(sps) {
            info.chromaFormatIdc = parsed.chromaFormatIdc
            info.bitDepthLuma = parsed.bitDepthLuma
            info.source = "SPS"
            return info
        }

        // Fallback: extensão High do avcC, se presente.
        guard i < b.count else { return info }
        let numPPS = Int(b[i]); i += 1
        for _ in 0..<numPPS {
            guard i + 2 <= b.count else { return info }
            let len = Int(b[i]) << 8 | Int(b[i + 1]); i += 2 + len
        }
        if [100, 110, 122, 144].contains(info.profileIdc), i + 2 < b.count {
            info.chromaFormatIdc = Int(b[i] & 0x03)
            info.bitDepthLuma = Int(b[i + 1] & 0x07) + 8
            info.source = "avcC"
        }
        return info
    }

    /// SPS H.264 (7.3.2.1.1): profile_idc, flags, level_idc,
    /// seq_parameter_set_id ue(v) e, nos perfis High e afins,
    /// chroma_format_idc ue(v), [separate_colour_plane_flag], bit_depth_luma_minus8 ue(v).
    /// Fora desses perfis, o padrão é 4:2:0 e 8 bits.
    static func parseSPS(_ nal: [UInt8]) -> (profileIdc: Int, chromaFormatIdc: Int, bitDepthLuma: Int)? {
        guard nal.count >= 4, nal[0] & 0x1F == 7 else { return nil }
        // Remove os bytes de prevenção de emulação (00 00 03 → 00 00).
        var rbsp: [UInt8] = []
        var zeros = 0
        for byte in nal.dropFirst() {
            if zeros >= 2, byte == 0x03 {
                zeros = 0
                continue
            }
            rbsp.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        var reader = BitReader(rbsp)
        guard let profile = reader.bits(8),
              reader.bits(8) != nil,   // constraint flags + reserved
              reader.bits(8) != nil,   // level_idc
              reader.ue() != nil       // seq_parameter_set_id
        else { return nil }

        let highProfiles: Set<Int> = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]
        guard highProfiles.contains(profile) else { return (profile, 1, 8) }
        guard let chroma = reader.ue() else { return nil }
        if chroma == 3 {
            guard reader.bits(1) != nil else { return nil } // separate_colour_plane_flag
        }
        guard let depthMinus8 = reader.ue() else { return nil }
        return (profile, chroma, depthMinus8 + 8)
    }

    /// audioObjectType do AudioSpecificConfig contido no magic cookie.
    static func audioObjectType(_ desc: CMAudioFormatDescription) -> Int? {
        var size = 0
        guard let pointer = CMAudioFormatDescriptionGetMagicCookie(desc, sizeOut: &size), size > 0 else {
            return nil
        }
        let cookie = [UInt8](UnsafeRawBufferPointer(start: pointer, count: size))
        guard let asc = audioSpecificConfig(fromCookie: cookie), !asc.isEmpty else { return nil }
        var reader = BitReader(asc)
        guard let aot = reader.bits(5) else { return nil }
        if aot == 31 { return reader.bits(6).map { 32 + $0 } }
        return aot
    }

    /// Extrai o AudioSpecificConfig do cookie.
    /// INCERTEZA: o cookie de AAC lido de MP4 costuma ser o conteúdo do
    /// `esds` (ES_Descriptor, tag 0x03); tratamos também o átomo `esds`
    /// completo e o AudioSpecificConfig "cru".
    static func audioSpecificConfig(fromCookie c: [UInt8]) -> [UInt8]? {
        var i = 0
        // Átomo 'esds' completo: tamanho(4) + 'esds'(4) + versão/flags(4).
        if c.count >= 12, Array(c[4..<8]) == Array("esds".utf8) { i = 12 }
        guard i < c.count else { return nil }
        // Sem ES_Descriptor: o próprio cookie é o AudioSpecificConfig.
        guard c[i] == 0x03 else { return i == 0 ? c : nil }

        func readLength() -> Int? {
            var length = 0
            for _ in 0..<4 {
                guard i < c.count else { return nil }
                let byte = c[i]; i += 1
                length = (length << 7) | Int(byte & 0x7F)
                if byte & 0x80 == 0 { return length }
            }
            return length
        }

        // ES_Descriptor
        i += 1
        guard readLength() != nil, i + 3 <= c.count else { return nil }
        i += 2 // ES_ID
        let flags = c[i]; i += 1
        if flags & 0x80 != 0 { i += 2 } // dependsOn_ES_ID
        if flags & 0x40 != 0 {          // URL
            guard i < c.count else { return nil }
            i += 1 + Int(c[i])
        }
        if flags & 0x20 != 0 { i += 2 } // OCR_ES_Id

        // DecoderConfigDescriptor
        guard i < c.count, c[i] == 0x04 else { return nil }
        i += 1
        guard readLength() != nil else { return nil }
        i += 13 // objectTypeIndication, streamType, bufferSizeDB, maxBitrate, avgBitrate

        // DecoderSpecificInfo = AudioSpecificConfig
        guard i < c.count, c[i] == 0x05 else { return nil }
        i += 1
        guard let length = readLength(), length > 0, i + length <= c.count else { return nil }
        return Array(c[i..<(i + length)])
    }
}

/// Leitor de bits MSB primeiro, com exp-Golomb sem sinal (ue(v)).
struct BitReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func bit() -> Int? {
        guard position < bytes.count * 8 else { return nil }
        let byte = bytes[position >> 3]
        let value = (byte >> UInt8(7 - (position & 7))) & 1
        position += 1
        return Int(value)
    }

    mutating func bits(_ count: Int) -> Int? {
        var value = 0
        for _ in 0..<count {
            guard let b = bit() else { return nil }
            value = (value << 1) | b
        }
        return value
    }

    mutating func ue() -> Int? {
        var leadingZeros = 0
        while true {
            guard let b = bit() else { return nil }
            if b == 1 { break }
            leadingZeros += 1
            if leadingZeros > 31 { return nil }
        }
        guard let rest = bits(leadingZeros) else { return nil }
        return (1 << leadingZeros) - 1 + rest
    }
}

/// Critérios 1, 2 e 3.
final class OutputProfileTests: XCTestCase {
    private var harness: QueueHarness!

    override func setUpWithError() throws {
        harness = try QueueHarness()
    }

    override func tearDown() {
        harness.tearDown()
        harness = nil
    }

    func testCriterio1_perfilCompletoNosDoisModos() async throws {
        let dir = try harness.temp.subdirectory("fixtures")
        let source = try await FixtureGenerator.videoWithAudio(AudioFixtureSpec(layout: .stereo, duration: 5),
                                                               videoSeconds: 5, in: dir, name: "perfil")
        for mode in ReframeMode.allCases {
            let h = try QueueHarness()
            defer { h.tearDown() }
            let clip = try await RealExport.single(source: source, mode: mode, harness: h)
            try await ReelsProfileAssertions.assertProfile(clip)
        }
    }

    func testCriterio2_altaEntropiaAbaixoDoTetoEstimado() async throws {
        let dir = try harness.temp.subdirectory("fixtures")
        var spec = VideoFixtureSpec()
        spec.content = .noise
        spec.frameCount = 150
        spec.bitRate = 50_000_000
        let source = try await FixtureGenerator.makeVideo(spec, in: dir, name: "entropia")

        let clip = try await RealExport.single(source: source, mode: .corteCentral, harness: harness)
        let compressed = try await FrameProbe.readCompressedVideo(clip)
        let seconds = Double(compressed.presentationTimes.count) / 30
        let bitrate = Double(compressed.totalBytes) * 8 / seconds
        XCTAssertLessThanOrEqual(bitrate, Double(ExportProfile.reels.maxAcceptedVideoBitRate),
                                 "Taxa média \(bitrate)")
    }

    /// Índice do quadro de ORIGEM exibido no instante k/30: o último com PTS ≤ k/30.
    /// Calculado só a partir dos tempos do fixture (independente da produção).
    static func expectedSourceIndex(frameTimes: [CMTime], outputFrame k: Int) -> Int {
        let t = CMTime(value: CMTimeValue(k), timescale: 30)
        return frameTimes.lastIndex { CMTimeCompare($0, t) <= 0 } ?? 0
    }

    /// N3: índices de origem ACEITÁVEIS para o quadro de saída k. Quando um
    /// PTS da origem cai exatamente (ou quase) em k/30 — empate, ex.: 60 fps
    /// em k/30 = 2k/60 —, a composição pode escolher o quadro anterior, o do
    /// empate ou o mais próximo. Aceita-se qualquer quadro exibido dentro de
    /// meio quadro de saída (1/60 s) em torno de k/30. Câmera lenta (ex.:
    /// composição sem frameDuration em 60 fps) continua reprovada: no último
    /// quadro ela mostraria ~149 em vez de 297...299.
    static func acceptableSourceIndices(frameTimes: [CMTime], outputFrame k: Int) -> ClosedRange<Int> {
        let center = CMTime(value: CMTimeValue(k), timescale: 30)
        let half = CMTime(value: 1, timescale: 60)
        let low = CMTimeSubtract(center, half)
        let high = CMTimeAdd(center, half)
        let first = frameTimes.lastIndex { CMTimeCompare($0, low) <= 0 } ?? 0
        let last = frameTimes.lastIndex { CMTimeCompare($0, high) <= 0 } ?? 0
        return first...max(first, last)
    }

    static func assertCounter(_ value: Int, frameTimes: [CMTime], outputFrame k: Int, _ label: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let accepted = acceptableSourceIndices(frameTimes: frameTimes, outputFrame: k)
        XCTAssertTrue(accepted.contains(value),
                      "\(label): contador \(value) fora de \(accepted) (quadro de saída \(k))",
                      file: file, line: line)
    }

    /// Os carimbos da saída são os da composição (não recarimbados por
    /// contagem), então intervalos, quantidade de quadros e contadores juntos
    /// detectam uma composição sem frameDuration (ex.: câmera lenta 2× em 60 fps).
    func testCriterio3_60fpsETaxaVariavelSaemEm30fps() async throws {
        let dir = try harness.temp.subdirectory("fixtures")
        var s60 = VideoFixtureSpec()
        s60.timing = .constant(fps: 60)
        s60.frameCount = 300
        var vfr = VideoFixtureSpec()
        vfr.timing = .variable
        vfr.frameCount = 150

        // Contador do fixture 1920 × 1080 no clipe (corte central).
        let mapping = ExpectedPositions.mapping(sourceWidth: 1920, sourceHeight: 1080, mode: .corteCentral)
        let counterCenters = MarkerLayout(width: 1920, height: 1080).cellCenters().map(mapping.point)
        let expectedFrames = 150 // 5 s × 30 nos dois fixtures

        // Sanidade da conta do próprio teste (60 fps: quadro k da saída = 2k da origem).
        XCTAssertEqual(Self.expectedSourceIndex(frameTimes: s60.frameTimes(), outputFrame: expectedFrames - 1), 298)
        // N3: no empate exato (60 fps), aceita o vizinho de cada lado, nunca mais.
        XCTAssertEqual(Self.acceptableSourceIndices(frameTimes: s60.frameTimes(), outputFrame: expectedFrames - 1),
                       297...299)
        XCTAssertEqual(Self.acceptableSourceIndices(frameTimes: s60.frameTimes(), outputFrame: 0), 0...1)

        for (spec, name) in [(s60, "f60"), (vfr, "vfr")] {
            let source = try await FixtureGenerator.makeVideo(spec, in: dir, name: name)
            let h = try QueueHarness()
            defer { h.tearDown() }
            let clip = try await RealExport.single(source: source, mode: .corteCentral, harness: h)

            let compressed = try await FrameProbe.readCompressedVideo(clip)
            ReelsProfileAssertions.assertConstant30fps(compressed.presentationTimes)

            let readout = try await FrameProbe.readVideo(clip)
            XCTAssertEqual(readout.frameCount, expectedFrames, "\(name): quantidade de quadros")
            guard let first = readout.first, let second = readout.second, let last = readout.last else {
                XCTFail("\(name): clipe sem quadros"); continue
            }
            // N3: tolerância de meio quadro de saída (empates exatos de tempo).
            let times = spec.frameTimes()
            Self.assertCounter(FrameProbe.readCounter(first, cellCenters: counterCenters),
                               frameTimes: times, outputFrame: 0, "\(name): primeiro quadro")
            Self.assertCounter(FrameProbe.readCounter(second, cellCenters: counterCenters),
                               frameTimes: times, outputFrame: 1, "\(name): segundo quadro")
            Self.assertCounter(FrameProbe.readCounter(last, cellCenters: counterCenters),
                               frameTimes: times, outputFrame: expectedFrames - 1, "\(name): último quadro")
        }
    }
}
