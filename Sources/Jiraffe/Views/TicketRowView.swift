import AppKit
import JiraffeCore
import SwiftUI

enum TicketColumnLayout {
    static let statusWidth: CGFloat = 152
    static let pointsWidth: CGFloat = 44
    static let assigneeWidth: CGFloat = 175
}

struct TicketRowView: View {
    let ticket: Ticket
    let browseURL: URL?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            // Issue Type + Key + Summary
            HStack(spacing: 8) {
                issueTypeIcon
                    .frame(width: 16, height: 16)
                    .help(ticket.issueTypeName)

                Text(ticket.key)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Text(ticket.summary)
                    .font(.body)
                    .foregroundStyle(ticket.status.category == .done ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(ticket.summary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Status
            StatusBadgeView(status: ticket.status)
                .frame(width: TicketColumnLayout.statusWidth, alignment: .leading)

            // Story Points
            StoryPointsBadgeView(formattedPoints: ticket.formattedStoryPoints)
                .frame(width: TicketColumnLayout.pointsWidth, alignment: .center)

            // Assignee
            assigneeColumn
                .frame(width: TicketColumnLayout.assigneeWidth, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isHovered ? Color.primary.opacity(0.045) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(count: 2) {
            openInJira()
        }
        .contextMenu {
            Button("Open in Jira") {
                openInJira()
            }
            .disabled(browseURL == nil)

            Button("Copy Ticket Key") {
                copyToPasteboard(ticket.key)
            }

            if let browseURL {
                Button("Copy Jira Link") {
                    copyToPasteboard(browseURL.absoluteString)
                }
            }
        }
    }

    private var assigneeColumn: some View {
        HStack(spacing: 7) {
            AvatarView(assignee: ticket.assignee, size: 20)
            if let assignee = ticket.assignee {
                Text(assignee.displayName)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(assignee.displayName)
            } else {
                Text("Unassigned")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private var issueTypeIcon: some View {
        let lower = ticket.issueTypeName.lowercased()
        let (symbol, color): (String, Color) = {
            if lower.contains("bug") || lower.contains("defect") {
                return ("ladybug.fill", .red)
            } else if lower.contains("story") {
                return ("bookmark.fill", .green)
            } else if lower.contains("spike") || lower.contains("research") {
                return ("bolt.fill", .purple)
            } else if lower.contains("epic") {
                return ("sparkles", .indigo)
            } else if lower.contains("task") {
                return ("checkmark.square.fill", .blue)
            } else {
                return ("doc.text.fill", .secondary)
            }
        }()

        return Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
    }

    private func openInJira() {
        guard let browseURL else { return }
        NSWorkspace.shared.open(browseURL)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct StatusBadgeView: View {
    let status: TicketStatus

    var body: some View {
        Text(status.name)
            .font(.caption.weight(.semibold))
            .foregroundStyle(foregroundColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(backgroundColor, in: Capsule())
            .help(status.name)
    }

    private var foregroundColor: Color {
        if status.isBlocked {
            return .red
        }
        switch status.category {
        case .todo:
            return Color(nsColor: .secondaryLabelColor)
        case .inProgress:
            return .blue
        case .done:
            return .green
        }
    }

    private var backgroundColor: Color {
        if status.isBlocked {
            return Color.red.opacity(0.14)
        }
        switch status.category {
        case .todo:
            return Color(nsColor: .quaternaryLabelColor).opacity(0.35)
        case .inProgress:
            return Color.blue.opacity(0.14)
        case .done:
            return Color.green.opacity(0.14)
        }
    }
}

private struct StoryPointsBadgeView: View {
    let formattedPoints: String?

    var body: some View {
        if let formattedPoints {
            Text(formattedPoints)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .frame(minWidth: 26)
                .background(Color(nsColor: .quaternaryLabelColor).opacity(0.45), in: Capsule())
        } else {
            Text("—")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
