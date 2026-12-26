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
    let onOpenTicket: (Ticket) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            // Issue Type + Key + Summary
            HStack(spacing: 8) {
                IssueTypeIconView(issueTypeName: ticket.issueTypeName, size: 12)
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
            onOpenTicket(ticket)
        }
        .contextMenu {
            Button("Open in Tab") {
                onOpenTicket(ticket)
            }

            Button("Open in Browser") {
                openInJira()
            }
            .disabled(browseURL == nil)

            Divider()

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

struct IssueTypeIconView: View {
    let issueTypeName: String
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: SidebarTab.symbolName(forIssueType: issueTypeName))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Self.color(for: issueTypeName))
    }

    static func color(for issueTypeName: String) -> Color {
        let lower = issueTypeName.lowercased()
        if lower.contains("bug") || lower.contains("defect") {
            return .red
        } else if lower.contains("story") {
            return .green
        } else if lower.contains("spike") || lower.contains("research") {
            return .purple
        } else if lower.contains("epic") {
            return .indigo
        } else if lower.contains("task") {
            return .blue
        }
        return .secondary
    }
}

struct StatusBadgeView: View {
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

struct StoryPointsBadgeView: View {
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
