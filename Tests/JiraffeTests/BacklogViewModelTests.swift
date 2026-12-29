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

    @Test("Rejects non-HTTPS Jira base URLs and unsafe external URL schemes")
    func enforcesSecureURLs() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dotEnv = tmpDir.appendingPathComponent(".env")
        try "ATTLASIAN_API_KEY=from-dotenv\nJIRA_BASE_URL=http://insecure.example.com\n".write(
            to: dotEnv,
            atomically: true,
            encoding: .utf8
        )

        let provider = CredentialProvider(
            defaultDotEnvURL: dotEnv,
            keychain: InMemoryKeychainStore(token: nil),
            defaultsSuiteName: "jiraffe.https.test.\(UUID().uuidString)"
        )
        #expect(throws: JiraClientError.self) {
            _ = try provider.resolve(environment: [:])
        }
        #expect(throws: JiraClientError.self) {
            _ = try provider.resolve(environment: [
                "JIRA_BASE_URL": "http://insecure.example.com",
                "ATTLASIAN_API_KEY": "tok"
            ])
        }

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

    @Test("Selecting a ticket updates selectedTicketID cleanly")
    @MainActor
    func ticketRowSelection() {
        let vm = BacklogViewModel(persistenceStore: .disabled)

        #expect(vm.selectedTicketID == nil)
        vm.selectTicket("101")
        #expect(vm.isTicketSelected("101"))
        #expect(!vm.isTicketSelected("202"))

        vm.selectTicket("202")
        #expect(!vm.isTicketSelected("101"))
        #expect(vm.isTicketSelected("202"))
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

        // Status options sorted in workflow order (Backlog, To Do -> In Progress -> Done)
        #expect(vm.availableStatuses.map(\.status.name) == ["Backlog", "To Do", "In Progress", "Done"])

        // Filter by single status
        vm.toggleStatusFilter("In Progress")
        #expect(vm.isFilteringByStatus)
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1"])

        // Multi-select statuses + combine with assignee filter
        vm.toggleStatusFilter("Done")
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1", "DEMO-2"])

        vm.toggleAssigneeFilter("u-bob")
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-2"])

        // Clear all filters
        vm.clearAllFilters()
        #expect(!vm.isFiltering)
        #expect(vm.filteredSections.count == 3)

        // Option-click / exclude filters out Done without force-expanding collapsed Backlog
        let backlogSection = vm.filteredSections.first(where: { $0.isBacklog })!
        #expect(!vm.isSectionExpanded(backlogSection))
        vm.toggleExcludeStatusFilter("Done")
        #expect(vm.isStatusExcluded("Done"))
        #expect(vm.filteredSections.flatMap(\.tickets).map(\.key) == ["DEMO-1", "DEMO-3", "DEMO-4"])
        #expect(!vm.isSectionExpanded(backlogSection))

        // Plain-clicking an excluded status clears the exclusion
        vm.toggleStatusFilter("Done")
        #expect(!vm.isStatusExcluded("Done"))
        #expect(vm.filteredSections.flatMap(\.tickets).count == 4)
    }

    @Test("Optimistically updates status, priority, points, and assignee, and rolls back on failure")
    @MainActor
    func optimisticUpdatesAndRollback() async {
        final class SwitchableTransport: HTTPTransport, @unchecked Sendable {
            var shouldFail = false
            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let status = shouldFail ? 400 : 204
                let data = shouldFail ? Data("{\"errorMessages\":[\"Transition blocked\"]}".utf8) : Data()
                let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (data, resp)
            }
        }

        let transport = SwitchableTransport()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let persistence = PersistenceStore(baseDirectoryURL: tempDir)

        let sprint = Sprint(id: 1, name: "Sprint 1", state: .active, originBoardId: 42)
        let ticket = Ticket(
            id: "1",
            key: "DEMO-1",
            summary: "Editable task",
            issueTypeName: "Story",
            status: TicketStatus(name: "To Do", category: .todo),
            priorityName: "Medium",
            storyPoints: 2,
            assignee: nil
        )
        persistence.saveBoardSnapshot(
            BoardSnapshot(
                board: BoardSummary(id: 42, name: "Scrum Board", projectKey: "DEMO"),
                estimationFieldId: "customfield_10033",
                sections: [BacklogSection(kind: .sprint(sprint), tickets: [ticket], boardId: 42)]
            )
        )

        let dotEnv = tempDir.appendingPathComponent(".env")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try? "ATTLASIAN_API_KEY=test-key\n".write(to: dotEnv, atomically: true, encoding: .utf8)
        let provider = CredentialProvider(
            defaultDotEnvURL: dotEnv,
            keychain: InMemoryKeychainStore(token: nil),
            defaultsSuiteName: "jiraffe.edit.test.\(UUID().uuidString)"
        )

        let vm = BacklogViewModel(
            credentialProvider: provider,
            persistenceStore: persistence,
            clientFactory: { JiraClient(config: $0, transport: transport) }
        )

        // 1. Update summary, status, priority, points, assignee successfully
        let okSummary = await vm.updateSummary(ticketKey: "DEMO-1", summary: "  Renamed task  ")
        let doneTransition = JiraTransition(
            id: "441",
            name: "Done",
            toStatus: TicketStatus(name: "Done", category: .done)
        )
        let okStatus = await vm.updateStatus(ticketKey: "DEMO-1", transition: doneTransition)
        let okPrio = await vm.updatePriority(ticketKey: "DEMO-1", priority: JiraPriorityOption(id: "2", name: "Critical"))
        let okPts = await vm.updateStoryPoints(ticketKey: "DEMO-1", points: 5)
        let alice = Assignee(accountId: "acc-alice", displayName: "Alice Rivera")
        let okAssignee = await vm.updateAssignee(ticketKey: "DEMO-1", assignee: alice)

        #expect(okSummary && okStatus && okPrio && okPts && okAssignee)
        let updated = vm.snapshot?.sections[0].tickets[0]
        #expect(updated?.summary == "Renamed task")
        #expect(updated?.status.name == "Done")
        #expect(updated?.priorityName == "Critical")
        #expect(updated?.storyPoints == 5)
        #expect(updated?.assignee?.displayName == "Alice Rivera")
        #expect(vm.snapshot?.sections[0].pointsSummary.done == 5)

        // 2. Failure rolls back cleanly and sets errorMessage
        transport.shouldFail = true
        let failed = await vm.updateStoryPoints(ticketKey: "DEMO-1", points: 13)
        #expect(!failed)
        #expect(vm.snapshot?.sections[0].tickets[0].storyPoints == 5)
        #expect(vm.errorMessage?.contains("Transition blocked") == true)
    }

    @Test("Moves tickets optimistically between sprints and backlog, updating points, and rolls back on failure")
    @MainActor
    func movesTicketsBetweenSprintsWithRollback() async {
        final class SwitchableTransport: HTTPTransport, @unchecked Sendable {
            var shouldFail = false
            var paths: [String] = []
            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
                let status = shouldFail ? 500 : 204
                let data = shouldFail ? Data("{\"errorMessages\":[\"Sprint locked\"]}".utf8) : Data()
                let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (data, resp)
            }
        }

        let transport = SwitchableTransport()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let persistence = PersistenceStore(baseDirectoryURL: tempDir)

        let sprint1 = Sprint(id: 101, name: "Sprint 1", state: .active, originBoardId: 42)
        let sprint2 = Sprint(id: 102, name: "Sprint 2", state: .future, originBoardId: 42)
        let t1 = Ticket(id: "1", key: "DEMO-1", summary: "First", issueTypeName: "Story", status: TicketStatus(name: "In Progress", category: .inProgress), storyPoints: 5)
        let t2 = Ticket(id: "2", key: "DEMO-2", summary: "Second", issueTypeName: "Bug", status: TicketStatus(name: "To Do", category: .todo), storyPoints: 3)
        let t3 = Ticket(id: "3", key: "DEMO-3", summary: "Third", issueTypeName: "Task", status: TicketStatus(name: "To Do", category: .todo), storyPoints: 2)

        persistence.saveBoardSnapshot(
            BoardSnapshot(
                board: BoardSummary(id: 42, name: "Scrum Board", projectKey: "DEMO"),
                estimationFieldId: "customfield_10033",
                sections: [
                    BacklogSection(kind: .sprint(sprint1), tickets: [t1], boardId: 42),
                    BacklogSection(kind: .sprint(sprint2), tickets: [t2], boardId: 42),
                    BacklogSection(kind: .backlog, tickets: [t3], boardId: 42)
                ]
            )
        )

        let dotEnv = tempDir.appendingPathComponent(".env")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try? "ATTLASIAN_API_KEY=test-key\n".write(to: dotEnv, atomically: true, encoding: .utf8)
        let provider = CredentialProvider(
            defaultDotEnvURL: dotEnv,
            keychain: InMemoryKeychainStore(token: nil),
            defaultsSuiteName: "jiraffe.move.test.\(UUID().uuidString)"
        )

        let vm = BacklogViewModel(
            credentialProvider: provider,
            persistenceStore: persistence,
            clientFactory: { JiraClient(config: $0, transport: transport) }
        )

        // 1. Dropping onto the same sprint is a no-op (no reordering / no API call)
        let sameSprintNoOp = await vm.moveTicket(key: "DEMO-1", toSectionID: "sprint-101")
        #expect(!sameSprintNoOp)
        #expect(transport.paths.isEmpty)

        // 2. Move DEMO-1 from Sprint 1 to Sprint 2
        let movedToSprint2 = await vm.moveTicket(key: "DEMO-1", toSectionID: "sprint-102")
        #expect(movedToSprint2)
        #expect(vm.snapshot?.sections[0].tickets.isEmpty == true)
        #expect(vm.snapshot?.sections[1].tickets.map(\.key) == ["DEMO-2", "DEMO-1"])
        #expect(vm.snapshot?.sections[1].pointsSummary.inProgress == 5)
        #expect(vm.snapshot?.sections[1].pointsSummary.todo == 3)
        #expect(transport.paths.last == "POST /rest/agile/1.0/sprint/102/issue")

        // 3. Move DEMO-2 from Sprint 2 to Backlog
        let movedToBacklog = await vm.moveTicket(key: "DEMO-2", toSectionID: "backlog")
        #expect(movedToBacklog)
        #expect(vm.snapshot?.sections[1].tickets.map(\.key) == ["DEMO-1"])
        #expect(vm.snapshot?.sections[2].tickets.map(\.key) == ["DEMO-3", "DEMO-2"])
        #expect(transport.paths.last == "POST /rest/agile/1.0/backlog/issue")

        // 4. Failure rolls back cleanly
        transport.shouldFail = true
        let failedMove = await vm.moveTicket(key: "DEMO-3", toSectionID: "sprint-101")
        #expect(!failedMove)
        #expect(vm.snapshot?.sections[0].tickets.isEmpty == true)
        #expect(vm.snapshot?.sections[2].tickets.map(\.key) == ["DEMO-3", "DEMO-2"])
        #expect(vm.errorMessage?.contains("Sprint locked") == true)
    }

    @Test("ensureConfigLoaded hydrates activeConfig baseURL from .env without loading the board")
    @MainActor
    func ensuresActiveConfigHydratesWithoutBoardRefresh() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dotEnv = tempDir.appendingPathComponent(".env")
        try "ATTLASIAN_API_KEY=tok\nJIRA_BASE_URL=https://acme.atlassian.net\n".write(
            to: dotEnv,
            atomically: true,
            encoding: .utf8
        )

        let provider = CredentialProvider(
            defaultDotEnvURL: dotEnv,
            keychain: InMemoryKeychainStore(token: nil),
            defaultsSuiteName: "jiraffe.config.test.\(UUID().uuidString)"
        )
        let vm = BacklogViewModel(credentialProvider: provider, persistenceStore: .disabled)
        #expect(vm.activeConfig == nil)

        await vm.ensureConfigLoaded()
        #expect(vm.activeConfig?.baseURL.absoluteString == "https://acme.atlassian.net")
    }
}
