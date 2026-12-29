import Foundation

public struct RecentTicket: Sendable, Equatable, Identifiable, Codable {
    public var id: String { key }
    public let key: String
    public let summary: String?
    public let issueTypeName: String
    public let lastOpenedAt: Date

    public init(
        key: String,
        summary: String? = nil,
        issueTypeName: String = "Task",
        lastOpenedAt: Date = Date()
    ) {
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.lastOpenedAt = lastOpenedAt
    }
}

public struct JiraLinkTarget: Sendable, Equatable {
    public let ticketKey: String
    public let commentID: String?

    public init(ticketKey: String, commentID: String? = nil) {
        self.ticketKey = ticketKey
        self.commentID = commentID
    }
}

public enum TicketKeyParser {
    private static let keyRegex = try! NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9_]*-[0-9]+$"#)
    private static let commentFragmentRegex = try! NSRegularExpression(
        pattern: #"^comment[-_]([A-Za-z0-9]+)$"#,
        options: .caseInsensitive
    )

    /// Extracts an explicit Jira issue key (e.g. `DEMO-10567`, `ENG-29009`, `DEVOPS-45`)
    /// from either a raw key string or a pasted Jira web URL.
    /// Does NOT auto-prefix bare numbers so multi-project workflows stay unambiguous.
    public static func extractKey(from rawInput: String) -> String? {
        extractLinkTarget(from: rawInput)?.ticketKey
    }

    /// Extracts a Jira ticket key and optional comment anchor ID from either a raw ticket key
    /// or a Jira URL (including `?focusedCommentId=`, `?focusedId=`, or `#comment-<id>`).
    public static func extractLinkTarget(
        from rawInput: String,
        jiraHost: String? = nil
    ) -> JiraLinkTarget? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct ticket key (exact match)
        if isValidTicketKey(trimmed) {
            return JiraLinkTarget(ticketKey: trimmed.uppercased(), commentID: nil)
        }

        // 2. Jira web URL
        if let url = URL(string: trimmed) {
            return parseJiraURL(url, jiraHost: jiraHost)
        }

        return nil
    }

    /// Parses a Jira web URL into a `JiraLinkTarget` (ticket key + optional comment ID).
    /// When `jiraHost` is supplied, only URLs matching that host (or `*.jira.com` / `*.atlassian.net`)
    /// are treated as Jira links, and Confluence `/wiki/` paths are always ignored.
    public static func parseJiraURL(_ url: URL, jiraHost: String? = nil) -> JiraLinkTarget? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }

        // Never treat Confluence wiki links as Jira issues.
        let lowerPath = url.path.lowercased()
        if lowerPath.hasPrefix("/wiki/") || lowerPath == "/wiki" {
            return nil
        }

        if let jiraHost = jiraHost?.lowercased(), !jiraHost.isEmpty {
            let isMatchingHost = host == jiraHost
                || host.hasSuffix(".jira.com")
                || host.hasSuffix(".atlassian.net")
            guard isMatchingHost else { return nil }
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []

        // 1. Extract ticket key
        var resolvedKey: String?
        if let selected = queryItems.first(where: {
            $0.name.caseInsensitiveCompare("selectedIssue") == .orderedSame
        })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidTicketKey(selected)
        {
            resolvedKey = selected.uppercased()
        }

        if resolvedKey == nil {
            let pathSegments = url.pathComponents
            // Prefer explicit Jira issue path shapes (/browse/KEY, /issues/KEY, /issue/KEY, /portal/<n>/KEY)
            for idx in pathSegments.indices {
                let seg = pathSegments[idx].lowercased()
                if (seg == "browse" || seg == "issues" || seg == "issue"),
                   idx + 1 < pathSegments.count
                {
                    let candidate = pathSegments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if isValidTicketKey(candidate) {
                        resolvedKey = candidate.uppercased()
                        break
                    }
                }
            }

            // Fallback: last valid ticket-key path segment on a Jira host (e.g. Service Desk portal URLs)
            if resolvedKey == nil {
                let isKnownJiraHost = (jiraHost != nil && host == jiraHost?.lowercased())
                    || host.hasSuffix(".jira.com")
                    || host.hasSuffix(".atlassian.net")
                if isKnownJiraHost {
                    for segment in pathSegments.reversed() {
                        let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                        if isValidTicketKey(clean) {
                            resolvedKey = clean.uppercased()
                            break
                        }
                    }
                }
            }
        }

        guard let ticketKey = resolvedKey else { return nil }

        // 2. Extract optional comment anchor ID
        let commentID = extractCommentID(queryItems: queryItems, fragment: components?.fragment ?? url.fragment)
        return JiraLinkTarget(ticketKey: ticketKey, commentID: commentID)
    }

    private static func extractCommentID(queryItems: [URLQueryItem], fragment: String?) -> String? {
        for paramName in ["focusedCommentId", "focusedId"] {
            if let value = queryItems.first(where: {
                $0.name.caseInsensitiveCompare(paramName) == .orderedSame
            })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty
            {
                return value
            }
        }

        if let rawFragment = fragment?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawFragment.isEmpty
        {
            let nsFragment = rawFragment as NSString
            if let match = Self.commentFragmentRegex.firstMatch(
                in: rawFragment,
                range: NSRange(location: 0, length: nsFragment.length)
            ),
               match.numberOfRanges >= 2
            {
                let id = nsFragment.substring(with: match.range(at: 1))
                if !id.isEmpty {
                    return id
                }
            }
        }

        return nil
    }

    public static func isValidTicketKey(_ candidate: String) -> Bool {
        let range = NSRange(location: 0, length: (candidate as NSString).length)
        return Self.keyRegex.firstMatch(in: candidate, range: range) != nil
    }
}
