import AppKit
import JiraffeCore
import SwiftUI

private struct ActiveWorklogMoveDrag {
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

    @Environment(ZoomController.self) private var zoomController
    @State private var selectedEntryID: String?
    @State private var logTimeDraft: TempoLogTimeDraft?
    @State private var activeMoveDrag: ActiveWorklogMoveDrag?
    @State private var actionErrorMessage: String?
    @State private var hasAutoScrolled = false

    private static let weekGridCoordinateSpace = "tempo-week-grid"

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var hourHeight: CGFloat {
        metrics.pt(68)
    }

    private var timeGutterWidth: CGFloat {
        metrics.pt(56)
    }

    private var todayKey: String {
        TempoWeekMath.dateKey(for: Date())
    }

    private var tempoWebURL: URL? {
        JiraConfig(baseURL: baseURL, apiToken: "").tempoWebURL
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

            if viewModel.isMissingTempoToken {
                missingTokenBanner
                Divider()
            } else if let error = actionErrorMessage ?? viewModel.errorMessage {
                errorBanner(error)
                Divider()
            }

            dayHeaderStrip

            Divider()

            calendarScrollGrid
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

    private var headerBar: some View {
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
        let jiraBlue = Color(red: 0.22, green: 0.56, blue: 0.96)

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
                        .foregroundStyle(isOn ? jiraBlue : .secondary)
                }
                Text(isLoadingSuggestions ? "Loading suggestions…" : "Suggestions")
                    .font(metrics.font(11.5, weight: .medium))
                    .foregroundStyle(isLoadingSuggestions ? .secondary : .primary)
                if !isLoadingSuggestions && suggestedTotal > 0 {
                    Text(TempoDurationFormatter.format(seconds: suggestedTotal))
                        .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isOn ? jiraBlue : .secondary)
                }
            }
            .padding(.horizontal, metrics.pt(8))
            .padding(.vertical, metrics.pt(4))
            .background(
                isOn ? jiraBlue.opacity(0.13) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                    .strokeBorder(
                        isOn ? jiraBlue.opacity(0.45) : Color(nsColor: .separatorColor).opacity(0.5),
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

        return VStack(alignment: .trailing, spacing: metrics.pt(4)) {
            HStack(spacing: metrics.pt(4)) {
                Text("Week:")
                    .font(metrics.font(11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("\(TempoDurationFormatter.format(seconds: logged)) of \(TempoDurationFormatter.format(seconds: required))")
                    .font(metrics.font(11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(progress > 0 ? 4 : 0, geo.size.width * progress))
                }
            }
            .frame(width: metrics.pt(116), height: metrics.pt(4))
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

    private var dayHeaderStrip: some View {
        let days = viewModel.displayDays
        let showSuggestionRow = viewModel.showSuggestions && viewModel.hasSuggestionsInCurrentWeek
        let jiraBlue = Color(red: 0.22, green: 0.56, blue: 0.96)

        return HStack(spacing: 0) {
            Color.clear
                .frame(width: timeGutterWidth, height: 1)

            ForEach(Array(days.enumerated()), id: \.element.id) { idx, day in
                let isToday = day.dateKey == todayKey
                let progress: Double = day.requiredSeconds > 0
                    ? min(1.0, Double(day.loggedSeconds) / Double(day.requiredSeconds))
                    : (day.loggedSeconds > 0 ? 1.0 : 0.0)
                let barColor: Color = (day.requiredSeconds > 0 && day.loggedSeconds >= day.requiredSeconds)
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

                        Text("\(TempoDurationFormatter.format(seconds: day.loggedSeconds)) of \(TempoDurationFormatter.format(seconds: day.requiredSeconds))")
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

                    // Thin day completion progress bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color(nsColor: .separatorColor).opacity(0.22))
                            if progress > 0 {
                                Rectangle()
                                    .fill(barColor)
                                    .frame(width: geo.size.width * progress)
                            }
                        }
                    }
                    .frame(height: 2.5)

                    if showSuggestionRow {
                        HStack(spacing: metrics.pt(4)) {
                            if day.suggestedSeconds > 0 {
                                Image(systemName: "diamond.fill")
                                    .font(metrics.font(8, weight: .semibold))
                                    .foregroundStyle(jiraBlue)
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
                                ? jiraBlue.opacity(0.07)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: metrics.pt(4), style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: metrics.pt(4), style: .continuous)
                                .strokeBorder(
                                    day.suggestedSeconds > 0 ? jiraBlue.opacity(0.24) : Color.clear,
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
                    if idx >= 0 {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor).opacity(0.35))
                            .frame(width: 1)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.45))
    }

    // MARK: - Scrollable 24-Hour Calendar Grid

    private var calendarScrollGrid: some View {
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

                    // 7 day columns in a shared coordinate space for same-day and cross-day worklog dragging
                    GeometryReader { gridGeo in
                        let gridWidth = max(1, gridGeo.size.width)
                        let dayColumnWidth = gridWidth / CGFloat(max(1, days.count))

                        ZStack(alignment: .topLeading) {
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(Array(days.enumerated()), id: \.element.id) { dayIdx, day in
                                    TempoDayGridColumn(
                                        day: day,
                                        isToday: day.dateKey == todayKey,
                                        isMoveDropTarget: activeMoveDrag?.targetDayIndex == dayIdx,
                                        movingWorklogID: activeMoveDrag?.worklog.id,
                                        showSuggestions: viewModel.showSuggestions,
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
                                                startTimeSeconds: suggestion.startTimeSeconds,
                                                durationSeconds: suggestion.durationSeconds,
                                                preselectedIssue: suggestion.issue,
                                                initialDescription: suggestion.reasonSummary
                                            )
                                        },
                                        onDeleteWorklog: { worklog in
                                            deleteWorklog(worklog)
                                        },
                                        onEditWorklog: { worklog in
                                            selectedEntryID = nil
                                            logTimeDraft = TempoLogTimeDraft(
                                                date: day.date,
                                                startTimeSeconds: worklog.startTimeSeconds,
                                                durationSeconds: worklog.timeSpentSeconds,
                                                preselectedIssue: worklog.issue ?? TempoIssueSummary(
                                                    id: worklog.issueId,
                                                    key: worklog.displayKey,
                                                    summary: worklog.displayTitle,
                                                    issueTypeName: worklog.issueTypeName
                                                ),
                                                initialDescription: worklog.description ?? "",
                                                editingWorklog: worklog
                                            )
                                        },
                                        onResizeWorklog: { worklog, newStart, newDuration in
                                            resizeWorklog(worklog, startTimeSeconds: newStart, durationSeconds: newDuration)
                                        },
                                        onMoveDragChanged: { worklog, startLocation, currentLocation in
                                            selectedEntryID = nil
                                            let cardTopY = CGFloat(worklog.startTimeSeconds) / 3600.0 * hourHeight
                                            let grabOffsetY: CGFloat
                                            if let existing = activeMoveDrag, existing.worklog.id == worklog.id {
                                                grabOffsetY = existing.grabOffsetY
                                            } else {
                                                grabOffsetY = startLocation.y - cardTopY
                                            }
                                            let snapped = TempoWeekMath.snapMovedWorklog(
                                                pointerX: Double(currentLocation.x),
                                                pointerY: Double(currentLocation.y),
                                                grabOffsetY: Double(grabOffsetY),
                                                durationSeconds: worklog.timeSpentSeconds,
                                                hourHeight: Double(hourHeight),
                                                gridWidth: Double(gridWidth),
                                                dayCount: days.count
                                            )
                                            activeMoveDrag = ActiveWorklogMoveDrag(
                                                worklog: worklog,
                                                sourceDayIndex: dayIdx,
                                                grabOffsetY: grabOffsetY,
                                                targetDayIndex: snapped.dayIndex,
                                                targetStartSeconds: snapped.startTimeSeconds
                                            )
                                        },
                                        onMoveDragEnded: {
                                            guard let drag = activeMoveDrag else { return }
                                            activeMoveDrag = nil
                                            guard days.indices.contains(drag.targetDayIndex) else { return }
                                            let destinationDay = days[drag.targetDayIndex]
                                            let didMoveDay = destinationDay.dateKey != drag.worklog.startDate
                                            let didMoveTime = drag.targetStartSeconds != drag.worklog.startTimeSeconds
                                            if didMoveDay || didMoveTime {
                                                moveWorklog(
                                                    drag.worklog,
                                                    toDate: destinationDay.date,
                                                    startTimeSeconds: drag.targetStartSeconds
                                                )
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
            .map { $0.startTimeSeconds / 3600 }
        let suggestionHours = viewModel.showSuggestions
            ? viewModel.displayDays.flatMap(\.suggestions).map { $0.startTimeSeconds / 3600 }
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

    private func deleteWorklog(_ worklog: TempoWorklog) {
        Task {
            do {
                try await viewModel.deleteWorklog(worklog)
                actionErrorMessage = nil
            } catch {
                actionErrorMessage = error.localizedDescription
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
        let endSeconds = min(86_400, drag.targetStartSeconds + drag.worklog.timeSpentSeconds)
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

    private func resizeWorklog(_ worklog: TempoWorklog, startTimeSeconds: Int, durationSeconds: Int) {
        Task {
            do {
                try await viewModel.updateWorklog(
                    worklog,
                    date: nil,
                    startTimeSeconds: startTimeSeconds,
                    timeSpentSeconds: durationSeconds,
                    description: worklog.description
                )
                actionErrorMessage = nil
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    private func moveWorklog(_ worklog: TempoWorklog, toDate: Date, startTimeSeconds: Int) {
        Task {
            do {
                try await viewModel.updateWorklog(
                    worklog,
                    date: toDate,
                    startTimeSeconds: startTimeSeconds,
                    timeSpentSeconds: worklog.timeSpentSeconds,
                    description: worklog.description
                )
                actionErrorMessage = nil
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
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

// MARK: - Single Day Column

private struct TempoDayGridColumn: View {
    let day: TempoDayColumn
    let isToday: Bool
    let isMoveDropTarget: Bool
    let movingWorklogID: Int?
    let showSuggestions: Bool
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
    let onResizeWorklog: (TempoWorklog, Int, Int) -> Void
    let onMoveDragChanged: (TempoWorklog, CGPoint, CGPoint) -> Void
    let onMoveDragEnded: () -> Void
    let isFavoriteIssue: (String) -> Bool
    let onToggleFavoriteIssue: (TempoIssueSummary) -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var hoveredQuarterSeconds: Int?
    @State private var dragRangeSeconds: (start: Int, end: Int)?
    @State private var activeResize: (worklogID: Int, start: Int, end: Int)?

    private var columnCoordinateSpaceName: String {
        "tempo-day-column-\(day.dateKey)"
    }

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var positionedEntries: [TempoPositionedEntry] {
        var entries: [TempoCalendarEntry] = day.worklogs.map { .worklog($0) }
        if showSuggestions {
            entries.append(contentsOf: day.suggestions.map { .suggestion($0) })
        }
        return TempoWeekMath.layoutEntries(entries)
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
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Column surface background
                if isMoveDropTarget {
                    Color.accentColor.opacity(0.07)
                } else if isToday {
                    Color.accentColor.opacity(0.03)
                } else if day.isNonWorkingDay {
                    Color.primary.opacity(0.025)
                } else {
                    Color.clear
                }

                // Hour, half-hour, and quarter-hour grid lines
                Canvas { context, size in
                    let hourColor = Color(nsColor: .separatorColor).opacity(0.45)
                    let halfColor = Color(nsColor: .separatorColor).opacity(0.18)
                    let quarterColor = Color(nsColor: .separatorColor).opacity(0.08)

                    for hour in 0...24 {
                        let y = CGFloat(hour) * hourHeight
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(line, with: .color(hourColor), lineWidth: 1)

                        if hour < 24 {
                            let q1 = y + hourHeight * 0.25
                            let half = y + hourHeight * 0.50
                            let q3 = y + hourHeight * 0.75

                            var q1Path = Path()
                            q1Path.move(to: CGPoint(x: 0, y: q1))
                            q1Path.addLine(to: CGPoint(x: size.width, y: q1))
                            context.stroke(q1Path, with: .color(quarterColor), lineWidth: 0.5)

                            var halfPath = Path()
                            halfPath.move(to: CGPoint(x: 0, y: half))
                            halfPath.addLine(to: CGPoint(x: size.width, y: half))
                            context.stroke(halfPath, with: .color(halfColor), lineWidth: 0.75)

                            var q3Path = Path()
                            q3Path.move(to: CGPoint(x: 0, y: q3))
                            q3Path.addLine(to: CGPoint(x: size.width, y: q3))
                            context.stroke(q3Path, with: .color(quarterColor), lineWidth: 0.5)
                        }
                    }
                }
                .allowsHitTesting(false)

                // Empty-space click/drag time-range selector (sits behind cards so cards still capture clicks)
                if canLogTime {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                hoveredQuarterSeconds = floorQuarterHourSeconds(for: location.y)
                            case .ended:
                                hoveredQuarterSeconds = nil
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { value in
                                    let dy = abs(value.location.y - value.startLocation.y)
                                    if dy < 5 {
                                        let start = floorQuarterHourSeconds(for: value.startLocation.y)
                                        let end = min(86_400, start + 3600)
                                        dragRangeSeconds = (start, max(start + 900, end))
                                    } else {
                                        let minY = min(value.startLocation.y, value.location.y)
                                        let maxY = max(value.startLocation.y, value.location.y)
                                        let start = floorQuarterHourSeconds(for: minY)
                                        let end = max(start + 900, ceilQuarterHourSeconds(for: maxY))
                                        dragRangeSeconds = (start, min(86_400, end))
                                    }
                                }
                                .onEnded { value in
                                    let dy = abs(value.location.y - value.startLocation.y)
                                    let start: Int
                                    let end: Int
                                    if dy < 5 {
                                        start = floorQuarterHourSeconds(for: value.startLocation.y)
                                        end = min(86_400, start + 3600)
                                    } else {
                                        let minY = min(value.startLocation.y, value.location.y)
                                        let maxY = max(value.startLocation.y, value.location.y)
                                        start = floorQuarterHourSeconds(for: minY)
                                        end = max(start + 900, ceilQuarterHourSeconds(for: maxY))
                                    }
                                    dragRangeSeconds = nil
                                    onSelectTimeRange(start, max(900, min(86_400, end) - start))
                                }
                        )
                }

                // Subtle Tempo-style "HH:mm +" hover indicator on empty grid space
                if canLogTime, dragRangeSeconds == nil, activeResize == nil, movingWorklogID == nil, let hovered = hoveredQuarterSeconds {
                    hoverTimeIndicator(seconds: hovered, width: geo.size.width)
                }

                // Live blue drag-selection overlay
                if let selection = dragRangeSeconds {
                    dragSelectionOverlay(start: selection.start, end: selection.end, width: geo.size.width)
                }

                // Current-time indicator line on today's column
                if isToday {
                    currentTimeLine(width: geo.size.width)
                }

                // Worklogs + Jira Activity suggestion cards
                ForEach(positionedEntries) { item in
                    let liveResize: (start: Int, end: Int)? = {
                        if case .worklog(let wl) = item.entry,
                           let current = activeResize,
                           current.worklogID == wl.id
                        {
                            return (current.start, current.end)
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
                    let usableWidth = max(20, geo.size.width - horizontalPadding * 2)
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
                                    switch edge {
                                    case .bottom:
                                        clampedStart = worklog.startTimeSeconds
                                        clampedEnd = max(
                                            worklog.startTimeSeconds + 900,
                                            min(86_400, ceilQuarterHourSeconds(for: pointerY))
                                        )
                                    case .top:
                                        clampedEnd = worklog.endTimeSeconds
                                        clampedStart = max(
                                            0,
                                            min(worklog.endTimeSeconds - 900, floorQuarterHourSeconds(for: pointerY))
                                        )
                                    }
                                    activeResize = (worklog.id, clampedStart, clampedEnd)
                                },
                                onResizeEnded: {
                                    guard let final = activeResize, final.worklogID == worklog.id else { return }
                                    activeResize = nil
                                    let newDuration = max(900, final.end - final.start)
                                    if final.start != worklog.startTimeSeconds || newDuration != worklog.timeSpentSeconds {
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
                    .offset(x: x, y: y + 1)
                    .zIndex(liveResize != nil ? 50 : 1)
                }
            }
            .coordinateSpace(name: columnCoordinateSpaceName)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(0.35))
                    .frame(width: 1)
            }
        }
        .frame(height: totalHeight)
    }

    private func hoverTimeIndicator(seconds: Int, width: CGFloat) -> some View {
        let y = CGFloat(seconds) / 3600.0 * hourHeight
        return ZStack {
            Rectangle()
                .fill(Color.accentColor.opacity(0.45))
                .frame(width: max(0, width - 2), height: 1)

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
        .frame(width: width, height: 16)
        .offset(y: y - 8)
        .allowsHitTesting(false)
    }

    private func dragSelectionOverlay(start: Int, end: Int, width: CGFloat) -> some View {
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
        .frame(width: max(16, width - 6), height: height, alignment: .topLeading)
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

    private func currentTimeLine(width: CGFloat) -> some View {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let seconds = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60
        let y = CGFloat(seconds) / 3600.0 * hourHeight

        return HStack(spacing: 0) {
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

// MARK: - Worklog Event Card

private enum WorklogResizeEdge {
    case top
    case bottom
}

private struct TempoWorklogCardView: View {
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
    let onDelete: () -> Void
    let onMoveDragChanged: (CGPoint, CGPoint) -> Void
    let onMoveDragEnded: () -> Void
    let onResizeChanged: (WorklogResizeEdge, CGFloat) -> Void
    let onResizeEnded: () -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false
    @State private var isHoveringResizeHandle = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var isResizing: Bool {
        liveResizeDurationSeconds != nil
    }

    private var displayedDurationText: String {
        if let liveSecs = liveResizeDurationSeconds {
            return TempoDurationFormatter.format(seconds: liveSecs)
        }
        return worklog.formattedDuration
    }

    private var isCompact: Bool {
        cardHeight < metrics.pt(40)
    }

    private var showsDescription: Bool {
        cardHeight >= metrics.pt(92) && (worklog.description?.isEmpty == false)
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
        return Color(red: 0.22, green: 0.56, blue: 0.96)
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
        HStack(spacing: 0) {
            // Crisp left accent stripe (matching Tempo's worklog cards)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(accentColor)
                .frame(width: 3)
                .padding(.vertical, metrics.pt(3))
                .padding(.leading, metrics.pt(3))

            if isCompact {
                compactContent
            } else {
                standardContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            isHovered
                ? Color(nsColor: .controlBackgroundColor).opacity(0.98)
                : Color(nsColor: .controlBackgroundColor).opacity(0.86),
            in: RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                .strokeBorder(
                    isResizing
                        ? Color.accentColor
                        : (isHovered || isPopoverPresented
                            ? accentColor.opacity(0.65)
                            : Color(nsColor: .separatorColor).opacity(0.55)),
                    style: isBeingMoved
                        ? StrokeStyle(lineWidth: 1, dash: [4, 3])
                        : StrokeStyle(lineWidth: isResizing ? 1.5 : (isHovered || isPopoverPresented ? 1.25 : 0.75))
                )
        )
        .shadow(color: .black.opacity(isResizing ? 0.28 : 0.14), radius: isResizing ? 6 : 2, x: 0, y: 1)
        .opacity(isBeingMoved ? 0.30 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous))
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
                resizeHandle(edge: .top)
            }
        }
        .overlay(alignment: .bottom) {
            if canEdit && !isBeingMoved {
                resizeHandle(edge: .bottom)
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
                    copyToPasteboard(issue.key)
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

    private var compactContent: some View {
        HStack(spacing: metrics.pt(5)) {
            IssueTypeIconView(
                issueTypeName: worklog.issueTypeName,
                size: metrics.pt(12),
                showsHoverTooltip: false
            )

            Text(worklog.displayTitle)
                .font(metrics.font(11, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: metrics.pt(2))

            Text(displayedDurationText)
                .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .fixedSize()
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(2))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var standardContent: some View {
        VStack(alignment: .leading, spacing: metrics.pt(3)) {
            Text(worklog.displayTitle)
                .font(metrics.font(11.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(cardHeight >= metrics.pt(80) ? 2 : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)

            if showsDescription, let desc = worklog.description {
                Text(desc)
                    .font(metrics.font(10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(cardHeight >= metrics.pt(140) ? 3 : 2)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            HStack(spacing: metrics.pt(4)) {
                IssueTypeIconView(
                    issueTypeName: worklog.issueTypeName,
                    size: metrics.pt(11.5),
                    showsHoverTooltip: false
                )

                Text(worklog.displayKey)
                    .font(metrics.mono(10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: metrics.pt(2))

                Text(displayedDurationText)
                    .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(5))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func resizeHandle(edge: WorklogResizeEdge) -> some View {
        let hitHeight: CGFloat = cardHeight < metrics.pt(30) ? 6 : 7
        return ZStack {
            Color.clear
            if isHovered || isHoveringResizeHandle || isResizing {
                Capsule()
                    .fill(isResizing ? Color.accentColor : Color.primary.opacity(0.42))
                    .frame(width: 24, height: 2.5)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: hitHeight)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering && !isHoveringResizeHandle {
                NSCursor.resizeUpDown.push()
                isHoveringResizeHandle = true
            } else if !hovering && isHoveringResizeHandle {
                NSCursor.pop()
                isHoveringResizeHandle = false
            }
        }
        .onDisappear {
            if isHoveringResizeHandle {
                NSCursor.pop()
                isHoveringResizeHandle = false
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

    private var worklogDetailPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                IssueTypeIconView(
                    issueTypeName: worklog.issueTypeName,
                    size: 14,
                    showsHoverTooltip: false
                )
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
            HStack(spacing: 8) {
                if canEdit {
                    Button {
                        isPopoverPresented = false
                        onEdit()
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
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
        .frame(width: 300)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

// MARK: - Jira Activity Suggestion Card

private struct TempoSuggestionCardView: View {
    let suggestion: TempoSuggestion
    let cardHeight: CGFloat
    let baseURL: URL
    let canLogTime: Bool
    @Binding var isPopoverPresented: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void
    let onLogTime: () -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var isCompact: Bool {
        cardHeight < metrics.pt(40)
    }

    private var showsReason: Bool {
        cardHeight >= metrics.pt(76)
    }

    private var jiraBlue: Color {
        Color(red: 0.22, green: 0.56, blue: 0.96)
    }

    private var browseURL: URL? {
        baseURL.appendingPathComponent("browse").appendingPathComponent(suggestion.displayKey)
    }

    private var tooltipText: String {
        [
            "Suggested · \(suggestion.displayKey) — \(suggestion.displayTitle)",
            "\(suggestion.formattedTimeRange) (\(suggestion.formattedDuration))",
            suggestion.reasonSummary
        ].joined(separator: "\n")
    }

    var body: some View {
        Button {
            isPopoverPresented = true
        } label: {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(jiraBlue.opacity(0.85))
                    .frame(width: 3)
                    .padding(.vertical, metrics.pt(3))
                    .padding(.leading, metrics.pt(3))

                if isCompact {
                    compactContent
                } else {
                    standardContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                isHovered
                    ? jiraBlue.opacity(0.14)
                    : jiraBlue.opacity(0.08),
                in: RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                    .strokeBorder(
                        isHovered || isPopoverPresented
                            ? jiraBlue.opacity(0.75)
                            : jiraBlue.opacity(0.42),
                        style: StrokeStyle(lineWidth: isHovered || isPopoverPresented ? 1.2 : 0.9, dash: [4, 3])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous))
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
                Divider()
            }
            Button("Open \(suggestion.displayKey) in Tab") {
                onOpenTicket(suggestion.issue)
            }
            Button("Copy Issue Key") {
                copyToPasteboard(suggestion.displayKey)
            }
            if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                Button("Open in Browser") {
                    NSWorkspace.shared.open(browseURL)
                }
            }
        }
    }

    private var compactContent: some View {
        HStack(spacing: metrics.pt(5)) {
            Image(systemName: "diamond.fill")
                .font(metrics.font(9.5, weight: .semibold))
                .foregroundStyle(jiraBlue)

            Text(suggestion.displayTitle)
                .font(metrics.font(11, weight: .medium))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: metrics.pt(2))

            Text(suggestion.formattedDuration)
                .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(2))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var standardContent: some View {
        VStack(alignment: .leading, spacing: metrics.pt(3)) {
            Text(suggestion.displayTitle)
                .font(metrics.font(11.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(cardHeight >= metrics.pt(80) ? 2 : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)

            if showsReason {
                Text(suggestion.reasonSummary)
                    .font(metrics.font(10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            HStack(spacing: metrics.pt(4)) {
                Image(systemName: "diamond.fill")
                    .font(metrics.font(9, weight: .semibold))
                    .foregroundStyle(jiraBlue)

                Text(suggestion.displayKey)
                    .font(metrics.mono(10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: metrics.pt(2))

                Text(suggestion.formattedDuration)
                    .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(5))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var suggestionDetailPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Suggested")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(jiraBlue)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(jiraBlue.opacity(0.14), in: Capsule())

                Text(suggestion.displayKey)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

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

            if !suggestion.events.isEmpty {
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
        .padding(14)
        .frame(width: 310)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static let eventTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}
