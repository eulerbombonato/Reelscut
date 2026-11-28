import Foundation

// MARK: - Bookmarks (injetável)

public struct ResolvedBookmark: Sendable, Equatable {
    public let url: URL
    public let isStale: Bool

    public init(url: URL, isStale: Bool) {
        self.url = url
        self.isStale = isStale
    }
}

/// Criação/resolução de bookmarks e acesso ao recurso. A implementação real
/// usa security scope; nos testes (`swift test` roda sem sandbox) usa-se um
/// dublê com bookmarks comuns.
public protocol BookmarkCoding: Sendable {
    func makeBookmark(for url: URL) throws -> Data
    func resolveBookmark(_ data: Data) throws -> ResolvedBookmark
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

public struct SecurityScopedBookmarkCoding: BookmarkCoding {
    public init() {}

    public func makeBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope],
                             includingResourceValuesForKeys: nil,
                             relativeTo: nil)
    }

    public func resolveBookmark(_ data: Data) throws -> ResolvedBookmark {
        var stale = false
        let url = try URL(resolvingBookmarkData: data,
                          options: [.withSecurityScope, .withoutUI],
                          relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        return ResolvedBookmark(url: url, isStale: stale)
    }

    public func startAccessing(_ url: URL) -> Bool {
        url.startAccessingSecurityScopedResource()
    }

    public func stopAccessing(_ url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

// MARK: - Seleção de pasta (implementada no App com NSOpenPanel)

@MainActor
public protocol FolderPicking: AnyObject {
    /// Abre o painel de seleção de PASTA já apontando para `startingAt`.
    /// Retorna nil se o usuário cancelar.
    func pickFolder(startingAt: URL?) async -> URL?
}

// MARK: - Estado e erros

public enum DestinationState: Sendable, Equatable {
    case autorizada(URL)
    /// Sem bookmark, bookmark obsoleto (isStale), inválido ou pasta inexistente:
    /// o app pede a pasta de novo.
    case precisaEscolherPasta
}

public enum DestinationError: Error, LocalizedError, Equatable {
    case pastaNaoAutorizada
    case acessoNegado
    case naoEPasta

    public var errorDescription: String? {
        switch self {
        case .pastaNaoAutorizada: return "Escolha a pasta de destino dos clipes."
        case .acessoNegado: return "Sem permissão para gravar na pasta de destino. Escolha a pasta de novo."
        case .naoEPasta: return "O destino escolhido não é uma pasta."
        }
    }
}

// MARK: - Acesso ao destino

/// Security-scoped bookmark da pasta de destino (6.5).
/// A pasta NÃO acompanha o vídeo: continua a última escolhida até ser alterada.
public final class DestinationAccess: @unchecked Sendable {
    // @unchecked: estado mutável só em Preferences (thread-safe).
    private let preferences: Preferences
    private let bookmarks: BookmarkCoding
    private let fileManager: FileManager

    public init(preferences: Preferences,
                bookmarks: BookmarkCoding = SecurityScopedBookmarkCoding(),
                fileManager: FileManager = .default) {
        self.preferences = preferences
        self.bookmarks = bookmarks
        self.fileManager = fileManager
    }

    /// Resolve o bookmark guardado. Obsoleto, inválido ou pasta inexistente →
    /// `.precisaEscolherPasta` (e o bookmark é removido).
    public func currentDestination() -> DestinationState {
        guard let data = preferences.destinationBookmark else { return .precisaEscolherPasta }
        let resolved: ResolvedBookmark
        do {
            resolved = try bookmarks.resolveBookmark(data)
        } catch {
            preferences.destinationBookmark = nil
            return .precisaEscolherPasta
        }
        guard !resolved.isStale else {
            preferences.destinationBookmark = nil
            return .precisaEscolherPasta
        }
        // No sandbox, até verificar a existência exige o acesso do bookmark.
        let accessing = bookmarks.startAccessing(resolved.url)
        defer { if accessing { bookmarks.stopAccessing(resolved.url) } }
        guard folderExists(resolved.url) else {
            if accessing {
                preferences.destinationBookmark = nil
            }
            return .precisaEscolherPasta
        }
        return .autorizada(resolved.url)
    }

    /// Dados do bookmark atual (registrados junto de cada parcial).
    public var currentBookmarkData: Data? { preferences.destinationBookmark }

    /// Guarda a pasta escolhida no painel como security-scoped bookmark.
    @discardableResult
    public func setDestination(_ url: URL) throws -> Data {
        let accessing = bookmarks.startAccessing(url)
        defer { if accessing { bookmarks.stopAccessing(url) } }
        guard folderExists(url) else {
            throw accessing ? DestinationError.naoEPasta : DestinationError.acessoNegado
        }
        let data = try bookmarks.makeBookmark(for: url)
        preferences.destinationBookmark = data
        return data
    }

    /// Envolve o trabalho em start/stopAccessingSecurityScopedResource.
    public func withAccess<T>(to folder: URL, _ body: () async throws -> T) async throws -> T {
        guard bookmarks.startAccessing(folder) else { throw DestinationError.acessoNegado }
        defer { bookmarks.stopAccessing(folder) }
        return try await body()
    }

    /// 6.7: mantém abertos, durante TODA a fila, o acesso security-scoped à
    /// pasta de destino (obrigatório) e ao arquivo de origem (se for um URL
    /// com escopo; um URL sem escopo retorna false e segue normalmente, pois o
    /// sandbox já o liberou ao ser escolhido). Fecha os dois ao fim, inclusive
    /// em erro ou cancelamento.
    public func withExportAccess<T>(folder: URL, source: URL?,
                                    _ body: () async throws -> T) async throws -> T {
        guard bookmarks.startAccessing(folder) else { throw DestinationError.acessoNegado }
        defer { bookmarks.stopAccessing(folder) }
        let sourceScoped = source.map { bookmarks.startAccessing($0) } ?? false
        defer {
            if sourceScoped, let source { bookmarks.stopAccessing(source) }
        }
        return try await body()
    }

    private func folderExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
