import JiraffeCore
import SwiftUI

private struct TempoDragRange: Equatable {
    let start: Int
    let end: Int
}

private struct TempoActiveResize: Equatable {
    let worklogID: Int64
    let start: Int
    let end: Int
}

// MARK: - Single Day Column (Zero GeometryReaders, Isolated Hover/Drag Overlay)

struct TempoDayGridColumn: View {
    let day: TempoDayColumn
    let positionedEntries: [TempoPositionedEntry]
    let columnWidth: CGFloat
    let isToday: Bool
    let isMoveDropTarget: Bool
    let movingWorklogID: Int64?
    let canLogTime: Bool
    let hourHeight: CGFloat
    let totalHeight: CGFloat
    let baseURL: URL
    let weekGridCoordinateSpace: String
    @Binding var selectedEntryID: String?
    let onOpenTicket: (TempoIssueSummary) -> Void
    let onSelectTimeRange: (Int, Int) -> Void
    let onLogSuggestion: (TempoSuggestion) -> Void
    let onDeleteWorklog: (TempoWorklog) -> Void
    let onEditWorklog: (TempoWorklog) -> Void
    let onCopyWorklog: (TempoWorklog) -> Void
    let onResizeWorklog: (TempoWorklog, Int, Int) -> Void
    let onMoveDragChanged: (TempoWorklog, CGPoint, CGPoint) -> Void
    let onMoveDragEnded: () -> Void
    let isFavoriteIssue: (String) -> Bool
    let onToggleFavoriteIssue: (TempoIssueSummary) -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var activeResize: TempoActiveResize?

    private var columnCoordinateSpaceName: String {
        "tempo-day-column-\(day.dateKey)"
    }

    private func floorQuarterHourSeconds(for y: CGFloat) -> Int {
        let raw = Int((y / hourHeight) * 3600.0)
        let floored = (max(0, raw) / 900) * 900
        return max(0, min(85_500, floored))
    }

