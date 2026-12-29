import Foundation

public struct TempoIssueSummary: Sendable, Equatable, Hashable, Codable {
    public let id: Int
    public let key: String
    public let summary: String
    public let issueTypeName: String
    public let statusName: String?

    public init(
        id: Int,
        key: String,
        summary: String,
        issueTypeName: String = "Task",
        statusName: String? = nil
    ) {
        self.id = id
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.statusName = statusName
    }
}

public struct TempoWorklog: Sendable, Identifiable, Equatable, Codable {
    public let id: Int
    public let issueId: Int
    public let issue: TempoIssueSummary?
    public let startDate: String
    /// Wall-clock start time in seconds from midnight (`0..<86400`).
    public let startTimeSeconds: Int
    public let timeSpentSeconds: Int
    public let billableSeconds: Int?
    public let description: String?

    public init(
        id: Int,
        issueId: Int,
        issue: TempoIssueSummary? = nil,
        startDate: String,
        startTimeSeconds: Int,
        timeSpentSeconds: Int,
        billableSeconds: Int? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.issueId = issueId
        self.issue = issue
        self.startDate = startDate
        self.startTimeSeconds = max(0, min(86_399, startTimeSeconds))
        self.timeSpentSeconds = max(0, timeSpentSeconds)
        self.billableSeconds = billableSeconds
        self.description = description
    }

    public var endTimeSeconds: Int {
        min(86_400, startTimeSeconds + timeSpentSeconds)
    }

    public var displayKey: String {
        issue?.key ?? "#\(issueId)"
    }

    public var displayTitle: String {
        if let summary = issue?.summary, !summary.isEmpty {
            return summary
        }
        if let description, !description.isEmpty {
            return description
        }
        return displayKey
    }

    public var issueTypeName: String {
        issue?.issueTypeName ?? "Task"
    }

    public var formattedDuration: String {
        TempoDurationFormatter.format(seconds: timeSpentSeconds)
    }

    public var formattedTimeRange: String {
        "\(TempoDurationFormatter.formatClock(secondsFromMidnight: startTimeSeconds)) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: endTimeSeconds))"
    }

    public func withIssue(_ issue: TempoIssueSummary?) -> TempoWorklog {
        TempoWorklog(
            id: id,
            issueId: issueId,
            issue: issue,
            startDate: startDate,
            startTimeSeconds: startTimeSeconds,
            timeSpentSeconds: timeSpentSeconds,
            billableSeconds: billableSeconds,
            description: description
        )
    }
}

public struct TempoDaySchedule: Sendable, Equatable, Codable {
    public let date: String
    public let requiredSeconds: Int
    public let dayType: String

    public init(date: String, requiredSeconds: Int, dayType: String = "WORKING_DAY") {
        self.date = date
        self.requiredSeconds = max(0, requiredSeconds)
        self.dayType = dayType
    }

    public var isHoliday: Bool {
        dayType.uppercased().contains("HOLIDAY")
    }
}

public enum TempoActivityEventKind: String, Sendable, Equatable, Hashable, Codable {
    case viewed
    case edited
    case commented
    case created

    public var displayVerb: String {
        switch self {
        case .viewed: return "Viewed in Jiraffe"
        case .edited: return "Edited in Jira"
        case .commented: return "Commented"
        case .created: return "Created"
        }
    }
}

public struct TempoActivityEvent: Sendable, Identifiable, Equatable, Codable {
    public let id: String
    public let issueKey: String
    public let issueId: Int?
    public let summary: String
    public let issueTypeName: String
    public let timestamp: Date
    public let kind: TempoActivityEventKind
    public let detail: String?

    public init(
        id: String = UUID().uuidString,
        issueKey: String,
        issueId: Int? = nil,
        summary: String,
        issueTypeName: String = "Task",
        timestamp: Date,
        kind: TempoActivityEventKind,
        detail: String? = nil
    ) {
        self.id = id
        self.issueKey = issueKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.issueId = issueId
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.timestamp = timestamp
        self.kind = kind
        self.detail = detail
    }
}

