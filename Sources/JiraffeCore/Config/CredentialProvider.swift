import Foundation
import Security

public protocol KeychainTokenStore: Sendable {
    func readToken() -> String?
    func saveToken(_ token: String) throws
    func deleteToken() throws
}

public struct SystemKeychainTokenStore: KeychainTokenStore {
    private let service: String
    private let account: String

    public init(service: String = "com.evaporei.jiraffe.jira", account: String = "atlassian_api_key") {
        self.service = service
        self.account = account
    }

    public func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (token?.isEmpty == false) ? token : nil
    }

    public func saveToken(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw JiraClientError.keychainError(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw JiraClientError.keychainError(updateStatus)
        }
    }

    public func deleteToken() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw JiraClientError.keychainError(status)
        }
    }
}

public struct StoredSettings: Sendable, Equatable {
    public var baseURLString: String
    public var email: String
    public var boardId: Int

    public init(
        baseURLString: String = JiraConfig.defaultBaseURL.absoluteString,
        email: String = JiraConfig.defaultEmail,
        boardId: Int = JiraConfig.defaultBoardId
    ) {
        self.baseURLString = baseURLString
        self.email = email
        self.boardId = boardId
    }
}

public struct CredentialProvider: Sendable {
    private static let baseURLDefaultsKey = "jiraffe.jira.baseURL"
    private static let emailDefaultsKey = "jiraffe.jira.email"
    private static let boardIdDefaultsKey = "jiraffe.jira.boardId"

    public let dotEnvSearchURLs: [URL]
    private let keychain: any KeychainTokenStore
    private let tempoKeychain: any KeychainTokenStore
    private let defaultsSuiteName: String?

    public init(
        defaultDotEnvURL: URL? = nil,
        keychain: any KeychainTokenStore = SystemKeychainTokenStore(),
        tempoKeychain: any KeychainTokenStore = SystemKeychainTokenStore(
            service: "com.evaporei.jiraffe.jira",
            account: "tempo_api_token"
        ),
        defaultsSuiteName: String? = nil
    ) {
        if let defaultDotEnvURL {
            self.dotEnvSearchURLs = [defaultDotEnvURL]
        } else {
            self.dotEnvSearchURLs = Self.defaultDotEnvSearchURLs()
        }
        self.keychain = keychain
        self.tempoKeychain = tempoKeychain
        self.defaultsSuiteName = defaultsSuiteName
    }

