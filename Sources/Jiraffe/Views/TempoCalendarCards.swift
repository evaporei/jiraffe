import AppKit
import JiraffeCore
import SwiftUI

enum WorklogResizeEdge {
    case top
    case bottom
}

// MARK: - Shared Calendar Card Shell (Worklog & Suggestion Cards)

private struct TempoCalendarCardShell<Icon: View>: View {
    let title: String
    let subtitle: String?
    let showsSubtitle: Bool
    let issueKey: String
    let durationText: String
    let durationIsPrimary: Bool
    let titleOpacity: Double
    let cardHeight: CGFloat
    let stripeColor: Color
    let backgroundColor: Color
    let borderColor: Color
    let borderStyle: StrokeStyle
    @ViewBuilder let compactIcon: () -> Icon
    @ViewBuilder let footerIcon: () -> Icon

    @Environment(\.zoomMetrics) private var metrics

    private var isCompact: Bool {
        cardHeight < metrics.pt(40)
    }

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(stripeColor)
                .frame(width: 3)
                .padding(.vertical, metrics.pt(3))
                .padding(.leading, metrics.pt(3))

            if isCompact {
                HStack(spacing: metrics.pt(5)) {
                    compactIcon()

                    Text(title)
                        .font(metrics.font(11, weight: durationIsPrimary ? .semibold : .medium))
                        .foregroundStyle(.primary.opacity(titleOpacity))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: metrics.pt(2))

                    Text(durationText)
                        .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(durationIsPrimary ? .primary : .secondary)
                        .fixedSize()
                }
                .padding(.horizontal, metrics.pt(6))
                .padding(.vertical, metrics.pt(2))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: metrics.pt(3)) {
                    Text(title)
                        .font(metrics.font(11.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(titleOpacity))
                        .lineLimit(cardHeight >= metrics.pt(80) ? 2 : 1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)

                    if showsSubtitle, let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(metrics.font(durationIsPrimary ? 10.5 : 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(durationIsPrimary ? (cardHeight >= metrics.pt(140) ? 3 : 2) : 1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: metrics.pt(4)) {
                        footerIcon()

                        Text(issueKey)
                            .font(metrics.mono(10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Spacer(minLength: metrics.pt(2))

                        Text(durationText)
                            .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(durationIsPrimary ? .primary : .secondary)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, metrics.pt(6))
                .padding(.vertical, metrics.pt(5))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            backgroundColor,
            in: RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                .strokeBorder(borderColor, style: borderStyle)
        )
        .contentShape(RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous))
    }
}

// MARK: - Independent Resize Handle (Fixes NSCursor Push/Pop Stack Balance)

private struct WorklogResizeHandle: View {
    let edge: WorklogResizeEdge
    let hitHeight: CGFloat
    let showIndicator: Bool
    let isResizing: Bool
    let columnCoordinateSpaceName: String
    let onResizeChanged: (WorklogResizeEdge, CGFloat) -> Void
    let onResizeEnded: () -> Void

    @State private var isHoveringHandle = false

    var body: some View {
        ZStack {
            Color.clear
            if showIndicator || isHoveringHandle || isResizing {
                Capsule()
                    .fill(isResizing ? Color.accentColor : Color.primary.opacity(0.42))
                    .frame(width: 24, height: 2.5)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: hitHeight)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering && !isHoveringHandle {
                NSCursor.resizeUpDown.push()
                isHoveringHandle = true
            } else if !hovering && isHoveringHandle {
                NSCursor.pop()
                isHoveringHandle = false
            }
        }
        .onDisappear {
            if isHoveringHandle {
                NSCursor.pop()
                isHoveringHandle = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named(columnCoordinateSpaceName))
                .onChanged { value in
                    onResizeChanged(edge, value.location.y)
                }
                .onEnded { _ in
                    onResizeEnded()
                }
        )
    }
}

// MARK: - Worklog Event Card

struct TempoWorklogCardView: View {
    let worklog: TempoWorklog
    let cardHeight: CGFloat
    let baseURL: URL
    let canEdit: Bool
    let isBeingMoved: Bool
    let columnCoordinateSpaceName: String
    let weekGridCoordinateSpaceName: String
    let liveResizeDurationSeconds: Int?
    let liveResizeRangeText: String?
    let isFavorite: Bool
    @Binding var isPopoverPresented: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void
    let onToggleFavorite: () -> Void
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onMoveDragChanged: (CGPoint, CGPoint) -> Void
    let onMoveDragEnded: () -> Void
    let onResizeChanged: (WorklogResizeEdge, CGFloat) -> Void
    let onResizeEnded: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    private var isResizing: Bool {
        liveResizeDurationSeconds != nil
    }

    private var displayedDurationText: String {
        if let liveSecs = liveResizeDurationSeconds {
            return TempoDurationFormatter.format(seconds: liveSecs)
        }
        return worklog.formattedDuration
    }

    private var accentColor: Color {
        let lower = worklog.issueTypeName.lowercased()
        if lower.contains("bug") || lower.contains("defect") {
            return Color(red: 0.90, green: 0.32, blue: 0.28)
        } else if lower.contains("story") {
            return Color(red: 0.26, green: 0.72, blue: 0.44)
        } else if lower.contains("spike") || lower.contains("research") {
            return .purple
        } else if lower.contains("epic") {
            return .indigo
        }
        return TempoStyle.jiraBlue
    }

    private var browseURL: URL? {
        guard let key = worklog.issue?.key else { return nil }
        return baseURL.appendingPathComponent("browse").appendingPathComponent(key)
    }

    private var tooltipText: String {
        var lines = [
            "\(worklog.displayKey) — \(worklog.displayTitle)",
            "\(worklog.formattedTimeRange) (\(worklog.formattedDuration))"
        ]
        if let desc = worklog.description, !desc.isEmpty {
            lines.append(desc)
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let handleHitHeight: CGFloat = cardHeight < metrics.pt(30) ? 6 : 7

        TempoCalendarCardShell(
            title: worklog.displayTitle,
            subtitle: worklog.description,
            showsSubtitle: cardHeight >= metrics.pt(92),
            issueKey: worklog.displayKey,
            durationText: displayedDurationText,
            durationIsPrimary: true,
            titleOpacity: 1.0,
            cardHeight: cardHeight,
            stripeColor: accentColor,
            backgroundColor: isHovered
                ? Color(nsColor: .controlBackgroundColor).opacity(0.98)
                : Color(nsColor: .controlBackgroundColor).opacity(0.86),
            borderColor: isResizing
                ? Color.accentColor
                : (isHovered || isPopoverPresented
                    ? accentColor.opacity(0.65)
                    : Color(nsColor: .separatorColor).opacity(0.55)),
            borderStyle: isBeingMoved
                ? StrokeStyle(lineWidth: 1, dash: [4, 3])
                : StrokeStyle(lineWidth: isResizing ? 1.5 : (isHovered || isPopoverPresented ? 1.25 : 0.75))
        ) {
            IssueTypeIconView(issueTypeName: worklog.issueTypeName, size: metrics.pt(12), showsHoverTooltip: false)
        } footerIcon: {
            IssueTypeIconView(issueTypeName: worklog.issueTypeName, size: metrics.pt(11.5), showsHoverTooltip: false)
        }
        .shadow(color: .black.opacity(isResizing ? 0.28 : 0.14), radius: isResizing ? 6 : 2, x: 0, y: 1)
        .opacity(isBeingMoved ? 0.30 : 1.0)
        .onTapGesture {
            if !isBeingMoved {
                isPopoverPresented = true
            }
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(weekGridCoordinateSpaceName))
                .onChanged { value in
                    guard canEdit else { return }
                    onMoveDragChanged(value.startLocation, value.location)
                }
                .onEnded { _ in
                    guard canEdit else { return }
                    onMoveDragEnded()
                }
        )
        .overlay(alignment: .top) {
            if canEdit && !isBeingMoved && cardHeight >= metrics.pt(36) {
                WorklogResizeHandle(
                    edge: .top,
                    hitHeight: handleHitHeight,
                    showIndicator: isHovered,
                    isResizing: isResizing,
                    columnCoordinateSpaceName: columnCoordinateSpaceName,
                    onResizeChanged: onResizeChanged,
                    onResizeEnded: onResizeEnded
                )
            }
        }
        .overlay(alignment: .bottom) {
            if canEdit && !isBeingMoved {
                WorklogResizeHandle(
                    edge: .bottom,
                    hitHeight: handleHitHeight,
                    showIndicator: isHovered,
                    isResizing: isResizing,
                    columnCoordinateSpaceName: columnCoordinateSpaceName,
                    onResizeChanged: onResizeChanged,
                    onResizeEnded: onResizeEnded
                )
            }
        }
        .overlay(alignment: .topTrailing) {
            if let liveResizeRangeText {
                Text("\(liveResizeRangeText) · \(displayedDurationText)")
                    .font(metrics.font(9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onHover { isHovered = $0 }
        .help(tooltipText)
        .popover(isPresented: $isPopoverPresented, arrowEdge: .trailing) {
            worklogDetailPopover
        }
        .contextMenu {
            if canEdit {
                Button("Edit Time…") {
                    isPopoverPresented = false
                    onEdit()
                }
                Button("Duplicate Worklog") {
                    isPopoverPresented = false
                    onCopy()
                }
                Divider()
            }
            if let issue = worklog.issue {
                Button(isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                    onToggleFavorite()
                }
                Button("Open \(issue.key) in Tab") {
                    onOpenTicket(issue)
                }
                Button("Copy Issue Key") {
                    copyTextToPasteboard(issue.key)
                }
            }
            if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                Button("Open in Browser") {
                    NSWorkspace.shared.open(browseURL)
                }
            }
            Divider()
            Button("Delete Worklog", role: .destructive) {
                isPopoverPresented = false
                onDelete()
            }
        }
    }

    private var worklogDetailPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                IssueTypeIconView(issueTypeName: worklog.issueTypeName, size: 14, showsHoverTooltip: false)
                Text(worklog.displayKey)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(worklog.formattedDuration)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(accentColor.opacity(0.16), in: Capsule())
            }

            Text(worklog.displayTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(worklog.startDate) · \(worklog.formattedTimeRange)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let desc = worklog.description, !desc.isEmpty {
                Divider()
                Text(desc)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Divider()
            HStack(spacing: 6) {
                if canEdit {
                    Button {
                        isPopoverPresented = false
                        onEdit()
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        isPopoverPresented = false
                        onCopy()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Duplicate worklog so you can drag it elsewhere")
                }

                if let issue = worklog.issue {
                    Button {
                        isPopoverPresented = false
                        onOpenTicket(issue)
                    } label: {
                        Label("Ticket", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                        Button("Browser") {
                            NSWorkspace.shared.open(browseURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Spacer()

                if canEdit {
                    Button(role: .destructive) {
                        isPopoverPresented = false
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Delete worklog")
                }
            }
        }
        .padding(14)
        .frame(width: 360)
    }
}

// MARK: - Jira Activity & Company Calendar Suggestion Card

struct TempoSuggestionCardView: View {
    let suggestion: TempoSuggestion
    let cardHeight: CGFloat
    let baseURL: URL
    let canLogTime: Bool
    @Binding var isPopoverPresented: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void
    let onLogTime: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    private var accentColor: Color {
        suggestion.isCalendarEvent ? TempoStyle.calendarRed : TempoStyle.jiraBlue
    }

    private var iconName: String {
        suggestion.isCalendarEvent ? "calendar" : "diamond.fill"
    }

    private var browseURL: URL? {
        guard suggestion.hasLinkedIssue else { return nil }
        return baseURL.appendingPathComponent("browse").appendingPathComponent(suggestion.displayKey)
    }

    private var tooltipText: String {
        let header: String
        if suggestion.isCalendarEvent {
            header = suggestion.hasLinkedIssue
                ? "Calendar · \(suggestion.displayTitle) (\(suggestion.displayKey))"
                : "Calendar · \(suggestion.displayTitle)"
        } else {
            header = "Suggested · \(suggestion.displayKey) — \(suggestion.displayTitle)"
        }
        return [
            header,
            "\(suggestion.formattedTimeRange) (\(suggestion.formattedDuration))",
            suggestion.reasonSummary
        ].joined(separator: "\n")
    }

    var body: some View {
        let footerKey = suggestion.hasLinkedIssue
            ? suggestion.displayKey
            : (suggestion.isCalendarEvent ? "Calendar" : suggestion.displayKey)

        Button {
            isPopoverPresented = true
        } label: {
            TempoCalendarCardShell(
                title: suggestion.displayTitle,
                subtitle: suggestion.reasonSummary,
                showsSubtitle: cardHeight >= metrics.pt(76),
                issueKey: footerKey,
                durationText: suggestion.formattedDuration,
                durationIsPrimary: false,
                titleOpacity: 0.92,
                cardHeight: cardHeight,
                stripeColor: accentColor.opacity(0.88),
                backgroundColor: isHovered ? accentColor.opacity(0.14) : accentColor.opacity(0.08),
                borderColor: isHovered || isPopoverPresented ? accentColor.opacity(0.75) : accentColor.opacity(0.42),
                borderStyle: StrokeStyle(
                    lineWidth: isHovered || isPopoverPresented ? 1.2 : 0.9,
                    dash: suggestion.isCalendarEvent ? [] : [4, 3]
                )
            ) {
                Image(systemName: iconName)
                    .font(metrics.font(9.5, weight: .semibold))
                    .foregroundStyle(accentColor)
            } footerIcon: {
                Image(systemName: iconName)
                    .font(metrics.font(9, weight: .semibold))
                    .foregroundStyle(accentColor)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(tooltipText)
        .popover(isPresented: $isPopoverPresented, arrowEdge: .trailing) {
            suggestionDetailPopover
        }
        .contextMenu {
            if canLogTime {
                Button("Log Time…") {
                    isPopoverPresented = false
                    onLogTime()
                }
                if suggestion.hasLinkedIssue {
                    Divider()
                }
            }
            if suggestion.hasLinkedIssue {
                Button("Open \(suggestion.displayKey) in Tab") {
                    onOpenTicket(suggestion.issue)
                }
                Button("Copy Issue Key") {
                    copyTextToPasteboard(suggestion.displayKey)
                }
                if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                    Button("Open in Browser") {
                        NSWorkspace.shared.open(browseURL)
                    }
                }
            }
        }
    }

    private var suggestionDetailPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: iconName)
                        .font(.system(size: 9, weight: .semibold))
                    Text(suggestion.isCalendarEvent ? "Calendar" : "Suggested")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(accentColor.opacity(0.14), in: Capsule())

                if suggestion.hasLinkedIssue {
                    Text(suggestion.displayKey)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(suggestion.formattedDuration)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            Text(suggestion.displayTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(suggestion.startDate) · \(suggestion.formattedTimeRange)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if suggestion.isCalendarEvent, let calTitle = suggestion.calendarTitle, !calTitle.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(calTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if !suggestion.events.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Detected Jira Activity")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(suggestion.events.prefix(6)) { event in
                        HStack(spacing: 6) {
                            Text(Self.eventTimeFormatter.string(from: event.timestamp))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text(event.detail ?? event.kind.displayVerb)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                if canLogTime {
                    Button {
                        isPopoverPresented = false
                        onLogTime()
                    } label: {
                        Label("Log Time…", systemImage: "clock.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if suggestion.hasLinkedIssue {
                    Button {
                        isPopoverPresented = false
                        onOpenTicket(suggestion.issue)
                    } label: {
                        Label("Open Ticket", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                        Button("Browser") {
                            NSWorkspace.shared.open(browseURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    private static let eventTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}