public enum TempoSuggestionSource: String, Sendable, Equatable, Codable {
    case jiraActivity
    case calendar
}

public struct TempoSuggestion: Sendable, Identifiable, Equatable, Codable {
    public let id: String
    public let issue: TempoIssueSummary
    public let startDate: String
    /// Wall-clock start time in seconds from midnight (`0..<86400`), snapped to 15m increments.
    public let startTimeSeconds: Int
    public let durationSeconds: Int
    public let events: [TempoActivityEvent]
    public let source: TempoSuggestionSource
    public let calendarTitle: String?
    public let eventTitle: String?

    public init(
        id: String,
        issue: TempoIssueSummary,
        startDate: String,
        startTimeSeconds: Int,
        durationSeconds: Int,
        events: [TempoActivityEvent] = [],
        source: TempoSuggestionSource = .jiraActivity,
        calendarTitle: String? = nil,
        eventTitle: String? = nil
    ) {
        self.id = id
        self.issue = issue
        self.startDate = startDate
        self.startTimeSeconds = max(0, min(86_399, startTimeSeconds))
        self.durationSeconds = max(900, durationSeconds)
        self.events = events
        self.source = source
        self.calendarTitle = calendarTitle
        self.eventTitle = eventTitle
    }

    private enum CodingKeys: String, CodingKey {
        case id, issue, startDate, startTimeSeconds, durationSeconds, events, source, calendarTitle, eventTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.issue = try c.decode(TempoIssueSummary.self, forKey: .issue)
        self.startDate = try c.decode(String.self, forKey: .startDate)
        self.startTimeSeconds = max(0, min(86_399, try c.decode(Int.self, forKey: .startTimeSeconds)))
        self.durationSeconds = max(900, try c.decode(Int.self, forKey: .durationSeconds))
        self.events = try c.decodeIfPresent([TempoActivityEvent].self, forKey: .events) ?? []
        self.source = try c.decodeIfPresent(TempoSuggestionSource.self, forKey: .source) ?? .jiraActivity
        self.calendarTitle = try c.decodeIfPresent(String.self, forKey: .calendarTitle)
        self.eventTitle = try c.decodeIfPresent(String.self, forKey: .eventTitle)
    }

    public var isCalendarEvent: Bool {
        source == .calendar
    }

    public var hasLinkedIssue: Bool {
        !issue.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var endTimeSeconds: Int {
        min(86_400, startTimeSeconds + durationSeconds)
    }

    public var displayKey: String {
        issue.key
    }

    public var displayTitle: String {
        if let eventTitle, !eventTitle.isEmpty {
            return eventTitle
        }
        return issue.summary.isEmpty ? issue.key : issue.summary
    }

    public var issueTypeName: String {
        issue.issueTypeName
    }

    public var formattedDuration: String {
        TempoDurationFormatter.format(seconds: durationSeconds)
    }

    public var formattedTimeRange: String {
        "\(TempoDurationFormatter.formatClock(secondsFromMidnight: startTimeSeconds)) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: endTimeSeconds))"
    }

    public var reasonSummary: String {
        if source == .calendar {
            if let calendarTitle, !calendarTitle.isEmpty {
                return calendarTitle
            }
            return "Calendar event"
        }
        var seen: [String] = []
        for event in events {
            let label = (event.detail?.isEmpty == false) ? event.detail! : event.kind.displayVerb
            if !seen.contains(label) {
                seen.append(label)
            }
        }
        return seen.isEmpty ? "Jira activity" : seen.prefix(3).joined(separator: " · ")
    }
}

public struct TempoDayColumn: Sendable, Identifiable, Equatable, Codable {
    public var id: String { dateKey }
    public let dateKey: String
    public let date: Date
    public let requiredSeconds: Int
    public let dayType: String
    public let worklogs: [TempoWorklog]
    public let suggestions: [TempoSuggestion]

