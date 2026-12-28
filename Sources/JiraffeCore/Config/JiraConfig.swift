import Foundation

public enum CredentialSource: String, Sendable, Equatable {
    case environment = "Environment Variables"
    case keychain = "Keychain / Settings"
    case localDotEnv = "Local .env"
    case missing = "Not Configured"
}

public struct JiraConfig: Sendable, Equatable {
    public static let defaultBaseURL = URL(string: "https://your-domain.atlassian.net")!
    public static let defaultEmail = "you@example.com"
    public static let defaultBoardId = 42

    public let baseURL: URL
    public let email: String
    public let boardId: Int
    public let apiToken: String
    public let tempoApiToken: String?
    public let source: CredentialSource

    public init(
        baseURL: URL = JiraConfig.defaultBaseURL,
        email: String = JiraConfig.defaultEmail,
        boardId: Int = JiraConfig.defaultBoardId,
        apiToken: String,
        tempoApiToken: String? = nil,
        source: CredentialSource = .environment
    ) {
        self.baseURL = baseURL
        self.email = email
        self.boardId = boardId
        self.apiToken = apiToken
        self.tempoApiToken = tempoApiToken
        self.source = source
    }

    public var basicAuthHeader: String {
        let raw = "\(email):\(apiToken)"
        let encoded = Data(raw.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    public func browseURL(forIssueKey key: String) -> URL? {
        baseURL.appendingPathComponent("browse").appendingPathComponent(key)
    }

    public var backlogWebURL: URL? {
        backlogWebURL(projectKey: nil)
    }

    public func backlogWebURL(projectKey: String?) -> URL? {
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let projectKey, !projectKey.isEmpty {
            return URL(string: "\(base)/jira/software/c/projects/\(projectKey)/boards/\(boardId)/backlog")
        }
        return URL(string: "\(base)/jira/software/boards/\(boardId)/backlog")
    }

    public var tempoWebURL: URL? {
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/plugins/servlet/ac/io.tempo.jira/tempo-app#!/my-work/week")
    }

    /// Requires `https://` with a non-empty host so Basic Auth credentials are never sent in cleartext.
    public static func isSecureBaseURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return false
        }
        return true
    }

    /// Restricts externally opened URLs to safe web schemes (`https`, `http`, and optionally `mailto`).
    public static func isAllowedExternalURL(_ url: URL, allowMailto: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "https", "http":
            return !(url.host?.isEmpty ?? true)
        case "mailto":
            return allowMailto
        default:
            return false
        }
    }
}
