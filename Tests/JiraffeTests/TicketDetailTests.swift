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

    @Test("Dynamically extracts custom screen fields from editmeta without hardcoding")
    func extractsDynamicEditMetaFields() throws {
        let json = """
        {
          "id": "555",
          "key": "DEMO-10567",
          "editmeta": {
            "fields": {
              "summary": { "name": "Summary", "schema": { "type": "string" } },
              "duedate": { "name": "Due date", "schema": { "type": "date" } },
              "customfield_14390": { "name": "Technical Team", "schema": { "type": "option", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:select" } },
              "customfield_17172": { "name": "PI Number", "schema": { "type": "option", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:select" } },
              "customfield_10693": { "name": "Sprint", "schema": { "type": "array", "items": "json", "custom": "com.pyxis.greenhopper.jira:gh-sprint" } },
              "customfield_17139": { "name": "Strategic Workstream", "schema": { "type": "option", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:select" } },
              "customfield_17405": { "name": "QA Assignee", "schema": { "type": "user", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:userpicker" } },
              "customfield_18855": { "name": "Work Category", "schema": { "type": "option-with-child", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:cascadingselect" } },
              "customfield_12797": { "name": "Background Information", "schema": { "type": "string", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:textarea" } },
              "customfield_16360": { "name": "Actual End Date", "schema": { "type": "date", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:datepicker" } }
            }
          },
          "fields": {
            "summary": "Localized Reviews",
            "issuetype": { "name": "Story", "subtask": false },
            "status": { "name": "Done", "statusCategory": { "key": "done" } },
            "duedate": "2026-12-23",
            "customfield_14390": { "value": "Platform Core" },
            "customfield_17172": { "value": "26.5" },
            "customfield_10693": [{ "id": 8321, "name": "Sprint 26.5.4", "state": "active" }],
            "customfield_17139": { "value": "Partner Connectivity" },
            "customfield_17405": { "accountId": "qa-1", "displayName": "Bob Chen" },
            "customfield_18855": { "value": "Product", "child": { "value": "Feature" } },
            "customfield_12797": {
              "type": "doc",
              "version": 1,
              "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "Extra context" }] }]
            },
            "customfield_16360": null
          }
        }
        """

        let detail = try JiraClient.decodeTicketDetail(
            data: Data(json.utf8),
            estimationFieldId: "customfield_10033"
        )

        let byName = Dictionary(uniqueKeysWithValues: detail.dynamicFields.map { ($0.name, $0) })
        #expect(byName["Summary"] == nil) // handled in dedicated header
        #expect(byName["Due date"]?.value == .date("2026-12-23"))
        #expect(byName["Technical Team"]?.value == .text("Platform Core"))
        #expect(byName["PI Number"]?.value == .text("26.5"))
        #expect(byName["Sprint"]?.value == .text("Sprint 26.5.4"))
        #expect(byName["Strategic Workstream"]?.value == .text("Partner Connectivity"))
        #expect(byName["Work Category"]?.value == .text("Product › Feature"))
        if case .user(let qa) = byName["QA Assignee"]?.value {
            #expect(qa.displayName == "Bob Chen")
        } else {
            Issue.record("Expected QA Assignee to decode as user")
        }

        #expect(detail.populatedRichTextFields.map(\.name) == ["Background Information"])
        #expect(detail.emptyDynamicFields.map(\.name) == ["Actual End Date"])
        #expect(detail.populatedInspectorFields.count == 7)
    }

    @Test("Builds exact Jira REST v3 JSON payloads for every dynamic field type")
    func buildsDynamicFieldPayloads() {
        let opt = DynamicFieldOption(id: "25157", label: "Platform Core")
        let singleDict = JiraClient.jsonValue(for: .singleOption(option: opt, isNumericID: false)) as? [String: String]
        #expect(singleDict?["id"] == "25157")

        let tempoOpt = DynamicFieldOption(id: "66", label: "Implementation Services")
        #expect(JiraClient.jsonValue(for: .singleOption(option: tempoOpt, isNumericID: true)) as? Int == 66)
        #expect(JiraClient.jsonValue(for: .singleOption(option: nil, isNumericID: false)) is NSNull)

        let multi = JiraClient.jsonValue(for: .multiOption(options: [opt])) as? [[String: String]]
        #expect(multi?.count == 1 && multi?[0]["id"] == "25157")

        let child = DynamicFieldOption(id: "26900", label: "Feature")
        let cascading = JiraClient.jsonValue(for: .cascadingOption(parent: opt, child: child)) as? [String: Any]
        #expect(cascading?["id"] as? String == "25157")
        #expect((cascading?["child"] as? [String: String])?["id"] == "26900")

        #expect(JiraClient.jsonValue(for: .date("2026-12-23")) as? String == "2026-12-23")
        #expect(JiraClient.jsonValue(for: .date(nil)) is NSNull)

        let sprint = Sprint(id: 8322, name: "Sprint 26.5.5", state: .future)
        #expect(JiraClient.jsonValue(for: .sprint(sprint)) as? Int == 8322)
        #expect(JiraClient.jsonValue(for: .sprint(nil)) is NSNull)

        let user = Assignee(accountId: "acc-9", displayName: "Bob Chen")
        #expect((JiraClient.jsonValue(for: .user(user)) as? [String: String])?["accountId"] == "acc-9")
        #expect(JiraClient.jsonValue(for: .user(nil)) is NSNull)

        #expect(JiraClient.jsonValue(for: .number(3.5)) as? Double == 3.5)
        #expect(JiraClient.jsonValue(for: .text("https://docs.example.com")) as? String == "https://docs.example.com")
    }

    @Test("Builds valid Jira ADF document from Markdown comments with paragraphs, lists, code, and links")
    func buildsADFCommentDocument() throws {
        let text = """
        Tested with **staging** using `fallback_lang` and [docs](https://example.com).
        Second line in same paragraph.

        - Checked `en-US`
        - Checked `fr-CA`

        ```rust
        let ok = true;
        ```
        """

        let doc = ADFBuilder.documentObject(from: text)
        #expect(doc["type"] as? String == "doc")
        #expect(doc["version"] as? Int == 1)

        // Round-trip through ADFParser to verify clean structural output
        let data = try JSONSerialization.data(withJSONObject: doc)
        let blocks = ADFParser.parseDocument(from: data)
        #expect(blocks.count == 3)

        if case .paragraph(_, let md) = blocks[0] {
            #expect(md.contains("**staging**"))
            #expect(md.contains("`fallback_lang`"))
            #expect(md.contains("[docs](https://example.com)"))
            #expect(md.contains("\nSecond line in same paragraph."))
        } else {
            Issue.record("Expected paragraph at index 0")
        }

        if case .bulletList(_, let items) = blocks[1] {
            #expect(items == ["Checked `en-US`", "Checked `fr-CA`"])
        } else {
            Issue.record("Expected bulletList at index 1")
        }

        if case .codeBlock(_, let lang, let code) = blocks[2] {
            #expect(lang == "rust")
            #expect(code == "let ok = true;")
        } else {
            Issue.record("Expected codeBlock at index 2")
        }

        // Serialize back to editable Markdown for comment editing
        let serialized = ADFMarkdownSerializer.markdown(from: blocks)
        #expect(serialized.contains("**staging**"))
        #expect(serialized.contains("- Checked `en-US`"))
        #expect(serialized.contains("```rust\nlet ok = true;\n```"))
    }

    @Test("Decodes inward and outward linked work items from Jira v3 issuelinks")
    func decodesLinkedWorkItems() throws {
        let json = """
        {
          "id": "555",
          "key": "DEMO-10567",
          "fields": {
            "summary": "Support Localized Reviews",
            "issuetype": { "name": "Story", "subtask": false },
            "status": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } },
            "issuelinks": [
              {
                "id": "link-1",
                "type": { "name": "Relates", "inward": "relates to", "outward": "relates to" },
                "outwardIssue": {
                  "id": "10274",
                  "key": "DEMO-10274",
                  "fields": {
                    "summary": "Booking | IHG | Retry bug",
                    "issuetype": { "name": "Bug", "subtask": false },
                    "priority": { "name": "High" },
                    "status": { "name": "Done", "statusCategory": { "key": "done" } }
                  }
                }
              },
              {
                "id": "link-2",
                "type": { "name": "Blocks", "inward": "is blocked by", "outward": "blocks" },
                "inwardIssue": {
                  "id": "869",
                  "key": "DEVOPS-869",
                  "fields": {
                    "summary": "Production deployment prep",
                    "issuetype": { "name": "Task", "subtask": false },
                    "priority": { "name": "Medium" },
                    "status": { "name": "Triage", "statusCategory": { "key": "indeterminate" } },
                    "assignee": { "accountId": "u-sam", "displayName": "Sam Kim" }
                  }
                }
              }
            ]
          }
        }
        """

        let detail = try JiraClient.decodeTicketDetail(
            data: Data(json.utf8),
            estimationFieldId: "customfield_10033"
        )

        #expect(detail.linkedIssues.count == 2)
        #expect(detail.linkedIssues[0].id == "link-1")
        #expect(detail.linkedIssues[0].relationship == "relates to")
        #expect(detail.linkedIssues[0].key == "DEMO-10274")
        #expect(detail.linkedIssues[0].issueTypeName == "Bug")
        #expect(detail.linkedIssues[0].priorityName == "High")
        #expect(detail.linkedIssues[0].status.name == "Done")
        #expect(detail.linkedIssues[0].assignee == nil)

        #expect(detail.linkedIssues[1].id == "link-2")
        #expect(detail.linkedIssues[1].relationship == "is blocked by")
        #expect(detail.linkedIssues[1].key == "DEVOPS-869")
        #expect(detail.linkedIssues[1].issueTypeName == "Task")
        #expect(detail.linkedIssues[1].priorityName == "Medium")
        #expect(detail.linkedIssues[1].status.name == "Triage")
        #expect(detail.linkedIssues[1].assignee?.displayName == "Sam Kim")
    }

    @Test("Parses Jira inlineCard, blockCard, and bare URLs with clean ticket/comment link labels")
    func parsesSmartCardsAndLinkifiesBareURLs() {
        let adfJSON = """
        {
          "type": "doc",
          "version": 1,
          "content": [
            {
              "type": "paragraph",
              "content": [
                { "type": "text", "text": "See " },
                {
                  "type": "inlineCard",
                  "attrs": { "url": "https://your-domain.atlassian.net/browse/DEMO-10274?focusedCommentId=8899" }
                }
              ]
            },
            {
              "type": "blockCard",
              "attrs": { "url": "https://your-domain.atlassian.net/jira/software/c/projects/DEMO/boards/42?selectedIssue=DEVOPS-869" }
            }
          ]
        }
        """

        let blocks = ADFParser.parseDocument(from: Data(adfJSON.utf8))
        #expect(blocks.count == 2)
        if case .paragraph(_, let md0) = blocks[0] {
            #expect(md0 == "See [DEMO-10274 (comment)](https://your-domain.atlassian.net/browse/DEMO-10274?focusedCommentId=8899)")
        } else {
            Issue.record("Expected inlineCard paragraph")
        }
        if case .paragraph(_, let md1) = blocks[1] {
            #expect(md1 == "[DEVOPS-869](https://your-domain.atlassian.net/jira/software/c/projects/DEMO/boards/42?selectedIssue=DEVOPS-869)")
        } else {
            Issue.record("Expected blockCard paragraph")
        }

        // Bare URL linkification preserves existing links & inline code
        let raw = "Check https://your-domain.atlassian.net/browse/DEMO-10567#comment-42. Ignore `https://your-domain.atlassian.net/browse/DEMO-1` and [existing](https://example.com)."
        let linkified = ADFParser.linkifyBareURLs(raw)
        #expect(linkified.contains("[DEMO-10567 (comment)](https://your-domain.atlassian.net/browse/DEMO-10567#comment-42)."))
        #expect(linkified.contains("`https://your-domain.atlassian.net/browse/DEMO-1`"))
        #expect(linkified.contains("[existing](https://example.com)"))
    }

    @Test("Finds case-insensitive matches across title, description, linked items, comments, and PRs")
    func findsInTicketSearchMatches() throws {
        let prURL = try #require(URL(string: "https://github.com/acme/demo-service/pull/2425"))
        let detail = TicketDetail(
            id: "359678",
            key: "DEMO-10207",
            summary: "Add Cafe Rapid en-GB fallback",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done),
            linkedIssues: [
                LinkedIssue(
                    id: "l1",
                    relationship: "relates to",
                    key: "DEMO-10001",
                    summary: "Cafe language headers",
                    issueTypeName: "Bug",
                    status: TicketStatus(name: "Open", category: .todo)
                )
            ],
            pullRequests: [
                DevelopmentPullRequest(
                    id: "#2425",
                    title: "Add en-GB to Cafe Rapid",
                    status: .merged,
                    url: prURL,
                    sourceBranch: "feat-cafe-en-gb"
                )
            ],
            descriptionBlocks: [
                .paragraph(id: "b-0", markdown: "Support Cafe Rapid and café locale matching.")
            ],
            comments: [
                TicketComment(
                    id: "c1",
                    author: Assignee(displayName: "Taylor"),
                    blocks: [.paragraph(id: "c1-0", markdown: "Verified Cafe response in staging.")]
                )
            ]
        )

        let matches = TicketFindHelper.findMatches(in: detail, query: "cafe")
        // 1 in title + 2 in description (case & diacritic insensitive) + 1 in linked item + 1 in comment + 2 in PR (title + branch)
        #expect(matches.count == 7)
        #expect(matches.map(\.scrollTargetID) == [
            "ticket-header",
            "desc-b-0",
            "desc-b-0",
            "linked-l1",
            "comment-c1",
            "development-section",
            "development-section"
        ])
        #expect(TicketFindHelper.findMatches(in: detail, query: "   ").isEmpty)
    }

    @Test("Orders comments newest-first for display and Cmd+F reading order")
    func ordersCommentsNewestFirst() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_005_000)
        let detail = TicketDetail(
            id: "2",
            key: "DEMO-2",
            summary: "Ordering check",
            issueTypeName: "Task",
            status: TicketStatus(name: "Open", category: .todo),
            comments: [
                TicketComment(id: "old", created: older, blocks: [.paragraph(id: "p1", markdown: "First ping")]),
                TicketComment(id: "new", created: newer, blocks: [.paragraph(id: "p2", markdown: "Latest ping")])
            ]
        )

        #expect(detail.commentsNewestFirst.map(\.id) == ["new", "old"])
        let matches = TicketFindHelper.findMatches(in: detail, query: "ping")
        #expect(matches.map(\.scrollTargetID) == ["comment-new", "comment-old"])
    }

    @Test("Builds comment trees with newest-first roots, chronological nested replies, orphan fallback, and cycle safety")
    func buildsThreadedCommentTrees() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let detail = TicketDetail(
            id: "3",
            key: "DEMO-3",
            summary: "Threaded comments",
            issueTypeName: "Task",
            status: TicketStatus(name: "Open", category: .todo),
            comments: [
                TicketComment(id: "r1", created: t0, blocks: [.paragraph(id: "p1", markdown: "Alpha root")]),
                TicketComment(id: "r1-b", parentId: "r1", created: t0.addingTimeInterval(300), blocks: [.paragraph(id: "p2", markdown: "Alpha reply 2")]),
                TicketComment(id: "r1-a", parentId: "r1", created: t0.addingTimeInterval(100), blocks: [.paragraph(id: "p3", markdown: "Alpha reply 1")]),
                TicketComment(id: "r1-a-1", parentId: "r1-a", created: t0.addingTimeInterval(200), blocks: [.paragraph(id: "p4", markdown: "Alpha nested reply")]),
                TicketComment(id: "r2", created: t0.addingTimeInterval(500), blocks: [.paragraph(id: "p5", markdown: "Alpha newer root")]),
                TicketComment(id: "orphan", parentId: "deleted-999", created: t0.addingTimeInterval(400), blocks: [.paragraph(id: "p6", markdown: "Alpha orphan")]),
                // Malformed cycle: must still appear without looping forever
                TicketComment(id: "cyc-a", parentId: "cyc-b", created: t0.addingTimeInterval(50), blocks: [.paragraph(id: "p7", markdown: "Alpha cycle A")]),
                TicketComment(id: "cyc-b", parentId: "cyc-a", created: t0.addingTimeInterval(60), blocks: [.paragraph(id: "p8", markdown: "Alpha cycle B")])
            ]
        )

        // Expected root order (newest first): r2 (500), orphan (400), r1 (0), then cycle fallback starting at cyc-b (60) -> cyc-a (50)
        // Under r1, replies are chronological: r1-a (100) -> r1-a-1 (200) -> r1-b (300)
        #expect(detail.commentThreadItems.map(\.id) == [
            "r2", "orphan", "r1", "r1-a", "r1-a-1", "r1-b", "cyc-b", "cyc-a"
        ])
        #expect(detail.commentThreadItems.map(\.depth) == [0, 0, 0, 1, 2, 1, 0, 1])
        #expect(detail.commentThreadItems.first(where: { $0.id == "r1" })?.directReplyCount == 2)
        #expect(detail.commentThreadItems.first(where: { $0.id == "r1-a" })?.directReplyCount == 1)

        // Cmd+F follows exact visual tree order
        let matches = TicketFindHelper.findMatches(in: detail, query: "alpha")
        #expect(matches.map(\.scrollTargetID) == [
            "comment-r2",
            "comment-orphan",
            "comment-r1",
            "comment-r1-a",
            "comment-r1-a-1",
            "comment-r1-b",
            "comment-cyc-b",
            "comment-cyc-a"
        ])
    }

    @Test("Detects @mention queries at cursor, ranks candidates, applies replacements, and emits Jira ADF mention nodes")
    func mentionAutocompleteAndADFGeneration() throws {
        // 1. Query detection & boundary rules
        let q1 = MentionHelper.activeMentionQuery(in: "@", cursorUTF16Offset: 1)
        #expect(q1 == ActiveMentionQuery(range: NSRange(location: 0, length: 1), query: ""))

        let q2 = MentionHelper.activeMentionQuery(in: "Ping @juan v please", cursorUTF16Offset: 12)
        #expect(q2 == ActiveMentionQuery(range: NSRange(location: 5, length: 7), query: "juan v"))

        // Emails and leading space after '@' must not trigger
        #expect(MentionHelper.activeMentionQuery(in: "user@iseatz.com", cursorUTF16Offset: 11) == nil)
        #expect(MentionHelper.activeMentionQuery(in: "Hello @ world", cursorUTF16Offset: 8) == nil)

        // 2. Candidate ranking (prefix > word-start > initials) & deduplication
        let juan = Assignee(accountId: "acc-juan", displayName: "Juan Vargas")
        let jose = Assignee(accountId: "acc-jose", displayName: "Jose Patria")
        let eva = Assignee(accountId: "acc-eva", displayName: "Eva Pace")
        let ranked = MentionHelper.rankCandidates(
            local: [eva, juan, jose],
            remote: [Assignee(accountId: "acc-juan", displayName: "Juan Vargas")],
            query: "var"
        )
        #expect(ranked.map(\.accountId) == ["acc-juan"])

        let initialsMatch = MentionHelper.rankCandidates(local: [eva, juan, jose], remote: [], query: "jp")
        #expect(initialsMatch.map(\.accountId) == ["acc-jose"])

        // 3. Replacing range avoids duplicate trailing spaces and places cursor right after mention
        let applied = MentionHelper.applyingMention(juan, replacing: NSRange(location: 5, length: 7), in: "Ping @juan v please")
        #expect(applied.text == "Ping @Juan Vargas please")
        #expect(applied.newCursorUTF16Offset == 18)

        // 4. ADFBuilder emits real Jira ADF mention nodes while preserving inline code & emails
        let doc = ADFBuilder.documentObject(
            from: "Hey @Juan Vargas and **@Jose Patria**, check `@Juan Vargas` or test@Juan Vargas.com",
            mentions: ["Juan Vargas": "acc-juan", "Jose Patria": "acc-jose"]
        )
        let content = try #require(doc["content"] as? [[String: Any]])
        let para = try #require(content.first?["content"] as? [[String: Any]])
        let mentionNodes = para.filter { ($0["type"] as? String) == "mention" }
        #expect(mentionNodes.count == 2)
        #expect((mentionNodes[0]["attrs"] as? [String: Any])?["id"] as? String == "acc-juan")
        #expect((mentionNodes[0]["attrs"] as? [String: Any])?["text"] as? String == "@Juan Vargas")
        #expect((mentionNodes[1]["attrs"] as? [String: Any])?["id"] as? String == "acc-jose")
        #expect((mentionNodes[1]["attrs"] as? [String: Any])?["text"] as? String == "@Jose Patria")
    }
}
