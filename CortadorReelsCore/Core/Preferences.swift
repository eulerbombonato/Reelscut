import Foundation

/// Preferências em UserDefaults (6.6). Único ponto de acesso a UserDefaults.
/// Nos testes, injete `UserDefaults(suiteName:)` e limpe com `removePersistentDomain`.
public final class Preferences: @unchecked Sendable {
    // @unchecked: UserDefaults é thread-safe; o read-modify-write dos
    // registros de parciais é serializado pelo `lock`.

    private enum Key {
        static let destinationBookmark = "cortadorReels.destinationBookmark"
        static let partialRecords = "cortadorReels.partialRecords"
        static let defaultClipDuration = "cortadorReels.defaultClipDuration"
        static let defaultReelCount = "cortadorReels.defaultReelCount"
        static let defaultReframeMode = "cortadorReels.defaultReframeMode"
        static let webcamCutout = "cortadorReels.webcamCutout"
        static let captionSettings = "cortadorReels.captionSettings"
    }

    private let defaults: UserDefaults
    private let profile: ExportProfile
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, profile: ExportProfile = .reels) {
        self.defaults = defaults
        self.profile = profile
    }

    /// Dados do security-scoped bookmark da pasta de destino (nunca o caminho).
    public var destinationBookmark: Data? {
        get { defaults.data(forKey: Key.destinationBookmark) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.destinationBookmark)
            } else {
                defaults.removeObject(forKey: Key.destinationBookmark)
            }
        }
    }

    /// Duração padrão do clipe (s), limitada a 3...180; padrão 60.
    public var defaultClipDuration: Int {
        get {
            guard defaults.object(forKey: Key.defaultClipDuration) != nil else {
                return profile.defaultClipDuration
            }
            return profile.clampClipDuration(defaults.integer(forKey: Key.defaultClipDuration))
        }
        set { defaults.set(profile.clampClipDuration(newValue), forKey: Key.defaultClipDuration) }
    }

    public var defaultReelCount: Int {
        get {
            guard defaults.object(forKey: Key.defaultReelCount) != nil else { return 1 }
            return max(1, defaults.integer(forKey: Key.defaultReelCount))
        }
        set { defaults.set(max(1, newValue), forKey: Key.defaultReelCount) }
    }

    /// Modo de reenquadramento padrão; o modo esquerdo antigo migra para a webcam centralizada.
    public var defaultReframeMode: ReframeMode {
        get {
            guard let raw = defaults.string(forKey: Key.defaultReframeMode),
                  let mode = ReframeMode(rawValue: raw) else { return .webcamCentralizada }
            return mode == .corteEsquerda ? .webcamCentralizada : mode
        }
        set { defaults.set(newValue.rawValue, forKey: Key.defaultReframeMode) }
    }

    public var defaultWebcamCutout: WebcamCutout {
        get {
            guard let data = defaults.data(forKey: Key.webcamCutout),
                  let cutout = try? JSONDecoder().decode(WebcamCutout.self, from: data) else {
                return .default
            }
            return cutout
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.webcamCutout)
            }
        }
    }

    public var defaultCaptionSettings: CaptionSettings {
        get {
            guard let data = defaults.data(forKey: Key.captionSettings),
                  let settings = try? JSONDecoder().decode(CaptionSettings.self, from: data) else {
                return .default
            }
            return settings
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.captionSettings)
            }
        }
    }

    // MARK: Registros de parciais

    public var partialRecords: [PartialRecord] {
        lock.lock(); defer { lock.unlock() }
        return loadRecords()
    }

    /// Read-modify-write atômico dos registros.
    @discardableResult
    public func updatePartialRecords<T>(_ body: (inout [PartialRecord]) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        var records = loadRecords()
        let result = try body(&records)
        try storeRecords(records)
        return result
    }

    private func loadRecords() -> [PartialRecord] {
        guard let data = defaults.data(forKey: Key.partialRecords) else { return [] }
        do {
            return try JSONDecoder().decode([PartialRecord].self, from: data)
        } catch {
            // Dados corrompidos: não há o que recuperar; os parciais serão
            // removidos pela varredura da próxima exportação (6.4).
            return []
        }
    }

    private func storeRecords(_ records: [PartialRecord]) throws {
        if records.isEmpty {
            defaults.removeObject(forKey: Key.partialRecords)
        } else {
            defaults.set(try JSONEncoder().encode(records), forKey: Key.partialRecords)
        }
    }
}
