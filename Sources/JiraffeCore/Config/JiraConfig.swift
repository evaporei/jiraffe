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
    public let source: CredentialSource

    public init(
        baseURL: URL = JiraConfig.defaultBaseURL,
        email: String = JiraConfig.defaultEmail,
        boardId: Int = JiraConfig.defaultBoardId,
        apiToken: String,
        source: CredentialSource = .environment
    ) {
        self.baseURL = baseURL
        self.email = email
        self.boardId = boardId
        self.apiToken = apiToken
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
        URL(string: "\(baseURL.absoluteString)/jira/software/c/projects/DEMO/boards/\(boardId)/backlog")
    }
}
