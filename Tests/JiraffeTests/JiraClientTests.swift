import Foundation
@testable import JiraffeCore
import Testing

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let handler: (URLRequest) throws -> (Data, Int)

    init(handler: @escaping (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, statusCode) = try handler(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        return (data, response)
    }
}

@Suite("JiraClient API & Pagination")
struct JiraClientTests {
    @Test("Fetches board config, active+future sprints, paginates backlog, and preserves section order")
    func fetchesFullSnapshotWithPagination() async throws {
        let transport = MockHTTPTransport { request in
            let url = request.url!
            let path = url.path
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let startAt = query.first(where: { $0.name == "startAt" })?.value ?? "0"

            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)

            switch path {
            case "/rest/agile/1.0/board/42":
                let body = """
                { "id": 42, "name": "Scrum Board", "location": { "projectKey": "DEMO", "projectName": "Demo Project" } }
                """
                return (Data(body.utf8), 200)

            case "/rest/agile/1.0/board/42/configuration":
                let body = """
                { "estimation": { "field": { "fieldId": "customfield_99999", "displayName": "Story Points" } } }
                """
                return (Data(body.utf8), 200)

            case "/rest/agile/1.0/board/42/sprint":
                let body = """
                {
                  "total": 2,
                  "isLast": true,
                  "values": [
                    { "id": 200, "name": "Blocked Tickets", "state": "future", "originBoardId": 951 },
                    { "id": 100, "name": "Sprint 26.5.4", "state": "active", "originBoardId": 42 }
                  ]
                }
                """
                return (Data(body.utf8), 200)

            case "/rest/agile/1.0/board/42/sprint/100/issue":
                let body = """
                {
                  "total": 2,
                  "issues": [
                    {
                      "id": "1",
                      "key": "DEMO-1",
                      "fields": {
                        "summary": "Active story",
                        "issuetype": { "name": "Story", "subtask": false },
                        "status": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } },
                        "customfield_99999": 5
                      }
                    },
                    {
                      "id": "2",
                      "key": "DEMO-2",
                      "fields": {
                        "summary": "Subtask should be filtered",
                        "issuetype": { "name": "Sub-task", "subtask": true },
                        "status": { "name": "To Do", "statusCategory": { "key": "new" } },
                        "customfield_99999": 1
                      }
                    }
                  ]
                }
                """
                return (Data(body.utf8), 200)

            case "/rest/agile/1.0/board/42/sprint/200/issue":
                let body = """
                { "total": 0, "issues": [] }
                """
                return (Data(body.utf8), 200)

            case "/rest/agile/1.0/board/42/backlog":
                if startAt == "0" {
                    let body = """
                    {
                      "total": 2,
                      "issues": [
                        {
                          "id": "10",
                          "key": "DEMO-10",
                          "fields": {
                            "summary": "Backlog page 1",
                            "issuetype": { "name": "Story", "subtask": false },
                            "status": { "name": "Backlog", "statusCategory": { "key": "new" } },
                            "customfield_99999": 2
                          }
                        }
                      ]
                    }
                    """
                    return (Data(body.utf8), 200)
                } else {
                    let body = """
                    {
                      "total": 2,
                      "issues": [
                        {
                          "id": "11",
                          "key": "DEMO-11",
                          "fields": {
                            "summary": "Backlog page 2",
                            "issuetype": { "name": "Bug", "subtask": false },
                            "status": { "name": "Ready", "statusCategory": { "key": "new" } },
                            "customfield_99999": 3
                          }
                        }
                      ]
                    }
                    """
                    return (Data(body.utf8), 200)
                }

            default:
                return (Data("{}".utf8), 404)
            }
        }

        let config = JiraConfig(apiToken: "test-token")
        let client = JiraClient(config: config, transport: transport)
        let snapshot = try await client.fetchBoardSnapshot()

        #expect(snapshot.board.name == "Scrum Board")
        #expect(snapshot.estimationFieldId == "customfield_99999")
        #expect(snapshot.sections.count == 3)

        // Active sprint must be sorted before future sprints, and backlog last.
        #expect(snapshot.sections[0].title == "Sprint 26.5.4")
        #expect(snapshot.sections[0].isActiveSprint)
        #expect(snapshot.sections[0].tickets.count == 1) // subtask filtered out
        #expect(snapshot.sections[0].tickets[0].storyPoints == 5)

        #expect(snapshot.sections[1].title == "Blocked Tickets")
        #expect(snapshot.sections[1].isExternalSprint)
        #expect(snapshot.sections[1].tickets.isEmpty)

        #expect(snapshot.sections[2].isBacklog)
        #expect(snapshot.sections[2].tickets.map(\.key) == ["DEMO-10", "DEMO-11"])
    }

    @Test("Maps HTTP 401 to unauthorized error")
    func mapsUnauthorizedError() async {
        let transport = MockHTTPTransport { _ in
            (Data("{\"message\":\"Unauthorized\"}".utf8), 401)
        }
        let client = JiraClient(config: JiraConfig(apiToken: "bad"), transport: transport)

        await #expect(throws: JiraClientError.unauthorized) {
            _ = try await client.fetchBoardSnapshot()
        }
    }
}
