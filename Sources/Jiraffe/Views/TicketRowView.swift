import AppKit
import JiraffeCore
import SwiftUI

struct TicketRowView: View {
    let ticket: Ticket
    let isSelected: Bool
    let browseURL: URL?
    let onSelect: () -> Void
    let onOpenTicket: (Ticket) -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false
    @State private var isTextHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        HStack(spacing: metrics.pt(12)) {
            // Issue Type + Key + Summary
            HStack(spacing: metrics.pt(8)) {
                IssueTypeIconView(issueTypeName: ticket.issueTypeName, size: 12 * metrics.scale)
                    .frame(width: metrics.pt(16), height: metrics.pt(16))
                    .help(ticket.issueTypeName)

                HStack(spacing: metrics.pt(8)) {
                    Text(ticket.key)
                        .font(metrics.mono(12, weight: .medium))
                        .foregroundStyle(isTextHovered ? Color.accentColor : .secondary)
                        .underline(isTextHovered)
                        .fixedSize()

                    Text(ticket.summary)
                        .font(metrics.body)
                        .foregroundStyle(ticket.status.category == .done ? .secondary : .primary)
                        .underline(isTextHovered)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(ticket.summary)
                }
                .contentShape(Rectangle())
                .onHover { hovering in
                    isTextHovered = hovering
                }
                .onTapGesture {
                    onSelect()
                    onOpenTicket(ticket)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Status
            StatusBadgeView(status: ticket.status)
                .frame(width: metrics.statusColumnWidth, alignment: .leading)

            // Priority
            PriorityIconView(priorityName: ticket.priorityName)
                .frame(width: metrics.priorityColumnWidth, alignment: .center)

            // Story Points
            StoryPointsBadgeView(formattedPoints: ticket.formattedStoryPoints)
                .frame(width: metrics.pointsColumnWidth, alignment: .center)

            // Assignee
            assigneeColumn
                .frame(width: metrics.assigneeColumnWidth, alignment: .leading)
        }
        .padding(.horizontal, metrics.pt(14))
        .padding(.vertical, metrics.pt(8))
        .background(rowBackground)
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onSelect()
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

    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.045)
        }
        return .clear
    }

    private var assigneeColumn: some View {
        HStack(spacing: metrics.pt(7)) {
            AvatarView(assignee: ticket.assignee, size: metrics.pt(20))
            if let assignee = ticket.assignee {
                Text(assignee.displayName)
                    .font(metrics.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(assignee.displayName)
            } else {
                Text("Unassigned")
                    .font(metrics.callout)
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

    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        Text(status.name)
            .font(metrics.font(11, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, metrics.pt(8))
            .padding(.vertical, metrics.pt(3))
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

    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        if let formattedPoints {
            Text(formattedPoints)
                .font(metrics.font(11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .padding(.horizontal, metrics.pt(7))
                .padding(.vertical, metrics.pt(2))
                .frame(minWidth: metrics.pt(26))
                .background(Color(nsColor: .quaternaryLabelColor).opacity(0.45), in: Capsule())
        } else {
            Text("—")
                .font(metrics.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
