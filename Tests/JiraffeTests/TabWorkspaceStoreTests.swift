@testable import JiraffeCore
import Testing

@Suite("TabWorkspaceStore")
struct TabWorkspaceStoreTests {
    @Test("Starts with the pinned Platform Core board tab selected")
    @MainActor
    func initializesWithPinnedBoardTab() {
        let store = TabWorkspaceStore()
        #expect(store.tabs.count == 1)
        #expect(store.selectedTab?.title == "Scrum Board")
        #expect(store.selectedTab?.isPinned == true)
    }

    @Test("Updates the board tab metadata when a snapshot loads")
    @MainActor
    func syncsBoardTabMetadata() {
        let store = TabWorkspaceStore()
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
        let store = TabWorkspaceStore()
        let boardID = store.tabs[0].id

        // Pinned tab cannot be closed
        store.closeTab(boardID)
        #expect(store.tabs.count == 1)

        // Opening a non-pinned tab selects it
        let extraTab = SidebarTab(
            id: "extra-1",
            kind: .board(boardId: 9999),
            title: "DEMO-6842",
            subtitle: "Story",
            systemImage: "doc.text",
            isPinned: false
        )
        store.openOrSelect(extraTab)
        #expect(store.tabs.count == 2)
        #expect(store.selectedTabID == "extra-1")

        // Closing it falls back to the board tab
        store.closeTab("extra-1")
        #expect(store.tabs.count == 1)
        #expect(store.selectedTabID == boardID)
    }
}
