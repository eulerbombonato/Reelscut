import Foundation
import Speech
import AVFoundation

public struct TranscriptWord: Sendable, Equatable {
    public let text: String
    public let startSeconds: Double
    public let durationSeconds: Double
    public let confidence: Float

    public init(text: String, startSeconds: Double, durationSeconds: Double, confidence: Float) {
        self.text = text
        self.startSeconds = startSeconds
        self.durationSeconds = durationSeconds
        self.confidence = confidence
    }

    public var endSeconds: Double { startSeconds + durationSeconds }
}

public struct CaptionCue: Sendable, Equatable {
    public let startFrame: Int
    public let endFrame: Int
    public let text: String

    public init(startFrame: Int, endFrame: Int, text: String) {
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.text = text
    }
}

public enum CaptionFont: String, Codable, CaseIterable, Identifiable, Sendable {
    case avenirNext
    case helveticaNeue
    case arial
    case georgia
    case menlo

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .avenirNext: return "Avenir Next"
        case .helveticaNeue: return "Helvetica Neue"
        case .arial: return "Arial"
        case .georgia: return "Georgia"
        case .menlo: return "Menlo"
        }
    }

    public var postScriptName: String {
        switch self {
        case .avenirNext: return "AvenirNext-DemiBold"
        case .helveticaNeue: return "HelveticaNeue-Bold"
        case .arial: return "Arial-BoldMT"
        case .georgia: return "Georgia-Bold"
        case .menlo: return "Menlo-Bold"
        }
    }
}

public struct CaptionSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var font: CaptionFont
    public var fontSize: Double
    public var centerX: Double
    public var centerY: Double

    public init(isEnabled: Bool = false,
                font: CaptionFont = .avenirNext,
                fontSize: Double = 50,
                centerX: Double = 0.5,
                centerY: Double = 0.87) {
        self.isEnabled = isEnabled
        self.font = font
        self.fontSize = fontSize
        self.centerX = centerX
        self.centerY = centerY
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, font, fontSize, centerX, centerY
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isEnabled: try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
                  font: try values.decodeIfPresent(CaptionFont.self, forKey: .font) ?? .avenirNext,
                  fontSize: try values.decodeIfPresent(Double.self, forKey: .fontSize) ?? 50,
                  centerX: try values.decodeIfPresent(Double.self, forKey: .centerX) ?? 0.5,
                  centerY: try values.decodeIfPresent(Double.self, forKey: .centerY) ?? 0.87)
    }

    public static let `default` = CaptionSettings()

    public static func maximumTextWidth(outputWidth: Int, centerX: Double) -> Double {
        let normalizedCenter = min(max(centerX, 0.1), 0.9)
        let available = 2 * min(normalizedCenter, 1 - normalizedCenter) * Double(outputWidth) - 40
        return min(900, max(160, available))
    }
}

public enum SpeechAnalysisError: Error, LocalizedError {
    case permissionDenied
    case recognizerUnavailable
    case onDeviceRecognitionUnavailable
    case noAudioTrack
    case noSpeechDetected
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Permita o reconhecimento de fala nas configurações do macOS para analisar este vídeo."
        case .recognizerUnavailable:
            return "O reconhecimento de fala em português não está disponível neste Mac."
        case .onDeviceRecognitionUnavailable:
            return "O reconhecimento local em português não está disponível. O vídeo não foi enviado para a internet."
        case .noAudioTrack:
            return "Este vídeo não contém uma faixa de áudio para analisar."
        case .noSpeechDetected:
            return "Não foi possível detectar fala neste vídeo."
        case let .transcriptionFailed(message):
            return "Falha ao transcrever o áudio: \(message)"
        }
    }
}

public protocol SpeechTranscribing: Sendable {
    func transcribe(url: URL, localeIdentifier: String) async throws -> [TranscriptWord]
}

public protocol SpeechProgressReportingTranscriber: SpeechTranscribing {
    func transcribe(url: URL,
                    localeIdentifier: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptWord]
}

/// Reconhecimento de fala explicitamente restrito ao dispositivo.
public struct OnDeviceSpeechAnalyzer: SpeechProgressReportingTranscriber {
    public init() {}

    public func transcribe(url: URL, localeIdentifier: String = "pt-BR") async throws -> [TranscriptWord] {
        try await transcribe(url: url, localeIdentifier: localeIdentifier, progress: { _ in })
    }

