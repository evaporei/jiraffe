import Foundation
@testable import JiraffeCore
import Testing

@Suite("Tempo Week View, Suggestions & Calendar Filter (Rust FFI)")
struct TempoTests {
    @Test("Formats Tempo durations and wall-clock times accurately")
    func formatsDurationsAndClockTimes() {
        #expect(TempoDurationFormatter.format(seconds: 0) == "0h")
        #expect(TempoDurationFormatter.format(seconds: 900) == "15m")
        #expect(TempoDurationFormatter.format(seconds: 3600) == "1h")
        #expect(TempoDurationFormatter.format(seconds: 5400) == "1h 30m")
        #expect(TempoDurationFormatter.format(seconds: 28_800) == "8h")
        #expect(TempoDurationFormatter.format(seconds: 144_000) == "40h")

        #expect(TempoDurationFormatter.parseStartTimeSeconds("09:30:00") == 9 * 3600 + 30 * 60)
        #expect(TempoDurationFormatter.parseStartTimeSeconds("06:15:00") == 6 * 3600 + 15 * 60)
        #expect(TempoDurationFormatter.parseStartTimeSeconds(nil) == 9 * 3600)

        #expect(TempoDurationFormatter.formatClock(secondsFromMidnight: 10 * 3600) == "10:00")
        #expect(TempoDurationFormatter.formatClock(secondsFromMidnight: 12 * 3600 + 15 * 60) == "12:15")
        #expect(TempoDurationFormatter.formatClockForAPI(secondsFromMidnight: 9 * 3600 + 45 * 60) == "09:45:00")

        #expect(TempoDurationFormatter.parseDurationSeconds("1h") == 3600)
        #expect(TempoDurationFormatter.parseDurationSeconds("1h 30m") == 5400)
        #expect(TempoDurationFormatter.parseDurationSeconds("45m") == 2700)
        #expect(TempoDurationFormatter.parseDurationSeconds("1.5h") == 5400)
        #expect(TempoDurationFormatter.parseDurationSeconds("2") == 7200)
        #expect(TempoDurationFormatter.parseDurationSeconds("1:15") == 4500)
        #expect(TempoDurationFormatter.parseDurationSeconds("invalid") == nil)
        #expect(TempoDurationFormatter.parseDurationSeconds("0h") == nil)
    }