    public var activeDotEnvPathDisplay: String {
        if let existing = dotEnvSearchURLs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            return existing.path
        }
        return dotEnvSearchURLs.first?.path ?? ".env"
    }

    public static func defaultDotEnvSearchURLs() -> [URL] {
        var candidates: [URL] = []
        var seen = Set<String>()

        func appendUnique(_ url: URL) {
            let standardized = url.standardizedFileURL
            if seen.insert(standardized.path).inserted {
                candidates.append(standardized)
            }
        }

        // 1. Current working directory (e.g., `swift run Jiraffe` from repo root)
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        appendUnique(cwd.appendingPathComponent(".env"))

        // 2. When running from a local dev build (`build/Jiraffe.app` or `.build/...`),
        // walk up to the repo root to find `.env` without picking up unrelated `.env` files elsewhere.
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        if bundleURL.path.contains("/build/") || bundleURL.path.contains("/.build/") {
            var dir = bundleURL
            if !dir.hasDirectoryPath {
                dir = dir.deletingLastPathComponent()
            }
            for _ in 0..<5 {
                let parent = dir.deletingLastPathComponent()
                appendUnique(dir.appendingPathComponent(".env"))
                if parent.path == dir.path { break }
                dir = parent
                if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                    appendUnique(dir.appendingPathComponent(".env"))
                    break
                }
            }
        }

        // 3. Per-user config fallback if Jiraffe.app is moved to /Applications
        let configDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/jiraffe", isDirectory: true)
        appendUnique(configDir.appendingPathComponent(".env"))

        return candidates
    }

    private func userDefaults() -> UserDefaults {
        if let defaultsSuiteName, let suite = UserDefaults(suiteName: defaultsSuiteName) {
            return suite
        }
        return .standard
    }

    public func loadSettings() -> StoredSettings {
        let defaults = userDefaults()
        let baseURL = defaults.string(forKey: Self.baseURLDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = defaults.string(forKey: Self.emailDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedBoard = defaults.integer(forKey: Self.boardIdDefaultsKey)
        return StoredSettings(
            baseURLString: (baseURL?.isEmpty == false) ? baseURL! : JiraConfig.defaultBaseURL.absoluteString,
            email: (email?.isEmpty == false) ? email! : JiraConfig.defaultEmail,
            boardId: storedBoard > 0 ? storedBoard : JiraConfig.defaultBoardId
        )
    }

    public func saveSettings(
        _ settings: StoredSettings,
        apiTokenOverride: String?,
        tempoTokenOverride: String? = nil
    ) throws {
        let defaults = userDefaults()
        defaults.set(settings.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.baseURLDefaultsKey)
        defaults.set(settings.email.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.emailDefaultsKey)
        defaults.set(settings.boardId, forKey: Self.boardIdDefaultsKey)

        if let apiTokenOverride {
            let trimmed = apiTokenOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                try keychain.deleteToken()
            } else {
                try keychain.saveToken(trimmed)
            }
        }

        if let tempoTokenOverride {
            let trimmed = tempoTokenOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                try tempoKeychain.deleteToken()
            } else {
                try tempoKeychain.saveToken(trimmed)
            }
        }
    }

    public func clearOverrides() throws {
        let defaults = userDefaults()
        defaults.removeObject(forKey: Self.baseURLDefaultsKey)
        defaults.removeObject(forKey: Self.emailDefaultsKey)
        defaults.removeObject(forKey: Self.boardIdDefaultsKey)
        try keychain.deleteToken()
        try tempoKeychain.deleteToken()
    }

    public func hasKeychainToken() -> Bool {
        keychain.readToken() != nil
    }

    public func hasTempoKeychainToken() -> Bool {
        tempoKeychain.readToken() != nil
    }

    /// Resolves Jira & Tempo credentials off the caller's actor (avoiding Keychain IPC & `.env` reads on `@MainActor`).
    public func resolveAsync() async throws -> JiraConfig {
        let provider = self
        return try await Task.detached(priority: .userInitiated) {
            try provider.resolve()
        }.value
    }

    /// Loads stored settings, Keychain presence flags, and active `.env` display path off `@MainActor`.
    public func loadSettingsSnapshotAsync() async -> (
        settings: StoredSettings,
        hasKeychainToken: Bool,
        hasTempoKeychainToken: Bool,
        dotEnvPathDisplay: String
    ) {
        let provider = self
        return await Task.detached(priority: .userInitiated) {
            (
                provider.loadSettings(),
                provider.hasKeychainToken(),
                provider.hasTempoKeychainToken(),
                provider.activeDotEnvPathDisplay
            )
        }.value
    }

    public func saveSettingsAsync(
        _ settings: StoredSettings,
        apiTokenOverride: String?,
        tempoTokenOverride: String? = nil
    ) async throws {
        let provider = self
        try await Task.detached(priority: .userInitiated) {
            try provider.saveSettings(
                settings,
                apiTokenOverride: apiTokenOverride,
                tempoTokenOverride: tempoTokenOverride
            )
        }.value
    }

    public func clearOverridesAsync() async throws {
        let provider = self
        try await Task.detached(priority: .userInitiated) {
            try provider.clearOverrides()
        }.value
    }

    public func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> JiraConfig {
        let settings = loadSettings()

        let baseURLString = nonEmpty(environment["JIRA_BASE_URL"]) ?? settings.baseURLString
        guard let baseURL = URL(string: baseURLString), JiraConfig.isSecureBaseURL(baseURL) else {
            throw JiraClientError.invalidConfiguration(
                "Invalid Jira base URL (must use https://): \(baseURLString)"
            )
        }

        let email = nonEmpty(environment["JIRA_EMAIL"]) ?? settings.email
        let boardId = environment["JIRA_BOARD_ID"].flatMap(Int.init) ?? settings.boardId
        let resolvedTempoToken = resolveTempoToken(environment: environment)

        // 1. Environment variable
        if let envToken = nonEmpty(environment["ATTLASIAN_API_KEY"]) ?? nonEmpty(environment["JIRA_API_TOKEN"]) {
            return JiraConfig(
                baseURL: baseURL,
                email: email,
                boardId: boardId,
                apiToken: envToken,
                tempoApiToken: resolvedTempoToken,
                source: .environment
            )
        }

        // 2. macOS Keychain override
        if let keychainToken = keychain.readToken() {
            return JiraConfig(
                baseURL: baseURL,
                email: email,
                boardId: boardId,
                apiToken: keychainToken,
                tempoApiToken: resolvedTempoToken,
                source: .keychain
            )
        }

        // 3. Fallback to local .env
        for dotEnvURL in dotEnvSearchURLs {
            guard let content = try? String(contentsOf: dotEnvURL, encoding: .utf8) else { continue }
            let parsed = Self.parseDotEnv(content)
            if let token = nonEmpty(parsed["ATTLASIAN_API_KEY"]) ?? nonEmpty(parsed["JIRA_API_TOKEN"]) {
                let resolvedEmail = nonEmpty(parsed["JIRA_EMAIL"]) ?? email
                let resolvedBaseURL: URL
                if let envURLStr = nonEmpty(parsed["JIRA_BASE_URL"]) {
                    guard let parsedURL = URL(string: envURLStr), JiraConfig.isSecureBaseURL(parsedURL) else {
                        throw JiraClientError.invalidConfiguration(
                            "Invalid JIRA_BASE_URL in .env (must use https://): \(envURLStr)"
                        )
                    }
                    resolvedBaseURL = parsedURL
                } else {
                    resolvedBaseURL = baseURL
                }
                let resolvedBoardId = parsed["JIRA_BOARD_ID"].flatMap(Int.init) ?? boardId
                let dotEnvTempo = resolvedTempoToken ?? nonEmpty(parsed["TEMPO_API_TOKEN"])
                return JiraConfig(
                    baseURL: resolvedBaseURL,
                    email: resolvedEmail,
                    boardId: resolvedBoardId,
                    apiToken: token,
                    tempoApiToken: dotEnvTempo,
                    source: .localDotEnv
                )
            }
        }

        throw JiraClientError.missingCredentials(
            "No Atlassian API key found in environment, Keychain, or local .env (\(activeDotEnvPathDisplay))."
        )
    }

    private func resolveTempoToken(environment: [String: String]) -> String? {
        if let envTempo = nonEmpty(environment["TEMPO_API_TOKEN"]) {
            return envTempo
        }
        if let keychainTempo = tempoKeychain.readToken() {
            return keychainTempo
        }
        for dotEnvURL in dotEnvSearchURLs {
            guard let content = try? String(contentsOf: dotEnvURL, encoding: .utf8) else { continue }
            let parsed = Self.parseDotEnv(content)
            if let token = nonEmpty(parsed["TEMPO_API_TOKEN"]) {
                return token
            }
        }
        return nil
    }

    public static func parseDotEnv(_ content: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }

            let cleanedLine = line.hasPrefix("export ") ? String(line.dropFirst(7)) : line
            guard let eqIndex = cleanedLine.firstIndex(of: "=") else { continue }
            let key = cleanedLine[..<eqIndex].trimmingCharacters(in: .whitespaces)
            var value = cleanedLine[cleanedLine.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)

            if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2)
                || (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2)
            {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty {
                values[key] = value
            }
        }
        return values
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
