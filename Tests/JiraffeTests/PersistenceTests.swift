import Foundation
@testable import JiraffeCore
import Testing

@Suite("Workspace & Cache Persistence")
struct PersistenceTests {
    @Test("Persists open ticket tabs and active selection across launches")
    @MainActor
    func persistsTabsAndSelection() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store1 = TabWorkspaceStore(persistenceStore: PersistenceStore(baseDirectoryURL: tempDir))
        let t1 = Ticket(
            id: "1",
            key: "DEMO-10567",
            summary: "Support Localized Reviews",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done)
        )
        let t2 = Ticket(
            id: "2",
            key: "DEMO-6842",
            summary: "Update Return Policy",
            issueTypeName: "Bug",
            status: TicketStatus(name: "In Progress", category: .inProgress)
        )

        store1.openTicket(t1)
        store1.openTicket(t2)
        store1.select("ticket-DEMO-10567")

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: tempDir.path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let fileAttrs = try FileManager.default.attributesOfItem(
            atPath: tempDir.appendingPathComponent("tabs-state.json").path
        )
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Simulate app relaunch with a fresh store reading from the same directory
        let store2 = TabWorkspaceStore(persistenceStore: PersistenceStore(baseDirectoryURL: tempDir))
        #expect(store2.tabs.count == 4)
        #expect(store2.tempoTabs.count == 1)
        #expect(store2.boardTabs.count == 1)
        #expect(store2.ticketTabs.map(\.title) == ["DEMO-10567", "DEMO-6842"])
        #expect(store2.selectedTabID == "ticket-DEMO-10567")
    }

    @Test("Persists cached board snapshot, expanded sections, and hideEmptySprints across launches")
    @MainActor
    func persistsBacklogSnapshotAndUIState() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = PersistenceStore(baseDirectoryURL: tempDir)
        let sprint = Sprint(id: 8321, name: "Sprint 26.5.4", state: .active, originBoardId: 42)
        let ticket = Ticket(
            id: "1",
            key: "DEMO-1",
            summary: "Cached issue",
            issueTypeName: "Story",
            status: TicketStatus(name: "In Progress", category: .inProgress),
            storyPoints: 3
        )
        let snapshot = BoardSnapshot(
            board: BoardSummary(id: 42, name: "Scrum Board", projectKey: "DEMO"),
            estimationFieldId: "customfield_10033",
            sections: [
                BacklogSection(kind: .sprint(sprint), tickets: [ticket], boardId: 42),
                BacklogSection(kind: .backlog, tickets: [], boardId: 42)
            ]
        )
        persistence.saveBoardSnapshot(snapshot)

        let vm1 = BacklogViewModel(persistenceStore: persistence)
        #expect(vm1.snapshot?.board.name == "Scrum Board")
        vm1.hideEmptySprints = true
        vm1.collapseAll()
        vm1.toggleSection("backlog")
        vm1.toggleAssigneeFilter("u-alice")
        vm1.toggleStatusFilter("In Progress")
        vm1.toggleExcludeStatusFilter("Done")

        // Relaunch
        let vm2 = BacklogViewModel(persistenceStore: persistence)
        #expect(vm2.snapshot?.totalIssueCount == 1)
        #expect(vm2.hideEmptySprints == true)
        #expect(vm2.expandedSectionIDs == ["backlog"])
        #expect(vm2.selectedAssigneeIDs == ["u-alice"])
        #expect(vm2.selectedStatusNames == ["In Progress"])
        #expect(vm2.excludedStatusNames == ["Done"])
    }

    @Test("Persists cached ticket details and removes them when evicted")
    @MainActor
    func persistsAndEvictsTicketDetails() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = PersistenceStore(baseDirectoryURL: tempDir)
        let preview = Ticket(
            id: "10",
            key: "DEMO-10567",
            summary: "Localized Reviews",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done),
            storyPoints: 5
        )
        let detail = TicketDetail(
            id: "10",
            key: "DEMO-10567",
            summary: "Localized Reviews",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done),
            priorityName: "High",
            storyPoints: 5,
            labels: ["BE"],
            descriptionBlocks: [.paragraph(id: "p0", markdown: "Cached description")],
            comments: [
                TicketComment(
                    id: "c1",
                    author: Assignee(displayName: "Alice Rivera"),
                    blocks: [.paragraph(id: "c1-0", markdown: "Cached comment")]
                )
            ]
        )

        persistence.saveTicketCache([
            "DEMO-10567": PersistedTicketCacheEntry(
                key: "DEMO-10567",
                preview: preview,
                detail: detail
            )
        ])

        // Relaunch hydrates cached detail immediately
        let detailStore1 = TicketDetailStore(persistenceStore: persistence)
        let hydrated = detailStore1.entry(for: "DEMO-10567")
        #expect(hydrated.preview?.key == "DEMO-10567")
        #expect(hydrated.detail?.priorityName == "High")
        #expect(hydrated.detail?.comments.count == 1)

        // Closing the tab evicts it from disk cache
        detailStore1.evict(key: "DEMO-10567")

        let detailStore2 = TicketDetailStore(persistenceStore: persistence)
        #expect(detailStore2.entries["DEMO-10567"] == nil)
    }
}
