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

    @Environment(ZoomController.self) private var zoomController
    @State private var hoveredTooltip: HoveredAssigneeTooltip?
    @State private var barWidth: CGFloat = 0

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var assignees: [AssigneeFilterOption] {
        viewModel.availableAssignees
    }

    private var unassignedCount: Int {
        viewModel.unassignedTicketCount
    }

    var body: some View {
        if !assignees.isEmpty || unassignedCount > 0 {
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
                    .padding(.vertical, metrics.pt(4))
                    .padding(.horizontal, metrics.pt(2))
                }

                if viewModel.isFilteringByAssignee {
                    HStack(spacing: metrics.pt(8)) {
                        Text("\(viewModel.totalVisibleTickets) \(viewModel.totalVisibleTickets == 1 ? "issue" : "issues")")
                            .font(metrics.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize()

                        Button("Clear") {
                            viewModel.clearAssigneeFilter()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Clear assignee filter")
                    }
                }
            }
            .padding(.horizontal, metrics.pt(16))
            .padding(.vertical, metrics.pt(6))
            .background(
                GeometryReader { geo in
                    Color(nsColor: .controlBackgroundColor).opacity(0.65)
                        .onAppear { barWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, newWidth in
                            barWidth = newWidth
                        }
                }
            )
            .overlay(alignment: .bottom) {
                Divider()
            }
            .coordinateSpace(name: "assigneeFilterBar")
            .overlay(alignment: .topLeading) {
                if let tooltip = hoveredTooltip {
                    FloatingAssigneeTooltipView(
                        name: tooltip.name,
                        issueCount: tooltip.issueCount,
                        anchorX: tooltip.midX,
                        anchorBottomY: tooltip.bottomY,
                        containerWidth: barWidth
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.1), value: hoveredTooltip?.id)
        }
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

private struct FloatingAssigneeTooltipView: View {
    let name: String
    let issueCount: Int
    let anchorX: CGFloat
    let anchorBottomY: CGFloat
    let containerWidth: CGFloat

    @Environment(ZoomController.self) private var zoomController
    @State private var tooltipWidth: CGFloat = 0

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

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

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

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
