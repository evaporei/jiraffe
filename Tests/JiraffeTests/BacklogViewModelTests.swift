import Foundation
@testable import JiraffeCore
import Testing

@Suite("BacklogViewModel & Security")
struct BacklogViewModelTests {
    @Test("Rejects non-HTTPS Jira base URLs and unsafe external URL schemes")
    func enforcesSecureURLs() {
        #expect(JiraConfig.isSecureBaseURL(URL(string: "https://your-domain.atlassian.net")!))
        #expect(!JiraConfig.isSecureBaseURL(URL(string: "http://your-domain.atlassian.net")!))
        #expect(!JiraConfig.isSecureBaseURL(URL(string: "file:///etc/passwd")!))

        #expect(JiraConfig.isAllowedExternalURL(URL(string: "https://github.com/acme/demo-service/pull/1")!))
        #expect(JiraConfig.isAllowedExternalURL(URL(string: "http://example.com")!))
        #expect(!JiraConfig.isAllowedExternalURL(URL(string: "file:///Applications/Calculator.app")!))
        #expect(!JiraConfig.isAllowedExternalURL(URL(string: "ssh://attacker.example")!))
        #expect(!JiraConfig.isAllowedExternalURL(URL(string: "mailto:alice@example.com")!, allowMailto: false))
        #expect(JiraConfig.isAllowedExternalURL(URL(string: "mailto:alice@example.com")!, allowMailto: true))
    }

