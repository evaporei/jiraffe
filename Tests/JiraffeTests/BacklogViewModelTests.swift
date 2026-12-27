import Foundation
@testable import JiraffeCore
import Testing

private struct InMemoryKeychainStore: KeychainTokenStore {
    let token: String?
    func readToken() -> String? { token }
    func saveToken(_ token: String) throws {}
    func deleteToken() throws {}
}

@Suite("BacklogViewModel & Credentials")
struct BacklogViewModelTests {
    @Test("Parses .env files with quotes, comments, and export prefix")
    func parsesDotEnv() {
        let sample = """
        # Comment line
        ATTLASIAN_API_KEY="secret-token-123"
        export EXTRA_TOKEN='extra-456'
        JIRA_EMAIL=alice@example.com
        """
        let parsed = CredentialProvider.parseDotEnv(sample)
        #expect(parsed["ATTLASIAN_API_KEY"] == "secret-token-123")
        #expect(parsed["EXTRA_TOKEN"] == "extra-456")
        #expect(parsed["JIRA_EMAIL"] == "alice@example.com")
    }

    @Test("Resolves credentials in priority order: environment > keychain > local .env")
    func resolvesCredentialPriority() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dotEnv = tmpDir.appendingPathComponent(".env")
        try "ATTLASIAN_API_KEY=from-dotenv\nJIRA_BOARD_ID=42\n".write(to: dotEnv, atomically: true, encoding: .utf8)

        let suite = "jiraffe.test.\(UUID().uuidString)"
        let providerWithKeychain = CredentialProvider(
            defaultDotEnvURL: dotEnv,
            keychain: InMemoryKeychainStore(token: "from-keychain"),
            defaultsSuiteName: suite
        )

        // 1. Environment wins
        let envResolved = try providerWithKeychain.resolve(environment: ["ATTLASIAN_API_KEY": "from-env"])
        #expect(envResolved.apiToken == "from-env")
        #expect(envResolved.source == .environment)

        // 2. Keychain beats .env
        let kcResolved = try providerWithKeychain.resolve(environment: [:])
        #expect(kcResolved.apiToken == "from-keychain")
        #expect(kcResolved.source == .keychain)

