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
    let currentSectionID: String
    let moveDestinations: [BacklogSection]
    let isSelected: Bool
    let isUpdating: Bool
    let isDropTarget: Bool
    let browseURL: URL?
    let editCallbacks: TicketRowEditCallbacks
    let onSelect: () -> Void
    let onOpenTicket: (Ticket) -> Void
    let onMoveToSection: (String) -> Void
    let onBeginDrag: () -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false
    @State private var isTextHovered = false
    @State private var isEditButtonHovered = false
    @State private var isStatusHovered = false
    @State private var isPriorityHovered = false
    @State private var isPointsHovered = false
    @State private var isAssigneeHovered = false

    @State private var isEditingSummary = false
    @State private var draftSummary = ""
    @FocusState private var isSummaryFieldFocused: Bool

    @State private var showStatusPopover = false
    @State private var showPriorityPopover = false
    @State private var showPointsPopover = false
    @State private var showAssigneePopover = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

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

            // Status (inline editable)
            Button {
                onSelect()
                showStatusPopover = true
            } label: {
                HStack(spacing: metrics.pt(4)) {
                    StatusBadgeView(status: ticket.status)
                    if isStatusHovered || showStatusPopover {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(metrics.font(8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, metrics.pt(2))
                .padding(.horizontal, metrics.pt(3))
                .background(
                    (isStatusHovered || showStatusPopover) ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: metrics.pt(6))
                )
                .frame(width: metrics.statusColumnWidth, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isStatusHovered = $0 }
            .popover(isPresented: $showStatusPopover, arrowEdge: .bottom) {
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

            // Priority (inline editable)
            Button {
                onSelect()
                showPriorityPopover = true
            } label: {
                PriorityIconView(
                    priorityName: ticket.priorityName,
                    showsHoverTooltip: !showPriorityPopover
                )
                .padding(.horizontal, metrics.pt(4))
                .padding(.vertical, metrics.pt(2))
                .background(
                    (isPriorityHovered || showPriorityPopover) ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: metrics.pt(6))
                )
                .frame(width: metrics.priorityColumnWidth, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isPriorityHovered = $0 }
            .popover(isPresented: $showPriorityPopover, arrowEdge: .bottom) {
                PriorityEditorPopover(
                    currentPriorityName: ticket.priorityName,
                    priorities: editCallbacks.availablePriorities,
                    onSelect: { priority in
                        editCallbacks.onUpdatePriority(ticket, priority)
                    }
                )
            }

            // Story Points (inline editable)
            Button {
                onSelect()
                showPointsPopover = true
            } label: {
                StoryPointsBadgeView(formattedPoints: ticket.formattedStoryPoints)
                    .padding(.horizontal, metrics.pt(4))
                    .padding(.vertical, metrics.pt(2))
                    .background(
                        (isPointsHovered || showPointsPopover) ? Color.primary.opacity(0.06) : Color.clear,
                        in: RoundedRectangle(cornerRadius: metrics.pt(6))
                    )
                    .frame(width: metrics.pointsColumnWidth, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isPointsHovered = $0 }
            .popover(isPresented: $showPointsPopover, arrowEdge: .bottom) {
                StoryPointsEditorPopover(
                    currentPoints: ticket.storyPoints,
                    onSave: { points in
                        editCallbacks.onUpdateStoryPoints(ticket, points)
                    }
                )
            }

            // Assignee (inline editable)
            Button {
                onSelect()
                showAssigneePopover = true
            } label: {
                assigneeColumn
                    .padding(.horizontal, metrics.pt(4))
                    .padding(.vertical, metrics.pt(2))
                    .background(
                        (isAssigneeHovered || showAssigneePopover) ? Color.primary.opacity(0.06) : Color.clear,
                        in: RoundedRectangle(cornerRadius: metrics.pt(6))
                    )
                    .frame(width: metrics.assigneeColumnWidth, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isAssigneeHovered = $0 }
            .popover(isPresented: $showAssigneePopover, arrowEdge: .bottom) {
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
        .overlay(alignment: .top) {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onSelect()
        }
        .modifier(ConditionalDraggableModifier(isEnabled: !isEditingSummary, payload: ticket.key) {
            dragPreview
                .onAppear {
                    onBeginDrag()
                }
        })
        .contextMenu {
            Button("Open in Tab") {
                onOpenTicket(ticket)
            }

            Button("Open in Browser") {
                openInJira()
            }
            .disabled(browseURL == nil)

            let otherSections = moveDestinations.filter { $0.id != currentSectionID }
            if !otherSections.isEmpty {
                Divider()

                Menu("Move to") {
                    ForEach(otherSections) { destination in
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

private struct ConditionalDraggableModifier<Preview: View>: ViewModifier {
    let isEnabled: Bool
    let payload: String
    @ViewBuilder let preview: () -> Preview

    func body(content: Content) -> some View {
        if isEnabled {
            content.draggable(payload, preview: preview)
        } else {
            content
        }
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
