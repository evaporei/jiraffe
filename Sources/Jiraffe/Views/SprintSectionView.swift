import JiraffeCore
import SwiftUI

struct SprintSectionView: View {
    let section: BacklogSection
    let isExpanded: Bool
    let onToggle: () -> Void
    let browseURLProvider: (Ticket) -> URL?
    let onOpenTicket: (Ticket) -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerButton

            if isExpanded {
                Divider()

                if section.tickets.isEmpty {
                    HStack {
                        Text(section.isBacklog ? "No issues in backlog" : "No issues in this sprint")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                } else {
                    columnHeader
                    Divider()
                    LazyVStack(spacing: 0) {
                        ForEach(Array(section.tickets.enumerated()), id: \.element.id) { index, ticket in
                            TicketRowView(
                                ticket: ticket,
                                browseURL: browseURLProvider(ticket),
                                onOpenTicket: onOpenTicket
                            )
                            if index < section.tickets.count - 1 {
                                Divider()
                                    .padding(.leading, 38)
                            }
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    section.isActiveSprint
                        ? Color.accentColor.opacity(0.45)
                        : Color(nsColor: .separatorColor).opacity(0.6),
                    lineWidth: 1
                )
        )
    }

    private var headerButton: some View {
        Button(action: onToggle) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(.easeInOut(duration: 0.15), value: isExpanded)
                    .frame(width: 12)

                Text(section.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if section.isActiveSprint {
                    Text("ACTIVE")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                } else if section.isExternalSprint {
                    Text("SHARED")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .help("Origin board ID: \(section.sprint?.originBoardId ?? 0)")
                }

                if let dateRange = formattedDateRange {
                    Text(dateRange)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(issueCountLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer(minLength: 12)

                pointsSummaryPills
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var columnHeader: some View {
        HStack(spacing: 12) {
            Text("Ticket")
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Status")
                .frame(width: TicketColumnLayout.statusWidth, alignment: .leading)

            Text("Pts")
                .frame(width: TicketColumnLayout.pointsWidth, alignment: .center)

            Text("Assignee")
                .frame(width: TicketColumnLayout.assigneeWidth, alignment: .leading)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.12))
    }

    private var pointsSummaryPills: some View {
        let summary = section.pointsSummary
        return HStack(spacing: 5) {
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

    var body: some View {
        Text(StoryPointsFormatter.format(value))
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .frame(minWidth: 24)
            .background(background, in: Capsule())
            .help(tooltip)
    }
}