    public init(
        dateKey: String,
        date: Date,
        requiredSeconds: Int,
        dayType: String = "WORKING_DAY",
        worklogs: [TempoWorklog],
        suggestions: [TempoSuggestion] = []
    ) {
        self.dateKey = dateKey
        self.date = date
        self.requiredSeconds = max(0, requiredSeconds)
        self.dayType = dayType
        self.worklogs = worklogs
        self.suggestions = suggestions
    }

    public var loggedSeconds: Int {
        worklogs.reduce(0) { $0 + $1.timeSpentSeconds }
    }

    public var suggestedSeconds: Int {
        suggestions.reduce(0) { $0 + $1.durationSeconds }
    }

    public var isNonWorkingDay: Bool {
        requiredSeconds == 0
    }
}

public struct TempoWeekSnapshot: Sendable, Equatable, Codable {
    public let weekStart: String
    public let weekEnd: String
    public let user: Assignee
    public let days: [TempoDayColumn]
    public let fetchedAt: Date

    public init(
        weekStart: String,
        weekEnd: String,
        user: Assignee,
        days: [TempoDayColumn],
        fetchedAt: Date = Date()
    ) {
        self.weekStart = weekStart
        self.weekEnd = weekEnd
        self.user = user
        self.days = days
        self.fetchedAt = fetchedAt
    }

    public var totalLoggedSeconds: Int {
        days.reduce(0) { $0 + $1.loggedSeconds }
    }

    public var totalRequiredSeconds: Int {
        days.reduce(0) { $0 + $1.requiredSeconds }
    }

    public var sidebarBadgeText: String {
        let logged = TempoDurationFormatter.format(seconds: totalLoggedSeconds)
        let required = TempoDurationFormatter.format(seconds: totalRequiredSeconds)
        return "\(logged)/\(required)"
    }
}

public enum TempoCalendarEntry: Sendable, Identifiable, Equatable {
    case worklog(TempoWorklog)
    case suggestion(TempoSuggestion)

    public var id: String {
        switch self {
        case .worklog(let w): return "w-\(w.id)"
        case .suggestion(let s): return "s-\(s.id)"
        }
    }

    public var startTimeSeconds: Int {
        switch self {
        case .worklog(let w): return w.startTimeSeconds
        case .suggestion(let s): return s.startTimeSeconds
        }
    }

    public var durationSeconds: Int {
        switch self {
        case .worklog(let w): return w.timeSpentSeconds
        case .suggestion(let s): return s.durationSeconds
        }
    }
}

public struct TempoPositionedEntry: Sendable, Identifiable, Equatable {
    public var id: String { entry.id }
    public let entry: TempoCalendarEntry
    public let columnIndex: Int
    public let columnCount: Int

    public init(entry: TempoCalendarEntry, columnIndex: Int, columnCount: Int) {
        self.entry = entry
        self.columnIndex = columnIndex
        self.columnCount = max(1, columnCount)
    }
}

/// Positioned worklog card inside a single day column, handling overlapping intervals side-by-side.
public struct TempoPositionedWorklog: Sendable, Identifiable, Equatable {
    public var id: Int { worklog.id }
    public let worklog: TempoWorklog
    public let columnIndex: Int
    public let columnCount: Int

    public init(worklog: TempoWorklog, columnIndex: Int, columnCount: Int) {
        self.worklog = worklog
        self.columnIndex = columnIndex
        self.columnCount = max(1, columnCount)
    }
}

public enum TempoDurationFormatter {
    /// Formats a duration in seconds like Tempo's UI (`"0h"`, `"15m"`, `"1h"`, `"1h 30m"`, `"40h"`).
    public static func format(seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped == 0 { return "0h" }

        let totalMinutes = Int((Double(clamped) / 60.0).rounded())
        if totalMinutes == 0 { return "<1m" }

        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m"
        } else if hours > 0 {
            return "\(hours)h"
        } else {
            return "\(minutes)m"
        }
    }

    /// Formats wall-clock seconds since midnight as `HH:mm` (e.g. `09:30`, `14:00`).
    public static func formatClock(secondsFromMidnight: Int) -> String {
        let clamped = max(0, min(86_400, secondsFromMidnight))
        let totalMinutes = clamped / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return String(format: "%02d:%02d", hours, minutes)
    }

