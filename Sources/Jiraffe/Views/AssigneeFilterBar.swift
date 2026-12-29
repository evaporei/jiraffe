import AppKit
import JiraffeCore
import SwiftUI

private struct HoveredAssigneeTooltip: Equatable {
    let id: String
    let name: String
    let issueCount: Int
    let midX: CGFloat
    let bottomY: CGFloat
}

struct AssigneeFilterBar: View {
    @Bindable var viewModel: BacklogViewModel

    @Environment(\.zoomMetrics) private var metrics

    var body: some View {
        let assignees = viewModel.availableAssignees
        let statuses = viewModel.availableStatuses
        let unassignedCount = viewModel.unassignedTicketCount
        let hasAssigneeRow = !assignees.isEmpty || unassignedCount > 0

        if hasAssigneeRow || !statuses.isEmpty {
            VStack(alignment: .leading, spacing: metrics.pt(6)) {
                if hasAssigneeRow {
                    AssigneeFilterRowWithTooltip(
                        viewModel: viewModel,
                        assignees: assignees,
                        unassignedCount: unassignedCount
                    )
                    .zIndex(2)
                }

                if !statuses.isEmpty {
                    statusRow(statuses: statuses)
                        .zIndex(1)
                }
            }
            .padding(.horizontal, metrics.pt(16))
            .padding(.vertical, metrics.pt(7))
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }

    private func statusRow(statuses: [StatusFilterOption]) -> some View {
        HStack(spacing: metrics.pt(10)) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: metrics.pt(6)) {
                    ForEach(statuses) { option in
                        StatusFilterPillButton(
                            option: option,
                            isSelected: viewModel.isStatusSelected(option.id),
                            isExcluded: viewModel.isStatusExcluded(option.id),
                            isDimmed: viewModel.hasIncludedStatusFilter && !viewModel.isStatusSelected(option.id),
                            onClick: {
                                if NSEvent.modifierFlags.contains(.option) {
                                    viewModel.toggleExcludeStatusFilter(option.id)
                                } else {
                                    viewModel.toggleStatusFilter(option.id)
                                }
                            },
                            onToggleExclude: {
                                viewModel.toggleExcludeStatusFilter(option.id)
                            }
                        )
                    }
                }
                .padding(.vertical, metrics.pt(1))
                .padding(.horizontal, metrics.pt(2))
            }

            if viewModel.isFilteringByStatus && viewModel.isFilteringByAssignee {
                Button("Clear Status") {
                    viewModel.clearStatusFilter()
                }
                .buttonStyle(.borderless)
                .font(metrics.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
        }
    }
}

/// Isolates avatar hover tooltip state so hovering assignees never invalidates the status filter row.
private struct AssigneeFilterRowWithTooltip: View {
    @Bindable var viewModel: BacklogViewModel
    let assignees: [AssigneeFilterOption]
    let unassignedCount: Int

    @Environment(\.zoomMetrics) private var metrics
    @State private var hoveredTooltip: HoveredAssigneeTooltip?
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        let visibleCount = viewModel.totalVisibleTickets

