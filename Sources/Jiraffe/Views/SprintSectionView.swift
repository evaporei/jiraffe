import JiraffeCore
import SwiftUI

struct SprintSectionView: View {
    let section: BacklogSection
    let allSections: [BacklogSection]
    let isExpanded: Bool
    let selectedTicketID: String?
    let updatingTicketKeys: Set<String>
    @Binding var draggedTicketKey: String?
    let editCallbacks: TicketRowEditCallbacks
    let onToggle: () -> Void
    let browseURLProvider: (Ticket) -> URL?
    let onSelectTicket: (Ticket) -> Void
    let onOpenTicket: (Ticket) -> Void
    let onMoveTicket: (String, String, String?) -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isSectionDropTargeted = false
    @State private var dropTargetTicketKey: String?

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var isDraggingTicketAlreadyInSection: Bool {
        guard let draggedTicketKey else { return false }
        return section.tickets.contains(where: { $0.key == draggedTicketKey })
    }

    private var showsSectionDropHighlight: Bool {
        isSectionDropTargeted && dropTargetTicketKey == nil && !isDraggingTicketAlreadyInSection
    }

    var body: some View {
        VStack(spacing: 0) {
            headerButton

            if isExpanded {
                Divider()

                if section.tickets.isEmpty {
                    HStack {
                        Text(section.isBacklog ? "No issues in backlog" : "No issues in this sprint")
                            .font(metrics.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, metrics.pt(16))
                    .padding(.vertical, metrics.pt(14))
                } else {
                    columnHeader
                    Divider()
                    LazyVStack(spacing: 0) {
                        ForEach(Array(section.tickets.enumerated()), id: \.element.id) { index, ticket in
                            TicketRowView(
                                ticket: ticket,
                                currentSectionID: section.id,
                                moveDestinations: allSections,
                                isSelected: selectedTicketID == ticket.id,
                                isUpdating: updatingTicketKeys.contains(ticket.key),
                                isDropTarget: dropTargetTicketKey == ticket.key && draggedTicketKey != ticket.key,
                                browseURL: browseURLProvider(ticket),
                                editCallbacks: editCallbacks,
                                onSelect: { onSelectTicket(ticket) },
                                onOpenTicket: onOpenTicket,
                                onMoveToSection: { destinationID in
                                    onMoveTicket(ticket.key, destinationID, nil)
                                },
                                onBeginDrag: {
                                    draggedTicketKey = ticket.key
                                }
                            )
                            .dropDestination(for: String.self) { items, _ in
                                defer {
                                    draggedTicketKey = nil
                                    dropTargetTicketKey = nil
                                    isSectionDropTargeted = false
                                }
                                guard let sourceKey = items.first,
                                      TicketKeyParser.isValidTicketKey(sourceKey),
                                      sourceKey != ticket.key
                                else {
                                    return false
                                }
                                onMoveTicket(sourceKey, section.id, ticket.key)
                                return true
                            } isTargeted: { targeted in
                                if targeted {
                                    dropTargetTicketKey = ticket.key
                                } else if dropTargetTicketKey == ticket.key {
                                    dropTargetTicketKey = nil
                                }
                            }
                            if index < section.tickets.count - 1 {
                                Divider()
                                    .padding(.leading, metrics.pt(38))
                            }
                        }
                    }
                }
            }
        }
        .background(
            showsSectionDropHighlight
                ? Color.accentColor.opacity(0.08)
                : Color(nsColor: .controlBackgroundColor)
        )
        .clipShape(RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous)
                .strokeBorder(
                    showsSectionDropHighlight
                        ? Color.accentColor
                        : (section.isActiveSprint
                            ? Color.accentColor.opacity(0.45)
                            : Color(nsColor: .separatorColor).opacity(0.6)),
                    lineWidth: showsSectionDropHighlight ? 2 : 1
                )
        )
        .dropDestination(for: String.self) { items, _ in
            defer {
                draggedTicketKey = nil
                dropTargetTicketKey = nil
                isSectionDropTargeted = false
            }
            guard let sourceKey = items.first,
                  TicketKeyParser.isValidTicketKey(sourceKey)
            else {
                return false
            }
            onMoveTicket(sourceKey, section.id, nil)
            return true
        } isTargeted: { targeted in
            isSectionDropTargeted = targeted
        }
    }

