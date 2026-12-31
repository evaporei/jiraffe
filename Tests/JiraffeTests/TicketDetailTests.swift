import Foundation
@testable import JiraffeCore
import Testing

@Suite("ADF, Comment Trees, Find & Mentions (Rust FFI)")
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

    @Test("Roundtrips Markdown to RichBlocks and back via Rust ADF serializer")
    func roundtripsMarkdownAndBlocks() {
        let text = """
        Tested with **staging** using `fallback_lang` and [docs](https://example.com).
        Second line in same paragraph.

        - Checked `en-US`
        - Checked `fr-CA`

        ```rust
        let ok = true;
        ```
        """

        let blocks = ADFParser.parseMarkdown(text)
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

        let serialized = ADFMarkdownSerializer.markdown(from: blocks)
        #expect(serialized.contains("**staging**"))
        #expect(serialized.contains("- Checked `en-US`"))
        #expect(serialized.contains("```rust\nlet ok = true;\n```"))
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

        let raw = "Check https://your-domain.atlassian.net/browse/DEMO-10567#comment-42. Ignore `https://your-domain.atlassian.net/browse/DEMO-1` and [existing](https://example.com)."
        let linkified = ADFParser.linkifyBareURLs(raw)
        #expect(linkified.contains("[DEMO-10567 (comment)](https://your-domain.atlassian.net/browse/DEMO-10567#comment-42)."))
        #expect(linkified.contains("`https://your-domain.atlassian.net/browse/DEMO-1`"))
        #expect(linkified.contains("[existing](https://example.com)"))
    }

    @Test("Finds case-insensitive matches across title, description, linked items, comments, and PRs")
    func findsInTicketSearchMatches() {
        let detail = TicketDetail(
            id: "359678",
            key: "DEMO-10207",
            summary: "Add Cafe Rapid en-GB fallback",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done),
            priorityName: nil,
            storyPoints: nil,
            assignee: nil,
            reporter: nil,
            labels: [],
            createdMs: nil,
            updatedMs: nil,
            parent: nil,
            subtasks: [],
            linkedIssues: [
                LinkedIssue(
                    id: "l1",
                    relationship: "relates to",
                    key: "DEMO-10001",
                    summary: "Cafe language headers",
                    issueTypeName: "Bug",
                    status: TicketStatus(name: "Open", category: .todo),
                    priorityName: nil,
                    assignee: nil
                )
            ],
            pullRequests: [
                DevelopmentPullRequest(
                    id: "#2425",
                    title: "Add en-GB to Cafe Rapid",
                    status: .merged,
                    url: "https://github.com/acme/demo-service/pull/2425",
                    authorName: nil,
                    authorAvatarUrl: nil,
                    repositoryName: nil,
                    sourceBranch: "feat-cafe-en-gb",
                    destinationBranch: nil,
                    lastUpdatedMs: nil,
                    approvedReviewerCount: 0,
                    totalReviewerCount: 0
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
            ],
            dynamicFields: []
        )

        let matches = TicketFindHelper.findMatches(in: detail, query: "cafe")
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

    @Test("Orders comments newest-first and builds threaded comment trees with cycle safety")
    func buildsThreadedCommentTrees() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let detail = TicketDetail(
            id: "3",
            key: "DEMO-3",
            summary: "Threaded comments",
            issueTypeName: "Task",
            status: TicketStatus(name: "Open", category: .todo),
            priorityName: nil,
            storyPoints: nil,
            assignee: nil,
            reporter: nil,
            labels: [],
            createdMs: nil,
            updatedMs: nil,
            parent: nil,
            subtasks: [],
            linkedIssues: [],
            pullRequests: [],
            descriptionBlocks: [],
            comments: [
                TicketComment(id: "r1", created: t0, blocks: [.paragraph(id: "p1", markdown: "Alpha root")]),
                TicketComment(id: "r1-b", parentId: "r1", created: t0.addingTimeInterval(300), blocks: [.paragraph(id: "p2", markdown: "Alpha reply 2")]),
                TicketComment(id: "r1-a", parentId: "r1", created: t0.addingTimeInterval(100), blocks: [.paragraph(id: "p3", markdown: "Alpha reply 1")]),
                TicketComment(id: "r1-a-1", parentId: "r1-a", created: t0.addingTimeInterval(200), blocks: [.paragraph(id: "p4", markdown: "Alpha nested reply")]),
                TicketComment(id: "r2", created: t0.addingTimeInterval(500), blocks: [.paragraph(id: "p5", markdown: "Alpha newer root")]),
                TicketComment(id: "orphan", parentId: "deleted-999", created: t0.addingTimeInterval(400), blocks: [.paragraph(id: "p6", markdown: "Alpha orphan")]),
                TicketComment(id: "cyc-a", parentId: "cyc-b", created: t0.addingTimeInterval(50), blocks: [.paragraph(id: "p7", markdown: "Alpha cycle A")]),
                TicketComment(id: "cyc-b", parentId: "cyc-a", created: t0.addingTimeInterval(60), blocks: [.paragraph(id: "p8", markdown: "Alpha cycle B")])
            ],
            dynamicFields: []
        )

        #expect(detail.commentThreadItems.map(\.id) == [
            "r2", "orphan", "r1", "r1-a", "r1-a-1", "r1-b", "cyc-b", "cyc-a"
        ])
        #expect(detail.commentThreadItems.map(\.depth) == [0, 0, 0, 1, 2, 1, 0, 1])
        #expect(detail.commentThreadItems.first(where: { $0.id == "r1" })?.directReplyCount == 2)
        #expect(detail.commentThreadItems.first(where: { $0.id == "r1-a" })?.directReplyCount == 1)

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

    @Test("Detects @mention queries at cursor, ranks candidates, and applies replacements via Rust FFI")
    func mentionAutocomplete() {
        let q1 = MentionHelper.activeMentionQuery(in: "@", cursorUTF16Offset: 1)
        #expect(q1 == ActiveMentionQuery(range: NSRange(location: 0, length: 1), query: ""))

        let q2 = MentionHelper.activeMentionQuery(in: "Ping @juan v please", cursorUTF16Offset: 12)
        #expect(q2 == ActiveMentionQuery(range: NSRange(location: 5, length: 7), query: "juan v"))

        #expect(MentionHelper.activeMentionQuery(in: "user@iseatz.com", cursorUTF16Offset: 11) == nil)
        #expect(MentionHelper.activeMentionQuery(in: "Hello @ world", cursorUTF16Offset: 8) == nil)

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

        let applied = MentionHelper.applyingMention(juan, replacing: NSRange(location: 5, length: 7), in: "Ping @juan v please")
        #expect(applied.text == "Ping @Juan Vargas please")
        #expect(applied.newCursorUTF16Offset == 18)
    }
}
