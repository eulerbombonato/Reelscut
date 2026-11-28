import Foundation
import AVFoundation
import CoreMedia
import AudioToolbox

/// Pipeline de áudio (5.2), auxiliar do ClipExporter.
///
/// - Leitura com `AVAssetReaderAudioMixOutput` sobre a PRIMEIRA faixa de áudio
///   habilitada, PCM linear 48 kHz, 2 canais (o conversor faz o downmix de 5.1,
///   incluindo o central em L e R, e a duplicação de mono).
/// - Sem faixa habilitada: PCM zerado pela duração exata do clipe.
/// - Áudio mais curto: completado com silêncio; mais longo: cortado.
/// - A janela é a mesma do vídeo (o `timeRange` do AVAssetReader), alinhada ao
///   `timeRange.start` da faixa de vídeo; os carimbos de saída começam em 0.
enum AudioPipeline {

    /// PCM intercalado Int16, 2 canais: 4 bytes por quadro de áudio.
    static let bytesPerSample = 2

    static func stereoLayoutData() -> Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    /// Configuração de leitura (PCM linear) a partir do perfil.
    static func readerSettings(profile: ExportProfile) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: profile.audioSampleRate,
            AVNumberOfChannelsKey: profile.audioChannels,
            AVChannelLayoutKey: stereoLayoutData(),
            AVLinearPCMBitDepthKey: bytesPerSample * 8,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    /// Configuração de gravação (AAC-LC 48 kHz estéreo 128 kbps) a partir do perfil.
    static func writerSettings(profile: ExportProfile) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: profile.audioSampleRate,
            AVNumberOfChannelsKey: profile.audioChannels,
            AVChannelLayoutKey: stereoLayoutData(),
            AVEncoderBitRateKey: profile.audioBitRate
        ]
    }

    /// Primeira faixa de áudio habilitada, ou nil.
    static func firstEnabledAudioTrack(of asset: AVAsset) async throws -> AVAssetTrack? {
        for track in try await asset.loadTracks(withMediaType: .audio) {
            if try await track.load(.isEnabled) { return track }
        }
        return nil
    }

    static func makeFormatDescription(profile: ExportProfile) throws -> CMAudioFormatDescription {
        let channels = UInt32(profile.audioChannels)
        let bytesPerFrame = UInt32(bytesPerSample) * channels
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(profile.audioSampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: UInt32(bytesPerSample * 8),
            mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size,
            layout: &layout,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &description)
        guard status == noErr, let description else {
            throw ClipExportError.audioFalhou(status)
        }
        return description
    }
}

/// Produz os buffers de áudio do clipe, um por chamada, com carimbos próprios
/// (amostra 0 = início do clipe). Usado na fila de `requestMediaDataWhenReady`.
final class AudioClipFeeder: @unchecked Sendable {
    // @unchecked: acessado só pela fila serial do input de áudio.

    private let output: AVAssetReaderAudioMixOutput?
    private let windowStart: CMTime
    private let totalSamples: Int
    private let sampleRate: Int32
    private let bytesPerFrame: Int
    private let format: CMAudioFormatDescription
    private let silenceChunk: Int

    private var written = 0
    private var sourceExhausted: Bool
    /// Bytes de origem aguardando (após uma lacuna preenchida com silêncio).
    private var pending: (bytes: Data, startSample: Int)?

    init(output: AVAssetReaderAudioMixOutput?,
         windowStart: CMTime,
         totalSamples: Int,
         profile: ExportProfile) throws {
        self.output = output
        self.windowStart = windowStart
        self.totalSamples = totalSamples
        self.sampleRate = Int32(profile.audioSampleRate)
        self.bytesPerFrame = AudioPipeline.bytesPerSample * profile.audioChannels
        self.format = try AudioPipeline.makeFormatDescription(profile: profile)
        // Blocos de silêncio de 1/10 s.
        self.silenceChunk = max(1, profile.audioSampleRate / 10)
        self.sourceExhausted = (output == nil)
    }

    var isFinished: Bool { written >= totalSamples }

    /// Próximo buffer, ou nil quando a duração do clipe foi atingida.
    func nextBuffer() throws -> CMSampleBuffer? {
        while written < totalSamples {
            // 1) Bytes pendentes depois de uma lacuna.
            if let p = pending {
                if p.startSample > written {
                    return try silence(count: min(p.startSample - written, totalSamples - written))
                }
                pending = nil
                if let buffer = try emit(bytes: p.bytes, startSample: p.startSample) { return buffer }
                continue
            }
            // 2) Próximo buffer da origem.
            if !sourceExhausted, let output {
                // Memória constante (6.7): o sample buffer de origem vive só
                // dentro deste pool; fica apenas a cópia dos bytes.
                let copied: (bytes: Data, start: Int)? = try autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer() else { return nil }
                    let bytes = try Self.copyBytes(of: sample)
                    let delta = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), windowStart)
                    let start = Int(CMTimeConvertScale(delta, timescale: sampleRate,
                                                       method: .roundHalfAwayFromZero).value)
                    return (bytes, start)
                }
                if let copied {
                    if copied.start > written {
                        pending = (copied.bytes, copied.start)
                        continue
                    }
                    if let buffer = try emit(bytes: copied.bytes, startSample: copied.start) { return buffer }
                    continue
                }
                sourceExhausted = true
            }
            // 3) Sem áudio ou áudio mais curto: silêncio até o fim.
            return try silence(count: min(silenceChunk, totalSamples - written))
        }
        return nil
    }

    /// Escreve a parte de `bytes` que cai em [written, totalSamples):
    /// descarta sobreposição no início e corta o excesso no fim.
    private func emit(bytes: Data, startSample: Int) throws -> CMSampleBuffer? {
        let frames = bytes.count / bytesPerFrame
        let skip = max(0, written - startSample)
        guard skip < frames else { return nil }
        let take = min(frames - skip, totalSamples - written)
        guard take > 0 else { return nil }
        let slice = bytes.subdata(in: (skip * bytesPerFrame)..<((skip + take) * bytesPerFrame))
        return try makeBuffer(slice, frames: take)
    }

    private func silence(count: Int) throws -> CMSampleBuffer {
        try makeBuffer(Data(count: count * bytesPerFrame), frames: count)
    }

    private func makeBuffer(_ data: Data, frames: Int) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: 0,
            blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw ClipExportError.audioFalhou(status) }

        status = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: data.count)
        }
        guard status == kCMBlockBufferNoErr else { throw ClipExportError.audioFalhou(status) }

        var sample: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: sampleRate),
            packetDescriptions: nil,
            sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw ClipExportError.audioFalhou(status) }
        written += frames
        return sample
    }

    private static func copyBytes(of sample: CMSampleBuffer) throws -> Data {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return Data() }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return Data() }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                       destination: raw.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { throw ClipExportError.audioFalhou(status) }
        return data
    }
}
