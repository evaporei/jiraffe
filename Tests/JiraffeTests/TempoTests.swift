import Foundation
@testable import JiraffeCore
import Testing

@Suite("Tempo Week View & API")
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

        // Wednesday 2026-12-30 should resolve to Monday 2026-12-28 .. Sunday 2027-01-03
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

        // Overlap layout: two overlapping morning entries split into 2 columns, separate afternoon entry gets 1 column
        let a = TempoWorklog(id: 1, issueId: 10, startDate: "2026-12-28", startTimeSeconds: 9 * 3600, timeSpentSeconds: 3600)
        let b = TempoWorklog(id: 2, issueId: 11, startDate: "2026-12-28", startTimeSeconds: 9 * 3600 + 1800, timeSpentSeconds: 3600)
        let c = TempoWorklog(id: 3, issueId: 12, startDate: "2026-12-28", startTimeSeconds: 14 * 3600, timeSpentSeconds: 3600)

        let positioned = TempoWeekMath.layoutWorklogs([c, b, a])
        let byID = Dictionary(uniqueKeysWithValues: positioned.map { ($0.id, $0) })
        #expect(byID[1]?.columnCount == 2)
        #expect(byID[2]?.columnCount == 2)
        #expect(byID[1]?.columnIndex != byID[2]?.columnIndex)
        #expect(byID[3]?.columnCount == 1)
        #expect(byID[3]?.columnIndex == 0)
    }

    @Test("TempoClient sends Bearer auth, paginates worklogs, and decodes user schedule")
    func tempoClientFetchesWorklogsAndSchedule() async throws {
        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-tempo-token")
            #expect(!url.absoluteString.contains("%25"))

            if url.path == "/4/worklogs/user/712020:acc-1" {
                let isPage2 = url.query?.contains("offset=1") == true
                if !isPage2 {
                    return (
                        """
                        {
                          "metadata": {
                            "next": "https://api.tempo.io/4/worklogs/user/712020:acc-1?from=2026-12-28&to=2027-01-03&offset=1"
                          },
                          "results": [
                            {
                              "tempoWorklogId": 501,
                              "issue": { "id": 10404 },
                              "timeSpentSeconds": 3600,
                              "billableSeconds": 3600,
                              "startDate": "2026-12-28",
                              "startTime": "10:00:00",
                              "description": "Morning bug fix"
                            }
                          ]
                        }
                        """,
                        200
                    )
                } else {
                    return (
                        """
                        {
                          "metadata": {},
                          "results": [
                            {
                              "tempoWorklogId": 502,
                              "issue": { "id": 10512 },
                              "timeSpentSeconds": 900,
                              "startDate": "2026-12-28",
                              "startTime": "12:00:00",
                              "description": ""
                            }
                          ]
                        }
                        """,
                        200
                    )
                }
            }

            if url.path == "/4/user-schedule/712020:acc-1" {
                return (
                    """
                    {
                      "results": [
                        { "date": "2026-12-28", "requiredSeconds": 28800, "type": "WORKING_DAY" },
                        { "date": "2027-01-01", "requiredSeconds": 0, "type": "HOLIDAY" }
                      ]
                    }
                    """,
                    200
                )
            }

            return ("{}", 404)
        }

        let client = TempoClient(apiToken: "test-tempo-token", transport: transport)
        let worklogs = try await client.fetchWorklogs(accountId: "712020:acc-1", from: "2026-12-28", to: "2027-01-03")
        #expect(worklogs.count == 2)
        #expect(worklogs[0].id == 501)
        #expect(worklogs[0].startTimeSeconds == 10 * 3600)
        #expect(worklogs[0].description == "Morning bug fix")
        #expect(worklogs[1].id == 502)
        #expect(worklogs[1].timeSpentSeconds == 900)
        #expect(worklogs[1].description == nil)

        let schedule = try await client.fetchUserSchedule(accountId: "712020:acc-1", from: "2026-12-28", to: "2027-01-03")
        #expect(schedule["2026-12-28"]?.requiredSeconds == 28_800)
        #expect(schedule["2027-01-01"]?.requiredSeconds == 0)
        #expect(schedule["2027-01-01"]?.isHoliday == true)
    }

    @Test("TempoViewModel enriches worklogs with known board tickets and batch Jira lookups")
    @MainActor
    func tempoViewModelLoadsAndEnrichesWeek() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-vm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let envURL = tempDir.appendingPathComponent(".env")
        try """
        JIRA_BASE_URL=https://demo.atlassian.net
        JIRA_EMAIL=dev@example.com
        JIRA_BOARD_ID=42
        ATTLASIAN_API_KEY=jira-key
        TEMPO_API_TOKEN=tempo-key
        """.write(to: envURL, atomically: true, encoding: .utf8)

        let provider = CredentialProvider(
            defaultDotEnvURL: envURL,
            keychain: InMemoryTempoKeychain(),
            tempoKeychain: InMemoryTempoKeychain(),
            defaultsSuiteName: "com.jiraffe.tests.tempo.\(UUID().uuidString)"
        )

        let calendar = TempoWeekMath.isoCalendar
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)))

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/myself" {
                return (#"{"accountId": "acc-42", "displayName": "Ada Leafelace"}"#, 200)
            }
            if url.path == "/4/worklogs/user/acc-42" {
                return (
                    """
                    {
                      "metadata": {},
                      "results": [
                        {
                          "tempoWorklogId": 701,
                          "issue": { "id": 1001 },
                          "timeSpentSeconds": 7200,
                          "startDate": "2026-12-28",
                          "startTime": "09:00:00",
                          "description": "From board cache"
                        },
                        {
                          "tempoWorklogId": 702,
                          "issue": { "id": 2002 },
                          "timeSpentSeconds": 3600,
                          "startDate": "2026-12-29",
                          "startTime": "14:00:00",
                          "description": "Fetched from Jira JQL"
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/user-schedule/acc-42" {
                return (
                    """
                    {
                      "results": [
                        { "date": "2026-12-28", "requiredSeconds": 28800, "type": "WORKING_DAY" },
                        { "date": "2026-12-29", "requiredSeconds": 28800, "type": "WORKING_DAY" }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/rest/api/3/search/jql" {
                let query = url.query?.removingPercentEncoding ?? ""
                if query.contains("expand=changelog") {
                    return (#"{"issues": []}"#, 200)
                }
                // Only issue 2002 should be requested because 1001 was already provided via knownTickets
                #expect(query.contains("2002"))
                #expect(!query.contains("1001"))
                return (
                    """
                    {
                      "issues": [
                        {
                          "id": "2002",
                          "key": "OPS-99",
                          "fields": {
                            "summary": "Alert triage",
                            "issuetype": { "name": "Bug" },
                            "status": { "name": "Done" }
                          }
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            return ("{}", 404)
        }

        let knownTicket = Ticket(
            id: "1001",
            key: "DEMO-101",
            summary: "Known board ticket",
            issueTypeName: "Story",
            status: TicketStatus(name: "In Progress", category: .inProgress)
        )

        let vm = TempoViewModel(
            initialDate: monday,
            credentialProvider: provider,
            persistenceStore: .disabled,
            transport: transport
        )
        await vm.refresh(knownTickets: [knownTicket])

        #expect(vm.errorMessage == nil)
        #expect(!vm.isMissingTempoToken)
        let snap = try #require(vm.snapshot)
        #expect(snap.user.displayName == "Ada Leafelace")
        #expect(snap.days.count == 7)
        #expect(snap.totalLoggedSeconds == 10_800) // 3h
        #expect(snap.days[0].worklogs.first?.displayKey == "DEMO-101")
        #expect(snap.days[1].worklogs.first?.displayKey == "OPS-99")
        #expect(snap.days[1].worklogs.first?.issue?.issueTypeName == "Bug")
    }

    @Test("Clusters Jira/Jiraffe activity into 15m-snapped suggestions and deduplicates against logged worklogs")
    func buildsAndDeduplicatesSuggestions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func makeTime(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }

        // Two events on DEMO-101 38 minutes apart -> clustered into one 12:15–13:00 (45m) suggestion
        let e1 = TempoActivityEvent(
            issueKey: "DEMO-101",
            issueId: 101,
            summary: "Fix connector retry",
            issueTypeName: "Bug",
            timestamp: try makeTime(28, 12, 18),
            kind: .viewed,
            detail: "Viewed in Jiraffe"
        )
        let e2 = TempoActivityEvent(
            issueKey: "DEMO-101",
            issueId: 101,
            summary: "Fix connector retry",
            issueTypeName: "Bug",
            timestamp: try makeTime(28, 12, 56),
            kind: .commented,
            detail: "Commented on ticket"
        )
        // Single event on DEMO-202 already covered by a logged worklog at 09:00–10:00 -> suppressed
        let e3 = TempoActivityEvent(
            issueKey: "DEMO-202",
            issueId: 202,
            summary: "Already logged task",
            issueTypeName: "Story",
            timestamp: try makeTime(28, 9, 20),
            kind: .edited,
            detail: "Updated Status"
        )
        // Single quick event on DEMO-303 -> 15m suggestion snapped to 14:30
        let e4 = TempoActivityEvent(
            issueKey: "DEMO-303",
            issueId: 303,
            summary: "Quick triage",
            issueTypeName: "Task",
            timestamp: try makeTime(29, 14, 37),
            kind: .edited,
            detail: "Updated Priority"
        )

        let logged = TempoWorklog(
            id: 1,
            issueId: 202,
            issue: TempoIssueSummary(id: 202, key: "DEMO-202", summary: "Already logged task"),
            startDate: "2026-12-28",
            startTimeSeconds: 9 * 3600,
            timeSpentSeconds: 3600
        )

        let byDate = TempoSuggestionBuilder.buildSuggestions(
            from: [e1, e2, e3, e4],
            loggedWorklogs: [logged],
            weekDateKeys: ["2026-12-28", "2026-12-29"],
            calendar: calendar
        )

        let mon = byDate["2026-12-28"] ?? []
        #expect(mon.count == 1)
        #expect(mon[0].displayKey == "DEMO-101")
        #expect(mon[0].startTimeSeconds == 12 * 3600 + 15 * 60)
        #expect(mon[0].durationSeconds == 45 * 60)
        #expect(mon[0].events.count == 2)

        let tue = byDate["2026-12-29"] ?? []
        #expect(tue.count == 1)
        #expect(tue[0].displayKey == "DEMO-303")
        #expect(tue[0].startTimeSeconds == 14 * 3600 + 30 * 60)
        #expect(tue[0].durationSeconds == 15 * 60)
    }

    @Test("JiraClient extracts current user's created, changelog, and comment activity within week")
    func fetchesJiraActivityEvents() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/search/jql" {
                return (
                    """
                    {
                      "issues": [
                        {
                          "id": "10410",
                          "key": "DEMO-410",
                          "fields": {
                            "summary": "Connector 404 retry bug",
                            "issuetype": { "name": "Bug" },
                            "created": "2026-12-28T11:05:00.000+0000",
                            "creator": { "accountId": "me-1" },
                            "comment": {
                              "comments": [
                                {
                                  "id": "c1",
                                  "author": { "accountId": "me-1" },
                                  "created": "2026-12-28T12:20:00.000+0000"
                                },
                                {
                                  "id": "c2",
                                  "author": { "accountId": "other-user" },
                                  "created": "2026-12-28T12:25:00.000+0000"
                                }
                              ]
                            }
                          },
                          "changelog": {
                            "histories": [
                              {
                                "id": "h1",
                                "author": { "accountId": "me-1" },
                                "created": "2026-12-28T12:15:00.000+0000",
                                "items": [{ "field": "status" }]
                              },
                              {
                                "id": "h2",
                                "author": { "accountId": "me-1" },
                                "created": "2026-12-20T10:00:00.000+0000",
                                "items": [{ "field": "summary" }]
                              }
                            ]
                          }
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            return ("{}", 404)
        }

        let client = JiraClient(
            config: JiraConfig(baseURL: URL(string: "https://demo.atlassian.net")!, email: "dev@example.com", boardId: 42, apiToken: "tok"),
            transport: transport
        )
        let events = try await client.fetchUserActivityEvents(
            accountId: "me-1",
            from: "2026-12-28",
            to: "2027-01-03",
            calendar: calendar
        )

        #expect(events.count == 3)
        #expect(events.contains(where: { $0.kind == .created && $0.issueKey == "DEMO-410" }))
        #expect(events.contains(where: { $0.kind == .edited && $0.detail == "Updated Status" }))
        #expect(events.contains(where: { $0.kind == .commented }))
    }

    @Test("TempoViewModel ignores passive tab views and persists real ticket edits with throttling")
    @MainActor
    func recordsAndPersistsLocalTicketActivity() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-activity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = PersistenceStore(baseDirectoryURL: tempDir)
        let calendar = TempoWeekMath.isoCalendar
        let t1 = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 5)))
        let t2 = t1.addingTimeInterval(120) // 2m later -> throttled

        // Pre-seed a legacy `.viewed` event on disk and verify TempoViewModel purges it on init
        persistence.saveTicketActivity([
            TempoActivityEvent(issueKey: "DEMO-OLD", summary: "Just browsed", timestamp: t1, kind: .viewed)
        ])

        let vm = TempoViewModel(initialDate: t1, persistenceStore: persistence)
        #expect(vm.displayDays[0].suggestions.isEmpty)

        // Passive `.viewed` recording must be ignored
        vm.recordTicketActivity(key: "DEMO-TAB", issueId: 88, summary: "Open tab", issueTypeName: "Task", kind: .viewed, at: t1)
        #expect(vm.displayDays[0].suggestions.isEmpty)

        // Active edit activity is recorded and throttled cleanly
        vm.recordTicketActivity(key: "DEMO-77", issueId: 77, summary: "Investigate timeout", issueTypeName: "Bug", kind: .edited, at: t1)
        vm.recordTicketActivity(key: "DEMO-77", issueId: 77, summary: "Investigate timeout", issueTypeName: "Bug", kind: .edited, at: t2)

        #expect(vm.totalSuggestedSeconds == 900)
        #expect(vm.displayDays[0].suggestions.count == 1)
        #expect(vm.displayDays[0].suggestions[0].displayKey == "DEMO-77")

        let reloaded = TempoViewModel(initialDate: t1, persistenceStore: persistence)
        #expect(reloaded.displayDays[0].suggestions.count == 1)
        #expect(reloaded.displayDays[0].suggestions[0].displayKey == "DEMO-77")
    }

    @Test("TempoClient creates and deletes worklogs with exact Tempo v4 payloads and TempoViewModel updates state")
    @MainActor
    func logsAndDeletesWorklogs() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let envURL = tempDir.appendingPathComponent(".env")
        try """
        JIRA_BASE_URL=https://demo.atlassian.net
        JIRA_EMAIL=dev@example.com
        JIRA_BOARD_ID=42
        ATTLASIAN_API_KEY=jira-key
        TEMPO_API_TOKEN=tempo-key
        """.write(to: envURL, atomically: true, encoding: .utf8)

        let provider = CredentialProvider(
            defaultDotEnvURL: envURL,
            keychain: InMemoryTempoKeychain(),
            tempoKeychain: InMemoryTempoKeychain(),
            defaultsSuiteName: "com.jiraffe.tests.tempo-log.\(UUID().uuidString)"
        )

        final class FlagBox: @unchecked Sendable {
            var didPost = false
            var didDelete = false
        }
        let flags = FlagBox()

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/myself" {
                return (#"{"accountId": "712020:acc-9", "displayName": "Grace Hopper"}"#, 200)
            }
            if url.path == "/4/worklogs/user/712020:acc-9" {
                return (#"{"metadata": {}, "results": []}"#, 200)
            }
            if url.path == "/4/user-schedule/712020:acc-9" {
                return (#"{"results": [{"date": "2026-12-28", "requiredSeconds": 28800, "type": "WORKING_DAY"}]}"#, 200)
            }
            if url.path == "/rest/api/3/search/jql" {
                return (#"{"issues": []}"#, 200)
            }
            if url.path == "/4/worklogs", request.httpMethod == "POST" {
                flags.didPost = true
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tempo-key")
                let bodyData = try #require(request.httpBody)
                let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
                #expect(json["authorAccountId"] as? String == "712020:acc-9")
                #expect(json["issueId"] as? Int == 10410)
                #expect(json["startDate"] as? String == "2026-12-28")
                #expect(json["startTime"] as? String == "10:15:00")
                #expect(json["timeSpentSeconds"] as? Int == 5400)
                #expect(json["billableSeconds"] as? Int == 5400)
                #expect(json["description"] as? String == "Debugging retry loop")
                return (
                    """
                    {
                      "tempoWorklogId": 88801,
                      "issue": { "id": 10410 },
                      "timeSpentSeconds": 5400,
                      "billableSeconds": 5400,
                      "startDate": "2026-12-28",
                      "startTime": "10:15:00",
                      "description": "Debugging retry loop"
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/worklogs/88801", request.httpMethod == "DELETE" {
                flags.didDelete = true
                return ("", 204)
            }
            return ("{}", 404)
        }

        let calendar = TempoWeekMath.isoCalendar
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 20)))

        let vm = TempoViewModel(
            initialDate: monday,
            credentialProvider: provider,
            persistenceStore: .disabled,
            transport: transport
        )
        vm.recordTicketActivity(
            key: "DEMO-410",
            issueId: 10410,
            summary: "Fix retry loop",
            issueTypeName: "Bug",
            kind: .commented,
            at: monday
        )
        await vm.refresh()
        #expect(vm.displayDays[0].suggestions.count == 1)

        let issue = TempoIssueSummary(id: 10410, key: "DEMO-410", summary: "Fix retry loop", issueTypeName: "Bug")
        let created = try await vm.logWorklog(
            issue: issue,
            date: monday,
            startTimeSeconds: 10 * 3600 + 15 * 60,
            timeSpentSeconds: 5400,
            description: "Debugging retry loop"
        )

        #expect(flags.didPost)
        #expect(created.id == 88801)
        #expect(vm.totalLoggedSeconds == 5400)
        #expect(vm.displayDays[0].worklogs.count == 1)
        // Matching suggestion on DEMO-410 at 10:15 should now be suppressed
        #expect(vm.displayDays[0].suggestions.isEmpty)

        try await vm.deleteWorklog(created)
        #expect(flags.didDelete)
        #expect(vm.totalLoggedSeconds == 0)
        #expect(vm.displayDays[0].worklogs.isEmpty)
        // Suggestion reappears once the worklog is deleted
        #expect(vm.displayDays[0].suggestions.count == 1)
    }

    @Test("Updates and extends existing Tempo worklogs via PUT with rollback on failure")
    @MainActor
    func extendsWorklogAndRollsBackOnFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-put-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let envURL = tempDir.appendingPathComponent(".env")
        try """
        JIRA_BASE_URL=https://demo.atlassian.net
        JIRA_EMAIL=dev@example.com
        JIRA_BOARD_ID=42
        ATTLASIAN_API_KEY=jira-key
        TEMPO_API_TOKEN=tempo-key
        """.write(to: envURL, atomically: true, encoding: .utf8)

        let provider = CredentialProvider(
            defaultDotEnvURL: envURL,
            keychain: InMemoryTempoKeychain(),
            tempoKeychain: InMemoryTempoKeychain(),
            defaultsSuiteName: "com.jiraffe.tests.tempo-put.\(UUID().uuidString)"
        )

        final class PutControl: @unchecked Sendable {
            var shouldFailNextPut = false
            var putCount = 0
        }
        let control = PutControl()

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/myself" {
                return (#"{"accountId": "712020:acc-9", "displayName": "Grace Hopper"}"#, 200)
            }
            if url.path == "/4/worklogs/user/712020:acc-9" {
                return (
                    """
                    {
                      "metadata": {},
                      "results": [
                        {
                          "tempoWorklogId": 77701,
                          "issue": { "id": 10410 },
                          "timeSpentSeconds": 900,
                          "billableSeconds": 900,
                          "startDate": "2026-12-28",
                          "startTime": "12:00:00",
                          "description": "Initial 15m"
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/user-schedule/712020:acc-9" {
                return (#"{"results": [{"date": "2026-12-28", "requiredSeconds": 28800, "type": "WORKING_DAY"}]}"#, 200)
            }
            if url.path == "/rest/api/3/search/jql" {
                let query = url.query?.removingPercentEncoding ?? ""
                if query.contains("expand=changelog") {
                    return (#"{"issues": []}"#, 200)
                }
                return (
                    """
                    {
                      "issues": [
                        {
                          "id": "10410",
                          "key": "DEMO-410",
                          "fields": { "summary": "Extendable ticket", "issuetype": { "name": "Bug" } }
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/worklogs/77701", request.httpMethod == "PUT" {
                control.putCount += 1
                if control.shouldFailNextPut {
                    return (#"{"message": "Server error"}"#, 500)
                }
                let bodyData = try #require(request.httpBody)
                let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
                #expect(json["authorAccountId"] as? String == "712020:acc-9")
                #expect(json["issueId"] as? Int == 10410)
                #expect(json["startDate"] as? String == "2026-12-28")
                #expect(json["startTime"] as? String == "12:00:00")
                #expect(json["timeSpentSeconds"] as? Int == 7200)
                #expect(json["billableSeconds"] as? Int == 7200)
                return (
                    """
                    {
                      "tempoWorklogId": 77701,
                      "issue": { "id": 10410 },
                      "timeSpentSeconds": 7200,
                      "billableSeconds": 7200,
                      "startDate": "2026-12-28",
                      "startTime": "12:00:00",
                      "description": "Extended to 2h"
                    }
                    """,
                    200
                )
            }
            return ("{}", 404)
        }

        let calendar = TempoWeekMath.isoCalendar
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)))
        let vm = TempoViewModel(
            initialDate: monday,
            credentialProvider: provider,
            persistenceStore: .disabled,
            transport: transport
        )
        await vm.refresh()
        let original = try #require(vm.displayDays[0].worklogs.first)
        #expect(original.timeSpentSeconds == 900)

        // Extend 15m -> 2h
        let updated = try await vm.updateWorklog(
            original,
            startTimeSeconds: 12 * 3600,
            timeSpentSeconds: 7200,
            description: "Extended to 2h"
        )
        #expect(control.putCount == 1)
        #expect(updated.timeSpentSeconds == 7200)
        #expect(vm.totalLoggedSeconds == 7200)
        #expect(vm.displayDays[0].worklogs.first?.timeSpentSeconds == 7200)
        #expect(vm.displayDays[0].worklogs.first?.displayKey == "DEMO-410")

        // Failure rolls back cleanly to 2h
        control.shouldFailNextPut = true
        do {
            _ = try await vm.updateWorklog(
                updated,
                startTimeSeconds: 12 * 3600,
                timeSpentSeconds: 10_800,
                description: "Should roll back"
            )
            Issue.record("Expected PUT failure to throw")
        } catch {
            #expect(vm.totalLoggedSeconds == 7200)
            #expect(vm.displayDays[0].worklogs.first?.timeSpentSeconds == 7200)
        }
    }

    @Test("Toggles and persists starred Tempo favorite issues across launches")
    @MainActor
    func togglesAndPersistsFavoriteIssues() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-favs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = PersistenceStore(baseDirectoryURL: tempDir)
        let vm = TempoViewModel(persistenceStore: persistence)

        let syncIssue = TempoIssueSummary(id: 895, key: "DEMO-895", summary: "[Technical Sync] Weekly", issueTypeName: "Task")
        let bugIssue = TempoIssueSummary(id: 410, key: "DEMO-410", summary: "Retry bug", issueTypeName: "Bug")

        #expect(vm.favoriteIssues.isEmpty)
        vm.toggleFavoriteIssue(syncIssue)
        vm.toggleFavoriteIssue(bugIssue)
        #expect(vm.isFavoriteIssue(key: "demo-895"))
        #expect(vm.favoriteIssues.map(\.key) == ["DEMO-895", "DEMO-410"])

        // Reload from persistence
        let reloaded = TempoViewModel(persistenceStore: persistence)
        #expect(reloaded.favoriteIssues.map(\.key) == ["DEMO-895", "DEMO-410"])

        // Unstar removes and persists
        reloaded.toggleFavoriteIssue(syncIssue)
        #expect(!reloaded.isFavoriteIssue(key: "DEMO-895"))
        #expect(reloaded.favoriteIssues.map(\.key) == ["DEMO-410"])

        let reloadedAgain = TempoViewModel(persistenceStore: persistence)
        #expect(reloadedAgain.favoriteIssues.map(\.key) == ["DEMO-410"])
    }

    @Test("Snaps dragged worklogs across days and times while preserving grab offset and bounds")
    func snapsDraggedWorklogAcrossDaysAndTimes() {
        // 7 columns across 700pt (100pt each), 60pt per hour (15pt per 15m)
        // Worklog is 2h (7200s) starting at 09:00 (y=540); user grabs at 09:30 (grabOffsetY=30).
        // Dragging right into Wed (col 2, x=240) and down so pointer is at y=645 -> topY=615 (10:15)
        let moved = TempoWeekMath.snapMovedWorklog(
            pointerX: 240,
            pointerY: 645,
            grabOffsetY: 30,
            durationSeconds: 7200,
            hourHeight: 60,
            gridWidth: 700,
            dayCount: 7
        )
        #expect(moved.dayIndex == 2)
        #expect(moved.startTimeSeconds == 10 * 3600 + 15 * 60)

        // Clamps left edge and top midnight
        let clampedTopLeft = TempoWeekMath.snapMovedWorklog(
            pointerX: -50,
            pointerY: -20,
            grabOffsetY: 15,
            durationSeconds: 3600,
            hourHeight: 60,
            gridWidth: 700,
            dayCount: 7
        )
        #expect(clampedTopLeft.dayIndex == 0)
        #expect(clampedTopLeft.startTimeSeconds == 0)

        // Clamps right edge and bottom (2h card cannot start past 22:00)
        let clampedBottomRight = TempoWeekMath.snapMovedWorklog(
            pointerX: 900,
            pointerY: 2000,
            grabOffsetY: 0,
            durationSeconds: 7200,
            hourHeight: 60,
            gridWidth: 700,
            dayCount: 7
        )
        #expect(clampedBottomRight.dayIndex == 6)
        #expect(clampedBottomRight.startTimeSeconds == 22 * 3600)
    }

    @Test("Moves a logged Tempo worklog to another day via PUT and updates both days' totals")
    @MainActor
    func movesWorklogAcrossDays() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-move-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let envURL = tempDir.appendingPathComponent(".env")
        try """
        JIRA_BASE_URL=https://demo.atlassian.net
        JIRA_EMAIL=dev@example.com
        JIRA_BOARD_ID=42
        ATTLASIAN_API_KEY=jira-key
        TEMPO_API_TOKEN=tempo-key
        """.write(to: envURL, atomically: true, encoding: .utf8)

        let provider = CredentialProvider(
            defaultDotEnvURL: envURL,
            keychain: InMemoryTempoKeychain(),
            tempoKeychain: InMemoryTempoKeychain(),
            defaultsSuiteName: "com.jiraffe.tests.tempo-move.\(UUID().uuidString)"
        )

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/myself" {
                return (#"{"accountId": "712020:acc-9", "displayName": "Grace Hopper"}"#, 200)
            }
            if url.path == "/4/worklogs/user/712020:acc-9" {
                return (
                    """
                    {
                      "metadata": {},
                      "results": [
                        {
                          "tempoWorklogId": 99901,
                          "issue": { "id": 10410 },
                          "timeSpentSeconds": 3600,
                          "billableSeconds": 3600,
                          "startDate": "2026-12-28",
                          "startTime": "09:00:00",
                          "description": "Monday block"
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/user-schedule/712020:acc-9" {
                return (#"{"results": []}"#, 200)
            }
            if url.path == "/rest/api/3/search/jql" {
                let query = url.query?.removingPercentEncoding ?? ""
                if query.contains("expand=changelog") { return (#"{"issues": []}"#, 200) }
                return (
                    """
                    {"issues": [{"id": "10410", "key": "DEMO-410", "fields": {"summary": "Movable", "issuetype": {"name": "Story"}}}]}
                    """,
                    200
                )
            }
            if url.path == "/4/worklogs/99901", request.httpMethod == "PUT" {
                let bodyData = try #require(request.httpBody)
                let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
                #expect(json["startDate"] as? String == "2026-12-30")
                #expect(json["startTime"] as? String == "14:30:00")
                #expect(json["timeSpentSeconds"] as? Int == 3600)
                return (
                    """
                    {
                      "tempoWorklogId": 99901,
                      "issue": { "id": 10410 },
                      "timeSpentSeconds": 3600,
                      "billableSeconds": 3600,
                      "startDate": "2026-12-30",
                      "startTime": "14:30:00",
                      "description": "Monday block"
                    }
                    """,
                    200
                )
            }
            return ("{}", 404)
        }

        let calendar = TempoWeekMath.isoCalendar
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)))
        let wednesday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12)))

        let vm = TempoViewModel(
            initialDate: monday,
            credentialProvider: provider,
            persistenceStore: .disabled,
            transport: transport
        )
        await vm.refresh()
        #expect(vm.displayDays[0].loggedSeconds == 3600)
        #expect(vm.displayDays[2].loggedSeconds == 0)

        let original = try #require(vm.displayDays[0].worklogs.first)
        let moved = try await vm.updateWorklog(
            original,
            date: wednesday,
            startTimeSeconds: 14 * 3600 + 30 * 60,
            timeSpentSeconds: 3600,
            description: original.description
        )
        #expect(moved.startDate == "2026-12-30")
        #expect(moved.startTimeSeconds == 14 * 3600 + 30 * 60)
        #expect(vm.displayDays[0].worklogs.isEmpty)
        #expect(vm.displayDays[0].loggedSeconds == 0)
        #expect(vm.displayDays[2].worklogs.count == 1)
        #expect(vm.displayDays[2].loggedSeconds == 3600)
    }

    @Test("TempoViewModel.updateWorklog recreates + deletes worklog when changing Jira ticket (since Tempo PUT ignores issueId)")
    @MainActor
    func updateWorklogChangesIssueAndResolvesID() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-reissue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let envURL = tempDir.appendingPathComponent(".env")
        try """
        JIRA_BASE_URL=https://demo.atlassian.net
        JIRA_EMAIL=dev@example.com
        JIRA_BOARD_ID=42
        ATTLASIAN_API_KEY=jira-key
        TEMPO_API_TOKEN=tempo-key
        """.write(to: envURL, atomically: true, encoding: .utf8)

        let provider = CredentialProvider(
            defaultDotEnvURL: envURL,
            keychain: InMemoryTempoKeychain(),
            tempoKeychain: InMemoryTempoKeychain(),
            defaultsSuiteName: "com.jiraffe.tests.tempo.reissue.\(UUID().uuidString)"
        )

        let calendar = TempoWeekMath.isoCalendar
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)))

        final class MutationTracker: @unchecked Sendable {
            var ops: [String] = []
        }
        let tracker = MutationTracker()

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/myself" {
                return (#"{"accountId": "acc-42", "displayName": "Ada Leafelace"}"#, 200)
            }
            if url.path == "/4/worklogs/user/acc-42" {
                return (
                    """
                    {
                      "metadata": {},
                      "results": [
                        {
                          "tempoWorklogId": 811,
                          "issue": { "id": 1001 },
                          "timeSpentSeconds": 3600,
                          "startDate": "2026-12-28",
                          "startTime": "09:00:00",
                          "description": "Original task"
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/user-schedule/acc-42" {
                return (
                    """
                    {
                      "results": [
                        { "date": "2026-12-28", "requiredSeconds": 28800, "type": "WORKING_DAY" }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/rest/api/3/search/jql" {
                let query = url.query?.removingPercentEncoding ?? ""
                if query.contains("expand=changelog") {
                    return (#"{"issues": []}"#, 200)
                }
                if query.contains("DEMO-202") {
                    return (
                        """
                        {
                          "issues": [
                            {
                              "id": "2002",
                              "key": "DEMO-202",
                              "fields": {
                                "summary": "New target ticket",
                                "issuetype": { "name": "Bug" },
                                "status": { "name": "In Progress" }
                              }
                            }
                          ]
                        }
                        """,
                        200
                    )
                }
                return (
                    """
                    {
                      "issues": [
                        {
                          "id": "1001",
                          "key": "DEMO-101",
                          "fields": {
                            "summary": "Original ticket",
                            "issuetype": { "name": "Story" },
                            "status": { "name": "In Progress" }
                          }
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/worklogs", request.httpMethod == "POST" {
                tracker.ops.append("POST /4/worklogs")
                let body = try #require(request.httpBody)
                let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(payload["issueId"] as? Int == 2002)
                #expect(payload["description"] as? String == "Moved to bug")
                return (
                    """
                    {
                      "tempoWorklogId": 899,
                      "issue": { "id": 2002 },
                      "timeSpentSeconds": 5400,
                      "billableSeconds": 5400,
                      "startDate": "2026-12-28",
                      "startTime": "10:00:00",
                      "description": "Moved to bug"
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/worklogs/811", request.httpMethod == "DELETE" {
                tracker.ops.append("DELETE /4/worklogs/811")
                return ("", 204)
            }
            if url.path == "/4/worklogs/811", request.httpMethod == "PUT" {
                Issue.record("Should not call PUT /4/worklogs/811 when changing issueId")
                return ("{}", 500)
            }
            return ("{}", 404)
        }

        let vm = TempoViewModel(
            initialDate: monday,
            credentialProvider: provider,
            persistenceStore: .disabled,
            transport: transport
        )
        await vm.refresh()

        let original = try #require(vm.displayDays[0].worklogs.first)
        #expect(original.id == 811)
        #expect(original.issueId == 1001)
        #expect(original.displayKey == "DEMO-101")

        // Pass an issue summary with id == 0 to verify numeric Jira ID resolution too
        let unresolvedTarget = TempoIssueSummary(
            id: 0,
            key: "DEMO-202",
            summary: "New target ticket",
            issueTypeName: "Bug"
        )
        let updated = try await vm.updateWorklog(
            original,
            issue: unresolvedTarget,
            date: monday,
            startTimeSeconds: 10 * 3600,
            timeSpentSeconds: 5400,
            description: "Moved to bug"
        )

        #expect(tracker.ops == ["POST /4/worklogs", "DELETE /4/worklogs/811"])
        #expect(updated.id == 899)
        #expect(updated.issueId == 2002)
        #expect(updated.displayKey == "DEMO-202")
        #expect(updated.issue?.summary == "New target ticket")
        #expect(vm.displayDays[0].worklogs.count == 1)
        let cached = try #require(vm.displayDays[0].worklogs.first)
        #expect(cached.id == 899)
        #expect(cached.issueId == 2002)
        #expect(cached.displayKey == "DEMO-202")
        #expect(cached.timeSpentSeconds == 5400)
    }

    @Test("TempoViewModel.duplicateWorklog clones a logged worklog via POST and places it side-by-side")
    @MainActor
    func duplicateWorklogClonesIntoSameSlot() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tempo-dup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let envURL = tempDir.appendingPathComponent(".env")
        try """
        JIRA_BASE_URL=https://demo.atlassian.net
        JIRA_EMAIL=dev@example.com
        JIRA_BOARD_ID=42
        ATTLASIAN_API_KEY=jira-key
        TEMPO_API_TOKEN=tempo-key
        """.write(to: envURL, atomically: true, encoding: .utf8)

        let provider = CredentialProvider(
            defaultDotEnvURL: envURL,
            keychain: InMemoryTempoKeychain(),
            tempoKeychain: InMemoryTempoKeychain(),
            defaultsSuiteName: "com.jiraffe.tests.tempo.dup.\(UUID().uuidString)"
        )

        let calendar = TempoWeekMath.isoCalendar
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12)))

        let transport = MockTempoTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/myself" {
                return (#"{"accountId": "acc-42", "displayName": "Ada Leafelace"}"#, 200)
            }
            if url.path == "/4/worklogs/user/acc-42" {
                return (
                    """
                    {
                      "metadata": {},
                      "results": [
                        {
                          "tempoWorklogId": 901,
                          "issue": { "id": 1001 },
                          "timeSpentSeconds": 3600,
                          "startDate": "2026-12-28",
                          "startTime": "09:30:00",
                          "description": "Development"
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/user-schedule/acc-42" {
                return (
                    """
                    {
                      "results": [
                        { "date": "2026-12-28", "requiredSeconds": 28800, "type": "WORKING_DAY" }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/rest/api/3/search/jql" {
                let query = url.query?.removingPercentEncoding ?? ""
                if query.contains("expand=changelog") {
                    return (#"{"issues": []}"#, 200)
                }
                return (
                    """
                    {
                      "issues": [
                        {
                          "id": "1001",
                          "key": "DEMO-101",
                          "fields": {
                            "summary": "Core feature",
                            "issuetype": { "name": "Story" },
                            "status": { "name": "In Progress" }
                          }
                        }
                      ]
                    }
                    """,
                    200
                )
            }
            if url.path == "/4/worklogs", request.httpMethod == "POST" {
                let body = try #require(request.httpBody)
                let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(payload["issueId"] as? Int == 1001)
                #expect(payload["startDate"] as? String == "2026-12-28")
                #expect(payload["startTime"] as? String == "09:30:00")
                #expect(payload["timeSpentSeconds"] as? Int == 3600)
                #expect(payload["description"] as? String == "Development")
                return (
                    """
                    {
                      "tempoWorklogId": 902,
                      "issue": { "id": 1001 },
                      "timeSpentSeconds": 3600,
                      "billableSeconds": 3600,
                      "startDate": "2026-12-28",
                      "startTime": "09:30:00",
                      "description": "Development"
                    }
                    """,
                    200
                )
            }
            return ("{}", 404)
        }

        let vm = TempoViewModel(
            initialDate: monday,
            credentialProvider: provider,
            persistenceStore: .disabled,
            transport: transport
        )
        await vm.refresh()

        let original = try #require(vm.displayDays[0].worklogs.first)
        let cloned = try await vm.duplicateWorklog(original)

        #expect(cloned.id == 902)
        #expect(cloned.issueId == 1001)
        #expect(cloned.displayKey == "DEMO-101")
        #expect(cloned.startDate == "2026-12-28")
        #expect(cloned.startTimeSeconds == 9 * 3600 + 30 * 60)
        #expect(cloned.timeSpentSeconds == 3600)
        #expect(cloned.description == "Development")
        #expect(vm.displayDays[0].worklogs.count == 2)
        #expect(vm.displayDays[0].loggedSeconds == 7200)
        let layout = vm.positionedEntries(forDayKey: "2026-12-28")
        #expect(layout.count == 2)
        #expect(layout.allSatisfy { $0.columnCount == 2 })
    }

    @Test("Filters @company calendar events, links Jira ticket keys, and suppresses logged meetings")
    func companyCalendarFilteringAndSuggestions() throws {
        let cal = TempoWeekMath.isoCalendar
        let tue10 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 10, minute: 0)))
        let tue11 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 11, minute: 0)))
        let tue16 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 16, minute: 0)))
        let tue17 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 17, minute: 0)))

        let rawEvents: [TempoCalendarSourceEvent] = [
            // Work calendar event with embedded Jira key
            TempoCalendarSourceEvent(
                id: "ev-sync",
                title: "[Technical Sync] Rustaceans | CORELXP-895",
                startDate: tue10,
                endDate: tue11,
                calendarTitle: "eva.pace@iseatz.com",
                sourceTitle: "Google"
            ),
            // Work calendar solo block without ticket key
            TempoCalendarSourceEvent(
                id: "ev-busy",
                title: "busy",
                startDate: tue16,
                endDate: tue17,
                calendarTitle: "eva.pace@iseatz.com",
                sourceTitle: "Google"
            ),
            // Personal iCloud event -> must be excluded when company calendar exists
            TempoCalendarSourceEvent(
                id: "ev-dentist",
                title: "Dentist",
                startDate: tue10,
                endDate: tue11,
                calendarTitle: "Personal",
                sourceTitle: "iCloud"
            ),
            // Declined work event -> must be excluded
            TempoCalendarSourceEvent(
                id: "ev-declined",
                title: "Optional All Hands",
                startDate: tue10,
                endDate: tue11,
                calendarTitle: "eva.pace@iseatz.com",
                sourceTitle: "Google",
                isDeclined: true
            ),
            // All-day work event -> must be excluded
            TempoCalendarSourceEvent(
                id: "ev-allday",
                title: "OOO",
                startDate: tue10,
                endDate: tue17,
                calendarTitle: "eva.pace@iseatz.com",
                sourceTitle: "Google",
                isAllDay: true
            )
        ]

        let filtered = CompanyCalendarFilter.filterCompanyEvents(rawEvents, userEmail: "eva.pace@iseatz.com")
        #expect(filtered.map(\.id) == ["ev-sync", "ev-busy"])

        // Fallback matching by attendee/organizer @company domain when account/calendar is renamed
        let renamedEvents = [
            TempoCalendarSourceEvent(
                id: "ev-renamed",
                title: "Design Review",
                startDate: tue10,
                endDate: tue11,
                calendarTitle: "Work",
                sourceTitle: "Google",
                organizerEmail: "lead@iseatz.com"
            ),
            TempoCalendarSourceEvent(
                id: "ev-personal",
                title: "Gym",
                startDate: tue16,
                endDate: tue17,
                calendarTitle: "Home",
                sourceTitle: "iCloud",
                organizerEmail: "me@gmail.com"
            )
        ]
        let fallbackFiltered = CompanyCalendarFilter.filterCompanyEvents(renamedEvents, userEmail: "eva.pace@iseatz.com")
        #expect(fallbackFiltered.map(\.id) == ["ev-renamed"])

        // Build suggestions with known issue enrichment + worklog deduplication
        let knownIssue = TempoIssueSummary(id: 895, key: "CORELXP-895", summary: "Rustaceans Meetings", issueTypeName: "Task")
        let weekKeys: Set<String> = ["2026-12-28", "2026-12-29", "2026-12-30"]

        let suggestions = TempoSuggestionBuilder.buildCalendarSuggestions(
            from: filtered,
            loggedWorklogs: [],
            weekDateKeys: weekKeys,
            knownIssuesByKey: ["CORELXP-895": knownIssue],
            calendar: cal
        )
        let tueItems = try #require(suggestions["2026-12-29"])
        #expect(tueItems.count == 2)
        #expect(tueItems[0].isCalendarEvent)
        #expect(tueItems[0].hasLinkedIssue)
        #expect(tueItems[0].displayKey == "CORELXP-895")
        #expect(tueItems[0].issue.id == 895)
        #expect(tueItems[0].displayTitle == "[Technical Sync] Rustaceans | CORELXP-895")
        #expect(tueItems[0].durationSeconds == 3600)

        #expect(tueItems[1].isCalendarEvent)
        #expect(!tueItems[1].hasLinkedIssue)
        #expect(tueItems[1].displayTitle == "busy")

        // Logging CORELXP-895 at 10:00 suppresses the matching calendar suggestion
        let loggedSync = TempoWorklog(
            id: 5001,
            issueId: 895,
            issue: knownIssue,
            startDate: "2026-12-29",
            startTimeSeconds: 10 * 3600,
            timeSpentSeconds: 3600
        )
        let afterLogging = TempoSuggestionBuilder.buildCalendarSuggestions(
            from: filtered,
            loggedWorklogs: [loggedSync],
            weekDateKeys: weekKeys,
            knownIssuesByKey: ["CORELXP-895": knownIssue],
            calendar: cal
        )
        #expect(afterLogging["2026-12-29"]?.map(\.displayTitle) == ["busy"])
    }
}

private final class InMemoryTempoKeychain: KeychainTokenStore, @unchecked Sendable {
    private var token: String?
    func readToken() -> String? { token }
    func saveToken(_ token: String) throws { self.token = token }
    func deleteToken() throws { token = nil }
}

private final class MockTempoTransport: HTTPTransport, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) throws -> (String, Int)

    init(handler: @escaping @Sendable (URLRequest) throws -> (String, Int)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (body, status) = try handler(request)
        let response = HTTPURLResponse(
            url: request.url ?? TempoClient.defaultBaseURL,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data(body.utf8), response)
    }
}