        HStack(spacing: metrics.pt(12)) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: metrics.pt(6)) {
                    ForEach(assignees) { option in
                        AssigneeFaceFilterButton(
                            id: option.id,
                            assignee: option.assignee,
                            isSelected: viewModel.isAssigneeSelected(option.id),
                            isDimmed: viewModel.isFilteringByAssignee && !viewModel.isAssigneeSelected(option.id),
                            onHoverChange: { hovering, frame in
                                updateHover(
                                    hovering: hovering,
                                    id: option.id,
                                    name: option.assignee.displayName,
                                    issueCount: option.issueCount,
                                    frame: frame
                                )
                            },
                            action: {
                                viewModel.toggleAssigneeFilter(option.id)
                            }
                        )
                    }

                    if unassignedCount > 0 {
                        if !assignees.isEmpty {
                            Divider()
                                .frame(height: metrics.pt(20))
                                .padding(.horizontal, metrics.pt(2))
                        }

                        AssigneeFaceFilterButton(
                            id: BacklogViewModel.unassignedFilterID,
                            assignee: nil,
                            isSelected: viewModel.isAssigneeSelected(BacklogViewModel.unassignedFilterID),
                            isDimmed: viewModel.isFilteringByAssignee && !viewModel.isAssigneeSelected(BacklogViewModel.unassignedFilterID),
                            onHoverChange: { hovering, frame in
                                updateHover(
                                    hovering: hovering,
                                    id: BacklogViewModel.unassignedFilterID,
                                    name: "Unassigned",
                                    issueCount: unassignedCount,
                                    frame: frame
                                )
                            },
                            action: {
                                viewModel.toggleAssigneeFilter(BacklogViewModel.unassignedFilterID)
                            }
                        )
                    }
                }
                .padding(.vertical, metrics.pt(2))
                .padding(.horizontal, metrics.pt(2))
            }

            if viewModel.isFilteringByAssignee || viewModel.isFilteringByStatus {
                HStack(spacing: metrics.pt(8)) {
                    Text("\(visibleCount) \(visibleCount == 1 ? "issue" : "issues")")
                        .font(metrics.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()

                    Button(viewModel.isFilteringByAssignee && viewModel.isFilteringByStatus ? "Clear All" : "Clear") {
                        viewModel.clearAllFilters()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Clear active filters")
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { rowWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, newWidth in
                        rowWidth = newWidth
                    }
            }
        )
        .coordinateSpace(name: "assigneeFilterBar")
        .overlay(alignment: .topLeading) {
            if let tooltip = hoveredTooltip {
                FloatingAssigneeTooltipView(
                    name: tooltip.name,
                    issueCount: tooltip.issueCount,
                    anchorX: tooltip.midX,
                    anchorBottomY: tooltip.bottomY,
                    containerWidth: rowWidth
                )
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: hoveredTooltip?.id)
    }

    private func updateHover(
        hovering: Bool,
        id: String,
        name: String,
        issueCount: Int,
        frame: CGRect
    ) {
        if hovering {
            hoveredTooltip = HoveredAssigneeTooltip(
                id: id,
                name: name,
                issueCount: issueCount,
                midX: frame.midX,
                bottomY: frame.maxY
            )
        } else if hoveredTooltip?.id == id {
            hoveredTooltip = nil
        }
    }
}

private struct StatusFilterPillButton: View {
    let option: StatusFilterOption
    let isSelected: Bool
    let isExcluded: Bool
    let isDimmed: Bool
    let onClick: () -> Void
    let onToggleExclude: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: metrics.pt(5)) {
                if isExcluded {
                    Image(systemName: "minus.circle.fill")
                        .font(metrics.font(10, weight: .semibold))
                        .foregroundStyle(.red.opacity(0.85))
                }

                Text(option.status.name)
                    .font(metrics.font(11, weight: .semibold))
                    .strikethrough(isExcluded)
                    .foregroundStyle(foregroundColor)
                    .lineLimit(1)

                Text("\(option.issueCount)")
                    .font(metrics.font(10, weight: .medium).monospacedDigit())
                    .foregroundStyle(foregroundColor.opacity(0.75))
            }
            .padding(.horizontal, metrics.pt(9))
            .padding(.vertical, metrics.pt(3.5))
            .background(backgroundColor, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: (isSelected || isExcluded) ? 1.5 : 1)
            )
            .opacity(effectiveOpacity)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button(isSelected ? "Remove \"\(option.status.name)\" from Filter" : "Filter Only \"\(option.status.name)\"") {
                onClick()
            }
            Button(isExcluded ? "Stop Excluding \"\(option.status.name)\"" : "Exclude \"\(option.status.name)\"") {
                onToggleExclude()
            }
        }
        .help("Click to filter · ⌥-click or right-click to exclude")
    }

    private var effectiveOpacity: Double {
        if isExcluded {
            return isHovered ? 0.9 : 0.72
        }
        if isDimmed && !isHovered {
            return 0.45
        }
        return 1.0
    }

    private var accentColor: Color {
        if option.status.isBlocked {
            return .red
        }
        switch option.status.category {
        case .todo:
            return Color(nsColor: .secondaryLabelColor)
        case .inProgress:
            return .blue
        case .done:
            return .green
        }
    }

    private var foregroundColor: Color {
        if isExcluded {
            return Color(nsColor: .secondaryLabelColor)
        }
        return accentColor
    }

    private var backgroundColor: Color {
        if isExcluded {
            return Color.red.opacity(isHovered ? 0.14 : 0.08)
        }
        if option.status.isBlocked {
            return Color.red.opacity(isSelected ? 0.22 : (isHovered ? 0.16 : 0.11))
        }
        switch option.status.category {
        case .todo:
            return Color(nsColor: .quaternaryLabelColor).opacity(isSelected ? 0.55 : (isHovered ? 0.42 : 0.3))
        case .inProgress:
            return Color.blue.opacity(isSelected ? 0.22 : (isHovered ? 0.16 : 0.11))
        case .done:
            return Color.green.opacity(isSelected ? 0.22 : (isHovered ? 0.16 : 0.11))
        }
    }

    private var borderColor: Color {
        if isExcluded {
            return Color.red.opacity(0.45)
        }
        if isSelected {
            return option.status.category == .todo && !option.status.isBlocked
                ? Color.accentColor
                : accentColor.opacity(0.85)
        }
        return isHovered ? accentColor.opacity(0.45) : Color.clear
    }
}