    public func transcribe(url: URL,
                           localeIdentifier: String = "pt-BR",
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptWord] {
        let authorization = await Self.requestAuthorization()
        guard authorization == .authorized else { throw SpeechAnalysisError.permissionDenied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) else {
            throw SpeechAnalysisError.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw SpeechAnalysisError.onDeviceRecognitionUnavailable
        }

        let audioURL = try await extractAudio(from: url)
        let words: [TranscriptWord]
        do {
            let duration = CMTimeGetSeconds(try await AVURLAsset(url: audioURL).load(.duration))
            words = try await recognize(audioURL: audioURL, duration: duration,
                                         with: recognizer, progress: progress)
        } catch {
            let recognitionError = error
            do {
                try FileManager.default.removeItem(at: audioURL)
            } catch {
                throw SpeechAnalysisError.transcriptionFailed(
                    "\(recognitionError.localizedDescription) A limpeza do áudio temporário também falhou: \(error.localizedDescription)")
            }
            throw recognitionError
        }
        do {
            try FileManager.default.removeItem(at: audioURL)
        } catch {
            throw SpeechAnalysisError.transcriptionFailed(
                "A limpeza do áudio temporário falhou: \(error.localizedDescription)")
        }
        progress(1)
        return words
    }

    private func recognize(audioURL: URL,
                           duration: Double,
                           with recognizer: SFSpeechRecognizer,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptWord] {
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        let state = SpeechTaskState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.install(continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        state.finish(.failure(SpeechAnalysisError.transcriptionFailed(error.localizedDescription)))
                    } else if let result {
                        let segments = result.bestTranscription.segments
                        let words = result.bestTranscription.segments.map {
                            TranscriptWord(text: $0.substring,
                                           startSeconds: $0.timestamp,
                                           durationSeconds: $0.duration,
                                           confidence: $0.confidence)
                        }
                        if result.isFinal {
                            progress(1)
                            state.finish(.success(words))
                        } else if duration.isFinite, duration > 0, let last = segments.last {
                            progress(min(0.98, max(0, (last.timestamp + last.duration) / duration)))
                        }
                    }
                }
                state.setTask(task)
            }
        } onCancel: {
            state.cancel()
        }
    }

    private func extractAudio(from videoURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw SpeechAnalysisError.noAudioTrack }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw SpeechAnalysisError.transcriptionFailed("Não foi possível preparar o áudio do vídeo.")
        }

        let sessionBox = AssetExportSessionBox(session)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CortadorReels-\(UUID().uuidString).m4a")
        sessionBox.session.outputURL = outputURL
        sessionBox.session.outputFileType = .m4a
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    sessionBox.session.exportAsynchronously {
                        switch sessionBox.session.status {
                        case .completed:
                            continuation.resume()
                        case .failed, .cancelled:
                            continuation.resume(throwing: sessionBox.session.error
                                ?? SpeechAnalysisError.transcriptionFailed("A extração local do áudio falhou."))
                        default:
                            continuation.resume(throwing: SpeechAnalysisError.transcriptionFailed(
                                "A extração local do áudio terminou em um estado inesperado."))
                        }
                    }
                }
            } onCancel: {
                sessionBox.session.cancelExport()
            }
        } catch {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            throw error
        }
        return outputURL
    }

    private static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }
}

private final class AssetExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession

    init(_ session: AVAssetExportSession) {
        self.session = session
    }
}

private final class SpeechTaskState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[TranscriptWord], Error>?
    private var task: SFSpeechRecognitionTask?
    private var isFinished = false

    func install(_ continuation: CheckedContinuation<[TranscriptWord], Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func setTask(_ task: SFSpeechRecognitionTask) {
        lock.lock()
        let shouldCancel = isFinished
        if !shouldCancel { self.task = task }
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func finish(_ result: Result<[TranscriptWord], Error>) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let continuation = self.continuation
        self.continuation = nil
        task = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let task = self.task
        self.task = nil
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        task?.cancel()
        continuation?.resume(throwing: CancellationError())
    }
}

