import JiraffeCore
import SwiftUI

struct AssigneeFilterBar: View {
    @Bindable var viewModel: BacklogViewModel

    @Environment(ZoomController.self) private var zoomController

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
                                assignee: option.assignee,
                                isSelected: viewModel.isAssigneeSelected(option.id),
                                isDimmed: viewModel.isFilteringByAssignee && !viewModel.isAssigneeSelected(option.id),
                                tooltip: "\(option.assignee.displayName) (\(option.issueCount) \(option.issueCount == 1 ? "issue" : "issues"))",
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
                                assignee: nil,
                                isSelected: viewModel.isAssigneeSelected(BacklogViewModel.unassignedFilterID),
                                isDimmed: viewModel.isFilteringByAssignee && !viewModel.isAssigneeSelected(BacklogViewModel.unassignedFilterID),
                                tooltip: "Unassigned (\(unassignedCount) \(unassignedCount == 1 ? "issue" : "issues"))",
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
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }
}

private struct AssigneeFaceFilterButton: View {
    let assignee: Assignee?
    let isSelected: Bool
    let isDimmed: Bool
    let tooltip: String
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
                            : (isHovered ? Color.primary.opacity(0.3) : Color(nsColor: .separatorColor).opacity(0.5)),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .opacity(isDimmed && !isHovered ? 0.42 : 1.0)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(tooltip)
    }
}
