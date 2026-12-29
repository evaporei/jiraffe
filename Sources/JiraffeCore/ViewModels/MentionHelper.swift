import Foundation

public struct ActiveMentionQuery: Sendable, Equatable {
    /// UTF-16 range covering `@` through the current cursor offset.
    public let range: NSRange
    /// Text typed after `@` up to the cursor (may be empty right after typing `@`).
    public let query: String

    public init(range: NSRange, query: String) {
        self.range = range
        self.query = query
    }
}

public enum MentionHelper {
    private static let maxQueryLength = 40

    /// Detects an active `@mention` token immediately preceding `cursorUTF16Offset`.
    /// Ignores email addresses (e.g. `user@company.com`), multi-line spans, and punctuation.
    public static func activeMentionQuery(in text: String, cursorUTF16Offset: Int) -> ActiveMentionQuery? {
        let nsText = text as NSString
        let clampedCursor = min(max(0, cursorUTF16Offset), nsText.length)
        guard clampedCursor > 0 else { return nil }

        let scanLimit = max(0, clampedCursor - maxQueryLength - 1)
        var spaceCount = 0
        var atIndex: Int?

        var idx = clampedCursor - 1
        while idx >= scanLimit {
            let codeUnit = nsText.character(at: idx)
            if codeUnit == 0x40 { // '@'
                if idx == 0 || isValidPrecedingBoundary(nsText.character(at: idx - 1)) {
                    atIndex = idx
                }
                break
            }
            if isDisallowedInQuery(codeUnit) {
                break
            }
            if codeUnit == 0x20 { // ' '
                spaceCount += 1
                // Allow at most 1 space inside a mention search (e.g., "@juan v" -> "Juan Vargas")
                if spaceCount > 1 {
                    break
                }
            }
            if idx == 0 { break }
            idx -= 1
        }

        guard let start = atIndex else { return nil }
        let queryRange = NSRange(location: start + 1, length: clampedCursor - (start + 1))
        let query = nsText.substring(with: queryRange)
        // Don't keep popup open if user just typed "@ " (leading space right after '@')
        if query.hasPrefix(" ") {
            return nil
        }
        return ActiveMentionQuery(
            range: NSRange(location: start, length: clampedCursor - start),
            query: query
        )
    }

    /// Replaces `range` with `@DisplayName ` (avoiding a duplicate trailing space if one already follows)
    /// and returns the updated text plus the new UTF-16 cursor offset right after the inserted mention.
    public static func applyingMention(
        _ user: Assignee,
        replacing range: NSRange,
        in text: String
    ) -> (text: String, newCursorUTF16Offset: Int) {
        let nsText = text as NSString
        let safeStart = min(max(0, range.location), nsText.length)
        let safeEnd = min(max(safeStart, range.location + range.length), nsText.length)
        let safeRange = NSRange(location: safeStart, length: safeEnd - safeStart)

        let hasTrailingSpace = safeEnd < nsText.length && nsText.character(at: safeEnd) == 0x20
        let replacement = hasTrailingSpace ? "@\(user.displayName)" : "@\(user.displayName) "
        let updated = nsText.replacingCharacters(in: safeRange, with: replacement)
        let cursorOffset = safeStart + (replacement as NSString).length + (hasTrailingSpace ? 1 : 0)
        return (updated, cursorOffset)
    }

    /// Collects local Jira users relevant to a ticket in priority order:
    /// ticket assignee & reporter, recent comment authors, linked issue assignees, and board assignees.
    public static func collectLocalCandidates(
        detail: TicketDetail?,
        boardAssignees: [Assignee]
    ) -> [Assignee] {
        var result: [Assignee] = []
        var seen = Set<String>()

        func appendIfValid(_ user: Assignee?) {
            guard let user else { return }
            let trimmedName = user.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { return }
            let dedupKey = user.accountId?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? trimmedName.lowercased()
            guard seen.insert(dedupKey).inserted else { return }
            result.append(user)
        }

        if let detail {
            appendIfValid(detail.assignee)
            appendIfValid(detail.reporter)
            for comment in detail.commentsNewestFirst {
                appendIfValid(comment.author)
            }
            for linked in detail.linkedIssues {
                appendIfValid(linked.assignee)
            }
        }
        for assignee in boardAssignees {
            appendIfValid(assignee)
        }

        return result
    }

    /// Builds a `displayName -> accountId` lookup map from known users so typed or edited mentions
    /// resolve to real Jira Cloud ADF `mention` nodes.
    public static func mentionMap(from users: [Assignee]) -> [String: String] {
        var map: [String: String] = [:]
        for user in users {
            guard let accountId = user.accountId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !accountId.isEmpty
            else { continue }
            let name = user.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            map[name] = accountId
        }
        return map
    }

    /// Merges, deduplicates, filters, and ranks local + remote user candidates for an `@query`.
    public static func rankCandidates(
        local: [Assignee],
        remote: [Assignee],
        query: String,
        limit: Int = 8
    ) -> [Assignee] {
        var merged: [Assignee] = []
        var seen = Set<String>()

        func appendUnique(_ users: [Assignee]) {
            for user in users {
                let name = user.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let key = user.accountId?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                    ?? name.lowercased()
                guard seen.insert(key).inserted else { continue }
                merged.append(user)
            }
        }

        appendUnique(local)
        appendUnique(remote)

        let needle = normalize(query)
        guard !needle.isEmpty else {
            return Array(merged.prefix(limit))
        }

        let scored: [(score: Int, index: Int, user: Assignee)] = merged.enumerated().compactMap { idx, user in
            let name = normalize(user.displayName)
            guard let score = matchScore(name: name, needle: needle) else { return nil }
            return (score, idx, user)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score < rhs.score }
                return lhs.index < rhs.index
            }
            .prefix(limit)
            .map(\.user)
    }

    private static func matchScore(name: String, needle: String) -> Int? {
        if name == needle { return 0 }
        if name.hasPrefix(needle) { return 1 }
        let words = name.split(separator: " ")
        if words.contains(where: { $0.hasPrefix(needle) }) { return 2 }
        if name.contains(needle) { return 3 }
        // Initials match (e.g. "jv" -> "Juan Vargas")
        let initials = String(words.compactMap(\.first))
        if !initials.isEmpty && initials.hasPrefix(needle) { return 4 }
        return nil
    }

    private static func normalize(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    private static func isValidPrecedingBoundary(_ codeUnit: unichar) -> Bool {
        switch codeUnit {
        case 0x20, 0x09, 0x0A, 0x0D, 0x28, 0x5B, 0x3E, 0x2A, 0x5F: // space, tab, newline, (, [, >, *, _
            return true
        default:
            return false
        }
    }

    private static func isDisallowedInQuery(_ codeUnit: unichar) -> Bool {
        switch codeUnit {
        case 0x0A, 0x0D, 0x09, // newline, CR, tab
             0x2C, 0x3B, 0x3A, // , ; :
             0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, // ( ) [ ] { }
             0x3C, 0x3E, 0x60: // < > `
            return true
        default:
            return false
        }
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