    /// Formats wall-clock seconds since midnight as `HH:mm:00` for Tempo REST API v4.
    public static func formatClockForAPI(secondsFromMidnight: Int) -> String {
        "\(formatClock(secondsFromMidnight: min(86_340, secondsFromMidnight))):00"
    }

    /// Parses user-entered duration strings (`"1h 30m"`, `"1.5h"`, `"45m"`, `"1:30"`, `"2h"`, `"90"`)
    /// into positive seconds, returning `nil` if empty or invalid.
    public static func parseDurationSeconds(_ input: String) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        // Support `H:MM` notation (e.g. "1:30")
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":")
            guard parts.count == 2,
                  let h = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                  let m = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                  h >= 0, m >= 0, m < 60
            else { return nil }
            let total = h * 3600 + m * 60
            return total > 0 ? total : nil
        }

        // Plain decimal number treated as hours (e.g. "1.5" -> 1h 30m, "2" -> 2h)
        if let plainHours = Double(trimmed.replacingOccurrences(of: ",", with: ".")) {
            let secs = Int((plainHours * 3600.0).rounded())
            return secs > 0 ? secs : nil
        }

        // Tokenized form like "1h 30m", "1.5h", "45m", "2h15m"
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let matches = Self.durationTokenRegex.matches(in: trimmed, range: nsRange)
        guard !matches.isEmpty else { return nil }

        // Verify no stray non-whitespace characters outside matched tokens
        var coveredLength = 0
        var totalSeconds = 0.0
        for match in matches {
            coveredLength += match.range.length
            guard let numRange = Range(match.range(at: 1), in: trimmed),
                  let unitRange = Range(match.range(at: 2), in: trimmed),
                  let value = Double(trimmed[numRange].replacingOccurrences(of: ",", with: "."))
            else { return nil }
            let unit = trimmed[unitRange]
            if unit == "h" {
                totalSeconds += value * 3600.0
            } else if unit == "m" {
                totalSeconds += value * 60.0
            }
        }
        let nonWhitespaceCount = trimmed.filter { !$0.isWhitespace }.count
        let matchedNonWhitespace = matches.reduce(0) { acc, m in
            guard let r = Range(m.range, in: trimmed) else { return acc }
            return acc + trimmed[r].filter { !$0.isWhitespace }.count
        }
        guard matchedNonWhitespace == nonWhitespaceCount, coveredLength > 0 else { return nil }

        let rounded = Int(totalSeconds.rounded())
        return rounded > 0 ? rounded : nil
    }

    private static let durationTokenRegex = try! NSRegularExpression(
        pattern: #"(\d+(?:[.,]\d+)?)\s*([hm])"#
    )

    /// Parses Tempo `HH:MM:SS` or `HH:MM` wall-clock strings into seconds from midnight.
    public static func parseStartTimeSeconds(_ value: String?) -> Int {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return 9 * 3600
        }
        let parts = value.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return 9 * 3600 }
        let hours = max(0, min(23, parts[0]))
        let minutes = max(0, min(59, parts[1]))
        let seconds = parts.count >= 3 ? max(0, min(59, parts[2])) : 0
        return hours * 3600 + minutes * 60 + seconds
    }
}

