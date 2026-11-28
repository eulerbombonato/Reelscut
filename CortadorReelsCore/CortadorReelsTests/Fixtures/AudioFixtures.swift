import Foundation
import AVFoundation
import CoreMedia
import AudioToolbox

/// Áudio sintético: tom de 1 kHz a −12 dBFS (10.1).
struct AudioFixtureSpec {
    enum Layout {
        case mono
        case stereo
        /// 5.1 (L R C LFE Ls Rs) com o tom SÓ no canal central.
        case surround51CenterOnly

        var channels: Int {
            switch self {
            case .mono: return 1
            case .stereo: return 2
            case .surround51CenterOnly: return 6
            }
        }

        var tag: AudioChannelLayoutTag {
            switch self {
            case .mono: return kAudioChannelLayoutTag_Mono
            case .stereo: return kAudioChannelLayoutTag_Stereo
            case .surround51CenterOnly: return kAudioChannelLayoutTag_MPEG_5_1_A
            }
        }

        /// Canais que recebem o tom.
        var toneChannels: Set<Int> {
            switch self {
            case .mono: return [0]
            case .stereo: return [0, 1]
            case .surround51CenterOnly: return [2]
            }
        }
    }

    enum Codec { case lpcm, aac }

    var layout: Layout = .stereo
    /// Duração em segundos.
    var duration: Double = 3
    var codec: Codec = .lpcm
    var frequency: Double = 1_000
    var levelDBFS: Double = -12
    let sampleRate = 48_000

    func layoutData() -> Data {
        var l = AudioChannelLayout()
        l.mChannelLayoutTag = layout.tag
        return Data(bytes: &l, count: MemoryLayout<AudioChannelLayout>.size)
    }

    /// LPCM em .mov (aceita 5.1 sem depender do codificador AAC) ou AAC (.m4a).
    func writerSettings() -> [String: Any] {
        switch codec {
        case .lpcm:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: layout.channels,
                AVChannelLayoutKey: layoutData(),
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        case .aac:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: layout.channels,
                AVChannelLayoutKey: layoutData(),
                AVEncoderBitRateKey: 64_000 * layout.channels
            ]
        }
    }
}

/// Produz buffers PCM Int16 intercalados do tom, em blocos de 1/10 s.
final class ToneProducer: @unchecked Sendable {
    private let spec: AudioFixtureSpec
    private let startTime: CMTime
    private let totalFrames: Int
    private let format: CMAudioFormatDescription
    private var written = 0

    init(spec: AudioFixtureSpec, startTime: CMTime) throws {
        self.spec = spec
        self.startTime = startTime
        totalFrames = Int((spec.duration * Double(spec.sampleRate)).rounded())
        let channels = UInt32(spec.layout.channels)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(spec.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2 * channels, mFramesPerPacket: 1, mBytesPerFrame: 2 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = spec.layout.tag
        var desc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
        guard status == noErr, let desc else { throw FixtureError.writerFailed("formato de áudio \(status)") }
        format = desc
    }

    func next() throws -> CMSampleBuffer? {
        guard written < totalFrames else { return nil }
        let frames = min(spec.sampleRate / 10, totalFrames - written)
        let channels = spec.layout.channels
        let amplitude = pow(10, spec.levelDBFS / 20) * Double(Int16.max)
        var samples = [Int16](repeating: 0, count: frames * channels)
        for f in 0..<frames {
            let t = Double(written + f) / Double(spec.sampleRate)
            let v = Int16((amplitude * sin(2 * Double.pi * spec.frequency * t)).rounded())
            for ch in spec.layout.toneChannels { samples[f * channels + ch] = v }
        }
        let byteCount = samples.count * 2

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: 0, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw FixtureError.writerFailed("bloco \(status)") }
        status = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard status == kCMBlockBufferNoErr else { throw FixtureError.writerFailed("cópia \(status)") }

        var sample: CMSampleBuffer?
        let pts = CMTimeAdd(startTime, CMTime(value: CMTimeValue(written), timescale: CMTimeScale(spec.sampleRate)))
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: frames, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw FixtureError.writerFailed("amostra \(status)") }
        written += frames
        return sample
    }
}

extension FixtureGenerator {
    /// Vídeo de marcadores (16:9, 5 s) com a faixa de áudio descrita.
    static func videoWithAudio(_ audio: AudioFixtureSpec?, videoSeconds: Double = 5,
                               in dir: URL, name: String) async throws -> URL {
        var spec = VideoFixtureSpec()
        spec.frameCount = Int((videoSeconds * 30).rounded())
        spec.audio = audio
        return try await makeVideo(spec, in: dir, name: name)
    }

    /// Arquivo .m4a (AAC só áudio) — fixture de rejeição.
    static func m4aAudioOnly(in dir: URL, name: String) async throws -> URL {
        let url = dir.appendingPathComponent("\(name).m4a")
        let audio = AudioFixtureSpec(layout: .mono, duration: 4, codec: .aac)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audio.writerSettings())
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        let producer = try ToneProducer(spec: audio, startTime: .zero)
        guard writer.startWriting() else { throw writer.error ?? FixtureError.writerFailed("m4a") }
        writer.startSession(atSourceTime: .zero)
        try await pumpInput(input, label: "fixture.m4a") {
            guard let b = try producer.next() else { return false }
            return input.append(b)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureError.writerFailed("m4a") }
        return url
    }
}
