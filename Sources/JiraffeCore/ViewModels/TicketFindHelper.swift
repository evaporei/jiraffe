import Foundation

public struct TicketFindMatch: Sendable, Equatable, Identifiable {
    public let id: String
    public let scrollTargetID: String
    public let sectionLabel: String

    public init(id: String, scrollTargetID: String, sectionLabel: String) {
        self.id = id
        self.scrollTargetID = scrollTargetID
        self.sectionLabel = sectionLabel
    }
}

public enum TicketFindHelper {
    /// Finds all case-insensitive occurrences of `query` across a `TicketDetail` in visual reading order,
    /// returning scroll target IDs so `ScrollViewReader` can jump directly to each match.
    public static func findMatches(in detail: TicketDetail, query: String) -> [TicketFindMatch] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }

        var matches: [TicketFindMatch] = []
        var counter = 0

        func appendMatches(in text: String, scrollTargetID: String, sectionLabel: String) {
            let hits = occurrenceCount(of: needle, in: text)
            guard hits > 0 else { return }
            for _ in 0..<hits {
                matches.append(
                    TicketFindMatch(
                        id: "m-\(counter)",
                        scrollTargetID: scrollTargetID,
                        sectionLabel: sectionLabel
                    )
                )
                counter += 1
            }
        }

        // 1. Header (key + summary)
        appendMatches(in: detail.key, scrollTargetID: "ticket-header", sectionLabel: "Header")
        appendMatches(in: detail.summary, scrollTargetID: "ticket-header", sectionLabel: "Title")

        // 2. Description blocks
        for block in detail.descriptionBlocks {
            appendMatches(
                in: plainText(for: block),
                scrollTargetID: "desc-\(block.id)",
                sectionLabel: "Description"
            )
        }

        // 3. Populated rich-text custom fields
        for field in detail.populatedRichTextFields {
            if case .richText(let blocks) = field.value {
                for block in blocks {
                    appendMatches(
                        in: plainText(for: block),
                        scrollTargetID: "rf-\(field.id)-\(block.id)",
                        sectionLabel: field.name
                    )
                }
            }
        }

        // 4. Subtasks
        for subtask in detail.subtasks {
            let combined = "\(subtask.key) \(subtask.summary) \(subtask.status.name)"
            appendMatches(
                in: combined,
                scrollTargetID: "subtask-\(subtask.id)",
                sectionLabel: "Subtasks"
            )
        }

        // 5. Linked work items
        for linked in detail.linkedIssues {
            let combined = [
                linked.relationship,
                linked.key,
                linked.summary,
                linked.priorityName ?? "",
                linked.assignee?.displayName ?? "",
                linked.status.name
            ].joined(separator: " ")
            appendMatches(
                in: combined,
                scrollTargetID: "linked-\(linked.id)",
                sectionLabel: "Linked work items"
            )
        }

        // 6. Comments (newest first, matching visual order on ticket page)
        for comment in detail.commentsNewestFirst {
            var parts: [String] = []
            if let author = comment.author?.displayName {
                parts.append(author)
            }
            for block in comment.blocks {
                parts.append(plainText(for: block))
            }
            appendMatches(
                in: parts.joined(separator: "\n"),
                scrollTargetID: "comment-\(comment.id)",
                sectionLabel: "Comments"
            )
        }

        // 7. Development Pull Requests
        for pr in detail.pullRequests {
            let combined = [
                pr.id,
                pr.title,
                pr.repositoryName ?? "",
                pr.sourceBranch ?? "",
                pr.destinationBranch ?? "",
                pr.authorName ?? "",
                pr.status.displayLabel
            ].joined(separator: " ")
            appendMatches(
                in: combined,
                scrollTargetID: "development-section",
                sectionLabel: "Development"
            )
        }

        return matches
    }

    public static func occurrenceCount(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(
                  of: needle,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<haystack.endIndex
              )
        {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    public static func plainText(for block: RichBlock) -> String {
        switch block {
        case .heading(_, _, let md), .paragraph(_, let md), .blockquote(_, let md):
            return md
        case .bulletList(_, let items), .orderedList(_, let items):
            return items.joined(separator: "\n")
        case .codeBlock(_, _, let code):
            return code
        case .panel(_, _, let nested):
            return nested.map(plainText(for:)).joined(separator: "\n")
        case .rule:
            return ""
        case .table(_, let rows):
            return rows.map { $0.joined(separator: " ") }.joined(separator: "\n")
        }
    }
}
