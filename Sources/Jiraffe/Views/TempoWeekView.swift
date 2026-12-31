import AppKit
import JiraffeCore
import SwiftUI

enum TempoStyle {
    static let jiraBlue = Color(red: 0.22, green: 0.56, blue: 0.96)
    static let calendarRed = Color(red: 0.90, green: 0.30, blue: 0.28)
}

private struct ActiveWorklogMoveDrag: Equatable {
    let worklogID: Int64
    let worklog: TempoWorklog
    let sourceDayIndex: Int
    let grabOffsetY: CGFloat
    var targetDayIndex: Int
    var targetStartSeconds: Int
}

struct TempoWeekView: View {
    @Bindable var viewModel: TempoViewModel
    let knownTickets: [Ticket]
    let baseURL: URL
    @Binding var showSettingsSheet: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var selectedEntryID: String?
    @State private var logTimeDraft: TempoLogTimeDraft?
    @State private var activeMoveDrag: ActiveWorklogMoveDrag?
    @State private var actionErrorMessage: String?
    @State private var hasAutoScrolled = false

    private static let weekGridCoordinateSpace = "tempo-week-grid"

    private var hourHeight: CGFloat {
        metrics.pt(68)
    }

    private var timeGutterWidth: CGFloat {
        metrics.pt(56)
    }

    private var tempoWebURL: URL? {
        baseURL.appendingPathComponent("plugins/servlet/ac/io.tempo.jira/tempo-app")
    }

    var body: some View {
        let todayKey = TempoWeekMath.dateKey(for: Date())

        VStack(spacing: 0) {
            headerBar(todayKey: todayKey)

            Divider()

            if viewModel.isMissingTempoToken {
                missingTokenBanner
                Divider()
            } else if let error = actionErrorMessage ?? viewModel.errorMessage {
                errorBanner(error)
                Divider()
            }

            dayHeaderStrip(todayKey: todayKey)

            Divider()

            calendarScrollGrid(todayKey: todayKey)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Tempo")
        .navigationSubtitle(viewModel.weekRangeLabel)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ZoomToolbarBadge()

                if let url = tempoWebURL, JiraConfig.isAllowedExternalURL(url) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Open Tempo in Browser", systemImage: "safari")
                    }
                    .help("Open Tempo My Work in browser")
                }