public enum TempoWeekMath {
    private static let cachedISOCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2 // Monday
        calendar.minimumDaysInFirstWeek = 4
        calendar.timeZone = .current
        return calendar
    }()

    public static var isoCalendar: Calendar {
        cachedISOCalendar
    }

    private static let rangeFormatterLock = NSLock()
    private static let dayMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd MMM"
        return f
    }()
    private static let endWithYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd MMM, yyyy"
        return f
    }()

    /// Returns midnight of the Monday for the week containing `date`.
    public static func monday(containing date: Date, calendar: Calendar = isoCalendar) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay) // 1 = Sun, 2 = Mon, ..., 7 = Sat
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) ?? startOfDay
    }

    public static func shiftWeek(fromMonday mondayDate: Date, byWeeks delta: Int, calendar: Calendar = isoCalendar) -> Date {
        let normalized = monday(containing: mondayDate, calendar: calendar)
        return calendar.date(byAdding: .day, value: delta * 7, to: normalized) ?? normalized
    }

    public static func weekDates(startingMonday mondayDate: Date, calendar: Calendar = isoCalendar) -> [Date] {
        let start = monday(containing: mondayDate, calendar: calendar)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    public static func dateKey(for date: Date, calendar: Calendar = isoCalendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    /// Formats e.g. `"28 Dec – 03 Jan, 2027"` or `"14 Dec – 20 Dec, 2026"`.
    public static func weekRangeLabel(startingMonday mondayDate: Date, calendar: Calendar = isoCalendar) -> String {
        let start = monday(containing: mondayDate, calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start

        return rangeFormatterLock.withLock {
            if dayMonthFormatter.calendar != calendar {
                dayMonthFormatter.calendar = calendar
            }
            if dayMonthFormatter.timeZone != calendar.timeZone {
                dayMonthFormatter.timeZone = calendar.timeZone
            }
            if endWithYearFormatter.calendar != calendar {
                endWithYearFormatter.calendar = calendar
            }
            if endWithYearFormatter.timeZone != calendar.timeZone {
                endWithYearFormatter.timeZone = calendar.timeZone
            }
            return "\(dayMonthFormatter.string(from: start)) – \(endWithYearFormatter.string(from: end))"
        }
    }

    /// Default schedule fallback when Tempo's user-schedule endpoint is unavailable (Mon–Fri 8h, Sat–Sun 0h).
    public static func defaultRequiredSeconds(for date: Date, calendar: Calendar = isoCalendar) -> Int {
        let weekday = calendar.component(.weekday, from: date)
        return (weekday == 1 || weekday == 7) ? 0 : 8 * 3600
    }

    /// Maps a pointer position across the 7-day calendar grid to a clamped day index and 15m-snapped start time,
    /// preserving the vertical grab offset inside the dragged worklog card.
    public static func snapMovedWorklog(
        pointerX: Double,
        pointerY: Double,
        grabOffsetY: Double,
        durationSeconds: Int,
        hourHeight: Double,
        gridWidth: Double,
        dayCount: Int
    ) -> (dayIndex: Int, startTimeSeconds: Int) {
        let safeDayCount = max(1, dayCount)
        let colWidth = max(1.0, gridWidth / Double(safeDayCount))
        let rawDay = Int(floor(pointerX / colWidth))
        let dayIndex = max(0, min(safeDayCount - 1, rawDay))

        let safeHourHeight = max(1.0, hourHeight)
        let topY = pointerY - grabOffsetY
        let rawSeconds = (topY / safeHourHeight) * 3600.0
        let snapped = Int((rawSeconds / 900.0).rounded()) * 900
        let maxStart = max(0, 86_400 - max(900, durationSeconds))
        let clampedStart = max(0, min(maxStart, snapped))
        return (dayIndex, clampedStart)
    }

    /// Assigns non-overlapping horizontal columns to worklogs in a day so overlapping entries sit side-by-side.
    public static func layoutWorklogs(_ worklogs: [TempoWorklog], minimumVisualSeconds: Int = 900) -> [TempoPositionedWorklog] {
        let entries = worklogs.map { TempoCalendarEntry.worklog($0) }
        return layoutEntries(entries, minimumVisualSeconds: minimumVisualSeconds).compactMap { positioned in
            guard case .worklog(let worklog) = positioned.entry else { return nil }
            return TempoPositionedWorklog(
                worklog: worklog,
                columnIndex: positioned.columnIndex,
                columnCount: positioned.columnCount
            )
        }
    }

    /// Assigns non-overlapping horizontal columns to mixed worklogs and suggestion cards in a single day.
    public static func layoutEntries(_ entries: [TempoCalendarEntry], minimumVisualSeconds: Int = 900) -> [TempoPositionedEntry] {
        guard !entries.isEmpty else { return [] }

        let sorted = entries.sorted { lhs, rhs in
            if lhs.startTimeSeconds != rhs.startTimeSeconds {
                return lhs.startTimeSeconds < rhs.startTimeSeconds
            }
            if lhs.durationSeconds != rhs.durationSeconds {
                return lhs.durationSeconds > rhs.durationSeconds
            }
            return lhs.id < rhs.id
        }

        // Partition into connected overlap clusters
        var clusters: [[TempoCalendarEntry]] = []
        var currentCluster: [TempoCalendarEntry] = []
        var clusterMaxEnd = 0

        for item in sorted {
            let visualEnd = item.startTimeSeconds + max(item.durationSeconds, minimumVisualSeconds)
            if currentCluster.isEmpty {
                currentCluster = [item]
                clusterMaxEnd = visualEnd
            } else if item.startTimeSeconds < clusterMaxEnd {
                currentCluster.append(item)
                clusterMaxEnd = max(clusterMaxEnd, visualEnd)
            } else {
                clusters.append(currentCluster)
                currentCluster = [item]
                clusterMaxEnd = visualEnd
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        var positioned: [TempoPositionedEntry] = []
        for cluster in clusters {
            var columnEndTimes: [Int] = []
            var assigned: [(TempoCalendarEntry, Int)] = []

            for item in cluster {
                let visualEnd = item.startTimeSeconds + max(item.durationSeconds, minimumVisualSeconds)
                if let colIdx = columnEndTimes.firstIndex(where: { $0 <= item.startTimeSeconds }) {
                    columnEndTimes[colIdx] = visualEnd
                    assigned.append((item, colIdx))
                } else {
                    let colIdx = columnEndTimes.count
                    columnEndTimes.append(visualEnd)
                    assigned.append((item, colIdx))
                }
            }

            let totalColumns = max(1, columnEndTimes.count)
            for (item, colIdx) in assigned {
                positioned.append(
                    TempoPositionedEntry(
                        entry: item,
                        columnIndex: colIdx,
                        columnCount: totalColumns
                    )
                )
            }
        }

        return positioned
    }
}

public enum TempoSuggestionBuilder {
    /// Clusters raw Jira/Jiraffe activity events into Tempo-style 15m-aligned suggestion blocks,
    /// suppressing suggestions already covered by a logged Tempo worklog for the same issue on that day.
    public static func buildSuggestions(
        from events: [TempoActivityEvent],
        loggedWorklogs: [TempoWorklog],
        weekDateKeys: Set<String>,
        calendar: Calendar = TempoWeekMath.isoCalendar,
        clusterGapSeconds: TimeInterval = 3600,
        maxSessionSeconds: Int = 4 * 3600
    ) -> [String: [TempoSuggestion]] {
        struct DayIssueKey: Hashable {
            let dateKey: String
            let issueKey: String
        }

        var grouped: [DayIssueKey: [TempoActivityEvent]] = [:]
        for event in events {
            let dateKey = TempoWeekMath.dateKey(for: event.timestamp, calendar: calendar)
            guard weekDateKeys.contains(dateKey) else { continue }
            let normalizedKey = event.issueKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !normalizedKey.isEmpty else { continue }
            grouped[DayIssueKey(dateKey: dateKey, issueKey: normalizedKey), default: []].append(event)
        }

        let worklogsByDate = Dictionary(grouping: loggedWorklogs, by: \.startDate)
        var suggestionsByDate: [String: [TempoSuggestion]] = [:]

        for (groupKey, groupEvents) in grouped {
            let sortedEvents = groupEvents.sorted { $0.timestamp < $1.timestamp }
            var clusters: [[TempoActivityEvent]] = []
            for event in sortedEvents {
                if var lastCluster = clusters.last,
                   let lastEvent = lastCluster.last,
                   event.timestamp.timeIntervalSince(lastEvent.timestamp) <= clusterGapSeconds
                {
                    lastCluster.append(event)
                    clusters[clusters.count - 1] = lastCluster
                } else {
                    clusters.append([event])
                }
            }

            let dayWorklogs = worklogsByDate[groupKey.dateKey] ?? []

            for cluster in clusters {
                guard let first = cluster.first, let last = cluster.last else { continue }
                let firstSecs = secondsSinceMidnight(for: first.timestamp, calendar: calendar)
                let lastSecs = secondsSinceMidnight(for: last.timestamp, calendar: calendar)

                // Snap start down to the nearest 15-minute mark (matching Tempo's 15m grid)
                let snappedStart = (firstSecs / 900) * 900
                let rawSpan = max(0, lastSecs - snappedStart)
                let snappedDuration: Int
                if rawSpan <= 900 {
                    snappedDuration = 900
                } else {
                    let blocks = (rawSpan + 899) / 900
                    snappedDuration = min(maxSessionSeconds, max(900, blocks * 900))
                }
                let boundedDuration = max(900, min(snappedDuration, max(900, 86_400 - snappedStart)))
                let endSecs = min(86_400, snappedStart + boundedDuration)

                let bestIssueId = cluster.compactMap(\.issueId).first ?? 0
                let bestSummary = cluster.last(where: { !$0.summary.isEmpty && $0.summary != $0.issueKey })?.summary
                    ?? first.summary
                let bestIssueType = cluster.last(where: { $0.issueTypeName != "Task" })?.issueTypeName
                    ?? first.issueTypeName

                // Suppress if the user already logged time for this same issue on the same day
                // overlapping (or within 30 minutes of) this activity burst.
                let alreadyLogged = dayWorklogs.contains { wl in
                    let sameIssue = (wl.issue?.key.caseInsensitiveCompare(groupKey.issueKey) == .orderedSame)
                        || (bestIssueId > 0 && wl.issueId == bestIssueId)
                    guard sameIssue else { return false }
                    let wlStart = wl.startTimeSeconds - 1800
                    let wlEnd = wl.endTimeSeconds + 1800
                    return snappedStart < wlEnd && endSecs > wlStart
                }
                if alreadyLogged { continue }

                let issueSummary = TempoIssueSummary(
                    id: bestIssueId,
                    key: groupKey.issueKey,
                    summary: bestSummary,
                    issueTypeName: bestIssueType
                )
                let suggestion = TempoSuggestion(
                    id: "\(groupKey.dateKey)-\(groupKey.issueKey)-\(snappedStart)",
                    issue: issueSummary,
                    startDate: groupKey.dateKey,
                    startTimeSeconds: snappedStart,
                    durationSeconds: boundedDuration,
                    events: cluster
                )
                suggestionsByDate[groupKey.dateKey, default: []].append(suggestion)
            }
        }

        for key in suggestionsByDate.keys {
            suggestionsByDate[key]?.sort { lhs, rhs in
                if lhs.startTimeSeconds != rhs.startTimeSeconds {
                    return lhs.startTimeSeconds < rhs.startTimeSeconds
                }
                return lhs.displayKey < rhs.displayKey
            }
        }

        return suggestionsByDate
    }

    /// Converts company macOS Calendar events into 15m-aligned Tempo suggestions, auto-linking any Jira
    /// ticket key mentioned in the event title, notes, or location, and suppressing events already logged.
    public static func buildCalendarSuggestions(
        from calendarEvents: [TempoCalendarSourceEvent],
        loggedWorklogs: [TempoWorklog],
        weekDateKeys: Set<String>,
        knownIssuesByKey: [String: TempoIssueSummary] = [:],
        calendar: Calendar = TempoWeekMath.isoCalendar
    ) -> [String: [TempoSuggestion]] {
        guard !calendarEvents.isEmpty else { return [:] }
        let worklogsByDate = Dictionary(grouping: loggedWorklogs, by: \.startDate)
        var result: [String: [TempoSuggestion]] = [:]

        for event in calendarEvents {
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, event.endDate > event.startDate else { continue }
            let dateKey = TempoWeekMath.dateKey(for: event.startDate, calendar: calendar)
            guard weekDateKeys.contains(dateKey) else { continue }

            let rawStart = secondsSinceMidnight(for: event.startDate, calendar: calendar)
            let snappedStart = (rawStart / 900) * 900
            let rawDuration = Int(event.endDate.timeIntervalSince(event.startDate))
            let roundedDuration = max(900, ((rawDuration + 450) / 900) * 900)
            let boundedDuration = max(900, min(roundedDuration, max(900, 86_400 - snappedStart)))
            let endSecs = min(86_400, snappedStart + boundedDuration)

            let detectedKey = extractJiraKey(from: title)
                ?? event.notes.flatMap(extractJiraKey(from:))
                ?? event.location.flatMap(extractJiraKey(from:))

            let linkedIssue: TempoIssueSummary
            if let key = detectedKey {
                if let known = knownIssuesByKey[key] {
                    linkedIssue = known
                } else {
                    linkedIssue = TempoIssueSummary(id: 0, key: key, summary: title, issueTypeName: "Task")
                }
            } else {
                linkedIssue = TempoIssueSummary(id: 0, key: "", summary: title, issueTypeName: "Task")
            }

            // Suppress if an overlapping worklog already covers this meeting (by linked issue or matching title)
            let dayWorklogs = worklogsByDate[dateKey] ?? []
            let alreadyLogged = dayWorklogs.contains { wl in
                let overlaps = snappedStart < wl.endTimeSeconds && endSecs > wl.startTimeSeconds
                guard overlaps else { return false }
                if let key = detectedKey,
                   wl.issue?.key.caseInsensitiveCompare(key) == .orderedSame
                {
                    return true
                }
                if let desc = wl.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !desc.isEmpty,
                   desc.caseInsensitiveCompare(title) == .orderedSame
                {
                    return true
                }
                return false
            }
            if alreadyLogged { continue }

            let suggestion = TempoSuggestion(
                id: "cal-\(dateKey)-\(event.id)",
                issue: linkedIssue,
                startDate: dateKey,
                startTimeSeconds: snappedStart,
                durationSeconds: boundedDuration,
                events: [],
                source: .calendar,
                calendarTitle: event.calendarTitle.isEmpty ? event.sourceTitle : event.calendarTitle,
                eventTitle: title
            )
            result[dateKey, default: []].append(suggestion)
        }

        for key in result.keys {
            result[key]?.sort { lhs, rhs in
                if lhs.startTimeSeconds != rhs.startTimeSeconds {
                    return lhs.startTimeSeconds < rhs.startTimeSeconds
                }
                return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
            }
        }
        return result
    }

    /// Merges Jira activity suggestions and calendar event suggestions per day in chronological order.
    public static func mergeSuggestions(
        jira: [String: [TempoSuggestion]],
        calendar: [String: [TempoSuggestion]]
    ) -> [String: [TempoSuggestion]] {
        guard !calendar.isEmpty else { return jira }
        var merged = jira
        for (dateKey, calItems) in calendar {
            var combined = merged[dateKey] ?? []
            combined.append(contentsOf: calItems)
            combined.sort { lhs, rhs in
                if lhs.startTimeSeconds != rhs.startTimeSeconds {
                    return lhs.startTimeSeconds < rhs.startTimeSeconds
                }
                if lhs.durationSeconds != rhs.durationSeconds {
                    return lhs.durationSeconds > rhs.durationSeconds
                }
                return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
            }
            merged[dateKey] = combined
        }
        return merged
    }

    private static let embeddedTicketKeyRegex = try! NSRegularExpression(
        pattern: #"\b([A-Z][A-Z0-9]{1,14}-[1-9][0-9]*)\b"#
    )

    private static func extractJiraKey(from text: String) -> String? {
        let ns = text as NSString
        guard let match = embeddedTicketKeyRegex.firstMatch(
            in: text,
            range: NSRange(location: 0, length: ns.length)
        ) else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func secondsSinceMidnight(for date: Date, calendar: Calendar) -> Int {
        let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
        return (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)
    }
}
