import AppKit
import JiraffeCore
import SwiftUI

struct TempoWeekView: View {
    @Bindable var viewModel: TempoViewModel
    let knownTickets: [Ticket]
    let baseURL: URL
    @Binding var showSettingsSheet: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var selectedEntryID: String?
    @State private var hasAutoScrolled = false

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
            } else if let error = viewModel.errorMessage {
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
        let suggestedTotal = viewModel.totalSuggestedSeconds
        let jiraBlue = Color(red: 0.22, green: 0.56, blue: 0.96)

        return Button {
            viewModel.showSuggestions.toggle()
        } label: {
            HStack(spacing: metrics.pt(5)) {
                Image(systemName: "diamond.fill")
                    .font(metrics.font(9.5, weight: .semibold))
                    .foregroundStyle(isOn ? jiraBlue : .secondary)
                Text("Suggestions")
                    .font(metrics.font(11.5, weight: .medium))
                if suggestedTotal > 0 {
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
        .help(isOn ? "Hide Jira activity suggestions" : "Show Jira activity suggestions")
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

                    // 7 day columns
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(days) { day in
                            TempoDayGridColumn(
                                day: day,
                                isToday: day.dateKey == todayKey,
                                showSuggestions: viewModel.showSuggestions,
                                hourHeight: hourHeight,
                                totalHeight: totalHeight,
                                baseURL: baseURL,
                                selectedEntryID: $selectedEntryID,
                                onOpenTicket: onOpenTicket
                            )
                            .frame(maxWidth: .infinity)
                        }
                    }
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
    let showSuggestions: Bool
    let hourHeight: CGFloat
    let totalHeight: CGFloat
    let baseURL: URL
    @Binding var selectedEntryID: String?
    let onOpenTicket: (TempoIssueSummary) -> Void

    @Environment(ZoomController.self) private var zoomController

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

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Column surface background
                if isToday {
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

                // Current-time indicator line on today's column
                if isToday {
                    currentTimeLine(width: geo.size.width)
                }

                // Worklogs + Jira Activity suggestion cards
                ForEach(positionedEntries) { item in
                    let y = CGFloat(item.entry.startTimeSeconds) / 3600.0 * hourHeight
                    let rawHeight = CGFloat(item.entry.durationSeconds) / 3600.0 * hourHeight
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
                                isPopoverPresented: popoverBinding,
                                onOpenTicket: onOpenTicket
                            )
                        case .suggestion(let suggestion):
                            TempoSuggestionCardView(
                                suggestion: suggestion,
                                cardHeight: cardHeight,
                                baseURL: baseURL,
                                isPopoverPresented: popoverBinding,
                                onOpenTicket: onOpenTicket
                            )
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .offset(x: x, y: y + 1)
                }
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(0.35))
                    .frame(width: 1)
            }
        }
        .frame(height: totalHeight)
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

private struct TempoWorklogCardView: View {
    let worklog: TempoWorklog
    let cardHeight: CGFloat
    let baseURL: URL
    @Binding var isPopoverPresented: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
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
        Button {
            isPopoverPresented = true
        } label: {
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
                        isHovered || isPopoverPresented
                            ? accentColor.opacity(0.65)
                            : Color(nsColor: .separatorColor).opacity(0.55),
                        lineWidth: isHovered || isPopoverPresented ? 1.25 : 0.75
                    )
            )
            .shadow(color: .black.opacity(0.14), radius: 2, x: 0, y: 1)
            .contentShape(RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(tooltipText)
        .popover(isPresented: $isPopoverPresented, arrowEdge: .trailing) {
            worklogDetailPopover
        }
        .contextMenu {
            if let issue = worklog.issue {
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

            Text(worklog.formattedDuration)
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

                Text(worklog.formattedDuration)
                    .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(5))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

            if let issue = worklog.issue {
                Divider()
                HStack(spacing: 8) {
                    Button {
                        isPopoverPresented = false
                        onOpenTicket(issue)
                    } label: {
                        Label("Open Ticket", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(.borderedProminent)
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
    @Binding var isPopoverPresented: Bool
    let onOpenTicket: (TempoIssueSummary) -> Void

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
                Button {
                    isPopoverPresented = false
                    onOpenTicket(suggestion.issue)
                } label: {
                    Label("Open Ticket", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderedProminent)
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