    private var headerButton: some View {
        Button(action: onToggle) {
            HStack(spacing: metrics.pt(10)) {
                Image(systemName: "chevron.right")
                    .font(metrics.font(11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(.easeInOut(duration: 0.15), value: isExpanded)
                    .frame(width: metrics.pt(12))

                Text(section.title)
                    .font(metrics.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if section.isActiveSprint {
                    Text("ACTIVE")
                        .font(metrics.font(10, weight: .bold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, metrics.pt(6))
                        .padding(.vertical, metrics.pt(2))
                        .background(Color.green.opacity(0.14), in: Capsule())
                } else if section.isExternalSprint {
                    Text("SHARED")
                        .font(metrics.font(10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, metrics.pt(6))
                        .padding(.vertical, metrics.pt(2))
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .help("Origin board ID: \(section.sprint?.originBoardId ?? 0)")
                }

                if let dateRange = formattedDateRange {
                    Text(dateRange)
                        .font(metrics.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(issueCountLabel)
                    .font(metrics.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if showsSectionDropHighlight {
                    Text("Drop to move here")
                        .font(metrics.font(10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, metrics.pt(8))
                        .padding(.vertical, metrics.pt(2))
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: metrics.pt(12))

                pointsSummaryPills
            }
            .padding(.horizontal, metrics.pt(14))
            .padding(.vertical, metrics.pt(11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var columnHeader: some View {
        HStack(spacing: metrics.pt(12)) {
            Text("Ticket")
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Status")
                .frame(width: metrics.statusColumnWidth, alignment: .leading)

            Text("Priority")
                .frame(width: metrics.priorityColumnWidth, alignment: .center)

            Text("Points")
                .frame(width: metrics.pointsColumnWidth, alignment: .center)

            Text("Assignee")
                .frame(width: metrics.assigneeColumnWidth, alignment: .leading)
        }
        .font(metrics.font(11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, metrics.pt(14))
        .padding(.vertical, metrics.pt(6))
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.12))
    }

    private var pointsSummaryPills: some View {
        let summary = section.pointsSummary
        return HStack(spacing: metrics.pt(5)) {
            PointBucketPill(
                value: summary.todo,
                foreground: Color(nsColor: .secondaryLabelColor),
                background: Color(nsColor: .quaternaryLabelColor).opacity(0.35),
                tooltip: "To Do: \(StoryPointsFormatter.format(summary.todo)) pts"
            )
            PointBucketPill(
                value: summary.inProgress,
                foreground: .blue,
                background: Color.blue.opacity(0.15),
                tooltip: "In Progress: \(StoryPointsFormatter.format(summary.inProgress)) pts"
            )
            PointBucketPill(
                value: summary.done,
                foreground: .green,
                background: Color.green.opacity(0.15),
                tooltip: "Done: \(StoryPointsFormatter.format(summary.done)) pts"
            )
        }
    }

    private var issueCountLabel: String {
        let count = section.tickets.count
        return count == 1 ? "(1 issue)" : "(\(count) issues)"
    }

    private var formattedDateRange: String? {
        guard let sprint = section.sprint else { return nil }
        let style = Date.FormatStyle().month(.abbreviated).day()
        switch (sprint.startDate, sprint.endDate) {
        case let (start?, end?):
            return "\(start.formatted(style)) – \(end.formatted(style))"
        case let (start?, nil):
            return "Starts \(start.formatted(style))"
        case let (nil, end?):
            return "Ends \(end.formatted(style))"
        case (nil, nil):
            return nil
        }
    }
}

private struct PointBucketPill: View {
    let value: Double
    let foreground: Color
    let background: Color
    let tooltip: String

    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        Text(StoryPointsFormatter.format(value))
            .font(metrics.font(11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(foreground)
            .padding(.horizontal, metrics.pt(7))
            .padding(.vertical, metrics.pt(2))
            .frame(minWidth: metrics.pt(24))
            .background(background, in: Capsule())
            .help(tooltip)
    }
}
