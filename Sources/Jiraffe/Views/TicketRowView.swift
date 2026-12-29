import AppKit
import JiraffeCore
import SwiftUI

struct TicketRowEditCallbacks {
    let availablePriorities: [JiraPriorityOption]
    let boardAssignees: [Assignee]
    let fetchTransitions: (String) async throws -> [JiraTransition]
    let searchAssignableUsers: (String) async throws -> [Assignee]
    let onUpdateSummary: (Ticket, String) -> Void
    let onUpdateStatus: (Ticket, JiraTransition) -> Void
    let onUpdatePriority: (Ticket, JiraPriorityOption) -> Void
    let onUpdateStoryPoints: (Ticket, Double?) -> Void
    let onUpdateAssignee: (Ticket, Assignee?) -> Void
}

struct TicketRowView: View {
    let ticket: Ticket
    let otherMoveDestinations: [SectionDestination]
    let isSelected: Bool
    let isUpdating: Bool
    let browseURL: URL?
    let editCallbacks: TicketRowEditCallbacks
    let onSelect: () -> Void
    let onOpenTicket: (Ticket) -> Void
    let onMoveToSection: (String) -> Void
    let onBeginDrag: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false
    @State private var isTextHovered = false
    @State private var isEditButtonHovered = false

    @State private var isEditingSummary = false
    @State private var draftSummary = ""
    @FocusState private var isSummaryFieldFocused: Bool

    @State private var showStatusPopover = false
    @State private var showPriorityPopover = false
    @State private var showPointsPopover = false
    @State private var showAssigneePopover = false

