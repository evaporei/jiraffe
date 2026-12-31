import Foundation
@_exported import JiraffeFFI

// MARK: - Story Points & ISO Date Helpers

public enum StoryPointsFormatter {
    public static func format(_ points: Double) -> String {
        formatStoryPointsFfi(points: points)
    }
}

/// Thread-safe cached `yyyy-MM-dd` ISO date parser/formatter shared across views & models.
public enum ISO8601DateOnlyFormatter {
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func date(from isoDate: String) -> Date? {
        lock.withLock { formatter.date(from: isoDate) }
    }

    public static func string(from date: Date) -> String {
        lock.withLock { formatter.string(from: date) }
    }

    public static func displayString(from isoDate: String) -> String {
        if let parsed = date(from: isoDate) {
            return parsed.formatted(date: .abbreviated, time: .omitted)
        }
        return isoDate
    }
}

// MARK: - ADF / Markdown Helper Shims (backed by Rust jiraffe-core)

public enum ADFParser {
    public static func parseDocument(from jsonData: Data) -> [RichBlock] {
        guard let str = String(data: jsonData, encoding: .utf8) else { return [] }
        return parseAdfDocumentJson(jsonStr: str)
    }

    public static func parseMarkdown(_ text: String) -> [RichBlock] {
        parseMarkdownToBlocks(text: text)
    }

    public static func linkifyBareURLs(_ markdown: String) -> String {
        linkifyBareUrls(markdown: markdown)
    }
}

public enum ADFMarkdownSerializer {
    public static func markdown(from blocks: [RichBlock]) -> String {
        adfMarkdownFromBlocks(blocks: blocks)
    }
}

// MARK: - Ticket Key & Link Parser Shim (backed by Rust jiraffe-core)

public enum TicketKeyParser {
    public static func extractKey(from rawInput: String) -> String? {
        extractTicketKey(rawInput: rawInput)
    }

    public static func extractLinkTarget(
        from rawInput: String,
        jiraHost: String? = nil
    ) -> JiraLinkTarget? {
        parseTicketLink(rawInput: rawInput, jiraHost: jiraHost)
    }

    public static func parseJiraURL(_ url: URL, jiraHost: String? = nil) -> JiraLinkTarget? {
        parseTicketLink(rawInput: url.absoluteString, jiraHost: jiraHost)
    }

    public static func isValidTicketKey(_ candidate: String) -> Bool {
        JiraffeFFI.isValidTicketKey(candidate: candidate)
    }
}

// MARK: - Mention Helper Shim (backed by Rust jiraffe-core)

public enum MentionHelper {
    public static func activeMentionQuery(in text: String, cursorUTF16Offset: Int) -> ActiveMentionQuery? {
        guard cursorUTF16Offset >= 0 else { return nil }
        return JiraffeFFI.activeMentionQuery(
            text: text,
            cursorUtf16Offset: UInt32(cursorUTF16Offset)
        )
    }

    public static func applyingMention(
        _ user: Assignee,
        replacing range: NSRange,
        in text: String
    ) -> (text: String, newCursorUTF16Offset: Int) {
        let result = applyMention(
            user: user,
            startUtf16: UInt32(max(0, range.location)),
            lengthUtf16: UInt32(max(0, range.length)),
            text: text
        )
        return (result.text, Int(result.newCursorUtf16))
    }

    public static func collectLocalCandidates(
        detail: TicketDetail?,
        boardAssignees: [Assignee]
    ) -> [Assignee] {
        collectLocalMentionCandidates(detail: detail, boardAssignees: boardAssignees)
    }

    public static func mentionMap(from users: [Assignee]) -> [String: String] {
        mentionMapFromUsers(users: users)
    }

    public static func rankCandidates(
        local: [Assignee],
        remote: [Assignee],
        query: String,
        limit: Int = 8
    ) -> [Assignee] {
        rankMentionCandidates(
            local: local,
            remote: remote,
            query: query,
            limit: UInt32(max(0, limit))
        )
    }
}

// MARK: - In-Ticket Find Shim (backed by Rust jiraffe-core)

public enum TicketFindHelper {
    public static func findMatches(in detail: TicketDetail, query: String) -> [TicketFindMatch] {
        findTicketMatches(detail: detail, query: query)
    }

