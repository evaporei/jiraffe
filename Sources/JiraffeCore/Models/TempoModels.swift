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

public struct TempoDayColumn: Sendable, Identifiable, Equatable, Codable {
    public var id: String { dateKey }
    public let dateKey: String
    public let date: Date
    public let requiredSeconds: Int
    public let dayType: String
    public let worklogs: [TempoWorklog]

    public init(
        dateKey: String,
        date: Date,
        requiredSeconds: Int,
        dayType: String = "WORKING_DAY",
        worklogs: [TempoWorklog]
    ) {
        self.dateKey = dateKey
        self.date = date
        self.requiredSeconds = max(0, requiredSeconds)
        self.dayType = dayType
        self.worklogs = worklogs
    }

    public var loggedSeconds: Int {
        worklogs.reduce(0) { $0 + $1.timeSpentSeconds }
    }

    public var isNonWorkingDay: Bool {
        requiredSeconds == 0
    }

    public var isHoliday: Bool {
        dayType.uppercased().contains("HOLIDAY")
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

    public var totalWorklogCount: Int {
        days.reduce(0) { $0 + $1.worklogs.count }
    }

    public var sidebarBadgeText: String {
        let logged = TempoDurationFormatter.format(seconds: totalLoggedSeconds)
        let required = TempoDurationFormatter.format(seconds: totalRequiredSeconds)
        return "\(logged)/\(required)"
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
    public static var isoCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2 // Monday
        calendar.minimumDaysInFirstWeek = 4
        calendar.timeZone = .current
        return calendar
    }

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

        let dayMonth = DateFormatter()
        dayMonth.calendar = calendar
        dayMonth.timeZone = calendar.timeZone
        dayMonth.locale = Locale(identifier: "en_US_POSIX")
        dayMonth.dateFormat = "dd MMM"

        let endWithYear = DateFormatter()
        endWithYear.calendar = calendar
        endWithYear.timeZone = calendar.timeZone
        endWithYear.locale = Locale(identifier: "en_US_POSIX")
        endWithYear.dateFormat = "dd MMM, yyyy"

        return "\(dayMonth.string(from: start)) – \(endWithYear.string(from: end))"
    }

    /// Default schedule fallback when Tempo's user-schedule endpoint is unavailable (Mon–Fri 8h, Sat–Sun 0h).
    public static func defaultRequiredSeconds(for date: Date, calendar: Calendar = isoCalendar) -> Int {
        let weekday = calendar.component(.weekday, from: date)
        return (weekday == 1 || weekday == 7) ? 0 : 8 * 3600
    }

    /// Assigns non-overlapping horizontal columns to worklogs in a day so overlapping entries sit side-by-side.
    public static func layoutWorklogs(_ worklogs: [TempoWorklog], minimumVisualSeconds: Int = 900) -> [TempoPositionedWorklog] {
        guard !worklogs.isEmpty else { return [] }

        let sorted = worklogs.sorted { lhs, rhs in
            if lhs.startTimeSeconds != rhs.startTimeSeconds {
                return lhs.startTimeSeconds < rhs.startTimeSeconds
            }
            if lhs.timeSpentSeconds != rhs.timeSpentSeconds {
                return lhs.timeSpentSeconds > rhs.timeSpentSeconds
            }
            return lhs.id < rhs.id
        }

        // Partition into connected overlap clusters
        var clusters: [[TempoWorklog]] = []
        var currentCluster: [TempoWorklog] = []
        var clusterMaxEnd = 0

        for item in sorted {
            let visualEnd = item.startTimeSeconds + max(item.timeSpentSeconds, minimumVisualSeconds)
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

        var positioned: [TempoPositionedWorklog] = []
        for cluster in clusters {
            var columnEndTimes: [Int] = []
            var assigned: [(TempoWorklog, Int)] = []

            for item in cluster {
                let visualEnd = item.startTimeSeconds + max(item.timeSpentSeconds, minimumVisualSeconds)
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
                    TempoPositionedWorklog(
                        worklog: item,
                        columnIndex: colIdx,
                        columnCount: totalColumns
                    )
                )
            }
        }

        return positioned
    }
}
