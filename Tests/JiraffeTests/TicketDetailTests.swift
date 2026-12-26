import Foundation
@testable import JiraffeCore
import Testing

@Suite("ADF Parser & Ticket Detail Decoding")
struct TicketDetailTests {
    @Test("Parses ADF headings, inline marks, bullet lists, code blocks, panels, and rules")
    func parsesRichADFDocument() {
        let json = """
        {
          "type": "doc",
          "version": 1,
          "content": [
            {
              "type": "heading",
              "attrs": { "level": 2 },
              "content": [{ "type": "text", "text": "Acceptance Criteria" }]
            },
            {
              "type": "paragraph",
              "content": [
                { "type": "text", "text": "Use " },
                { "type": "text", "text": "fallback_lang", "marks": [{ "type": "code" }] },
                { "type": "text", "text": " for " },
                { "type": "text", "text": "English", "marks": [{ "type": "strong" }] },
                { "type": "text", "text": " " },
                { "type": "mention", "attrs": { "text": "@Eva" } }
              ]
            },
            {
              "type": "bulletList",
              "content": [
                {
                  "type": "listItem",
                  "content": [
                    { "type": "paragraph", "content": [{ "type": "text", "text": "First item" }] }
                  ]
                },
                {
                  "type": "listItem",
                  "content": [
                    { "type": "paragraph", "content": [{ "type": "text", "text": "Second item" }] }
                  ]
                }
              ]
            },
            {
              "type": "codeBlock",
              "attrs": { "language": "rust" },
              "content": [{ "type": "text", "text": "let lang = \\"en\\";" }]
            },
            {
              "type": "panel",
              "attrs": { "panelType": "warning" },
              "content": [
                { "type": "paragraph", "content": [{ "type": "text", "text": "Watch rate limits" }] }
              ]
            },
            { "type": "rule" }
          ]
        }
        """

        let blocks = ADFParser.parseDocument(from: Data(json.utf8))
        #expect(blocks.count == 6)

        if case .heading(_, let level, let md) = blocks[0] {
            #expect(level == 2)
            #expect(md == "Acceptance Criteria")
        } else {
            Issue.record("Expected heading at index 0")
        }

        if case .paragraph(_, let md) = blocks[1] {
            #expect(md == "Use `fallback_lang` for **English** **@Eva**")
        } else {
            Issue.record("Expected paragraph at index 1")
        }

        if case .bulletList(_, let items) = blocks[2] {
            #expect(items == ["First item", "Second item"])
        } else {
            Issue.record("Expected bulletList at index 2")
        }

        if case .codeBlock(_, let lang, let code) = blocks[3] {
            #expect(lang == "rust")
            #expect(code == "let lang = \"en\";")
        } else {
            Issue.record("Expected codeBlock at index 3")
        }

        if case .panel(_, let panelType, let nested) = blocks[4] {
            #expect(panelType == "warning")
            #expect(nested.count == 1)
        } else {
            Issue.record("Expected panel at index 4")
        }

        if case .rule = blocks[5] {
            // pass
        } else {
            Issue.record("Expected rule at index 5")
        }
    }

    @Test("Decodes full Jira v3 ticket detail including -0600 timestamps, labels, subtasks, and comments")
    func decodesFullTicketDetail() throws {
        let json = """
        {
          "id": "555",
          "key": "DEMO-10567",
          "fields": {
            "summary": "Support Localized Reviews",
            "issuetype": { "name": "Story", "subtask": false },
            "status": { "name": "Done", "statusCategory": { "key": "done" } },
            "priority": { "name": "High" },
            "assignee": { "accountId": "a1", "displayName": "Bob Chen" },
            "reporter": { "accountId": "r1", "displayName": "Carol Diaz" },
            "labels": ["26.5.4.1-release", "BE"],
            "created": "2026-11-13T08:09:41.374-0600",
            "updated": "2026-12-21T08:48:51.326-0600",
            "customfield_10033": 5,
            "parent": {
              "key": "DEMO-9452",
              "fields": {
                "summary": "Reviews Epic",
                "issuetype": { "name": "Epic", "subtask": false }
              }
            },
            "subtasks": [
              {
                "id": "556",
                "key": "DEMO-10600",
                "fields": {
                  "summary": "Add fallback test",
                  "issuetype": { "name": "Sub-task", "subtask": true },
                  "status": { "name": "Done", "statusCategory": { "key": "done" } }
                }
              }
            ],
            "description": {
              "type": "doc",
              "version": 1,
              "content": [
                { "type": "paragraph", "content": [{ "type": "text", "text": "Hello world" }] }
              ]
            },
            "comment": {
              "comments": [
                {
                  "id": "c1",
                  "author": { "accountId": "u2", "displayName": "Alice Rivera" },
                  "created": "2026-11-14T10:00:00.000-0600",
                  "body": {
                    "type": "doc",
                    "version": 1,
                    "content": [
                      { "type": "paragraph", "content": [{ "type": "text", "text": "Looks good!" }] }
                    ]
                  }
                }
              ]
            }
          }
        }
        """

        let detail = try JiraClient.decodeTicketDetail(
            data: Data(json.utf8),
            estimationFieldId: "customfield_10033"
        )

        #expect(detail.key == "DEMO-10567")
        #expect(detail.priorityName == "High")
        #expect(detail.storyPoints == 5)
        #expect(detail.reporter?.displayName == "Carol Diaz")
        #expect(detail.labels == ["26.5.4.1-release", "BE"])
        #expect(detail.created != nil)
        #expect(detail.updated != nil)
        #expect(detail.parent?.key == "DEMO-9452")
        #expect(detail.parent?.summary == "Reviews Epic")
        #expect(detail.subtasks.count == 1)
        #expect(detail.subtasks[0].key == "DEMO-10600")
        #expect(detail.descriptionBlocks.count == 1)
        #expect(detail.comments.count == 1)
        #expect(detail.comments[0].author?.displayName == "Alice Rivera")
        #expect(detail.comments[0].created != nil)
    }
}
