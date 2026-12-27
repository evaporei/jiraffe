import Foundation
@testable import JiraffeCore
import Testing

@Suite("Jira Decoding & Formatting")
struct JiraDecodingTests {
    @Test("Decodes dynamic story points field including integers, decimals, and null")
    func decodesDynamicStoryPoints() throws {
        let json = """
        {
          "total": 3,
          "issues": [
            {
              "id": "101",
              "key": "DEMO-6842",
              "fields": {
                "summary": "Checkout | Localization | Currency",
                "issuetype": { "name": "Story", "subtask": false },
                "status": { "name": "Done", "statusCategory": { "key": "done" } },
                "priority": { "name": "High" },
                "assignee": {
                  "accountId": "abc",
                  "displayName": "Dana Brooks",
                  "avatarUrls": { "48x48": "https://example.com/avatar.png" }
                },
                "parent": { "key": "DEMO-6787" },
                "customfield_10033": 3.0
              }
            },
            {
              "id": "102",
              "key": "DEMO-6843",
              "fields": {
                "summary": "Half point spike",
                "issuetype": { "name": "Spike", "subtask": false },
                "status": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } },
                "assignee": null,
                "customfield_10033": 0.5
              }
            },
            {
              "id": "103",
              "key": "DEMO-6844",
              "fields": {
                "summary": "Unestimated backlog item",
                "issuetype": { "name": "Bug", "subtask": false },
                "status": { "name": "Blocked", "statusCategory": { "key": "new" } },
                "customfield_10033": null
              }
            }
          ]
        }
        """

        let page = try JiraClient.decodeIssuePage(
            data: Data(json.utf8),
            estimationFieldId: "customfield_10033"
        )

        #expect(page.total == 3)
        #expect(page.tickets.count == 3)

        let first = page.tickets[0]
        #expect(first.key == "DEMO-6842")
        #expect(first.priorityName == "High")
        #expect(first.storyPoints == 3.0)
        #expect(first.formattedStoryPoints == "3")
        #expect(first.status.category == .done)
        #expect(first.assignee?.displayName == "Dana Brooks")
        #expect(first.assignee?.initials == "DB")
        #expect(first.parentKey == "DEMO-6787")

        let second = page.tickets[1]
        #expect(second.storyPoints == 0.5)
        #expect(second.formattedStoryPoints == "0.5")
        #expect(second.status.category == .inProgress)
        #expect(second.assignee == nil)

        let third = page.tickets[2]
        #expect(third.storyPoints == nil)
        #expect(third.formattedStoryPoints == nil)
        #expect(third.status.isBlocked)
    }

    @Test("Parses Jira ISO-8601 dates with and without fractional seconds")
    func parsesJiraDates() {
        #expect(JiraDateParser.parse("2026-12-10T16:03:47.380Z") != nil)
        #expect(JiraDateParser.parse("2026-12-24T04:00:00Z") != nil)
        #expect(JiraDateParser.parse("not-a-date") == nil)
    }

    @Test("Formats story points cleanly")
    func formatsStoryPoints() {
        #expect(StoryPointsFormatter.format(0) == "0")
        #expect(StoryPointsFormatter.format(3.0) == "3")
        #expect(StoryPointsFormatter.format(0.5) == "0.5")
        #expect(StoryPointsFormatter.format(1.25) == "1.25")
    }
}
