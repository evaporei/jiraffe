@testable import JiraffeCore
import Testing

@Suite("TabWorkspaceStore")
struct TabWorkspaceStoreTests {
    @Test("Starts with the pinned Platform Core board tab selected")
    @MainActor
    func initializesWithPinnedBoardTab() {
        let store = TabWorkspaceStore(persistenceStore: .disabled)
        #expect(store.tabs.count == 1)
        #expect(store.selectedTab?.title == "Scrum Board")
        #expect(store.selectedTab?.isPinned == true)
    }

    @Test("Updates the board tab metadata when a snapshot loads")
    @MainActor
    func syncsBoardTabMetadata() {
        let store = TabWorkspaceStore(persistenceStore: .disabled)
        let board = BoardSummary(id: 2042, name: "Platform Team", projectKey: "PLAT")

        store.syncPrimaryBoardTab(board: board)

        #expect(store.tabs.count == 1)
        #expect(store.selectedTab?.id == "board-2042")
        #expect(store.selectedTab?.title == "Platform Team")
        #expect(store.selectedTab?.subtitle == "PLAT")
    }

    @Test("Opens, switches, and closes non-pinned tabs while preserving pinned board tab")
    @MainActor
    func managesDynamicTabs() {
        let store = TabWorkspaceStore(persistenceStore: .disabled)
        let boardID = store.tabs[0].id

        // Pinned tab cannot be closed
        store.closeTab(boardID)
        #expect(store.tabs.count == 1)

        // Opening a ticket tab selects it and deduplicates repeat opens
        let ticket = Ticket(
            id: "1",
            key: "DEMO-6842",
            summary: "Checkout | Localization | Currency",
            issueTypeName: "Story",
            status: TicketStatus(name: "Done", category: .done)
        )
        store.openTicket(ticket)
        #expect(store.tabs.count == 2)
        #expect(store.ticketTabs.count == 1)
        #expect(store.selectedTabID == "ticket-DEMO-6842")
        #expect(store.canCloseSelectedTab)

        // Opening the same ticket again focuses existing tab without duplicating
        store.openTicket(ticket)
        #expect(store.tabs.count == 2)

        // Closing it falls back to the board tab
        store.closeTab("ticket-DEMO-6842")
        #expect(store.tabs.count == 1)
        #expect(store.ticketTabs.isEmpty)
        #expect(store.selectedTabID == boardID)
        #expect(!store.canCloseSelectedTab)
    }
}