        // 3. Fallback to local .env
        let providerNoKeychain = CredentialProvider(
            defaultDotEnvURL: dotEnv,
            keychain: InMemoryKeychainStore(token: nil),
            defaultsSuiteName: suite
        )
        let dotEnvResolved = try providerNoKeychain.resolve(environment: [:])
        #expect(dotEnvResolved.apiToken == "from-dotenv")
        #expect(dotEnvResolved.source == .localDotEnv)
    }

    @Test("Aggregates story points by status category")
    func aggregatesPointsSummary() {
        let sprint = Sprint(id: 1, name: "Sprint 26.5.4", state: .active, originBoardId: 42)
        let tickets = [
            Ticket(id: "1", key: "DEMO-1", summary: "A", issueTypeName: "Story", status: TicketStatus(name: "To Do", category: .todo), storyPoints: 2),
            Ticket(id: "2", key: "DEMO-2", summary: "B", issueTypeName: "Story", status: TicketStatus(name: "Code Review", category: .inProgress), storyPoints: 3.5),
            Ticket(id: "3", key: "DEMO-3", summary: "C", issueTypeName: "Bug", status: TicketStatus(name: "Done", category: .done), storyPoints: 5),
            Ticket(id: "4", key: "DEMO-4", summary: "D", issueTypeName: "Task", status: TicketStatus(name: "Done", category: .done), storyPoints: nil)
        ]

        let section = BacklogSection(kind: .sprint(sprint), tickets: tickets, boardId: 42)
        #expect(section.pointsSummary == PointsSummary(todo: 2, inProgress: 3.5, done: 5))
        #expect(section.pointsSummary.total == 10.5)
    }

    @Test("Default expansion expands populated/active sprints and collapses empty sprints & backlog")
    @MainActor
    func defaultExpansionRules() {
        let activeEmpty = BacklogSection(
            kind: .sprint(Sprint(id: 1, name: "Active", state: .active)),
            tickets: [],
            boardId: 42
        )
        let futurePopulated = BacklogSection(
            kind: .sprint(Sprint(id: 2, name: "Future Populated", state: .future)),
            tickets: [
                Ticket(id: "1", key: "DEMO-1", summary: "T", issueTypeName: "Story", status: TicketStatus(name: "To Do", category: .todo))
            ],
            boardId: 42
        )
        let futureEmpty = BacklogSection(
            kind: .sprint(Sprint(id: 3, name: "Future Empty", state: .future)),
            tickets: [],
            boardId: 42
        )
        let backlog = BacklogSection(
            kind: .backlog,
            tickets: [
                Ticket(id: "2", key: "DEMO-2", summary: "B", issueTypeName: "Story", status: TicketStatus(name: "Backlog", category: .todo))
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
            status: TicketStatus(name: "Code Review", category: .inProgress),
            storyPoints: 5,
            assignee: Assignee(displayName: "Bob Chen")
        )

        #expect(BacklogViewModel.ticketMatches(ticket, query: "10567"))
        #expect(BacklogViewModel.ticketMatches(ticket, query: "localized"))
        #expect(BacklogViewModel.ticketMatches(ticket, query: "code review"))
        #expect(BacklogViewModel.ticketMatches(ticket, query: "bob"))
        #expect(!BacklogViewModel.ticketMatches(ticket, query: "unassigned"))
    }

    @Test("First click highlights ticket; second click on text opens it; clicking another ticket moves highlight")
    @MainActor
    func ticketSelectionAndSecondClickOpen() {
        let vm = BacklogViewModel(persistenceStore: .disabled)

        // First click on ticket A text highlights A without opening
        #expect(vm.handleTicketTextClick("101") == false)
        #expect(vm.selectedTicketID == "101")

        // Second click on ticket A text opens A
        #expect(vm.handleTicketTextClick("101") == true)

        // Clicking ticket B highlights B without opening
        #expect(vm.handleTicketTextClick("202") == false)
        #expect(vm.selectedTicketID == "202")

        // Clicking ticket B row keeps it selected; next click on B text opens it
        vm.selectTicket("202")
        #expect(vm.handleTicketTextClick("202") == true)
    }

    @Test("Filters across all sections by one or multiple selected assignees and unassigned")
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
                    kind: .sprint(sprint1),
                    tickets: [
                        Ticket(id: "1", key: "DEMO-1", summary: "Alice task", issueTypeName: "Story", status: TicketStatus(name: "In Progress", category: .inProgress), assignee: alice),
                        Ticket(id: "2", key: "DEMO-2", summary: "Bob task", issueTypeName: "Story", status: TicketStatus(name: "Done", category: .done), assignee: bob)
                    ],
                    boardId: 42
                ),
                BacklogSection(
                    kind: .sprint(sprint2),
                    tickets: [
                        Ticket(id: "3", key: "DEMO-3", summary: "Second Bob task", issueTypeName: "Bug", status: TicketStatus(name: "To Do", category: .todo), assignee: bob)
                    ],
                    boardId: 42
                ),
                BacklogSection(
                    kind: .backlog,
                    tickets: [
                        Ticket(id: "4", key: "DEMO-4", summary: "Unassigned idea", issueTypeName: "Story", status: TicketStatus(name: "Backlog", category: .todo), assignee: nil)
                    ],
                    boardId: 42
                )
            ]
        )

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let persistence = PersistenceStore(baseDirectoryURL: tempDir)
        persistence.saveBoardSnapshot(snapshot)

        let vm = BacklogViewModel(persistenceStore: persistence)

        // Unique sorted assignees + unassigned count
        #expect(vm.availableAssignees.map(\.assignee.displayName) == ["Alice Rivera", "Bob Chen"])
        #expect(vm.availableAssignees.map(\.issueCount) == [1, 2])
        #expect(vm.unassignedTicketCount == 1)

        // Single assignee filter
        vm.toggleAssigneeFilter("u-bob")
        #expect(vm.isFilteringByAssignee)
        #expect(vm.filteredSections.count == 2) // Sprint 1 and Sprint 2; Backlog hidden
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-2", "DEMO-3"])

        // Multi-select: add Eva -> union of Bob + Eva
        vm.toggleAssigneeFilter("u-alice")
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1", "DEMO-2", "DEMO-3"])

        // Combine with search query
        vm.searchText = "Second"
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-3"])
        vm.searchText = ""

        // Filter unassigned only
        vm.clearAssigneeFilter()
        vm.toggleAssigneeFilter(BacklogViewModel.unassignedFilterID)
        #expect(vm.filteredSections.count == 1)
        #expect(vm.filteredSections[0].isBacklog)
        #expect(vm.filteredSections[0].tickets.map(\.key) == ["DEMO-4"])

        // Clear restores all sections
        vm.clearAssigneeFilter()
        #expect(!vm.isFilteringByAssignee)
        #expect(vm.filteredSections.count == 3)
    }
}
