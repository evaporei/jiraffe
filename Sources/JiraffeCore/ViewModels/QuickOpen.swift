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

public enum TicketKeyParser {
    private static let keyPattern = #"^[A-Za-z][A-Za-z0-9_]*-[0-9]+$"#

    /// Extracts an explicit Jira issue key (e.g. `DEMO-10567`, `ENG-29009`, `DEVOPS-45`)
    /// from either a raw key string or a pasted Jira web URL.
    /// Does NOT auto-prefix bare numbers so multi-project workflows stay unambiguous.
    public static func extractKey(from rawInput: String) -> String? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct ticket key (exact match)
        if isValidTicketKey(trimmed) {
            return trimmed.uppercased()
        }

        // 2. Pasted Jira URL (browse/<KEY>, issues/<KEY>, or ?selectedIssue=<KEY>)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"), url.host != nil
        {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let selected = components.queryItems?.first(where: {
                   $0.name.caseInsensitiveCompare("selectedIssue") == .orderedSame
               })?.value,
               isValidTicketKey(selected)
            {
                return selected.uppercased()
            }

            // Check path segments from end to start (handles /browse/KEY and /issues/KEY)
            for segment in url.pathComponents.reversed() {
                let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidTicketKey(clean) {
                    return clean.uppercased()
                }
            }
        }

        return nil
    }

    public static func isValidTicketKey(_ candidate: String) -> Bool {
        candidate.range(of: keyPattern, options: .regularExpression) != nil
    }
}