    var body: some View {
        HStack(alignment: isEditingSummary ? .top : .center, spacing: metrics.pt(12)) {
            // Issue Type + Key + Summary (with inline edit)
            HStack(alignment: isEditingSummary ? .top : .center, spacing: metrics.pt(8)) {
                IssueTypeIconView(
                    issueTypeName: ticket.issueTypeName,
                    size: metrics.pt(15),
                    showsHoverTooltip: !isEditingSummary
                )
                .frame(width: metrics.pt(16), height: metrics.pt(16))
                .padding(.top, isEditingSummary ? metrics.pt(4) : 0)

                if isEditingSummary {
                    Text(ticket.key)
                        .font(metrics.mono(12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .padding(.top, metrics.pt(4))

                    inlineSummaryEditor
                } else {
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

                    if isHovered || isSelected {
                        Button {
                            beginSummaryEdit()
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(metrics.font(12, weight: .medium))
                                .foregroundStyle(isEditButtonHovered ? .primary : .secondary)
                                .frame(width: metrics.pt(22), height: metrics.pt(22))
                                .background(
                                    isEditButtonHovered ? Color.primary.opacity(0.1) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: metrics.pt(5))
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isEditButtonHovered = $0 }
                        .help("Edit summary")
                    }

                    if isUpdating {
                        ProgressView()
                            .controlSize(.mini)
                    }

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Status (inline editable — isolated hover state)
            InlineEditableCellButton(
                isPresented: $showStatusPopover,
                width: metrics.statusColumnWidth,
                alignment: .leading,
                horizontalPadding: metrics.pt(3),
                onActivate: onSelect
            ) { isCellHovered in
                HStack(spacing: metrics.pt(4)) {
                    StatusBadgeView(status: ticket.status)
                    if isCellHovered || showStatusPopover {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(metrics.font(8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            } popover: {
                StatusEditorPopover(
                    currentStatusName: ticket.status.name,
                    fetchTransitions: {
                        try await editCallbacks.fetchTransitions(ticket.key)
                    },
                    onSelect: { transition in
                        editCallbacks.onUpdateStatus(ticket, transition)
                    }
                )
            }

            // Priority (inline editable — isolated hover state)
            InlineEditableCellButton(
                isPresented: $showPriorityPopover,
                width: metrics.priorityColumnWidth,
                alignment: .center,
                horizontalPadding: metrics.pt(4),
                onActivate: onSelect
            ) { _ in
                PriorityIconView(
                    priorityName: ticket.priorityName,
                    showsHoverTooltip: !showPriorityPopover
                )
            } popover: {
                PriorityEditorPopover(
                    currentPriorityName: ticket.priorityName,
                    priorities: editCallbacks.availablePriorities,
                    onSelect: { priority in
                        editCallbacks.onUpdatePriority(ticket, priority)
                    }
                )
            }

            // Story Points (inline editable — isolated hover state)
            InlineEditableCellButton(
                isPresented: $showPointsPopover,
                width: metrics.pointsColumnWidth,
                alignment: .center,
                horizontalPadding: metrics.pt(4),
                onActivate: onSelect
            ) { _ in
                StoryPointsBadgeView(formattedPoints: ticket.formattedStoryPoints)
            } popover: {
                StoryPointsEditorPopover(
                    currentPoints: ticket.storyPoints,
                    onSave: { points in
                        editCallbacks.onUpdateStoryPoints(ticket, points)
                    }
                )
            }

            // Assignee (inline editable — isolated hover state)
            InlineEditableCellButton(
                isPresented: $showAssigneePopover,
                width: metrics.assigneeColumnWidth,
                alignment: .leading,
                horizontalPadding: metrics.pt(4),
                onActivate: onSelect
            ) { _ in
                assigneeColumn
            } popover: {
                AssigneeEditorPopover(
                    currentAssignee: ticket.assignee,
                    boardAssignees: editCallbacks.boardAssignees,
                    searchRemoteUsers: { query in
                        try await editCallbacks.searchAssignableUsers(query)
                    },
                    onSelect: { assignee in
                        editCallbacks.onUpdateAssignee(ticket, assignee)
                    }
                )
            }
        }
        .padding(.horizontal, metrics.pt(14))
        .padding(.vertical, metrics.pt(7))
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
        .draggable(isEditingSummary ? "" : ticket.key) {
            dragPreview
                .onAppear {
                    onSelect()
                    onBeginDrag()
                }
        }
        .contextMenu {
            Button("Open in Tab") {
                onOpenTicket(ticket)
            }

            Button("Open in Browser") {
                openInJira()
            }
            .disabled(browseURL == nil)

            if !otherMoveDestinations.isEmpty {
                Divider()

                Menu("Move to") {
                    ForEach(otherMoveDestinations) { destination in
                        Button(destination.title) {
                            onMoveToSection(destination.id)
                        }
                    }
                }
            }

            Divider()

            Button("Edit Summary…") {
                beginSummaryEdit()
            }
            Button("Change Status…") {
                showStatusPopover = true
            }
            Button("Set Priority…") {
                showPriorityPopover = true
            }
            Button("Edit Story Points…") {
                showPointsPopover = true
            }
            Button("Change Assignee…") {
                showAssigneePopover = true
            }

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

    private var dragPreview: some View {
        HStack(spacing: 7) {
            IssueTypeIconView(
                issueTypeName: ticket.issueTypeName,
                size: 14,
                showsHoverTooltip: false
            )
            Text(ticket.key)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(ticket.summary)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: 280, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
        )
    }

    private var inlineSummaryEditor: some View {
        VStack(alignment: .trailing, spacing: metrics.pt(6)) {
            TextField("Ticket summary", text: $draftSummary, axis: .vertical)
                .textFieldStyle(.plain)
                .font(metrics.body)
                .lineLimit(1...4)
                .padding(.horizontal, metrics.pt(8))
                .padding(.vertical, metrics.pt(5))
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                )
                .focused($isSummaryFieldFocused)
                .onSubmit {
                    commitSummaryEdit()
                }
                .onExitCommand {
                    cancelSummaryEdit()
                }

            HStack(spacing: metrics.pt(5)) {
                Button {
                    commitSummaryEdit()
                } label: {
                    Image(systemName: "checkmark")
                        .font(metrics.font(11, weight: .semibold))
                        .frame(width: metrics.pt(26), height: metrics.pt(24))
                        .background(
                            Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: metrics.pt(5))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: metrics.pt(5))
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(draftSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Save summary (Return)")

                Button {
                    cancelSummaryEdit()
                } label: {
                    Image(systemName: "xmark")
                        .font(metrics.font(11, weight: .semibold))
                        .frame(width: metrics.pt(26), height: metrics.pt(24))
                        .background(
                            Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: metrics.pt(5))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: metrics.pt(5))
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func beginSummaryEdit() {
        onSelect()
        draftSummary = ticket.summary
        isEditingSummary = true
        isSummaryFieldFocused = true
    }

    private func commitSummaryEdit() {
        let trimmed = draftSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditingSummary = false
        isSummaryFieldFocused = false
        guard !trimmed.isEmpty, trimmed != ticket.summary else { return }
        editCallbacks.onUpdateSummary(ticket, trimmed)
    }

    private func cancelSummaryEdit() {
        isEditingSummary = false
        isSummaryFieldFocused = false
        draftSummary = ticket.summary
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
        guard let browseURL, JiraConfig.isAllowedExternalURL(browseURL) else { return }
        NSWorkspace.shared.open(browseURL)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct InlineEditableCellButton<Label: View, PopoverContent: View>: View {
    @Binding var isPresented: Bool
    let width: CGFloat
    let alignment: Alignment
    let horizontalPadding: CGFloat
    let onActivate: () -> Void
    @ViewBuilder let label: (_ isHovered: Bool) -> Label
    @ViewBuilder let popover: () -> PopoverContent

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    var body: some View {
        Button {
            onActivate()
            isPresented = true
        } label: {
            label(isHovered)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, metrics.pt(2))
                .background(
                    (isHovered || isPresented) ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: metrics.pt(6))
                )
                .frame(width: width, alignment: alignment)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .bottom, content: popover)
    }
}

struct StatusBadgeView: View {
    let status: TicketStatus

    @Environment(\.zoomMetrics) private var metrics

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

    @Environment(\.zoomMetrics) private var metrics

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