    @Test("Computes Monday-start ISO weeks, range labels, and side-by-side overlap columns")
    func computesWeekMathAndOverlapLayout() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let wednesday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15)))
        let monday = TempoWeekMath.monday(containing: wednesday, calendar: calendar)
        #expect(TempoWeekMath.dateKey(for: monday, calendar: calendar) == "2026-12-28")

        let dates = TempoWeekMath.weekDates(startingMonday: monday, calendar: calendar)
        #expect(dates.count == 7)
        #expect(TempoWeekMath.dateKey(for: dates.first!, calendar: calendar) == "2026-12-28")
        #expect(TempoWeekMath.dateKey(for: dates.last!, calendar: calendar) == "2027-01-03")
        #expect(TempoWeekMath.weekRangeLabel(startingMonday: monday, calendar: calendar) == "28 Dec – 03 Jan, 2027")

        let nextMonday = TempoWeekMath.shiftWeek(fromMonday: monday, byWeeks: 1, calendar: calendar)
        #expect(TempoWeekMath.dateKey(for: nextMonday, calendar: calendar) == "2027-01-04")

        let a = TempoWorklog(id: 1, issueId: 10, startDate: "2026-12-28", startTimeSeconds: 9 * 3600, timeSpentSeconds: 3600)
        let b = TempoWorklog(id: 2, issueId: 11, startDate: "2026-12-28", startTimeSeconds: 9 * 3600 + 1800, timeSpentSeconds: 3600)
        let c = TempoWorklog(id: 3, issueId: 12, startDate: "2026-12-28", startTimeSeconds: 14 * 3600, timeSpentSeconds: 3600)

        let positioned = TempoWeekMath.layoutEntries([.worklog(worklog: c), .worklog(worklog: b), .worklog(worklog: a)])
        let byID = Dictionary(uniqueKeysWithValues: positioned.map { ($0.id, $0) })
        #expect(byID["w-1"]?.columnCount == 2)
        #expect(byID["w-2"]?.columnCount == 2)
        #expect(byID["w-1"]?.columnIndex != byID["w-2"]?.columnIndex)
        #expect(byID["w-3"]?.columnCount == 1)
        #expect(byID["w-3"]?.columnIndex == 0)
    }

    @Test("Clusters Jira activity into 15m-snapped suggestions and deduplicates against logged worklogs")
    func buildsAndDeduplicatesSuggestions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func makeTime(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }

        let e1 = TempoActivityEvent(
            issueKey: "DEMO-101",
            issueId: 101,
            summary: "Fix connector retry",
            issueTypeName: "Bug",
            timestamp: try makeTime(28, 12, 20),
            kind: .edited,
            detail: "Edited status"
        )
        let e2 = TempoActivityEvent(
            issueKey: "DEMO-101",
            issueId: 101,
            summary: "Fix connector retry",
            issueTypeName: "Bug",
            timestamp: try makeTime(28, 12, 58),
            kind: .commented,
            detail: "Commented"
        )
        let e3 = TempoActivityEvent(
            issueKey: "DEMO-202",
            issueId: 202,
            summary: "Already logged task",
            issueTypeName: "Task",
            timestamp: try makeTime(28, 10, 10),
            kind: .edited
        )
        let logged = TempoWorklog(
            id: 901,
            issueId: 202,
            issue: TempoIssueSummary(id: 202, key: "DEMO-202", summary: "Already logged task"),
            startDate: "2026-12-28",
            startTimeSeconds: 10 * 3600,
            timeSpentSeconds: 3600
        )

        let suggestions = buildJiraSuggestionsUtc(
            events: [e1, e2, e3],
            loggedWorklogs: [logged],
            weekDateKeys: ["2026-12-28"],
            clusterGapMs: 3_600_000,
            maxSessionSeconds: 4 * 3600
        )
        let dayItems = try #require(suggestions["2026-12-28"])
        #expect(dayItems.count == 1)
        #expect(dayItems[0].displayKey == "DEMO-101")
        #expect(dayItems[0].startTimeSeconds == 12 * 3600 + 15 * 60)
        #expect(dayItems[0].durationSeconds == 45 * 60)
    }

    @Test("TempoViewModel ignores passive tab views and persists real ticket edits with throttling")
    @MainActor
    func recordsThrottledLocalTicketActivity() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = JiraffeEngineProvider.atDirectory(tempDir)
        let vm = TempoViewModel(engine: engine, calendarProvider: DisabledCalendarEventProvider())
        let now = Date()

        vm.recordTicketActivity(key: "JRF-10", summary: "Passive view", kind: .viewed, at: now)
        vm.recordTicketActivity(key: "JRF-10", summary: "Edited title", kind: .edited, at: now)
        vm.recordTicketActivity(key: "JRF-10", summary: "Edited again 2m later", kind: .edited, at: now.addingTimeInterval(120))
        vm.recordTicketActivity(key: "JRF-10", summary: "Commented", kind: .commented, at: now.addingTimeInterval(180))
        engine.flushPersistenceSync()

        let reloaded = engine.loadTicketActivitySync()
        #expect(reloaded.count == 2)
        #expect(reloaded.map(\.kind) == [.edited, .commented])
    }

    @Test("Toggles and persists starred Tempo favorite issues across launches")
    @MainActor
    func persistsFavoriteIssues() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = JiraffeEngineProvider.atDirectory(tempDir)
        let vm1 = TempoViewModel(engine: engine, calendarProvider: DisabledCalendarEventProvider())
        let issue = TempoIssueSummary(id: 404, key: "JRF-404", summary: "Connector retry", issueTypeName: "Bug")

        vm1.toggleFavoriteIssue(issue)
        #expect(vm1.isFavoriteIssue(key: "jrf-404"))
        engine.flushPersistenceSync()

        let engine2 = JiraffeEngineProvider.atDirectory(tempDir)
        let vm2 = TempoViewModel(engine: engine2, calendarProvider: DisabledCalendarEventProvider())
        #expect(vm2.isFavoriteIssue(key: "JRF-404"))

        vm2.toggleFavoriteIssue(issue)
        #expect(!vm2.isFavoriteIssue(key: "JRF-404"))
        engine2.flushPersistenceSync()

        let vm3 = TempoViewModel(engine: JiraffeEngineProvider.atDirectory(tempDir), calendarProvider: DisabledCalendarEventProvider())
        #expect(vm3.favoriteIssues.isEmpty)
    }

    @Test("Snaps dragged worklogs across days and times while preserving grab offset and bounds")
    func snapsDraggedWorklogs() {
        // 7 columns across 700pt width (100pt/day), 60pt/hour
        let moved = TempoWeekMath.snapMovedWorklog(
            pointerX: 250,       // day index 2 (Wednesday)
            pointerY: 645,       // 10.75h
            grabOffsetY: 30,     // grabbed 30m below top -> top at 10:15
            durationSeconds: 3600,
            hourHeight: 60,
            gridWidth: 700,
            dayCount: 7
        )
        #expect(moved.dayIndex == 2)
        #expect(moved.startTimeSeconds == 10 * 3600 + 15 * 60)

        // Clamps out-of-bounds pointer to valid range
        let clamped = TempoWeekMath.snapMovedWorklog(
            pointerX: 9999,
            pointerY: 9999,
            grabOffsetY: 0,
            durationSeconds: 3600,
            hourHeight: 60,
            gridWidth: 700,
            dayCount: 7
        )
        #expect(clamped.dayIndex == 6)
        #expect(clamped.startTimeSeconds == 23 * 3600)
    }

    @Test("Filters @company calendar events, links Jira ticket keys, and suppresses logged meetings")
    func filtersCompanyCalendarEventsAndBuildsSuggestions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func makeUTC(_ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: hour, minute: minute)))
        }

        let workMeeting = TempoCalendarSourceEvent(
            id: "ev-work",
            title: "JRF-404 architecture review",
            startDate: try makeUTC(10, 0),
            endDate: try makeUTC(11, 0),
            calendarTitle: "grace@savanna.dev",
            sourceTitle: "Google",
            organizerEmail: "ada@savanna.dev"
        )
        let personalEvent = TempoCalendarSourceEvent(
            id: "ev-personal",
            title: "Dentist",
            startDate: try makeUTC(14, 0),
            endDate: try makeUTC(15, 0),
            calendarTitle: "Personal",
            sourceTitle: "iCloud"
        )
        let declinedWork = TempoCalendarSourceEvent(
            id: "ev-declined",
            title: "Optional sync",
            startDate: try makeUTC(16, 0),
            endDate: try makeUTC(17, 0),
            calendarTitle: "grace@savanna.dev",
            sourceTitle: "Google",
            isDeclined: true
        )

        let filtered = CompanyCalendarFilter.filterCompanyEvents(
            [workMeeting, personalEvent, declinedWork],
            userEmail: "grace@savanna.dev"
        )
        #expect(filtered.map(\.id) == ["ev-work"])

        let suggestions = buildCalendarSuggestionsUtc(
            calendarEvents: filtered,
            loggedWorklogs: [],
            weekDateKeys: ["2026-12-28"],
            knownIssuesByKey: [
                "JRF-404": TempoIssueSummary(id: 10404, key: "JRF-404", summary: "Retry bug", issueTypeName: "Bug")
            ]
        )
        let items = try #require(suggestions["2026-12-28"])
        #expect(items.count == 1)
        #expect(items[0].isCalendarEvent)
        #expect(items[0].issue.key == "JRF-404")
        #expect(items[0].issue.id == 10404)
        #expect(items[0].durationSeconds == 3600)
    }

    @Test("TempoViewModel demo mode logs, duplicates, updates, and deletes worklogs cleanly")
    @MainActor
    func demoWorklogCrudFlow() async throws {
        let stores = DemoData.makeDemoStores()
        let vm = stores.tempoViewModel
        let initialDay = try #require(vm.displayDays.first)
        let initialCount = initialDay.worklogs.count

        let issue = TempoIssueSummary(id: 10404, key: "JRF-404", summary: "Retry bug", issueTypeName: "Bug")
        let created = try await vm.logWorklog(
            issue: issue,
            date: initialDay.date,
            startTimeSeconds: 15 * 3600,
            timeSpentSeconds: 1800,
            description: "Investigated retry loop"
        )
        #expect(vm.displayDays[0].worklogs.count == initialCount + 1)

        let cloned = try await vm.duplicateWorklog(created)
        #expect(cloned.id != created.id)
        #expect(vm.displayDays[0].worklogs.count == initialCount + 2)

        let resized = try await vm.updateWorklog(
            cloned,
            startTimeSeconds: 16 * 3600,
            timeSpentSeconds: 3600,
            description: "Extended investigation"
        )
        #expect(resized.startTimeSeconds == 16 * 3600)
        #expect(resized.timeSpentSeconds == 3600)

        try await vm.deleteWorklog(created)
        try await vm.deleteWorklog(resized)
        #expect(vm.displayDays[0].worklogs.count == initialCount)
    }
}
