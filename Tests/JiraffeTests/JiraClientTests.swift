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

    @Test("Deduplicates transitions by target status preferring exact name match")
    func deduplicatesTransitions() async throws {
        let transport = MockHTTPTransport { request in
            #expect(request.url?.path == "/rest/api/3/issue/DEMO-1/transitions")
            let body = """
            {
              "transitions": [
                { "id": "111", "name": "Start Progress", "to": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } } },
                { "id": "551", "name": "In Progress", "to": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } } },
                { "id": "441", "name": "Done", "to": { "name": "Done", "statusCategory": { "key": "done" } } }
              ]
            }
            """
            return (Data(body.utf8), 200)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let transitions = try await client.fetchTransitions(issueKey: "DEMO-1")
        #expect(transitions.count == 2)
        #expect(transitions[0].id == "551")
        #expect(transitions[0].toStatus.name == "In Progress")
        #expect(transitions[1].id == "441")
    }

    @Test("Sends correct HTTP methods and JSON payloads for status, priority, points, and assignee updates")
    func sendsWriteMutationPayloads() async throws {
        final class RecordedRequests: @unchecked Sendable {
            var items: [(method: String, path: String, body: [String: Any])] = []
        }
        let recorded = RecordedRequests()

        let transport = MockHTTPTransport { request in
            let bodyDict = (request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }) ?? [:]
            recorded.items.append((request.httpMethod ?? "", request.url?.path ?? "", bodyDict))
            return (Data(), 204)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        try await client.updateIssueSummary(key: "DEMO-10", summary: "Updated summary")
        try await client.transitionIssue(key: "DEMO-10", transitionId: "441")
        try await client.updateIssuePriority(key: "DEMO-10", priority: JiraPriorityOption(id: "2", name: "Critical"))
        try await client.updateIssueStoryPoints(key: "DEMO-10", points: 5, estimationFieldId: "customfield_10033")
        try await client.updateIssueStoryPoints(key: "DEMO-10", points: nil, estimationFieldId: "customfield_10033")
        try await client.updateIssueAssignee(key: "DEMO-10", accountId: "acc-1")
        try await client.updateIssueAssignee(key: "DEMO-10", accountId: nil)

        #expect(recorded.items.count == 7)
        #expect(recorded.items[0].method == "PUT")
        #expect(recorded.items[0].path == "/rest/api/3/issue/DEMO-10")
        let summaryFields = recorded.items[0].body["fields"] as? [String: Any]
        #expect(summaryFields?["summary"] as? String == "Updated summary")

        #expect(recorded.items[1].method == "POST")
        #expect(recorded.items[1].path == "/rest/api/3/issue/DEMO-10/transitions")
        #expect((recorded.items[1].body["transition"] as? [String: String])?["id"] == "441")

        #expect(recorded.items[2].method == "PUT")
        #expect(recorded.items[2].path == "/rest/api/3/issue/DEMO-10")
        let prioFields = recorded.items[2].body["fields"] as? [String: Any]
        #expect((prioFields?["priority"] as? [String: String])?["id"] == "2")

        let ptsFields = recorded.items[3].body["fields"] as? [String: Any]
        #expect(ptsFields?["customfield_10033"] as? Double == 5)

        let clearedPtsFields = recorded.items[4].body["fields"] as? [String: Any]
        #expect(clearedPtsFields?["customfield_10033"] is NSNull)

        #expect(recorded.items[5].method == "PUT")
        #expect(recorded.items[5].path == "/rest/api/3/issue/DEMO-10/assignee")
        #expect(recorded.items[5].body["accountId"] as? String == "acc-1")

        #expect(recorded.items[6].body["accountId"] is NSNull)
    }

    @Test("Queries Jira v3 label autocomplete and cleans JQL-quoted results")
    func searchesLabelSuggestions() async throws {
        let transport = MockHTTPTransport { request in
            #expect(request.url?.path == "/rest/api/3/jql/autocompletedata/suggestions")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.first(where: { $0.name == "fieldName" })?.value == "labels")
            #expect(items.first(where: { $0.name == "fieldValue" })?.value == "qa-not")
            let body = """
            {
              "results": [
                { "value": "qa-not-sprint-work" },
                { "value": "\\"qa-not-testable\\"" },
                { "value": "qa-not-testable" }
              ]
            }
            """
            return (Data(body.utf8), 200)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let labels = try await client.searchLabels(query: "qa-not")
        #expect(labels == ["qa-not-sprint-work", "qa-not-testable"])
    }

    @Test("Posts a new ADF comment and decodes the created TicketComment")
    func postsNewComment() async throws {
        let transport = MockHTTPTransport { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/rest/api/3/issue/DEMO-10567/comment")
            let bodyObj = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            let adf = bodyObj?["body"] as? [String: Any]
            #expect(adf?["type"] as? String == "doc")
            #expect(adf?["version"] as? Int == 1)

            let responseJSON = """
            {
              "id": "99001",
              "author": { "accountId": "u1", "displayName": "Alice Rivera" },
              "created": "2026-12-27T15:20:00.000-0300",
              "body": {
                "type": "doc",
                "version": 1,
                "content": [
                  { "type": "paragraph", "content": [{ "type": "text", "text": "Ship it!" }] }
                ]
              }
            }
            """
            return (Data(responseJSON.utf8), 201)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let comment = try await client.addComment(issueKey: "DEMO-10567", text: "Ship it!")
        #expect(comment.id == "99001")
        #expect(comment.author?.displayName == "Alice Rivera")
        #expect(comment.created != nil)
        #expect(comment.blocks.count == 1)
    }

    @Test("Updates an existing comment via PUT and decodes the updated TicketComment")
    func updatesExistingComment() async throws {
        let transport = MockHTTPTransport { request in
            #expect(request.httpMethod == "PUT")
            #expect(request.url?.path == "/rest/api/3/issue/DEMO-10567/comment/99001")
            let bodyObj = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            let adf = bodyObj?["body"] as? [String: Any]
            #expect(adf?["type"] as? String == "doc")

            let responseJSON = """
            {
              "id": "99001",
              "author": { "accountId": "u1", "displayName": "Alice Rivera" },
              "created": "2026-12-27T15:20:00.000-0300",
              "updated": "2026-12-27T15:25:00.000-0300",
              "body": {
                "type": "doc",
                "version": 1,
                "content": [
                  { "type": "paragraph", "content": [{ "type": "text", "text": "Updated comment text" }] }
                ]
              }
            }
            """
            return (Data(responseJSON.utf8), 200)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let updated = try await client.updateComment(
            issueKey: "DEMO-10567",
            commentId: "99001",
            text: "Updated comment text"
        )
        #expect(updated.id == "99001")
        #expect(updated.updated != nil)
        if case .paragraph(_, let md) = updated.blocks.first {
            #expect(md == "Updated comment text")
        } else {
            Issue.record("Expected updated paragraph")
        }
    }

    @Test("Updates ticket description with ADF document or null when cleared")
    func updatesTicketDescription() async throws {
        final class Recorder: @unchecked Sendable {
            var bodies: [[String: Any]] = []
        }
        let recorder = Recorder()

        let transport = MockHTTPTransport { request in
            #expect(request.httpMethod == "PUT")
            #expect(request.url?.path == "/rest/api/3/issue/DEMO-10567")
            if let data = request.httpBody,
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                recorder.bodies.append(dict)
            }
            return (Data(), 204)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        try await client.updateIssueDescription(key: "DEMO-10567", text: "## Goal\n- Ship cleanly")
        try await client.updateIssueDescription(key: "DEMO-10567", text: "   ")

        #expect(recorder.bodies.count == 2)
        let firstFields = recorder.bodies[0]["fields"] as? [String: Any]
        let adf = firstFields?["description"] as? [String: Any]
        #expect(adf?["type"] as? String == "doc")
        #expect(adf?["version"] as? Int == 1)

        let secondFields = recorder.bodies[1]["fields"] as? [String: Any]
        #expect(secondFields?["description"] is NSNull)
    }

    @Test("Enriches missing assignees on linked work items via batch JQL lookup")
    func enrichesLinkedIssueAssignees() async throws {
        let transport = MockHTTPTransport { request in
            let url = request.url!
            switch url.path {
            case "/rest/api/3/issue/DEMO-999":
                let body = """
                {
                  "id": "999",
                  "key": "DEMO-999",
                  "fields": {
                    "summary": "Parent ticket",
                    "issuetype": { "name": "Story", "subtask": false },
                    "status": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } },
                    "issuelinks": [
                      {
                        "id": "l1",
                        "type": { "name": "Relates", "inward": "relates to", "outward": "relates to" },
                        "outwardIssue": {
                          "id": "10274",
                          "key": "DEMO-10274",
                          "fields": {
                            "summary": "Linked bug",
                            "issuetype": { "name": "Bug", "subtask": false },
                            "priority": { "name": "High" },
                            "status": { "name": "Done", "statusCategory": { "key": "done" } }
                          }
                        }
                      }
                    ]
                  }
                }
                """
                return (Data(body.utf8), 200)

            case "/rest/api/3/search/jql":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let jql = query.first(where: { $0.name == "jql" })?.value ?? ""
                #expect(jql.contains("DEMO-10274"))
                let body = """
                {
                  "issues": [
                    {
                      "id": "10274",
                      "key": "DEMO-10274",
                      "fields": {
                        "assignee": { "accountId": "u-alice", "displayName": "Alice Rivera" }
                      }
                    }
                  ]
                }
                """
                return (Data(body.utf8), 200)

            case "/rest/api/3/issue/DEMO-999/comment":
                return (Data(#"{"comments":[],"total":0}"#.utf8), 200)

            case "/rest/dev-status/latest/issue/summary":
                return (Data(#"{"summary":{}}"#.utf8), 200)

            default:
                Issue.record("Unexpected path: \(url.path)")
                return (Data(), 404)
            }
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let detail = try await client.fetchTicketDetail(
            key: "DEMO-999",
            estimationFieldId: "customfield_10033"
        )

        #expect(detail.linkedIssues.count == 1)
        #expect(detail.linkedIssues[0].key == "DEMO-10274")
        #expect(detail.linkedIssues[0].assignee?.displayName == "Alice Rivera")
    }

    @Test("Discovers dev-status provider dynamically and decodes linked Pull Requests")
    func fetchesDevelopmentPullRequests() async throws {
        let transport = MockHTTPTransport { request in
            let url = request.url!
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

            switch url.path {
            case "/rest/api/3/issue/DEMO-10207":
                let body = """
                {
                  "id": "359678",
                  "key": "DEMO-10207",
                  "fields": {
                    "summary": "Add en-GB to Cafe Rapid",
                    "issuetype": { "name": "Story", "subtask": false },
                    "status": { "name": "Done", "statusCategory": { "key": "done" } }
                  }
                }
                """
                return (Data(body.utf8), 200)

            case "/rest/api/3/issue/DEMO-10207/comment":
                return (Data(#"{"comments":[],"total":0}"#.utf8), 200)

            case "/rest/dev-status/latest/issue/summary":
                #expect(query.first(where: { $0.name == "issueId" })?.value == "359678")
                let body = """
                {
                  "summary": {
                    "pullrequest": {
                      "byInstanceType": {
                        "oAuth-com.github.integration.production": { "count": 1, "name": "GitHub" }
                      }
                    }
                  }
                }
                """
                return (Data(body.utf8), 200)

            case "/rest/dev-status/latest/issue/detail":
                #expect(query.first(where: { $0.name == "issueId" })?.value == "359678")
                #expect(query.first(where: { $0.name == "applicationType" })?.value == "oAuth-com.github.integration.production")
                #expect(query.first(where: { $0.name == "dataType" })?.value == "pullrequest")
                let body = """
                {
                  "detail": [
                    {
                      "pullRequests": [
                        {
                          "id": "#2425",
                          "name": "[DEMO-10207] Add `en-GB` to Cafe Rapid",
                          "status": "MERGED",
                          "url": "https://github.com/acme/demo-service/pull/2425",
                          "author": { "name": "Taylor Brooks", "avatar": "https://example.com/avatar.png" },
                          "source": { "branch": "feat-add-en-gb-to-cafe-rapid" },
                          "destination": { "branch": "main" },
                          "repositoryName": "acme/demo-service",
                          "lastUpdate": "2026-12-22T20:44:59.000+0000",
                          "reviewers": [
                            { "name": "User", "approved": false },
                            { "name": "Morgan Lee", "approved": true },
                            { "name": "Taylor Brooks", "approved": false }
                          ]
                        }
                      ]
                    }
                  ]
                }
                """
                return (Data(body.utf8), 200)

            default:
                Issue.record("Unexpected path: \(url.path)")
                return (Data(), 404)
            }
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let detail = try await client.fetchTicketDetail(
            key: "DEMO-10207",
            estimationFieldId: "customfield_10033"
        )

        #expect(detail.pullRequests.count == 1)
        let pr = try #require(detail.pullRequests.first)
        #expect(pr.id == "#2425")
        #expect(pr.title == "[DEMO-10207] Add `en-GB` to Cafe Rapid")
        #expect(pr.status == .merged)
        #expect(pr.url.absoluteString == "https://github.com/acme/demo-service/pull/2425")
        #expect(pr.repositoryName == "acme/demo-service")
        #expect(pr.sourceBranch == "feat-add-en-gb-to-cafe-rapid")
        #expect(pr.destinationBranch == "main")
        #expect(pr.authorName == "Taylor Brooks")
        #expect(pr.approvedReviewerCount == 1)
        #expect(pr.totalReviewerCount == 3)
        #expect(pr.lastUpdated != nil)
    }

    @Test("Sends correct Agile REST payloads when moving issues between sprints, backlog, and ranking")
    func movesIssuesBetweenSprintsAndBacklog() async throws {
        final class Recorder: @unchecked Sendable {
            var requests: [(method: String, path: String, body: [String: Any])] = []
        }
        let recorder = Recorder()

        let transport = MockHTTPTransport { request in
            let body = (request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }) ?? [:]
            recorder.requests.append((request.httpMethod ?? "", request.url?.path ?? "", body))
            return (Data(), 204)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        try await client.moveIssueToSprint(key: "DEMO-10", sprintId: 200, rankBeforeIssue: "DEMO-20")
        try await client.moveIssueToBacklog(key: "DEMO-10")
        try await client.rankIssue(key: "DEMO-10", beforeIssueKey: "DEMO-11")

        #expect(recorder.requests.count == 3)

        #expect(recorder.requests[0].method == "POST")
        #expect(recorder.requests[0].path == "/rest/agile/1.0/sprint/200/issue")
        #expect(recorder.requests[0].body["issues"] as? [String] == ["DEMO-10"])
        #expect(recorder.requests[0].body["rankBeforeIssue"] as? String == "DEMO-20")

        #expect(recorder.requests[1].method == "POST")
        #expect(recorder.requests[1].path == "/rest/agile/1.0/backlog/issue")
        #expect(recorder.requests[1].body["issues"] as? [String] == ["DEMO-10"])

        #expect(recorder.requests[2].method == "PUT")
        #expect(recorder.requests[2].path == "/rest/agile/1.0/issue/rank")
        #expect(recorder.requests[2].body["issues"] as? [String] == ["DEMO-10"])
        #expect(recorder.requests[2].body["rankBeforeIssue"] as? String == "DEMO-11")
    }

    @Test("Decodes transition screen fields, prefill values, and sends fields + comment on transition")
    func decodesTransitionScreenAndSubmitsFields() async throws {
        final class CaptureBox: @unchecked Sendable {
            var transitionPostBody: [String: Any]?
            var sawExpandFields = false
        }
        let box = CaptureBox()

        let transport = MockHTTPTransport { request in
            let url = try #require(request.url)
            if url.path == "/rest/api/3/issue/DEMO-5223/transitions", request.httpMethod == "GET" {
                box.sawExpandFields = (url.query?.contains("expand=transitions.fields") == true)
                let json = """
                {
                  "transitions": [
                    {
                      "id": "81",
                      "name": "In Progress",
                      "hasScreen": false,
                      "to": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } },
                      "fields": {}
                    },
                    {
                      "id": "61",
                      "name": "Done",
                      "hasScreen": true,
                      "to": { "name": "Done", "statusCategory": { "key": "done" } },
                      "fields": {
                        "fixVersions": {
                          "required": false,
                          "name": "Fix versions",
                          "schema": { "type": "array", "items": "version", "system": "fixVersions" },
                          "allowedValues": [
                            { "id": "45416", "name": "Release-2.0", "archived": false },
                            { "id": "45417", "name": "Release-2.1", "archived": false }
                          ]
                        },
                        "customfield_13992": {
                          "required": true,
                          "name": "Partner",
                          "schema": { "type": "option", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:select" },
                          "allowedValues": [
                            { "id": "24917", "value": "Acme" },
                            { "id": "24987", "value": "Partner B" }
                          ]
                        },
                        "resolution": {
                          "required": true,
                          "name": "Resolution",
                          "schema": { "type": "resolution", "system": "resolution" },
                          "allowedValues": [
                            { "id": "10400", "name": "Done" },
                            { "id": "6", "name": "Won't Do" }
                          ]
                        },
                        "customfield_13090": {
                          "required": false,
                          "name": "Account",
                          "schema": { "type": "option2", "custom": "com.atlassian.plugins.atlassian-connect-plugin:io.tempo.jira__account" },
                          "allowedValues": [
                            { "id": 62, "value": "Administration" },
                            { "id": 64, "value": "Enhancement" }
                          ]
                        }
                      }
                    }
                  ]
                }
                """
                return (Data(json.utf8), 200)
            }

            if url.path == "/rest/api/3/issue/DEMO-5223", request.httpMethod == "GET" {
                let json = """
                {
                  "fields": {
                    "customfield_13992": { "id": "24917", "value": "Acme" },
                    "fixVersions": [{ "id": "45416", "name": "Release-2.0" }],
                    "customfield_13090": { "id": 64, "value": "Enhancement" }
                  }
                }
                """
                return (Data(json.utf8), 200)
            }

            if url.path == "/rest/api/3/issue/DEMO-5223/transitions", request.httpMethod == "POST" {
                box.transitionPostBody = request.httpBody.flatMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                }
                return (Data(), 204)
            }

            return (Data("{}".utf8), 404)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let transitions = try await client.fetchTransitions(issueKey: "DEMO-5223")
        #expect(box.sawExpandFields)
        #expect(transitions.count == 2)

        let inProgress = try #require(transitions.first(where: { $0.id == "81" }))
        #expect(!inProgress.requiresPrompt)

        let done = try #require(transitions.first(where: { $0.id == "61" }))
        #expect(done.hasScreen)
        #expect(done.requiresPrompt)
        #expect(done.fields.count == 4)
        // Required fields sorted first: Partner, Resolution
        #expect(done.fields[0].name == "Partner")
        #expect(done.fields[0].isRequired)
        #expect(done.fields[1].name == "Resolution")
        #expect(done.fields[1].isRequired)
        #expect(done.fields[1].editKind == .singleOption(isNumericID: false))

        let accountField = try #require(done.fields.first(where: { $0.id == "customfield_13090" }))
        #expect(accountField.editKind == .singleOption(isNumericID: true))

        // Verify prefill maps existing issue values accurately
        let prefill = try await client.fetchIssueTransitionPrefill(issueKey: "DEMO-5223", fields: done.fields)
        if case .singleOption(let partner, false) = prefill["customfield_13992"] {
            #expect(partner?.id == "24917")
        } else {
            Issue.record("Expected prefilled Partner option")
        }
        if case .multiOption(let versions) = prefill["fixVersions"] {
            #expect(versions.map(\.id) == ["45416"])
        } else {
            Issue.record("Expected prefilled fixVersions")
        }
        if case .singleOption(let acct, true) = prefill["customfield_13090"] {
            #expect(acct?.id == "64")
        } else {
            Issue.record("Expected prefilled numeric Account option")
        }

        // Submit transition with fields + comment
        try await client.transitionIssue(
            key: "DEMO-5223",
            transitionId: "61",
            fields: [
                "customfield_13992": .singleOption(option: DynamicFieldOption(id: "24917", label: "Acme"), isNumericID: false),
                "resolution": .singleOption(option: DynamicFieldOption(id: "10400", label: "Done"), isNumericID: false),
                "fixVersions": .multiOption(options: [DynamicFieldOption(id: "45416", label: "Release-2.0")]),
                "customfield_13090": .singleOption(option: DynamicFieldOption(id: "64", label: "Enhancement"), isNumericID: true)
            ],
            comment: "Verified in staging"
        )

        let body = try #require(box.transitionPostBody)
        #expect((body["transition"] as? [String: Any])?["id"] as? String == "61")
        let fields = try #require(body["fields"] as? [String: Any])
        #expect((fields["customfield_13992"] as? [String: String])?["id"] == "24917")
        #expect((fields["resolution"] as? [String: String])?["id"] == "10400")
        #expect((fields["fixVersions"] as? [[String: String]])?.first?["id"] == "45416")
        #expect(fields["customfield_13090"] as? Int == 64)
        let update = try #require(body["update"] as? [String: Any])
        let commentOps = try #require(update["comment"] as? [[String: Any]])
        #expect(commentOps.count == 1)
    }

    @Test("Fetches paginated threaded comments with numeric and string parentId via /comment endpoint and posts replies")
    func fetchesThreadedCommentsAndPostsReply() async throws {
        let transport = MockHTTPTransport { request in
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""

            if request.httpMethod == "GET" && path == "/rest/api/3/issue/DEMO-77" {
                let issueJSON = """
                {
                  "id": "7700",
                  "key": "DEMO-77",
                  "fields": {
                    "summary": "Threaded test",
                    "issuetype": { "name": "Task" },
                    "status": { "name": "Open", "statusCategory": { "key": "new" } },
                    "comment": { "comments": [] }
                  }
                }
                """
                return (Data(issueJSON.utf8), 200)
            }

            if request.httpMethod == "GET" && path == "/rest/api/3/issue/DEMO-77/comment" {
                if query.contains("startAt=0") {
                    let page1 = """
                    {
                      "startAt": 0,
                      "maxResults": 100,
                      "total": 3,
                      "comments": [
                        {
                          "id": "1001",
                          "created": "2026-12-27T10:00:00.000-0300",
                          "body": { "type": "doc", "version": 1, "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "Root" }] }] }
                        },
                        {
                          "id": "1002",
                          "parentId": 1001,
                          "created": "2026-12-27T10:05:00.000-0300",
                          "body": { "type": "doc", "version": 1, "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "Numeric parent reply" }] }] }
                        }
                      ]
                    }
                    """
                    return (Data(page1.utf8), 200)
                } else {
                    let page2 = """
                    {
                      "startAt": 2,
                      "maxResults": 100,
                      "total": 3,
                      "comments": [
                        {
                          "id": "1003",
                          "parentId": "1002",
                          "created": "2026-12-27T10:10:00.000-0300",
                          "body": { "type": "doc", "version": 1, "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "String parent nested reply" }] }] }
                        }
                      ]
                    }
                    """
                    return (Data(page2.utf8), 200)
                }
            }

            if request.httpMethod == "POST" && path == "/rest/api/3/issue/DEMO-77/comment" {
                let bodyObj = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
                #expect(bodyObj?["parentId"] as? Int == 1001)
                let createdJSON = """
                {
                  "id": "1004",
                  "parentId": 1001,
                  "created": "2026-12-27T10:15:00.000-0300",
                  "body": { "type": "doc", "version": 1, "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "Reply via API" }] }] }
                }
                """
                return (Data(createdJSON.utf8), 201)
            }

            return (Data("{}".utf8), 404)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let detail = try await client.fetchTicketDetail(key: "DEMO-77", estimationFieldId: "customfield_10033")

        #expect(detail.commentThreadItems.map(\.id) == ["1001", "1002", "1003"])
        #expect(detail.commentThreadItems.map(\.depth) == [0, 1, 2])
        #expect(detail.comments.first(where: { $0.id == "1002" })?.parentId == "1001")
        #expect(detail.comments.first(where: { $0.id == "1003" })?.parentId == "1002")

        let reply = try await client.addComment(issueKey: "DEMO-77", text: "Reply via API", parentId: "1001")
        #expect(reply.id == "1004")
        #expect(reply.parentId == "1001")
    }

    @Test("Searches active Atlassian users for @mentions and sends ADF mention nodes when posting comments")
    func searchesUsersAndPostsMentionComment() async throws {
        let transport = MockHTTPTransport { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET" && path == "/rest/api/3/user/search" {
                let usersJSON = """
                [
                  { "accountId": "u-juan", "displayName": "Juan Vargas", "active": true, "accountType": "atlassian" },
                  { "accountId": "u-bot", "displayName": "Automation for Jira", "active": true, "accountType": "app" },
                  { "accountId": "u-old", "displayName": "Juan Former", "active": false, "accountType": "atlassian" }
                ]
                """
                return (Data(usersJSON.utf8), 200)
            }
            if request.httpMethod == "POST" && path == "/rest/api/3/issue/DEMO-77/comment" {
                let bodyObj = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
                let adf = bodyObj?["body"] as? [String: Any]
                let para = ((adf?["content"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []
                let mention = para.first(where: { ($0["type"] as? String) == "mention" })
                #expect((mention?["attrs"] as? [String: Any])?["id"] as? String == "u-juan")
                #expect((mention?["attrs"] as? [String: Any])?["text"] as? String == "@Juan Vargas")

                let createdJSON = """
                {
                  "id": "1005",
                  "created": "2026-12-29T12:00:00.000-0300",
                  "body": { "type": "doc", "version": 1, "content": [{ "type": "paragraph", "content": [{ "type": "mention", "attrs": { "id": "u-juan", "text": "@Juan Vargas" } }] }] }
                }
                """
                return (Data(createdJSON.utf8), 201)
            }
            return (Data("{}".utf8), 404)
        }

        let client = JiraClient(config: JiraConfig(apiToken: "tok"), transport: transport)
        let users = try await client.searchUsers(query: "juan")
        #expect(users.map(\.accountId) == ["u-juan"])

        let comment = try await client.addComment(
            issueKey: "DEMO-77",
            text: "cc @Juan Vargas",
            mentions: ["Juan Vargas": "u-juan"]
        )
        #expect(comment.id == "1005")
    }
}
