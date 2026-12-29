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
    /// scanning leaf strings directly without temporary joined-string allocations.
    public static func findMatches(in detail: TicketDetail, query: String) -> [TicketFindMatch] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }

        var matches: [TicketFindMatch] = []
        var counter = 0

        func appendMatches(in text: String?, scrollTargetID: String, sectionLabel: String) {
            guard let text, !text.isEmpty else { return }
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

        func appendBlockMatches(in block: RichBlock, scrollTargetID: String, sectionLabel: String) {
            visitText(in: block) { text in
                appendMatches(in: text, scrollTargetID: scrollTargetID, sectionLabel: sectionLabel)
            }
        }

        // 1. Header (key + summary)
        appendMatches(in: detail.key, scrollTargetID: "ticket-header", sectionLabel: "Header")
        appendMatches(in: detail.summary, scrollTargetID: "ticket-header", sectionLabel: "Title")

        // 2. Description blocks
        for block in detail.descriptionBlocks {
            appendBlockMatches(
                in: block,
                scrollTargetID: "desc-\(block.id)",
                sectionLabel: "Description"
            )
        }

        // 3. Populated rich-text custom fields
        for field in detail.dynamicFields {
            guard case .richText(let blocks) = field.value, !blocks.isEmpty else { continue }
            for block in blocks {
                appendBlockMatches(
                    in: block,
                    scrollTargetID: "rf-\(field.id)-\(block.id)",
                    sectionLabel: field.name
                )
            }
        }

        // 4. Subtasks
        for subtask in detail.subtasks {
            let target = "subtask-\(subtask.id)"
            appendMatches(in: subtask.key, scrollTargetID: target, sectionLabel: "Subtasks")
            appendMatches(in: subtask.summary, scrollTargetID: target, sectionLabel: "Subtasks")
            appendMatches(in: subtask.status.name, scrollTargetID: target, sectionLabel: "Subtasks")
        }

        // 5. Linked work items
        for linked in detail.linkedIssues {
            let target = "linked-\(linked.id)"
            appendMatches(in: linked.relationship, scrollTargetID: target, sectionLabel: "Linked work items")
            appendMatches(in: linked.key, scrollTargetID: target, sectionLabel: "Linked work items")
            appendMatches(in: linked.summary, scrollTargetID: target, sectionLabel: "Linked work items")
            appendMatches(in: linked.priorityName, scrollTargetID: target, sectionLabel: "Linked work items")
            appendMatches(in: linked.assignee?.displayName, scrollTargetID: target, sectionLabel: "Linked work items")
            appendMatches(in: linked.status.name, scrollTargetID: target, sectionLabel: "Linked work items")
        }

        // 6. Comments (in visual thread reading order: newest roots first, chronological replies beneath)
        for item in detail.commentThreadItems {
            let comment = item.comment
            let target = "comment-\(comment.id)"
            appendMatches(in: comment.author?.displayName, scrollTargetID: target, sectionLabel: "Comments")
            for block in comment.blocks {
                appendBlockMatches(in: block, scrollTargetID: target, sectionLabel: "Comments")
            }
        }

        // 7. Development Pull Requests
        for pr in detail.pullRequests {
            appendMatches(in: pr.id, scrollTargetID: "development-section", sectionLabel: "Development")
            appendMatches(in: pr.title, scrollTargetID: "development-section", sectionLabel: "Development")
            appendMatches(in: pr.repositoryName, scrollTargetID: "development-section", sectionLabel: "Development")
            appendMatches(in: pr.sourceBranch, scrollTargetID: "development-section", sectionLabel: "Development")
            appendMatches(in: pr.destinationBranch, scrollTargetID: "development-section", sectionLabel: "Development")
            appendMatches(in: pr.authorName, scrollTargetID: "development-section", sectionLabel: "Development")
            appendMatches(in: pr.status.displayLabel, scrollTargetID: "development-section", sectionLabel: "Development")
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

    private static func visitText(in block: RichBlock, _ visit: (String) -> Void) {
        switch block {
        case .heading(_, _, let md), .paragraph(_, let md), .blockquote(_, let md):
            visit(md)
        case .bulletList(_, let items), .orderedList(_, let items):
            for item in items { visit(item) }
        case .codeBlock(_, _, let code):
            visit(code)
        case .panel(_, _, let nested):
            for child in nested { visitText(in: child, visit) }
        case .rule:
            break
        case .table(_, let rows):
            for row in rows {
                for cell in row { visit(cell) }
            }
        }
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