public enum HighlightSuggester {
    /// Seleciona janelas com fala contínua, boa confiança e limites próximos de pausas.
    public static func suggest(words: [TranscriptWord],
                               totalFrames: Int,
                               clipDurationSeconds: Int,
                               numberOfClips: Int? = nil,
                               profile: ExportProfile = .reels) throws -> [ClipSegment] {
        guard !words.isEmpty else { throw SpeechAnalysisError.noSpeechDetected }
        let allTemplates = try Segmenter(profile: profile)
            .segments(totalFrames: totalFrames, clipDurationSeconds: clipDurationSeconds)
        let normalSegments = numberOfClips.map { Array(allTemplates.prefix(max(0, $0))) } ?? allTemplates
        guard !normalSegments.isEmpty else { return [] }

        let framesPerSecond = profile.framesPerSecond
        let maxStart = max(0, totalFrames - (normalSegments.map(\.frameCount).max() ?? 0))
        let stepFrames = max(framesPerSecond * 5, 1)
        var candidateStarts = Set(stride(from: 0, through: maxStart, by: stepFrames))
        candidateStarts.insert(maxStart)

        let sortedWords = words.sorted { $0.startSeconds < $1.startSeconds }
        for (previous, next) in zip(sortedWords, sortedWords.dropFirst())
        where next.startSeconds - previous.endSeconds >= 0.55 {
            let frame = Int((next.startSeconds * Double(framesPerSecond)).rounded())
            if frame <= maxStart { candidateStarts.insert(max(0, frame)) }
        }

        var selected: [ClipSegment] = []
        for template in normalSegments {
            let lengthSeconds = Double(template.frameCount) / Double(framesPerSecond)
            let candidates = candidateStarts
                .filter { $0 + template.frameCount <= totalFrames }
                .filter { start in
                    !selected.contains { start < $0.frameEnd && start + template.frameCount > $0.frameStart }
                }
                .map { start in
                    (start: start, score: score(words: sortedWords,
                                                start: Double(start) / Double(framesPerSecond),
                                                end: Double(start + template.frameCount) / Double(framesPerSecond),
                                                length: lengthSeconds))
                }
                .sorted { $0.score > $1.score }

            guard let best = candidates.first else { continue }
            selected.append(ClipSegment(index: 0, frameStart: best.start, frameCount: template.frameCount))
        }

        return selected.sorted { $0.frameStart < $1.frameStart }.enumerated().map {
            ClipSegment(index: $0.offset, frameStart: $0.element.frameStart, frameCount: $0.element.frameCount)
        }
    }

    private static func score(words: [TranscriptWord], start: Double, end: Double, length: Double) -> Double {
        let inWindow = words.filter { $0.startSeconds < end && $0.endSeconds > start }
        guard !inWindow.isEmpty else { return 0 }

        let spokenSeconds = inWindow.reduce(0.0) {
            $0 + max(0, min($1.endSeconds, end) - max($1.startSeconds, start))
        }
        let coverage = min(1, spokenSeconds / length)
        let density = min(1, Double(inWindow.count) / (length * 2.5))
        let confidence = inWindow.reduce(0.0) { $0 + Double($1.confidence) } / Double(inWindow.count)
        let vocabulary = Double(Set(inWindow.map { $0.text.lowercased() }).count) / Double(inWindow.count)
        let phraseEnds = Double(inWindow.filter {
            $0.text.hasSuffix(".") || $0.text.hasSuffix("?") || $0.text.hasSuffix("!")
        }.count) / Double(inWindow.count)
        return coverage * 0.35 + density * 0.25 + confidence * 0.2 + vocabulary * 0.1 + phraseEnds * 0.1
    }
}

public enum CaptionCueBuilder {
    public static func build(words: [TranscriptWord],
                             framesPerSecond: Int = 30,
                             totalFrames: Int) -> [CaptionCue] {
        guard framesPerSecond > 0 else { return [] }
        let sortedWords = words
            .filter { $0.startSeconds.isFinite && $0.durationSeconds.isFinite && $0.durationSeconds > 0 }
            .sorted { $0.startSeconds < $1.startSeconds }
        guard !sortedWords.isEmpty else { return [] }

        var groups: [[TranscriptWord]] = []
        var current: [TranscriptWord] = []
        for word in sortedWords {
            let pause = current.last.map { word.startSeconds - $0.endSeconds } ?? 0
            let endsPhrase = current.last.map {
                $0.text.hasSuffix(".") || $0.text.hasSuffix("?") || $0.text.hasSuffix("!")
            } ?? false
            if !current.isEmpty && (current.count >= 7 || pause > 0.65 || endsPhrase) {
                groups.append(current)
                current = []
            }
            current.append(word)
        }
        if !current.isEmpty { groups.append(current) }

        return groups.compactMap { group in
            guard let first = group.first, let last = group.last else { return nil }
            let start = max(0, Int((first.startSeconds * Double(framesPerSecond)).rounded(.down)))
            let end = min(totalFrames,
                          Int(((last.endSeconds + 0.18) * Double(framesPerSecond)).rounded(.up)))
            guard end > start else { return nil }
            return CaptionCue(startFrame: start, endFrame: end,
                              text: group.map(\.text).joined(separator: " "))
        }
    }
}
