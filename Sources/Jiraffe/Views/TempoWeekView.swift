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
    @State private var selectedWorklogID: Int?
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
                                hourHeight: hourHeight,
                                totalHeight: totalHeight,
                                baseURL: baseURL,
                                selectedWorklogID: $selectedWorklogID,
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
        let earliestLoggedHour = viewModel.displayDays
            .flatMap(\.worklogs)
            .map { $0.startTimeSeconds / 3600 }
            .min()
        let targetHour: Int
        if let earliest = earliestLoggedHour, earliest < 7 {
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
    let hourHeight: CGFloat
    let totalHeight: CGFloat
    let baseURL: URL
    @Binding var selectedWorklogID: Int?
    let onOpenTicket: (TempoIssueSummary) -> Void

    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var positionedWorklogs: [TempoPositionedWorklog] {
        TempoWeekMath.layoutWorklogs(day.worklogs)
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

                // Worklog cards
                ForEach(positionedWorklogs) { item in
                    let y = CGFloat(item.worklog.startTimeSeconds) / 3600.0 * hourHeight
                    let rawHeight = CGFloat(item.worklog.timeSpentSeconds) / 3600.0 * hourHeight
                    let cardHeight = max(metrics.pt(22), rawHeight - 2)
                    let horizontalPadding: CGFloat = 3
                    let columnGap: CGFloat = 3
                    let usableWidth = max(20, geo.size.width - horizontalPadding * 2)
                    let colCount = CGFloat(item.columnCount)
                    let cardWidth = max(16, (usableWidth - columnGap * (colCount - 1)) / colCount)
                    let x = horizontalPadding + CGFloat(item.columnIndex) * (cardWidth + columnGap)

                    TempoWorklogCardView(
                        worklog: item.worklog,
                        cardHeight: cardHeight,
                        baseURL: baseURL,
                        isPopoverPresented: Binding(
                            get: { selectedWorklogID == item.worklog.id },
                            set: { presented in
                                if presented {
                                    selectedWorklogID = item.worklog.id
                                } else if selectedWorklogID == item.worklog.id {
                                    selectedWorklogID = nil
                                }
                            }
                        ),
                        onOpenTicket: onOpenTicket
                    )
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
