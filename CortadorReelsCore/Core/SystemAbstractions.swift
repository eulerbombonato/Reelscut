import Foundation
import Darwin

// Único arquivo do projeto com `import Darwin`.
// Protocolos injetáveis (testes) + implementações reais.

// MARK: - Renomeação exclusiva

/// Renomeia sem sobrescrever. Erros são `POSIXError` com o errno original
/// (EEXIST, ENOTSUP, ...), para que a ExportQueue decida o que fazer.
public protocol FileRenaming: Sendable {
    func renameExclusive(from source: URL, to destination: URL) throws
}

/// `renamex_np(origem, destino, RENAME_EXCL)`: falha de forma atômica com
/// EEXIST se o destino existir; volumes sem suporte (exFAT, FAT, rede)
/// retornam ENOTSUP.
///
/// Ponto de incerteza (sem compilador): `RENAME_EXCL` é uma macro C importada
/// como Int32; por isso a conversão explícita `UInt32(RENAME_EXCL)`.
public struct DarwinExclusiveRenamer: FileRenaming {
    public init() {}

    public func renameExclusive(from source: URL, to destination: URL) throws {
        var savedErrno: Int32 = 0
        let result: Int32 = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else {
                    savedErrno = EINVAL
                    return -1
                }
                let r = renamex_np(src, dst, UInt32(RENAME_EXCL))
                if r != 0 { savedErrno = errno }
                return r
            }
        }
        if result != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: savedErrno) ?? .EIO)
        }
    }
}

// MARK: - Volumes

public protocol VolumeInspecting: Sendable {
    /// `volumeAvailableCapacityForImportantUsage` do volume que contém `url`.
    func availableCapacityForImportantUsage(at url: URL) throws -> Int64
    /// URL do volume que contém `url` (nil se não for possível determinar).
    func volumeURL(containing url: URL) -> URL?
    /// `true` se o volume está montado.
    func isVolumeMounted(_ volumeURL: URL) -> Bool
}

public enum VolumeError: Error, LocalizedError, Equatable {
    case capacidadeIndisponivel

    public var errorDescription: String? {
        "Não foi possível consultar o espaço livre do disco de destino."
    }
}

public struct SystemVolumeInspector: VolumeInspecting {
    public init() {}

    public func availableCapacityForImportantUsage(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values.volumeAvailableCapacityForImportantUsage else {
            throw VolumeError.capacidadeIndisponivel
        }
        return capacity
    }

    public func volumeURL(containing url: URL) -> URL? {
        // Ausência de valor = "não determinado"; o PartialRegistry grava então
        // o volume deduzido do caminho (/Volumes/<nome> ou "/").
        guard let values = try? url.resourceValues(forKeys: [.volumeURLKey]) else { return nil }
        return values.volume
    }

    public func isVolumeMounted(_ volumeURL: URL) -> Bool {
        let target = volumeURL.standardizedFileURL.path
        if target == "/" { return true }
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                            options: []) ?? []
        return mounted.contains { $0.standardizedFileURL.path == target }
    }
}

// MARK: - Atividade do sistema (6.7)

/// Impede App Nap e o repouso por inatividade durante a fila.
/// Toda chamada de `begin` tem exatamente uma chamada de `end` correspondente.
public protocol ActivityControlling: Sendable {
    func begin(reason: String) -> ActivityToken
    func end(_ token: ActivityToken)
}

/// Embrulho opaco do objeto devolvido por `beginActivity`.
public final class ActivityToken: @unchecked Sendable {
    // @unchecked: o objeto só é passado de volta para endActivity, uma vez.
    let handle: NSObjectProtocol?

    public init(handle: NSObjectProtocol?) {
        self.handle = handle
    }
}

/// `ProcessInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled])`.
public struct SystemActivity: ActivityControlling {
    public static let options: ProcessInfo.ActivityOptions = [.userInitiated, .idleSystemSleepDisabled]

    public init() {}

    public func begin(reason: String) -> ActivityToken {
        ActivityToken(handle: ProcessInfo.processInfo.beginActivity(options: Self.options, reason: reason))
    }

    public func end(_ token: ActivityToken) {
        guard let handle = token.handle else { return }
        ProcessInfo.processInfo.endActivity(handle)
    }
}

// MARK: - Estado térmico (6.7)

public protocol ThermalStateProviding: Sendable {
    var thermalState: ProcessInfo.ThermalState { get }
}

public struct SystemThermalState: ThermalStateProviding {
    public init() {}
    public var thermalState: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }
}

// MARK: - Acessibilidade da origem e do destino (6.7)

/// Verifica se um arquivo ou pasta continua acessível (ex.: disco externo
/// ainda montado). Não lê conteúdo e não registra caminhos.
public protocol ResourceAvailability: Sendable {
    func isAvailable(_ url: URL) -> Bool
}

public struct SystemResourceAvailability: ResourceAvailability {
    public init() {}

    public func isAvailable(_ url: URL) -> Bool {
        // checkResourceIsReachable lança se o item não existe ou o volume
        // sumiu; ausência = indisponível (não é supressão de erro de transação).
        (try? url.checkResourceIsReachable()) ?? false
    }
}
