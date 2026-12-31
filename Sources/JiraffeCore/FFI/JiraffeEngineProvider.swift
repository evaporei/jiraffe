import Foundation
@_exported import JiraffeFFI

/// Shared access point and lifecycle helper for the Rust `JiraffeEngine` singleton.
public enum JiraffeEngineProvider {
    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var _shared: JiraffeEngine?
    nonisolated(unsafe) private static var didRunLegacyDefaultsMigration = false

    /// Default system-backed Rust engine (`~/Library/Application Support/Jiraffe` + macOS Keychain).
    public static var shared: JiraffeEngine {
        sharedLock.withLock {
            if let existing = _shared {
                return existing
            }
            let engine: JiraffeEngine
            do {
                engine = try JiraffeEngine()
            } catch {
                fatalError("Failed to initialize Rust JiraffeEngine: \(error)")
            }
            _shared = engine
            return engine
        }
    }

    /// Creates an isolated Rust engine backed by a custom storage directory (for tests).
    public static func atDirectory(_ url: URL) -> JiraffeEngine {
        do {
            return try JiraffeEngine.withStorageDirectory(storageDir: url.path)
        } catch {
            fatalError("Failed to initialize JiraffeEngine at \(url.path): \(error)")
        }
    }

    /// Creates an in-memory/no-persistence Rust engine (for `--demo` and unit tests).
    public static func disabled() -> JiraffeEngine {
        do {
            return try JiraffeEngine.withDisabledPersistence()
        } catch {
            fatalError("Failed to initialize disabled JiraffeEngine: \(error)")
        }
    }

    /// Flushes any pending coalesced Rust persistence writes before app termination.
    public static func flushPendingWrites() {
        let engine: JiraffeEngine? = sharedLock.withLock { _shared }
        engine?.flushPersistenceSync()
    }

    /// One-time migration of legacy macOS `UserDefaults` Jira connection settings (`baseURL`, `email`, `boardId`)
    /// into Rust's `settings.json` when no `settings.json` exists yet. Keychain tokens already share the exact same
    /// service (`com.evaporei.jiraffe.jira`) and account names, so they work automatically without migration.
    public static func migrateLegacyUserDefaultsIfNeeded(using engine: JiraffeEngine = shared) async {
        let shouldCheck: Bool = sharedLock.withLock {
            if didRunLegacyDefaultsMigration { return false }
            didRunLegacyDefaultsMigration = true
            return true
        }
        guard shouldCheck else { return }
        guard !engine.hasSavedSettingsFileSync() else { return }

        let defaults = UserDefaults.standard
        let baseURL = defaults.string(forKey: "jiraffe.jira.baseURL")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = defaults.string(forKey: "jiraffe.jira.email")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let boardId = defaults.integer(forKey: "jiraffe.jira.boardId")

        let hasAnyLegacyValue = (baseURL?.isEmpty == false) || (email?.isEmpty == false) || boardId > 0
        guard hasAnyLegacyValue else { return }

        let migrated = StoredSettings(
            baseUrl: (baseURL?.isEmpty == false) ? baseURL! : JiraConfig.defaultBaseURL.absoluteString,
            email: (email?.isEmpty == false) ? email! : JiraConfig.defaultEmail,
            boardId: Int64(boardId > 0 ? boardId : Int(JiraConfig.defaultBoardId))
        )
        try? await engine.saveSettings(
            settings: migrated,
            apiTokenOverride: nil,
            tempoTokenOverride: nil
        )
    }
}