    @Test("Aggregates story points by status category")
    func aggregatesPointsSummary() {
        let sprint = Sprint(id: 1, name: "Sprint 26.5.4", state: .active, originBoardId: 42)
        let tickets = [
            Ticket(id: "1", key: "DEMO-1", summary: "A", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "To Do", category: .todo), priorityName: nil, storyPoints: 2, assignee: nil, parentKey: nil),
            Ticket(id: "2", key: "DEMO-2", summary: "B", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "Code Review", category: .inProgress), priorityName: nil, storyPoints: 3.5, assignee: nil, parentKey: nil),
            Ticket(id: "3", key: "DEMO-3", summary: "C", issueTypeName: "Bug", isSubtask: false, status: TicketStatus(name: "Done", category: .done), priorityName: nil, storyPoints: 5, assignee: nil, parentKey: nil),
            Ticket(id: "4", key: "DEMO-4", summary: "D", issueTypeName: "Task", isSubtask: false, status: TicketStatus(name: "Done", category: .done), priorityName: nil, storyPoints: nil, assignee: nil, parentKey: nil)
        ]

        let section = BacklogSection(kind: .sprint(sprint: sprint), tickets: tickets, boardId: 42)
        #expect(section.pointsSummary == PointsSummary(todo: 2, inProgress: 3.5, done: 5))
        #expect(section.pointsSummary.total == 10.5)
    }

    @Test("Default expansion expands populated/active sprints and collapses empty sprints & backlog")
    @MainActor
    func defaultExpansionRules() {
        let activeEmpty = BacklogSection(
            kind: .sprint(sprint: Sprint(id: 1, name: "Active", state: .active)),
            tickets: [],
            boardId: 42
        )
        let futurePopulated = BacklogSection(
            kind: .sprint(sprint: Sprint(id: 2, name: "Future Populated", state: .future)),
            tickets: [
                Ticket(id: "1", key: "DEMO-1", summary: "T", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "To Do", category: .todo), priorityName: nil, storyPoints: nil, assignee: nil, parentKey: nil)
            ],
            boardId: 42
        )
        let futureEmpty = BacklogSection(
            kind: .sprint(sprint: Sprint(id: 3, name: "Future Empty", state: .future)),
            tickets: [],
            boardId: 42
        )
        let backlog = BacklogSection(
            kind: .backlog,
            tickets: [
                Ticket(id: "2", key: "DEMO-2", summary: "B", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "Backlog", category: .todo), priorityName: nil, storyPoints: nil, assignee: nil, parentKey: nil)
            ],
            boardId: 42
        )

        let defaults = BacklogViewModel.defaultExpandedSectionIDs(for: [activeEmpty, futurePopulated, futureEmpty, backlog])
        #expect(defaults.contains(activeEmpty.id))
        #expect(defaults.contains(futurePopulated.id))
        #expect(!defaults.contains(futureEmpty.id))
        #expect(!defaults.contains(backlog.id))
    }

    @Test("Search matches ticket key, summary, status, and assignee")
    @MainActor
    func searchMatching() {
        let ticket = Ticket(
            id: "1",
            key: "DEMO-10567",
            summary: "Support Localized Reviews",
            issueTypeName: "Story",
            isSubtask: false,
            status: TicketStatus(name: "Code Review", category: .inProgress),
            priorityName: nil,
            storyPoints: 5,
            assignee: Assignee(displayName: "Bob Chen"),
            parentKey: nil
        )

        #expect(BacklogViewModel.ticketMatches(ticket, query: "10567"))
        #expect(BacklogViewModel.ticketMatches(ticket, query: "localized"))
        #expect(BacklogViewModel.ticketMatches(ticket, query: "code review"))
        #expect(BacklogViewModel.ticketMatches(ticket, query: "bob"))
        #expect(!BacklogViewModel.ticketMatches(ticket, query: "unassigned"))
    }

    @Test("Selecting a ticket updates selectedTicketID cleanly")
    @MainActor
    func ticketRowSelection() {
        let vm = BacklogViewModel(engine: JiraffeEngineProvider.disabled())

        #expect(vm.selectedTicketID == nil)
        vm.selectTicket("101")
        #expect(vm.isTicketSelected("101"))
        #expect(!vm.isTicketSelected("202"))

        vm.selectTicket("202")
        #expect(!vm.isTicketSelected("101"))
        #expect(vm.isTicketSelected("202"))
    }

    @Test("Filters across all sections by one or multiple selected assignees, statuses, and exclusions")
    @MainActor
    func assigneeMultiSelectFiltering() {
        let alice = Assignee(accountId: "u-alice", displayName: "Alice Rivera")
        let bob = Assignee(accountId: "u-bob", displayName: "Bob Chen")

        let sprint1 = Sprint(id: 1, name: "Sprint 1", state: .active, originBoardId: 42)
        let sprint2 = Sprint(id: 2, name: "Sprint 2", state: .future, originBoardId: 42)
        let snapshot = BoardSnapshot(
            board: BoardSummary(id: 42, name: "Scrum Board", projectKey: "DEMO"),
            estimationFieldId: "customfield_10033",
            sections: [
                BacklogSection(
                    kind: .sprint(sprint: sprint1),
                    tickets: [
                        Ticket(id: "1", key: "DEMO-1", summary: "Alice task", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "In Progress", category: .inProgress), priorityName: nil, storyPoints: nil, assignee: alice, parentKey: nil),
                        Ticket(id: "2", key: "DEMO-2", summary: "Bob task", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "Done", category: .done), priorityName: nil, storyPoints: nil, assignee: bob, parentKey: nil)
                    ],
                    boardId: 42
                ),
                BacklogSection(
                    kind: .sprint(sprint: sprint2),
                    tickets: [
                        Ticket(id: "3", key: "DEMO-3", summary: "Second Bob task", issueTypeName: "Bug", isSubtask: false, status: TicketStatus(name: "To Do", category: .todo), priorityName: nil, storyPoints: nil, assignee: bob, parentKey: nil)
                    ],
                    boardId: 42
                ),
                BacklogSection(
                    kind: .backlog,
                    tickets: [
                        Ticket(id: "4", key: "DEMO-4", summary: "Unassigned idea", issueTypeName: "Story", isSubtask: false, status: TicketStatus(name: "Backlog", category: .todo), priorityName: nil, storyPoints: nil, assignee: nil, parentKey: nil)
                    ],
                    boardId: 42
                )
            ]
        )

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let engine = JiraffeEngineProvider.atDirectory(tempDir)
        engine.saveBoardSnapshotSync(snapshot: snapshot)
        engine.flushPersistenceSync()

        let vm = BacklogViewModel(engine: engine)

        #expect(vm.availableAssignees.map(\.assignee.displayName) == ["Alice Rivera", "Bob Chen"])
        #expect(vm.availableAssignees.map(\.issueCount) == [1, 2])
        #expect(vm.unassignedTicketCount == 1)

        vm.toggleAssigneeFilter("u-bob")
        #expect(vm.isFilteringByAssignee)
        #expect(vm.filteredSections.count == 2)
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-2", "DEMO-3"])

        vm.toggleAssigneeFilter("u-alice")
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1", "DEMO-2", "DEMO-3"])

        vm.searchText = "Second"
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-3"])
        vm.searchText = ""

        vm.clearAssigneeFilter()
        vm.toggleAssigneeFilter(BacklogViewModel.unassignedFilterID)
        #expect(vm.filteredSections.count == 1)
        #expect(vm.filteredSections[0].isBacklog)
        #expect(vm.filteredSections[0].tickets.map(\.key) == ["DEMO-4"])

        vm.clearAssigneeFilter()
        #expect(!vm.isFilteringByAssignee)
        #expect(vm.filteredSections.count == 3)

        #expect(vm.availableStatuses.map(\.status.name) == ["Backlog", "To Do", "In Progress", "Done"])

        vm.toggleStatusFilter("In Progress")
        #expect(vm.isFilteringByStatus)
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1"])

        vm.toggleStatusFilter("Done")
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1", "DEMO-2"])

        vm.toggleAssigneeFilter("u-bob")
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-2"])

        vm.clearAllFilters()
        #expect(!vm.isFiltering)
        #expect(vm.filteredSections.count == 3)

        let backlogSection = vm.filteredSections.first(where: { $0.isBacklog })!
        #expect(!vm.isSectionExpanded(backlogSection))
        vm.toggleExcludeStatusFilter("Done")
        #expect(vm.isStatusExcluded("Done"))
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1", "DEMO-3", "DEMO-4"])
        #expect(!vm.isSectionExpanded(backlogSection))

        vm.toggleStatusFilter("Done")
        #expect(!vm.isStatusExcluded("Done"))
        #expect(vm.filteredSections.flatMap(\.tickets).count == 4)
    }

    @Test("Loads Rust demo bundle and moves tickets optimistically via FFI")
    @MainActor
    func demoBundleAndOptimisticMove() throws {
        let stores = DemoData.makeDemoStores()
        let snapshot = try #require(stores.viewModel.snapshot)
        #expect(snapshot.board.name == "Savanna Core")
        #expect(snapshot.totalIssueCount >= 5)
        #expect(stores.detailStore.existingEntry(for: "JRF-404")?.detail != nil)
        #expect(stores.tempoViewModel.snapshot?.days.count == 7)

        let moved = try #require(
            moveTicketOptimistically(
                snapshot: snapshot,
                ticketKey: "JRF-404",
                destinationSectionId: "backlog",
                beforeTicketKey: nil
            )
        )
        let backlog = try #require(moved.sections.first(where: { $0.id == "backlog" }))
        #expect(backlog.tickets.contains(where: { $0.key == "JRF-404" }))
    }
}