    public static func occurrenceCount(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(
                  of: needle,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<haystack.endIndex
              )
        {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    public static func plainText(for block: RichBlock) -> String {
        switch block {
        case .heading(_, _, let md), .paragraph(_, let md), .blockquote(_, let md):
            return md
        case .bulletList(_, let items), .orderedList(_, let items):
            return items.joined(separator: "\n")
        case .codeBlock(_, _, let code):
            return code
        case .panel(_, _, let nested):
            return nested.map { plainText(for: $0.asRichBlock) }.joined(separator: "\n")
        case .rule:
            return ""
        case .table(_, let rows):
            return rows.map { $0.joined(separator: " ") }.joined(separator: "\n")
        }
    }
}

// MARK: - Tempo Formatters, Week Math & Suggestions Shims (backed by Rust jiraffe-core)

public enum TempoDurationFormatter {
    public static func format(seconds: Int) -> String {
        formatTempoDuration(seconds: Int32(clamping: seconds))
    }

    public static func formatClock(secondsFromMidnight: Int) -> String {
        formatTempoClock(secondsFromMidnight: Int32(clamping: secondsFromMidnight))
    }

    public static func formatClockForAPI(secondsFromMidnight: Int) -> String {
        formatTempoClockForApi(secondsFromMidnight: Int32(clamping: secondsFromMidnight))
    }

    public static func parseDurationSeconds(_ input: String) -> Int? {
        parseTempoDurationSeconds(input: input).map(Int.init)
    }

    public static func parseStartTimeSeconds(_ value: String?) -> Int {
        Int(parseTempoStartTimeSeconds(value: value))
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

    public static func monday(containing date: Date, calendar: Calendar = isoCalendar) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay)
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

    public static func weekRangeLabel(startingMonday mondayDate: Date, calendar: Calendar = isoCalendar) -> String {
        JiraffeFFI.weekRangeLabel(mondayDateKey: dateKey(for: mondayDate, calendar: calendar))
    }

    public static func defaultRequiredSeconds(for date: Date, calendar: Calendar = isoCalendar) -> Int {
        let weekday = calendar.component(.weekday, from: date)
        return (weekday == 1 || weekday == 7) ? 0 : 8 * 3600
    }

    public static func snapMovedWorklog(
        pointerX: Double,
        pointerY: Double,
        grabOffsetY: Double,
        durationSeconds: Int,
        hourHeight: Double,
        gridWidth: Double,
        dayCount: Int
    ) -> (dayIndex: Int, startTimeSeconds: Int) {
        let snapped = JiraffeFFI.snapMovedWorklog(
            pointerX: pointerX,
            pointerY: pointerY,
            grabOffsetY: grabOffsetY,
            durationSeconds: Int32(clamping: durationSeconds),
            hourHeight: hourHeight,
            gridWidth: gridWidth,
            dayCount: Int32(clamping: dayCount)
        )
        return (Int(snapped.dayIndex), Int(snapped.startTimeSeconds))
    }

    public static func layoutEntries(
        _ entries: [TempoCalendarEntry],
        minimumVisualSeconds: Int = 900
    ) -> [TempoPositionedEntry] {
        layoutTempoEntries(
            entries: entries,
            minimumVisualSeconds: Int32(clamping: minimumVisualSeconds)
        )
    }
}

public enum TempoSuggestionBuilder {
    public static func buildSuggestions(
        from events: [TempoActivityEvent],
        loggedWorklogs: [TempoWorklog],
        weekDateKeys: Set<String>
    ) -> [String: [TempoSuggestion]] {
        buildJiraSuggestions(
            events: events,
            loggedWorklogs: loggedWorklogs,
            weekDateKeys: Array(weekDateKeys)
        )
    }

    public static func buildCalendarSuggestions(
        from calendarEvents: [TempoCalendarSourceEvent],
        loggedWorklogs: [TempoWorklog],
        weekDateKeys: Set<String>,
        knownIssuesByKey: [String: TempoIssueSummary] = [:]
    ) -> [String: [TempoSuggestion]] {
        JiraffeFFI.buildCalendarSuggestions(
            calendarEvents: calendarEvents,
            loggedWorklogs: loggedWorklogs,
            weekDateKeys: Array(weekDateKeys),
            knownIssuesByKey: knownIssuesByKey
        )
    }

    public static func mergeSuggestions(
        jira: [String: [TempoSuggestion]],
        calendar: [String: [TempoSuggestion]]
    ) -> [String: [TempoSuggestion]] {
        mergeTempoSuggestions(jira: jira, calendar: calendar)
    }
}

public enum CompanyCalendarFilter {
    public static func domain(fromEmail email: String) -> String? {
        companyDomainFromEmail(email: email)
    }

    public static func calendarMatchesCompany(
        calendarTitle: String,
        sourceTitle: String,
        userEmail: String,
        companyDomain: String
    ) -> Bool {
        JiraffeFFI.calendarMatchesCompany(
            calendarTitle: calendarTitle,
            sourceTitle: sourceTitle,
            userEmail: userEmail,
            companyDomain: companyDomain
        )
    }

    public static func filterCompanyEvents(
        _ events: [TempoCalendarSourceEvent],
        userEmail: String
    ) -> [TempoCalendarSourceEvent] {
        filterCompanyCalendarEvents(events: events, userEmail: userEmail)
    }
}
