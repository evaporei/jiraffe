import Foundation
@testable import JiraffeCore
import Testing

@Suite("Workspace & Cache Persistence (Rust FFI)")
struct PersistenceTests {
    @Test("Persists open ticket tabs and active selection across launches with 0700/0600 perms")
    @MainActor
    func persistsTabsAndSelection() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine1 = JiraffeEngineProvider.atDirectory(tempDir)
        let store1 = TabWorkspaceStore(engine: engine1)
        let t1 = Ticket(
            id: "1",
            key: "DEMO-10567",
            summary: "Support Localized Reviews",
            issueTypeName: "Story",
            isSubtask: false,
            status: TicketStatus(name: "Done", category: .done),
            priorityName: nil,
            storyPoints: nil,
            assignee: nil,
            parentKey: nil
        )
        let t2 = Ticket(
            id: "2",
            key: "DEMO-6842",
            summary: "Update Return Policy",
            issueTypeName: "Bug",
            isSubtask: false,
            status: TicketStatus(name: "In Progress", category: .inProgress),
            priorityName: nil,
            storyPoints: nil,
            assignee: nil,
            parentKey: nil
        )

        store1.openTicket(t1)
        store1.openTicket(t2)
        store1.select("ticket-DEMO-10567")
        engine1.flushPersistenceSync()

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let fileAttrs = try FileManager.default.attributesOfItem(
            atPath: tempDir.appendingPathComponent("tabs-state.json").path
        )
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let store2 = TabWorkspaceStore(engine: JiraffeEngineProvider.atDirectory(tempDir))
        #expect(store2.tabs.count == 4)
        #expect(store2.tempoTabs.count == 1)
        #expect(store2.boardTabs.count == 1)
        #expect(store2.ticketTabs.map(\.title) == ["DEMO-10567", "DEMO-6842"])
        #expect(store2.selectedTabID == "ticket-DEMO-10567")
    }

    @Test("Persists cached board snapshot, expanded sections, and filters across launches")
    @MainActor
    func persistsBacklogSnapshotAndUIState() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine1 = JiraffeEngineProvider.atDirectory(tempDir)
        let sprint = Sprint(id: 8321, name: "Sprint 26.5.4", state: .active, originBoardId: 42)
        let ticket = Ticket(
            id: "1",
            key: "DEMO-1",
            summary: "Cached issue",
            issueTypeName: "Story",
            isSubtask: false,
            status: TicketStatus(name: "In Progress", category: .inProgress),
            priorityName: nil,
            storyPoints: 3,
            assignee: nil,
            parentKey: nil
        )
        let snapshot = BoardSnapshot(
            board: BoardSummary(id: 42, name: "Scrum Board", projectKey: "DEMO"),
            estimationFieldId: "customfield_10033",
            sections: [
                BacklogSection(kind: .sprint(sprint: sprint), tickets: [ticket], boardId: 42),
                BacklogSection(kind: .backlog, tickets: [], boardId: 42)
            ]
        )
        engine1.saveBoardSnapshotSync(snapshot: snapshot)
        engine1.flushPersistenceSync()

        let vm1 = BacklogViewModel(engine: engine1)
        #expect(vm1.snapshot?.board.name == "Scrum Board")
        vm1.hideEmptySprints = true
        vm1.collapseAll()
        vm1.toggleSection("backlog")
        vm1.toggleAssigneeFilter("u-alice")
        vm1.toggleStatusFilter("In Progress")
        vm1.toggleExcludeStatusFilter("Done")
        engine1.flushPersistenceSync()

        let vm2 = BacklogViewModel(engine: JiraffeEngineProvider.atDirectory(tempDir))
        #expect(vm2.snapshot?.totalIssueCount == 1)
        #expect(vm2.hideEmptySprints == true)
        #expect(vm2.expandedSectionIDs == ["backlog"])
        #expect(vm2.selectedAssigneeIDs == ["u-alice"])
        #expect(vm2.selectedStatusNames == ["In Progress"])
        #expect(vm2.excludedStatusNames == ["Done"])
    }

    @Test("Persists cached ticket details as per-ticket 0600 files and removes them when evicted")
    @MainActor
    func persistsAndEvictsTicketDetails() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine1 = JiraffeEngineProvider.atDirectory(tempDir)
        let preview = Ticket(
            id: "10",
            key: "DEMO-10567",
            summary: "Localized Reviews",
            issueTypeName: "Story",
            isSubtask: false,
            status: TicketStatus(name: "Done", category: .done),
            priorityName: nil,
            storyPoints: 5,
            assignee: nil,
            parentKey: nil
        )
        let detail = TicketDetail(
            id: "10",
            key: "DEMO-10567",
            summary: "Localized Reviews",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done),
            priorityName: "High",
            storyPoints: 5,
            assignee: nil,
            reporter: nil,
            labels: ["BE"],
            createdMs: nil,
            updatedMs: nil,
            parent: nil,
            subtasks: [],
            linkedIssues: [],
            pullRequests: [],
            descriptionBlocks: [.paragraph(id: "p0", markdown: "Cached description")],
            comments: [
                TicketComment(
                    id: "c1",
                    author: Assignee(displayName: "Alice Rivera"),
                    blocks: [.paragraph(id: "c1-0", markdown: "Cached comment")]
                )
            ],
            dynamicFields: []
        )

        engine1.saveTicketEntrySync(
            entry: PersistedTicketCacheEntry(
                key: "DEMO-10567",
                preview: preview,
                detail: detail
            )
        )
        engine1.flushPersistenceSync()

        let perTicketPath = tempDir
            .appendingPathComponent("tickets", isDirectory: true)
            .appendingPathComponent("DEMO-10567.json").path
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: perTicketPath)
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let engine2 = JiraffeEngineProvider.atDirectory(tempDir)
        let detailStore1 = TicketDetailStore(engine: engine2)
        let hydrated = detailStore1.entry(for: "DEMO-10567")
        #expect(hydrated.preview?.key == "DEMO-10567")
        #expect(hydrated.detail?.priorityName == "High")
        #expect(hydrated.detail?.comments.count == 1)

        detailStore1.evict(key: "DEMO-10567")
        engine2.flushPersistenceSync()

        let detailStore2 = TicketDetailStore(engine: JiraffeEngineProvider.atDirectory(tempDir))
        #expect(detailStore2.entries["DEMO-10567"] == nil)
    }

    @Test("Rust markdown-to-blocks parser roundtrips headings, lists, quotes, and code blocks")
    func markdownToBlocksRoundtrip() {
        let markdown = """
        # Heading

        Paragraph with **bold**, `code`, and [link](https://example.com)

        - Bullet one
        - Bullet two

        1. Step one
        2. Step two

        > Quoted line

        ```swift
        let x = 42
        ```
        """
        let blocks = ADFParser.parseMarkdown(markdown)
        #expect(blocks.count == 6)
        let serialized = ADFMarkdownSerializer.markdown(from: blocks)
        #expect(serialized.contains("# Heading"))
        #expect(serialized.contains("- Bullet one"))
        #expect(serialized.contains("```swift\nlet x = 42\n```"))
    }
}
