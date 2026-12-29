import Foundation
@testable import JiraffeCore
import Testing

@Suite("TabWorkspaceStore")
struct TabWorkspaceStoreTests {
    @Test("Starts with pinned Tempo and board tabs with board tab selected")
    @MainActor
    func initializesWithPinnedBoardTab() {
        let store = TabWorkspaceStore(persistenceStore: .disabled)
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
        let store = TabWorkspaceStore(persistenceStore: .disabled)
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
        let store = TabWorkspaceStore(persistenceStore: .disabled)
        let tempoID = store.tempoTabs[0].id
        let boardID = store.boardTabs[0].id

        // Pinned tabs cannot be closed
        store.closeTab(tempoID)
        store.closeTab(boardID)
        #expect(store.tabs.count == 2)

        // Opening a ticket tab selects it and deduplicates repeat opens
        let ticket = Ticket(
            id: "1",
            key: "DEMO-6842",
            summary: "Checkout | Localization | Currency",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done)
        )
        store.openTicket(ticket)
        #expect(store.tabs.count == 3)
        #expect(store.ticketTabs.count == 1)
        #expect(store.selectedTabID == "ticket-DEMO-6842")
        #expect(store.canCloseSelectedTab)

        // Opening the same ticket again focuses existing tab without duplicating
        store.openTicket(ticket)
        #expect(store.tabs.count == 3)

        // Closing it falls back to the board tab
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

        let persistence = PersistenceStore(baseDirectoryURL: tempDir)
        let store = TabWorkspaceStore(persistenceStore: persistence)

        store.openTicket(key: "DEMO-1", summary: "First")
        store.openTicket(key: "DEMO-2", summary: "Second")
        store.openTicket(key: "DEMO-3", summary: "Third")
        store.openTicket(key: "DEMO-4", summary: "Fourth")

        // Drag first ticket (index 0) after third ticket (toOffset: 3)
        store.moveTicketTabs(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-3", "DEMO-1", "DEMO-4"])
        #expect(store.boardTabs.count == 1)
        #expect(store.selectedTabID == "ticket-DEMO-4")

        // Drag last ticket (index 3) to top (toOffset: 0)
        store.moveTicketTabs(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-4", "DEMO-2", "DEMO-3", "DEMO-1"])

        // Up/down helpers & bounds checks
        #expect(!store.canMoveTicketTabUp("ticket-DEMO-4"))
        #expect(store.canMoveTicketTabDown("ticket-DEMO-4"))
        #expect(store.canMoveTicketTabUp("ticket-DEMO-1"))
        #expect(!store.canMoveTicketTabDown("ticket-DEMO-1"))

        store.moveTicketTabDown("ticket-DEMO-4")
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-4", "DEMO-3", "DEMO-1"])

        store.moveTicketTabUp("ticket-DEMO-1")
        #expect(store.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-4", "DEMO-1", "DEMO-3"])

        // Reloading from persistence restores the reordered ticket tabs
        let reloaded = TabWorkspaceStore(persistenceStore: persistence)
        #expect(reloaded.ticketTabs.map { $0.title } == ["DEMO-2", "DEMO-4", "DEMO-1", "DEMO-3"])
        #expect(reloaded.selectedTabID == "ticket-DEMO-4")
    }

    @Test("Tracks back/forward page navigation history across Tempo, board, and ticket tabs")
    @MainActor
    func tracksBackAndForwardNavigationHistory() {
        let store = TabWorkspaceStore(persistenceStore: .disabled)
        let tempoID = store.tempoTabs[0].id
        let boardID = store.boardTabs[0].id

        #expect(!store.canGoBack)
        #expect(!store.canGoForward)

        // Syncing board metadata migrates board ID without polluting back history
        store.syncPrimaryBoardTab(board: BoardSummary(id: 99, name: "Core Board", projectKey: "CORE"))
        let syncedBoardID = "board-99"
        #expect(store.selectedTabID == syncedBoardID)
        #expect(!store.canGoBack)
        #expect(syncedBoardID != boardID)

        // Navigate: Board -> Tempo -> CORE-1 -> CORE-2
        store.select(tempoID)
        store.openTicket(key: "CORE-1", summary: "First ticket")
        store.openTicket(key: "CORE-2", summary: "Second ticket")

        #expect(store.canGoBack)
        #expect(!store.canGoForward)
        #expect(store.backTab?.id == "ticket-CORE-1")

        // Back -> CORE-1 -> Tempo -> Board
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

        // Forward -> Tempo -> CORE-1
        store.goForward()
        #expect(store.selectedTabID == tempoID)
        store.goForward()
        #expect(store.selectedTabID == "ticket-CORE-1")

        // Branching with a new navigation clears forward history
        store.openTicket(key: "CORE-3", summary: "Third ticket")
        #expect(!store.canGoForward)
        #expect(store.backTab?.id == "ticket-CORE-1")

        // Closing a visited ticket removes it from history without leaving broken entries
        store.closeTab("ticket-CORE-1")
        #expect(store.selectedTabID == "ticket-CORE-3")
        #expect(store.backTab?.id == tempoID)

        // Closing the active ticket does not push the closed ticket onto backStack
        store.closeTab("ticket-CORE-3")
        #expect(store.selectedTabID == "ticket-CORE-2")
        #expect(store.backTab?.id == tempoID)
    }
}