                Button {
                    Task {
                        await viewModel.refresh(knownTickets: knownTickets)
                    }
                } label: {
                    if viewModel.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 16, height: 16)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.isLoading)
                .help("Refresh Tempo week (⌘R)")
            }
        }
        .task {
            await viewModel.loadIfNeeded(knownTickets: knownTickets)
        }
        .sheet(item: $logTimeDraft) { draft in
            TempoLogTimeSheet(
                draft: draft,
                viewModel: viewModel,
                knownTickets: knownTickets,
                onLogged: { _ in
                    actionErrorMessage = nil
                }
            )
        }
    }

    // MARK: - Header Bar

    private func headerBar(todayKey: String) -> some View {
        HStack(spacing: metrics.pt(14)) {
            if let user = viewModel.snapshot?.user {
                HStack(spacing: metrics.pt(8)) {
                    AvatarView(assignee: user, size: metrics.pt(26))
                    Text(user.displayName)
                        .font(metrics.font(14, weight: .semibold))
                        .lineLimit(1)
                }

                Divider()
                    .frame(height: metrics.pt(18))
            }

            HStack(spacing: metrics.pt(6)) {
                HStack(spacing: metrics.pt(6)) {
                    Image(systemName: "calendar")
                        .font(metrics.font(11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(viewModel.weekRangeLabel)
                        .font(metrics.font(12.5, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                }
                .padding(.horizontal, metrics.pt(10))
                .padding(.vertical, metrics.pt(5))
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
                )

                HStack(spacing: metrics.pt(2)) {
                    Button {
                        Task { await viewModel.previousWeek(knownTickets: knownTickets) }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(metrics.font(11, weight: .semibold))
                            .frame(width: metrics.pt(24), height: metrics.pt(24))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Previous week")

                    Button {
                        Task { await viewModel.nextWeek(knownTickets: knownTickets) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(metrics.font(11, weight: .semibold))
                            .frame(width: metrics.pt(24), height: metrics.pt(24))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Next week")
                }

                Button("Today") {
                    Task { await viewModel.goToToday(knownTickets: knownTickets) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isViewingCurrentWeek && viewModel.snapshot != nil)

                suggestionsToggleButton

                Button {
                    openLogTimeForDay(
                        viewModel.displayDays.first(where: { $0.dateKey == todayKey })
                            ?? viewModel.displayDays.first
                    )
                } label: {
                    HStack(spacing: metrics.pt(4)) {
                        Image(systemName: "plus")
                            .font(metrics.font(10.5, weight: .semibold))
                        Text("Log Time")
                            .font(metrics.font(11.5, weight: .semibold))
                    }
                    .padding(.horizontal, metrics.pt(9))
                    .padding(.vertical, metrics.pt(4))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.isMissingTempoToken)
                .help("Log time (or click and drag on any day column)")
            }

            Spacer(minLength: metrics.pt(8))

            if viewModel.isLoading {
                HStack(spacing: metrics.pt(6)) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading…")
                        .font(metrics.caption)
                        .foregroundStyle(.secondary)
                }
            }

            weekSummaryPill
        }
        .padding(.horizontal, metrics.pt(16))
        .padding(.vertical, metrics.pt(10))
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.65))
    }

    private var suggestionsToggleButton: some View {
        let isOn = viewModel.showSuggestions
        let isLoadingSuggestions = viewModel.isLoadingSuggestions
        let suggestedTotal = viewModel.totalSuggestedSeconds

        return Button {
            viewModel.showSuggestions.toggle()
        } label: {
            HStack(spacing: metrics.pt(5)) {
                if isLoadingSuggestions {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "diamond.fill")
                        .font(metrics.font(9.5, weight: .semibold))
                        .foregroundStyle(isOn ? TempoStyle.jiraBlue : .secondary)
                }
                Text(isLoadingSuggestions ? "Loading suggestions…" : "Suggestions")
                    .font(metrics.font(11.5, weight: .medium))
                    .foregroundStyle(isLoadingSuggestions ? .secondary : .primary)
                if !isLoadingSuggestions && suggestedTotal > 0 {
                    Text(TempoDurationFormatter.format(seconds: suggestedTotal))
                        .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isOn ? TempoStyle.jiraBlue : .secondary)
                }
            }
            .padding(.horizontal, metrics.pt(8))
            .padding(.vertical, metrics.pt(4))
            .background(
                isOn ? TempoStyle.jiraBlue.opacity(0.13) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                    .strokeBorder(
                        isOn ? TempoStyle.jiraBlue.opacity(0.45) : Color(nsColor: .separatorColor).opacity(0.5),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(
            isLoadingSuggestions
                ? "Fetching Jira activity suggestions…"
                : (isOn ? "Hide Jira activity suggestions" : "Show Jira activity suggestions")
        )
    }

    private var weekSummaryPill: some View {
        let logged = viewModel.totalLoggedSeconds
        let required = viewModel.totalRequiredSeconds
        let progress: Double = required > 0 ? min(1.0, Double(logged) / Double(required)) : (logged > 0 ? 1.0 : 0.0)
        let barColor: Color = (required > 0 && logged >= required)
            ? .green
            : (logged > 0 ? Color.accentColor : Color.secondary.opacity(0.35))
        let pillBarWidth = metrics.pt(116)

        return VStack(alignment: .trailing, spacing: metrics.pt(4)) {
            HStack(spacing: metrics.pt(4)) {
                Text("Week:")
                    .font(metrics.font(11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(TempoDurationFormatter.format(seconds: logged)) of \(TempoDurationFormatter.format(seconds: required))")
                    .font(metrics.font(11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(barColor)
                    .frame(width: max(progress > 0 ? 4 : 0, pillBarWidth * progress))
            }
            .frame(width: pillBarWidth, height: metrics.pt(4))
        }
        .padding(.horizontal, metrics.pt(10))
        .padding(.vertical, metrics.pt(5))
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        )
    }

    // MARK: - Banners

    private var missingTokenBanner: some View {
        HStack(spacing: metrics.pt(10)) {
            Image(systemName: "key.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Tempo API token required")
                    .font(metrics.font(12, weight: .semibold))
                Text("Add TEMPO_API_TOKEN to your local .env file or configure it in Settings to load your logged work.")
                    .font(metrics.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Settings…") {
                showSettingsSheet = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, metrics.pt(16))
        .padding(.vertical, metrics.pt(10))
        .background(Color.orange.opacity(0.10))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: metrics.pt(10)) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(metrics.callout)
                .lineLimit(2)
            Spacer()
            Button("Retry") {
                Task { await viewModel.refresh(knownTickets: knownTickets) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, metrics.pt(16))
        .padding(.vertical, metrics.pt(8))
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Sticky Day Header Strip

    private func dayHeaderStrip(todayKey: String) -> some View {
        let days = viewModel.displayDays
        let showSuggestionRow = viewModel.showSuggestions && viewModel.hasSuggestionsInCurrentWeek

        return HStack(spacing: 0) {
            Color.clear
                .frame(width: timeGutterWidth, height: 1)

            ForEach(days) { day in
                let isToday = day.dateKey == todayKey
                let progress: Double = day.requiredSeconds > 0
                    ? min(1.0, Double(day.loggedSeconds) / Double(day.requiredSeconds))
                    : (day.loggedSeconds > 0 ? 1.0 : 0.0)
                let barColor: Color = (day.requiredSeconds > 0 && day.loggedSeconds >= Int(day.requiredSeconds))
                    ? .green
                    : (day.loggedSeconds > 0 ? Color.accentColor : Color.clear)

                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: metrics.pt(3)) {
                        HStack(spacing: metrics.pt(3)) {
                            Text(weekdayShort(day.date))
                                .font(metrics.font(11.5, weight: .semibold))
                                .foregroundStyle(isToday ? Color.accentColor : (day.isNonWorkingDay ? .secondary : .primary))
                                .fixedSize()

                            Text(dayNumber(day.date))
                                .font(metrics.font(11.5, weight: isToday ? .bold : .regular).monospacedDigit())
                                .foregroundStyle(isToday ? Color.white : .secondary)
                                .padding(.horizontal, isToday ? metrics.pt(5) : 0)
                                .padding(.vertical, isToday ? metrics.pt(1) : 0)
                                .background(
                                    isToday ? Color.accentColor : Color.clear,
                                    in: Capsule()
                                )
                                .fixedSize()
                        }
                        .fixedSize()

                        Spacer(minLength: metrics.pt(3))

                        Text("\(TempoDurationFormatter.format(seconds: day.loggedSeconds)) of \(TempoDurationFormatter.format(seconds: Int(day.requiredSeconds)))")
                            .font(metrics.font(10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(day.loggedSeconds > 0 ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        Button {
                            openLogTimeForDay(day)
                        } label: {
                            Image(systemName: "plus")
                                .font(metrics.font(9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: metrics.pt(16), height: metrics.pt(16))
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isMissingTempoToken)
                        .help("Log time on \(weekdayShort(day.date)) \(dayNumber(day.date))")
                    }
                    .padding(.horizontal, metrics.pt(6))
                    .padding(.vertical, metrics.pt(8))

                    // Thin day completion progress bar (scaleEffect eliminates 7 GeometryReaders)
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor).opacity(0.22))
                        if progress > 0 {
                            Rectangle()
                                .fill(barColor)
                                .scaleEffect(x: progress, y: 1, anchor: .leading)
                        }
                    }
                    .frame(height: 2.5)

                    if showSuggestionRow {
                        HStack(spacing: metrics.pt(4)) {
                            if day.suggestedSeconds > 0 {
                                Image(systemName: "diamond.fill")
                                    .font(metrics.font(8, weight: .semibold))
                                    .foregroundStyle(TempoStyle.jiraBlue)
                                Text("Suggested (\(TempoDurationFormatter.format(seconds: day.suggestedSeconds)))")
                                    .font(metrics.font(10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            } else {
                                Text(" ")
                                    .font(metrics.font(10.5))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, metrics.pt(6))
                        .padding(.vertical, metrics.pt(4))
                        .background(
                            day.suggestedSeconds > 0
                                ? TempoStyle.jiraBlue.opacity(0.07)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: metrics.pt(4), style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: metrics.pt(4), style: .continuous)
                                .strokeBorder(
                                    day.suggestedSeconds > 0 ? TempoStyle.jiraBlue.opacity(0.24) : Color.clear,
                                    style: StrokeStyle(lineWidth: 0.75, dash: [3, 2])
                                )
                        )
                        .padding(.horizontal, metrics.pt(5))
                        .padding(.vertical, metrics.pt(4))
                    }
                }
                .frame(maxWidth: .infinity)
                .background(
                    isToday
                        ? Color.accentColor.opacity(0.06)
                        : (day.isNonWorkingDay ? Color.primary.opacity(0.025) : Color.clear)
                )
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor).opacity(0.35))
                        .frame(width: 1)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.45))
    }

    // MARK: - Scrollable 24-Hour Calendar Grid

    private func calendarScrollGrid(todayKey: String) -> some View {
        let days = viewModel.displayDays
        let totalHeight = hourHeight * 24

        return ScrollViewReader { scrollProxy in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    // Left time axis gutter
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            ZStack(alignment: .topTrailing) {
                                Color.clear
                                Text(String(format: "%02d:00", hour))
                                    .font(metrics.font(10.5, weight: .regular).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, metrics.pt(8))
                                    .padding(.top, metrics.pt(2))
                            }
                            .frame(width: timeGutterWidth, height: hourHeight)
                            .id("tempo-hour-\(hour)")
                        }
                    }

                    // 7 day columns in a shared coordinate space with one batched background Canvas
                    GeometryReader { gridGeo in
                        let gridWidth = max(1, gridGeo.size.width)
                        let dayColumnWidth = gridWidth / CGFloat(max(1, days.count))

                        ZStack(alignment: .topLeading) {
                            // Single Equatable background Canvas (3 batched Path strokes instead of 679 per-column strokes)
                            TempoGridLinesBackground(hourHeight: hourHeight)
                                .equatable()
                                .frame(width: gridWidth, height: totalHeight)
                                .allowsHitTesting(false)

                            HStack(alignment: .top, spacing: 0) {
                                ForEach(Array(days.enumerated()), id: \.element.id) { dayIdx, day in
                                    TempoDayGridColumn(
                                        day: day,
                                        positionedEntries: viewModel.positionedEntries(forDayKey: day.dateKey),
                                        columnWidth: dayColumnWidth,
                                        isToday: day.dateKey == todayKey,
                                        isMoveDropTarget: activeMoveDrag?.targetDayIndex == dayIdx,
                                        movingWorklogID: activeMoveDrag?.worklogID,
                                        canLogTime: !viewModel.isMissingTempoToken,
                                        hourHeight: hourHeight,
                                        totalHeight: totalHeight,
                                        baseURL: baseURL,
                                        weekGridCoordinateSpace: Self.weekGridCoordinateSpace,
                                        selectedEntryID: $selectedEntryID,
                                        onOpenTicket: onOpenTicket,
                                        onSelectTimeRange: { startSeconds, durationSeconds in
                                            selectedEntryID = nil
                                            logTimeDraft = TempoLogTimeDraft(
                                                date: day.date,
                                                startTimeSeconds: startSeconds,
                                                durationSeconds: durationSeconds
                                            )
                                        },
                                        onLogSuggestion: { suggestion in
                                            selectedEntryID = nil
                                            logTimeDraft = TempoLogTimeDraft(
                                                date: day.date,
                                                startTimeSeconds: Int(suggestion.startTimeSeconds),
                                                durationSeconds: Int(suggestion.durationSeconds),
                                                preselectedIssue: suggestion.hasLinkedIssue ? suggestion.issue : nil,
                                                initialDescription: suggestion.isCalendarEvent
                                                    ? suggestion.displayTitle
                                                    : suggestion.reasonSummary
                                            )
                                        },
                                        onDeleteWorklog: { worklog in
                                            runWorklogMutation {
                                                try await viewModel.deleteWorklog(worklog)
                                            }
                                        },
                                        onEditWorklog: { worklog in
                                            selectedEntryID = nil
                                            logTimeDraft = TempoLogTimeDraft(
                                                date: day.date,
                                                startTimeSeconds: Int(worklog.startTimeSeconds),
                                                durationSeconds: Int(worklog.timeSpentSeconds),
                                                preselectedIssue: worklog.issue ?? TempoIssueSummary(
                                                    id: worklog.issueId,
                                                    key: worklog.displayKey,
                                                    summary: worklog.displayTitle,
                                                    issueTypeName: worklog.issueTypeName,
                                                    statusName: nil
                                                ),
                                                initialDescription: worklog.description ?? "",
                                                editingWorklog: worklog
                                            )
                                        },
                                        onCopyWorklog: { worklog in
                                            selectedEntryID = nil
                                            runWorklogMutation {
                                                _ = try await viewModel.duplicateWorklog(worklog)
                                            }
                                        },
                                        onResizeWorklog: { worklog, newStart, newDuration in
                                            runWorklogMutation {
                                                _ = try await viewModel.updateWorklog(
                                                    worklog,
                                                    date: nil,
                                                    startTimeSeconds: newStart,
                                                    timeSpentSeconds: newDuration,
                                                    description: worklog.description
                                                )
                                            }
                                        },
                                        onMoveDragChanged: { worklog, startLocation, currentLocation in
                                            if selectedEntryID != nil {
                                                selectedEntryID = nil
                                            }
                                            let cardTopY = CGFloat(worklog.startTimeSeconds) / 3600.0 * hourHeight
                                            let grabOffsetY: CGFloat
                                            if let existing = activeMoveDrag, existing.worklogID == worklog.id {
                                                grabOffsetY = existing.grabOffsetY
                                            } else {
                                                grabOffsetY = startLocation.y - cardTopY
                                            }
                                            let snapped = TempoWeekMath.snapMovedWorklog(
                                                pointerX: Double(currentLocation.x),
                                                pointerY: Double(currentLocation.y),
                                                grabOffsetY: Double(grabOffsetY),
                                                durationSeconds: Int(worklog.timeSpentSeconds),
                                                hourHeight: Double(hourHeight),
                                                gridWidth: Double(gridWidth),
                                                dayCount: days.count
                                            )
                                            let next = ActiveWorklogMoveDrag(
                                                worklogID: worklog.id,
                                                worklog: worklog,
                                                sourceDayIndex: dayIdx,
                                                grabOffsetY: grabOffsetY,
                                                targetDayIndex: snapped.dayIndex,
                                                targetStartSeconds: snapped.startTimeSeconds
                                            )
                                            // Avoid full-week re-renders when pointer moves inside the same 15m slot
                                            guard activeMoveDrag != next else { return }
                                            activeMoveDrag = next
                                        },
                                        onMoveDragEnded: {
                                            guard let drag = activeMoveDrag else { return }
                                            activeMoveDrag = nil
                                            guard days.indices.contains(drag.targetDayIndex) else { return }
                                            let destinationDay = days[drag.targetDayIndex]
                                            let didMoveDay = destinationDay.dateKey != drag.worklog.startDate
                                            let didMoveTime = drag.targetStartSeconds != Int(drag.worklog.startTimeSeconds)
                                            if didMoveDay || didMoveTime {
                                                runWorklogMutation {
                                                    _ = try await viewModel.updateWorklog(
                                                        drag.worklog,
                                                        date: destinationDay.date,
                                                        startTimeSeconds: drag.targetStartSeconds,
                                                        timeSpentSeconds: Int(drag.worklog.timeSpentSeconds),
                                                        description: drag.worklog.description
                                                    )
                                                }
                                            }
                                        },
                                        isFavoriteIssue: { key in
                                            viewModel.isFavoriteIssue(key: key)
                                        },
                                        onToggleFavoriteIssue: { issue in
                                            viewModel.toggleFavoriteIssue(issue)
                                        }
                                    )
                                    .frame(width: dayColumnWidth)
                                }
                            }

                            // Floating ghost preview while dragging a worklog within or across days
                            if let drag = activeMoveDrag, days.indices.contains(drag.targetDayIndex) {
                                moveDragGhostCard(
                                    drag: drag,
                                    destinationDay: days[drag.targetDayIndex],
                                    dayColumnWidth: dayColumnWidth
                                )
                                .zIndex(100)
                                .allowsHitTesting(false)
                            }
                        }
                        .coordinateSpace(name: Self.weekGridCoordinateSpace)
                    }
                    .frame(height: totalHeight)
                }
                .padding(.bottom, metrics.pt(16))
            }
            .onAppear {
                scrollToStartHour(using: scrollProxy)
            }
            .onChange(of: viewModel.snapshot?.weekStart) { _, _ in
                if !hasAutoScrolled {
                    scrollToStartHour(using: scrollProxy)
                }
            }
        }
    }

    private func scrollToStartHour(using scrollProxy: ScrollViewProxy) {
        let loggedHours = viewModel.displayDays
            .flatMap(\.worklogs)
            .map { Int($0.startTimeSeconds) / 3600 }
        let suggestionHours = viewModel.showSuggestions
            ? viewModel.displayDays.flatMap(\.suggestions).map { Int($0.startTimeSeconds) / 3600 }
            : []
        let earliestHour = (loggedHours + suggestionHours).min()
        let targetHour: Int
        if let earliest = earliestHour, earliest < 7 {
            targetHour = max(0, earliest)
        } else {
            targetHour = 7
        }
        hasAutoScrolled = true
        DispatchQueue.main.async {
            scrollProxy.scrollTo("tempo-hour-\(targetHour)", anchor: .top)
        }
    }

    private func openLogTimeForDay(_ day: TempoDayColumn?) {
        let targetDate = day?.date ?? Date()
        let nextStart: Int
        if let lastEnd = day?.worklogs.map(\.endTimeSeconds).max(), lastEnd < 23 * 3600 {
            nextStart = (lastEnd / 900) * 900
        } else {
            nextStart = 9 * 3600
        }
        selectedEntryID = nil
        logTimeDraft = TempoLogTimeDraft(
            date: targetDate,
            startTimeSeconds: nextStart,
            durationSeconds: 3600
        )
    }

    private func runWorklogMutation(_ operation: @escaping () async throws -> Void) {
        Task {
            do {
                try await operation()
                actionErrorMessage = nil
            } catch {
                actionErrorMessage = (error as? JiraffeError)?.localizedErrorMessage ?? error.localizedDescription
            }
        }
    }

    private func moveDragGhostCard(
        drag: ActiveWorklogMoveDrag,
        destinationDay: TempoDayColumn,
        dayColumnWidth: CGFloat
    ) -> some View {
        let y = CGFloat(drag.targetStartSeconds) / 3600.0 * hourHeight
        let rawHeight = CGFloat(drag.worklog.timeSpentSeconds) / 3600.0 * hourHeight
        let cardHeight = max(metrics.pt(22), rawHeight - 2)
        let cardWidth = max(20, dayColumnWidth - 6)
        let x = CGFloat(drag.targetDayIndex) * dayColumnWidth + 3
        let endSeconds = min(86_400, drag.targetStartSeconds + Int(drag.worklog.timeSpentSeconds))
        let timeLabel = "\(TempoDurationFormatter.formatClock(secondsFromMidnight: drag.targetStartSeconds)) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: endSeconds))"
        let headerBadge = drag.targetDayIndex != drag.sourceDayIndex
            ? "\(weekdayShort(destinationDay.date)) \(dayNumber(destinationDay.date)) · \(timeLabel)"
            : timeLabel

        return VStack(alignment: .leading, spacing: metrics.pt(2)) {
            HStack(spacing: 4) {
                Text(headerBadge)
                    .font(metrics.font(9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor, in: Capsule())
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(drag.worklog.formattedDuration)
                    .font(metrics.font(10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .fixedSize()
            }

            if cardHeight >= metrics.pt(40) {
                Text(drag.worklog.displayTitle)
                    .font(metrics.font(11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(4))
        .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.95),
            in: RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.32), radius: 8, x: 0, y: 3)
        .offset(x: x, y: y + 1)
    }

    private func weekdayShort(_ date: Date) -> String {
        Self.weekdayFormatter.string(from: date)
    }

    private func dayNumber(_ date: Date) -> String {
        Self.dayNumberFormatter.string(from: date)
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE"
        return f
    }()

    private static let dayNumberFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd"
        return f
    }()
}

// MARK: - Single Batched Background Grid Canvas (3 Paths total across all 7 days)

private struct TempoGridLinesBackground: View, Equatable {
    let hourHeight: CGFloat

    var body: some View {
        Canvas { context, size in
            var hourPath = Path()
            var halfPath = Path()
            var quarterPath = Path()

            for hour in 0...24 {
                let y = CGFloat(hour) * hourHeight
                hourPath.move(to: CGPoint(x: 0, y: y))
                hourPath.addLine(to: CGPoint(x: size.width, y: y))

                if hour < 24 {
                    let q1 = y + hourHeight * 0.25
                    let half = y + hourHeight * 0.50
                    let q3 = y + hourHeight * 0.75

                    quarterPath.move(to: CGPoint(x: 0, y: q1))
                    quarterPath.addLine(to: CGPoint(x: size.width, y: q1))
                    quarterPath.move(to: CGPoint(x: 0, y: q3))
                    quarterPath.addLine(to: CGPoint(x: size.width, y: q3))

                    halfPath.move(to: CGPoint(x: 0, y: half))
                    halfPath.addLine(to: CGPoint(x: size.width, y: half))
                }
            }

            context.stroke(hourPath, with: .color(Color(nsColor: .separatorColor).opacity(0.45)), lineWidth: 1)
            context.stroke(halfPath, with: .color(Color(nsColor: .separatorColor).opacity(0.18)), lineWidth: 0.75)
            context.stroke(quarterPath, with: .color(Color(nsColor: .separatorColor).opacity(0.08)), lineWidth: 0.5)
        }
    }
}