    private func ceilQuarterHourSeconds(for y: CGFloat) -> Int {
        let raw = Int((y / hourHeight) * 3600.0)
        let ceiled = ((max(0, raw) + 899) / 900) * 900
        return max(900, min(86_400, ceiled))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Column surface tint (background grid lines sit behind the HStack in TempoWeekView)
            if isMoveDropTarget {
                Color.accentColor.opacity(0.07)
            } else if isToday {
                Color.accentColor.opacity(0.03)
            } else if day.isNonWorkingDay {
                Color.primary.opacity(0.025)
            } else {
                Color.clear
            }

            // Isolated empty-space hover & drag-to-log overlay so pointer movement never invalidates cards
            if canLogTime {
                TempoEmptySlotInteractionOverlay(
                    columnWidth: columnWidth,
                    hourHeight: hourHeight,
                    suppressHoverIndicator: activeResize != nil || movingWorklogID != nil,
                    onSelectTimeRange: onSelectTimeRange
                )
            }

            // Live current-time indicator line on today's column (updates once per minute)
            if isToday {
                TempoCurrentTimeLine(width: columnWidth, hourHeight: hourHeight)
            }

            // Worklogs + Jira Activity suggestion cards (pre-laid-out by TempoViewModel)
            ForEach(positionedEntries) { item in
                let liveResize: TempoActiveResize? = {
                    if case .worklog(let wl) = item.entry,
                       let current = activeResize,
                       current.worklogID == wl.id
                    {
                        return current
                    }
                    return nil
                }()
                let effectiveStart = liveResize?.start ?? item.entry.startTimeSeconds
                let effectiveDuration = liveResize.map { max(900, $0.end - $0.start) } ?? item.entry.durationSeconds
                let y = CGFloat(effectiveStart) / 3600.0 * hourHeight
                let rawHeight = CGFloat(effectiveDuration) / 3600.0 * hourHeight
                let cardHeight = max(metrics.pt(22), rawHeight - 2)
                let horizontalPadding: CGFloat = 3
                let columnGap: CGFloat = 3
                let usableWidth = max(20, columnWidth - horizontalPadding * 2)
                let colCount = CGFloat(item.columnCount)
                let cardWidth = max(16, (usableWidth - columnGap * (colCount - 1)) / colCount)
                let x = horizontalPadding + CGFloat(item.columnIndex) * (cardWidth + columnGap)
                let popoverBinding = Binding<Bool>(
                    get: { selectedEntryID == item.id },
                    set: { presented in
                        if presented {
                            selectedEntryID = item.id
                        } else if selectedEntryID == item.id {
                            selectedEntryID = nil
                        }
                    }
                )

                Group {
                    switch item.entry {
                    case .worklog(let worklog):
                        TempoWorklogCardView(
                            worklog: worklog,
                            cardHeight: cardHeight,
                            baseURL: baseURL,
                            canEdit: canLogTime,
                            isBeingMoved: movingWorklogID == worklog.id,
                            columnCoordinateSpaceName: columnCoordinateSpaceName,
                            weekGridCoordinateSpaceName: weekGridCoordinateSpace,
                            liveResizeDurationSeconds: liveResize.map { max(900, $0.end - $0.start) },
                            liveResizeRangeText: liveResize.map {
                                "\(TempoDurationFormatter.formatClock(secondsFromMidnight: $0.start)) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: $0.end))"
                            },
                            isFavorite: isFavoriteIssue(worklog.displayKey),
                            isPopoverPresented: popoverBinding,
                            onOpenTicket: onOpenTicket,
                            onToggleFavorite: {
                                if let issue = worklog.issue {
                                    onToggleFavoriteIssue(issue)
                                }
                            },
                            onEdit: { onEditWorklog(worklog) },
                            onCopy: { onCopyWorklog(worklog) },
                            onDelete: { onDeleteWorklog(worklog) },
                            onMoveDragChanged: { startLoc, currLoc in
                                onMoveDragChanged(worklog, startLoc, currLoc)
                            },
                            onMoveDragEnded: {
                                onMoveDragEnded()
                            },
                            onResizeChanged: { edge, pointerY in
                                let clampedStart: Int
                                let clampedEnd: Int
                                let worklogStart = Int(worklog.startTimeSeconds)
                                switch edge {
                                case .bottom:
                                    clampedStart = worklogStart
                                    clampedEnd = max(
                                        worklogStart + 900,
                                        min(86_400, ceilQuarterHourSeconds(for: pointerY))
                                    )
                                case .top:
                                    clampedEnd = worklog.endTimeSeconds
                                    clampedStart = max(
                                        0,
                                        min(worklog.endTimeSeconds - 900, floorQuarterHourSeconds(for: pointerY))
                                    )
                                }
                                let next = TempoActiveResize(worklogID: worklog.id, start: clampedStart, end: clampedEnd)
                                guard activeResize != next else { return }
                                activeResize = next
                            },
                            onResizeEnded: {
                                guard let final = activeResize, final.worklogID == worklog.id else { return }
                                activeResize = nil
                                let newDuration = max(900, final.end - final.start)
                                if final.start != Int(worklog.startTimeSeconds) || newDuration != Int(worklog.timeSpentSeconds) {
                                    onResizeWorklog(worklog, final.start, newDuration)
                                }
                            }
                        )
                    case .suggestion(let suggestion):
                        TempoSuggestionCardView(
                            suggestion: suggestion,
                            cardHeight: cardHeight,
                            baseURL: baseURL,
                            canLogTime: canLogTime,
                            isPopoverPresented: popoverBinding,
                            onOpenTicket: onOpenTicket,
                            onLogTime: { onLogSuggestion(suggestion) }
                        )
                    }
                }
                .frame(width: cardWidth, height: cardHeight)
                .clipped()
                .offset(x: x, y: y + 1)
                .zIndex(liveResize != nil ? 50 : 1)
            }
        }
        .frame(width: columnWidth, height: totalHeight)
        .clipped()
        .coordinateSpace(name: columnCoordinateSpaceName)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(0.35))
                .frame(width: 1)
        }
    }
}

// MARK: - Isolated Empty-Slot Hover & Drag-to-Log Overlay

private struct TempoEmptySlotInteractionOverlay: View {
    let columnWidth: CGFloat
    let hourHeight: CGFloat
    let suppressHoverIndicator: Bool
    let onSelectTimeRange: (Int, Int) -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var hoveredQuarterSeconds: Int?
    @State private var dragRange: TempoDragRange?

    private func floorQuarterHourSeconds(for y: CGFloat) -> Int {
        let raw = Int((y / hourHeight) * 3600.0)
        let floored = (max(0, raw) / 900) * 900
        return max(0, min(85_500, floored))
    }