private struct FloatingAssigneeTooltipView: View {
    let name: String
    let issueCount: Int
    let anchorX: CGFloat
    let anchorBottomY: CGFloat
    let containerWidth: CGFloat

    @Environment(\.zoomMetrics) private var metrics
    @State private var tooltipWidth: CGFloat = 0

    private var horizontalPadding: CGFloat { 10 }

    private var resolvedLeftX: CGFloat {
        let half = tooltipWidth / 2
        let idealLeft = anchorX - half
        guard containerWidth > 0, tooltipWidth > 0 else {
            return max(horizontalPadding, idealLeft)
        }
        let maxLeft = max(horizontalPadding, containerWidth - tooltipWidth - horizontalPadding)
        return min(max(horizontalPadding, idealLeft), maxLeft)
    }

    var body: some View {
        HStack(spacing: metrics.pt(6)) {
            Text(name)
                .font(metrics.font(11.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text("\(issueCount)")
                .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(.horizontal, metrics.pt(9))
        .padding(.vertical, metrics.pt(5))
        .background(
            RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                .fill(Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
        .fixedSize()
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { tooltipWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, newWidth in
                        tooltipWidth = newWidth
                    }
            }
        )
        .offset(x: resolvedLeftX, y: anchorBottomY + metrics.pt(6))
    }
}

private struct AssigneeFaceFilterButton: View {
    let id: String
    let assignee: Assignee?
    let isSelected: Bool
    let isDimmed: Bool
    let onHoverChange: (Bool, CGRect) -> Void
    let action: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    private var avatarSize: CGFloat {
        metrics.pt(28)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if let assignee {
                    AvatarView(assignee: assignee, size: avatarSize)
                } else {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35))
                        Image(systemName: "person.fill.questionmark")
                            .font(metrics.font(12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: avatarSize, height: avatarSize)
                }
            }
            .padding(2)
            .background(
                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color.primary.opacity(0.35) : Color(nsColor: .separatorColor).opacity(0.5)),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .opacity(isDimmed && !isHovered ? 0.42 : 1.0)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onChange(of: isHovered) { _, hovering in
                        onHoverChange(hovering, geo.frame(in: .named("assigneeFilterBar")))
                    }
            }
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
