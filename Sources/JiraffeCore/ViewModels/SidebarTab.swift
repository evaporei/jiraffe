import Foundation
import Observation

public enum SidebarTabKind: Sendable, Hashable {
    case board(boardId: Int)
}

public struct SidebarTab: Sendable, Identifiable, Hashable {
    public let id: String
    public let kind: SidebarTabKind
    public var title: String
    public var subtitle: String?
    public var systemImage: String
    public var isPinned: Bool

    public init(
        id: String,
        kind: SidebarTabKind,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.isPinned = isPinned
    }

    public static func boardTab(
        boardId: Int = JiraConfig.defaultBoardId,
        title: String = "Scrum Board",
        subtitle: String? = "DEMO"
    ) -> SidebarTab {
        SidebarTab(
            id: "board-\(boardId)",
            kind: .board(boardId: boardId),
            title: title,
            subtitle: subtitle,
            systemImage: "rectangle.3.group",
            isPinned: true
        )
    }
}

@MainActor
@Observable
public final class TabWorkspaceStore {
    public private(set) var tabs: [SidebarTab]
    public var selectedTabID: SidebarTab.ID?

    public init(initialTabs: [SidebarTab]? = nil) {
        let resolvedTabs = initialTabs ?? [SidebarTab.boardTab()]
        self.tabs = resolvedTabs
        self.selectedTabID = resolvedTabs.first?.id
    }

    public var selectedTab: SidebarTab? {
        if let selectedTabID, let match = tabs.first(where: { $0.id == selectedTabID }) {
            return match
        }
        return tabs.first
    }

    public func select(_ tabID: SidebarTab.ID) {
        guard tabs.contains(where: { $0.id == tabID }) else { return }
        selectedTabID = tabID
    }

    public func openOrSelect(_ tab: SidebarTab) {
        if let existing = tabs.first(where: { $0.id == tab.id }) {
            selectedTabID = existing.id
            return
        }
        tabs.append(tab)
        selectedTabID = tab.id
    }

    public func closeTab(_ tabID: SidebarTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[index].isPinned
        else {
            return
        }
        tabs.remove(at: index)
        if selectedTabID == tabID {
            let fallbackIndex = max(0, min(index - 1, tabs.count - 1))
            selectedTabID = tabs.indices.contains(fallbackIndex) ? tabs[fallbackIndex].id : nil
        }
    }

    public func syncPrimaryBoardTab(board: BoardSummary) {
        let updated = SidebarTab.boardTab(
            boardId: board.id,
            title: board.name,
            subtitle: board.projectKey
        )
        if let index = tabs.firstIndex(where: {
            if case .board = $0.kind { return true }
            return false
        }) {
            let wasSelected = selectedTabID == tabs[index].id
            tabs[index] = updated
            if wasSelected {
                selectedTabID = updated.id
            }
        } else {
            tabs.insert(updated, at: 0)
            if selectedTabID == nil {
                selectedTabID = updated.id
            }
        }
    }
}