    private func ceilQuarterHourSeconds(for y: CGFloat) -> Int {
        let raw = Int((y / hourHeight) * 3600.0)
        let ceiled = ((max(0, raw) + 899) / 900) * 900
        return max(900, min(86_400, ceiled))
    }

    private func snappedSelectionRange(startY: CGFloat, currentY: CGFloat) -> TempoDragRange {
        if abs(currentY - startY) < 5 {
            let start = floorQuarterHourSeconds(for: startY)
            let end = min(86_400, start + 3600)
            return TempoDragRange(start: start, end: max(start + 900, end))
        }
        let start = floorQuarterHourSeconds(for: min(startY, currentY))
        let end = max(start + 900, ceilQuarterHourSeconds(for: max(startY, currentY)))
        return TempoDragRange(start: start, end: min(86_400, end))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let next = floorQuarterHourSeconds(for: location.y)
                        if hoveredQuarterSeconds != next {
                            hoveredQuarterSeconds = next
                        }
                    case .ended:
                        if hoveredQuarterSeconds != nil {
                            hoveredQuarterSeconds = nil
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            let next = snappedSelectionRange(startY: value.startLocation.y, currentY: value.location.y)
                            if dragRange != next {
                                dragRange = next
                            }
                        }
                        .onEnded { value in
                            let final = snappedSelectionRange(startY: value.startLocation.y, currentY: value.location.y)
                            dragRange = nil
                            onSelectTimeRange(final.start, max(900, final.end - final.start))
                        }
                )

            if dragRange == nil, !suppressHoverIndicator, let hovered = hoveredQuarterSeconds {
                hoverTimeIndicator(seconds: hovered)
            }

            if let selection = dragRange {
                dragSelectionOverlay(start: selection.start, end: selection.end)
            }
        }
    }

    private func hoverTimeIndicator(seconds: Int) -> some View {
        let y = CGFloat(seconds) / 3600.0 * hourHeight
        return ZStack {
            Rectangle()
                .fill(Color.accentColor.opacity(0.45))
                .frame(width: max(0, columnWidth - 2), height: 1)

            HStack(spacing: 3) {
                Text(TempoDurationFormatter.formatClock(secondsFromMidnight: seconds))
                    .font(metrics.font(9.5, weight: .semibold).monospacedDigit())
                Image(systemName: "plus")
                    .font(metrics.font(8.5, weight: .bold))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                Color(nsColor: .windowBackgroundColor).opacity(0.95),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 0.75)
            )
        }
        .frame(width: columnWidth, height: 16)
        .offset(y: y - 8)
        .allowsHitTesting(false)
    }

    private func dragSelectionOverlay(start: Int, end: Int) -> some View {
        let y = CGFloat(start) / 3600.0 * hourHeight
        let duration = max(900, end - start)
        let height = max(metrics.pt(22), CGFloat(duration) / 3600.0 * hourHeight - 2)
        let rangeLabel = "\(TempoDurationFormatter.formatClock(secondsFromMidnight: start)) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: end))"
        let durLabel = TempoDurationFormatter.format(seconds: duration)

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(rangeLabel)
                    .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(durLabel)
                    .font(metrics.font(10.5, weight: .bold).monospacedDigit())
                    .fixedSize()
            }
            .foregroundStyle(Color.white)
            if height >= metrics.pt(42) {
                Text("Release to log time")
                    .font(metrics.font(10))
                    .foregroundStyle(Color.white.opacity(0.82))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(width: max(16, columnWidth - 6), height: height, alignment: .topLeading)
        .background(
            Color.accentColor.opacity(0.32),
            in: RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)
        )
        .offset(x: 3, y: y + 1)
        .allowsHitTesting(false)
    }
}

// MARK: - Live Current-Time Line (Updates Once Per Minute)

private struct TempoCurrentTimeLine: View {
    let width: CGFloat
    let hourHeight: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let comps = Calendar.current.dateComponents([.hour, .minute], from: context.date)
            let seconds = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60
            let y = CGFloat(seconds) / 3600.0 * hourHeight

            HStack(spacing: 0) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .offset(x: -3)
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: max(0, width - 4), height: 1.5)
            }
            .offset(y: y - 3.5)
            .allowsHitTesting(false)
        }
    }
}
