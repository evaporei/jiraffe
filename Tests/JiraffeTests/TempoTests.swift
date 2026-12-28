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
                // Only issue 2002 should be requested because 1001 was already provided via knownTickets
                let query = url.query?.removingPercentEncoding ?? ""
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
