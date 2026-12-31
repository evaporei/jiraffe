import Foundation
@testable import JiraffeCore
import Testing

@Suite("TabWorkspaceStore")
struct TabWorkspaceStoreTests {
    @Test("Starts with pinned Tempo and board tabs with board tab selected")
    @MainActor
    func initializesWithPinnedBoardTab() {
        let store = TabWorkspaceStore(engine: JiraffeEngineProvider.disabled())
        #expect(store.tabs.count == 2)
        #expect(store.tempoTabs.count == 1)
        #expect(store.tempoTabs.first?.title == "My Work")
        #expect(store.tempoTabs.first?.isPinned == true)
        #expect(store.boardTabs.count == 1)
        #expect(store.selectedTab?.title == "Scrum Board")
        #expect(store.selectedTab?.isPinned == true)
    }

    @Test("Updates the board tab metadata when a snapshot loads")
    @MainActor
    func syncsBoardTabMetadata() {
        let store = TabWorkspaceStore(engine: JiraffeEngineProvider.disabled())
        let board = BoardSummary(id: 2042, name: "Platform Team", projectKey: "PLAT")

        store.syncPrimaryBoardTab(board: board)

        #expect(store.tabs.count == 2)
        #expect(store.tempoTabs.count == 1)
        #expect(store.boardTabs.count == 1)
        #expect(store.selectedTab?.id == "board-2042")
        #expect(store.selectedTab?.title == "Platform Team")
        #expect(store.selectedTab?.subtitle == "PLAT")
    }

    @Test("Opens, switches, and closes non-pinned tabs while preserving pinned Tempo and board tabs")
    @MainActor
    func managesDynamicTabs() {
        let store = TabWorkspaceStore(engine: JiraffeEngineProvider.disabled())
        let tempoID = store.tempoTabs[0].id
        let boardID = store.boardTabs[0].id

        store.closeTab(tempoID)
        store.closeTab(boardID)
        #expect(store.tabs.count == 2)

        let ticket = Ticket(
            id: "1",
            key: "DEMO-6842",
            summary: "Checkout | Localization | Currency",
            issueTypeName: "Story",
            isSubtask: false,
            status: TicketStatus(name: "Done", category: .done),
            priorityName: nil,
            storyPoints: nil,
            assignee: nil,
            parentKey: nil
        )
        store.openTicket(ticket)
        #expect(store.tabs.count == 3)
        #expect(store.ticketTabs.count == 1)
        #expect(store.selectedTabID == "ticket-DEMO-6842")
        #expect(store.canCloseSelectedTab)

        store.openTicket(ticket)
        #expect(store.tabs.count == 3)

        store.closeTab("ticket-DEMO-6842")
        #expect(store.tabs.count == 2)
        #expect(store.ticketTabs.isEmpty)
        #expect(store.selectedTabID == boardID)
        #expect(!store.canCloseSelectedTab)
    }

    @Test("Reorders ticket tabs via drag offsets and up/down helpers while persisting order")
    @MainActor
    func reordersAndPersistsTicketTabs() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jiraffe-tab-reorder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = JiraffeEngineProvider.atDirectory(tempDir)
        let store = TabWorkspaceStore(engine: engine)

        store.openTicket(key: "DEMO-1", summary: "First")
        store.openTicket(key: "DEMO-2", summary: "Second")
        store.openTicket(key: "DEMO-3", summary: "Third")
        store.openTicket(key: "DEMO-4", summary: "Fourth")

        store.moveTicketTabs(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-3", "DEMO-1", "DEMO-4"])
        #expect(store.boardTabs.count == 1)
        #expect(store.selectedTabID == "ticket-DEMO-4")

        store.moveTicketTabs(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-4", "DEMO-2", "DEMO-3", "DEMO-1"])

        #expect(!store.canMoveTicketTabUp("ticket-DEMO-4"))
        #expect(store.canMoveTicketTabDown("ticket-DEMO-4"))
        #expect(store.canMoveTicketTabUp("ticket-DEMO-1"))
        #expect(!store.canMoveTicketTabDown("ticket-DEMO-1"))

        store.moveTicketTabDown("ticket-DEMO-4")
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-4", "DEMO-3", "DEMO-1"])

        store.moveTicketTabUp("ticket-DEMO-1")
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-4", "DEMO-1", "DEMO-3"])
        engine.flushPersistenceSync()

        let reloaded = TabWorkspaceStore(engine: JiraffeEngineProvider.atDirectory(tempDir))
        #expect(reloaded.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-4", "DEMO-1", "DEMO-3"])
        #expect(reloaded.selectedTabID == "ticket-DEMO-4")
    }

    @Test("Tracks back/forward page navigation history across Tempo, board, and ticket tabs")
    @MainActor
    func tracksBackAndForwardNavigationHistory() {
        let store = TabWorkspaceStore(engine: JiraffeEngineProvider.disabled())
        let tempoID = store.tempoTabs[0].id
        let boardID = store.boardTabs[0].id

        #expect(!store.canGoBack)
        #expect(!store.canGoForward)

        store.syncPrimaryBoardTab(board: BoardSummary(id: 99, name: "Core Board", projectKey: "CORE"))
        let syncedBoardID = "board-99"
        #expect(store.selectedTabID == syncedBoardID)
        #expect(!store.canGoBack)
        #expect(syncedBoardID != boardID)

        store.select(tempoID)
        store.openTicket(key: "CORE-1", summary: "First ticket")
        store.openTicket(key: "CORE-2", summary: "Second ticket")

        #expect(store.canGoBack)
        #expect(!store.canGoForward)
        #expect(store.backTab?.id == "ticket-CORE-1")

        store.goBack()
        #expect(store.selectedTabID == "ticket-CORE-1")
        #expect(store.canGoBack)
        #expect(store.canGoForward)
        #expect(store.backTab?.id == tempoID)
        #expect(store.forwardTab?.id == "ticket-CORE-2")

        store.goBack()
        #expect(store.selectedTabID == tempoID)
        #expect(store.backTab?.id == syncedBoardID)
        #expect(store.forwardTab?.id == "ticket-CORE-1")

        store.goBack()
        #expect(store.selectedTabID == syncedBoardID)
        #expect(!store.canGoBack)
        #expect(store.canGoForward)
        #expect(store.forwardTab?.id == tempoID)

        store.goForward()
        #expect(store.selectedTabID == tempoID)
        store.goForward()
        #expect(store.selectedTabID == "ticket-CORE-1")

        store.openTicket(key: "CORE-3", summary: "Third ticket")
        #expect(!store.canGoForward)
        #expect(store.backTab?.id == "ticket-CORE-1")

        store.closeTab("ticket-CORE-1")
        #expect(store.selectedTabID == "ticket-CORE-3")
        #expect(store.backTab?.id == tempoID)

        store.closeTab("ticket-CORE-3")
        #expect(store.selectedTabID == "ticket-CORE-2")
        #expect(store.backTab?.id == tempoID)
    }
}
