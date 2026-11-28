import Foundation
import AVFoundation
import CoreMedia

/// Fixtures de rejeição e de fronteira (critérios 15 e 16).
enum RejectionFixtures {

    /// Arquivo de texto renomeado para .mp4 → semFaixaDeVideo.
    static func textRenamedAsMP4(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("texto.mp4")
        try Data("Isto é um arquivo de texto, não um vídeo.\n".utf8).write(to: url)
        return url
    }

    /// Bytes arbitrários com extensão .avi → conteinerNaoSuportado.
    static func avi(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("video.avi")
        var bytes = [UInt8]("RIFF".utf8) + [0, 0, 0, 0] + [UInt8]("AVI LIST".utf8)
        bytes += [UInt8](repeating: 0x41, count: 1024)
        try Data(bytes).write(to: url)
        return url
    }

    /// AAC só áudio (.m4a) → conteinerNaoSuportado.
    static func m4a(in dir: URL) async throws -> URL {
        try await FixtureGenerator.m4aAudioOnly(in: dir, name: "audio")
    }

    /// ProRes 422 em .mov → codecNaoSuportado.
    static func proRes(in dir: URL) async throws -> URL {
        var spec = VideoFixtureSpec()
        spec.codec = .proRes422
        spec.frameCount = 120
        spec.content = .flatGray
        return try await FixtureGenerator.makeVideo(spec, in: dir, name: "prores")
    }

    /// H.264 com a altura indicada (718 → alturaInsuficiente; 720 → aceito).
    static func h264(width: Int, height: Int, frames: Int, in dir: URL, name: String) async throws -> URL {
        var spec = VideoFixtureSpec()
        spec.width = width
        spec.height = height
        spec.frameCount = frames
        spec.content = .flatGray
        return try await FixtureGenerator.makeVideo(spec, in: dir, name: name)
    }
}
