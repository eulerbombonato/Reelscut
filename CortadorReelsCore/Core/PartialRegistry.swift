import Foundation

/// Registro de um parcial em andamento, guardado em UserDefaults ANTES de o
/// arquivo ser criado (6.4): caminho do parcial + bookmark da pasta.
public struct PartialRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let partialPath: String
    public let folderBookmark: Data
    /// Caminho do volume no momento do registro (para detectar volume não montado).
    public let volumePath: String?
    /// Aberturas do app pelas quais o registro já passou.
    public var launchCount: Int

    public init(id: UUID = UUID(), partialPath: String, folderBookmark: Data,
                volumePath: String?, launchCount: Int = 0) {
        self.id = id
        self.partialPath = partialPath
        self.folderBookmark = folderBookmark
        self.volumePath = volumePath
        self.launchCount = launchCount
    }
}

/// Resultado do tratamento na abertura (contagens, sem caminhos: nada de log de caminho).
public struct LaunchCleanupReport: Sendable, Equatable {
    public var apagados = 0
    public var mantidos = 0
    public var descartados = 0
    public var falhasAoApagar = 0
}

/// Parciais órfãos (6.4). Usado exclusivamente pela ExportQueue e pelo bootstrap do app.
public final class PartialRegistry: @unchecked Sendable {
    // @unchecked: todo estado persistente passa por Preferences (com lock).
    private let preferences: Preferences
    private let bookmarks: BookmarkCoding
    private let volumes: VolumeInspecting
    private let fileManager: FileManager
    private let profile: ExportProfile
    /// Um registro que sobreviva a este número de aberturas é descartado.
    public let maxLaunches: Int

    public init(preferences: Preferences,
                bookmarks: BookmarkCoding = SecurityScopedBookmarkCoding(),
                volumes: VolumeInspecting = SystemVolumeInspector(),
                fileManager: FileManager = .default,
                profile: ExportProfile = .reels,
                maxLaunches: Int = 10) {
        self.preferences = preferences
        self.bookmarks = bookmarks
        self.volumes = volumes
        self.fileManager = fileManager
        self.profile = profile
        self.maxLaunches = maxLaunches
    }

    public var records: [PartialRecord] { preferences.partialRecords }

    /// Registra ANTES de o arquivo existir.
    @discardableResult
    public func register(partialURL: URL, folderBookmark: Data) throws -> UUID {
        let folder = partialURL.deletingLastPathComponent()
        // O volume é SEMPRE gravado: se o sistema não o determinar, usa o
        // volume deduzido do caminho (/Volumes/<nome> ou "/"), para que o caso
        // "volume não montado" seja decidido na abertura.
        let volumePath = volumes.volumeURL(containing: folder)?.path
            ?? Self.fallbackVolumePath(forPath: folder.path)
        let record = PartialRecord(partialPath: partialURL.path,
                                   folderBookmark: folderBookmark,
                                   volumePath: volumePath)
        try preferences.updatePartialRecords { $0.append(record) }
        return record.id
    }

    /// Volume deduzido do caminho: `/Volumes/<nome>` para discos montados em
    /// /Volumes; caso contrário o volume raiz "/".
    static func fallbackVolumePath(forPath path: String) -> String {
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        // pathComponents de "/Volumes/X/a" = ["/", "Volumes", "X", "a"]
        if components.count >= 3, components[0] == "/", components[1] == "Volumes" {
            return "/Volumes/" + components[2]
        }
        return "/"
    }

    /// Remove o registro depois da finalização ou da exclusão.
    public func unregister(_ id: UUID) throws {
        try preferences.updatePartialRecords { $0.removeAll { $0.id == id } }
    }

    /// Tratamento na abertura do app:
    /// - pasta acessível → apaga o parcial e remove o registro;
    /// - volume não montado → mantém (até `maxLaunches` aberturas);
    /// - volume montado e pasta inexistente → descarta;
    /// - registro que sobreviva a `maxLaunches` aberturas → descarta.
    @discardableResult
    public func processOnLaunch() throws -> LaunchCleanupReport {
        try preferences.updatePartialRecords { records in
            var report = LaunchCleanupReport()
            var remaining: [PartialRecord] = []

            for var record in records {
                record.launchCount += 1
                // Registros antigos sem volume: deduz do caminho do parcial
                // (nunca assume "montado" por ausência de informação).
                let volumePath = record.volumePath
                    ?? Self.fallbackVolumePath(forPath: URL(fileURLWithPath: record.partialPath)
                                                .deletingLastPathComponent().path)
                let mounted = volumes.isVolumeMounted(URL(fileURLWithPath: volumePath, isDirectory: true))

                if !mounted {
                    if record.launchCount >= maxLaunches {
                        report.descartados += 1
                    } else {
                        report.mantidos += 1
                        remaining.append(record)
                    }
                    continue
                }

                switch deletePartial(of: record) {
                case .apagado:
                    report.apagados += 1
                case .pastaInexistente:
                    report.descartados += 1
                case .falhou:
                    report.falhasAoApagar += 1
                    if record.launchCount < maxLaunches {
                        remaining.append(record)
                    } else {
                        report.descartados += 1
                    }
                }
            }
            records = remaining
            return report
        }
    }

    private enum DeleteOutcome { case apagado, pastaInexistente, falhou }

    private func deletePartial(of record: PartialRecord) -> DeleteOutcome {
        let resolvedFolder: URL
        do {
            resolvedFolder = try bookmarks.resolveBookmark(record.folderBookmark).url
        } catch {
            // Volume montado e bookmark que não resolve = pasta não existe mais.
            return .pastaInexistente
        }
        let accessing = bookmarks.startAccessing(resolvedFolder)
        defer { if accessing { bookmarks.stopAccessing(resolvedFolder) } }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedFolder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return .pastaInexistente
        }
        let partialName = URL(fileURLWithPath: record.partialPath).lastPathComponent
        let partial = resolvedFolder.appendingPathComponent(partialName)
        guard fileManager.fileExists(atPath: partial.path) else { return .apagado }
        do {
            try fileManager.removeItem(at: partial)
            return .apagado
        } catch {
            return .falhou
        }
    }

    /// Varredura no início de cada exportação: apaga `.*.partial.mp4` da pasta
    /// que não estejam em andamento (`excluding` = nomes em andamento).
    /// Retorna quantos foram apagados.
    @discardableResult
    public func sweep(folder: URL, excluding inProgress: Set<String>) throws -> Int {
        let items = try fileManager.contentsOfDirectory(at: folder,
                                                        includingPropertiesForKeys: nil,
                                                        options: []) // inclui ocultos
        var removedNames: Set<String> = []
        for item in items {
            let name = item.lastPathComponent
            guard OutputNaming.isPartialFileName(name, profile: profile), !inProgress.contains(name) else { continue }
            try fileManager.removeItem(at: item)
            removedNames.insert(name)
        }
        if !removedNames.isEmpty {
            let folderPath = folder.standardizedFileURL.path
            try preferences.updatePartialRecords { records in
                records.removeAll { record in
                    let url = URL(fileURLWithPath: record.partialPath)
                    return removedNames.contains(url.lastPathComponent)
                        && url.deletingLastPathComponent().standardizedFileURL.path == folderPath
                }
            }
        }
        return removedNames.count
    }
}
