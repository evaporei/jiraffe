import Foundation
import Observation

public enum SidebarTabKind: Sendable, Hashable, Codable {
    case tempo
    case board(boardId: Int)
    case ticket(key: String)
}

public struct SidebarTab: Sendable, Identifiable, Hashable, Codable {
    public let id: String
    public let kind: SidebarTabKind
    public var title: String
    public var subtitle: String?
    public var systemImage: String
    public var issueTypeName: String?
    public var isPinned: Bool

    public init(
        id: String,
        kind: SidebarTabKind,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        issueTypeName: String? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.issueTypeName = issueTypeName
        self.isPinned = isPinned
    }

    public static func tempoTab(
        title: String = "My Work",
        subtitle: String? = "Week View"
    ) -> SidebarTab {
        SidebarTab(
            id: "tempo-my-work",
            kind: .tempo,
            title: title,
            subtitle: subtitle,
            systemImage: "calendar.badge.clock",
            isPinned: true
        )
    }

    public static func boardTab(
        boardId: Int = JiraConfig.defaultBoardId,
        title: String = "Scrum Board",
        subtitle: String? = "DEMO"
    ) -> SidebarTab {
        return SidebarTab(
            id: "board-\(boardId)",
            kind: .board(boardId: boardId),
            title: title,
            subtitle: subtitle,
            systemImage: "rectangle.3.group",
            isPinned: true
        )
    }

    public static func ticketTab(
        key: String,
        summary: String? = nil,
        issueTypeName: String = "Task"
    ) -> SidebarTab {
        SidebarTab(
            id: "ticket-\(key)",
            kind: .ticket(key: key),
            title: key,
            subtitle: summary,
            systemImage: Self.symbolName(forIssueType: issueTypeName),
            issueTypeName: issueTypeName,
            isPinned: false
        )
    }

    public static func ticketTab(from ticket: Ticket) -> SidebarTab {
        ticketTab(key: ticket.key, summary: ticket.summary, issueTypeName: ticket.issueTypeName)
    }

    public static func symbolName(forIssueType issueTypeName: String) -> String {
        let lower = issueTypeName.lowercased()
        if lower.contains("bug") || lower.contains("defect") {
            return "ladybug.fill"
        } else if lower.contains("story") {
            return "bookmark.fill"
        } else if lower.contains("spike") || lower.contains("research") {
            return "bolt.fill"
        } else if lower.contains("epic") {
            return "sparkles"
        } else if lower.contains("task") {
            return "checkmark.square.fill"
        }
        return "doc.text.fill"
    }
}

public struct CommentFocusRequest: Sendable, Equatable {
    public let ticketKey: String
    public let commentID: String
    public let nonce: UUID

    public init(ticketKey: String, commentID: String, nonce: UUID = UUID()) {
        self.ticketKey = ticketKey
        self.commentID = commentID
        self.nonce = nonce
    }
}

@MainActor
@Observable
public final class TabWorkspaceStore {
    public static let maxRecentTickets = 15
    public static let maxNavigationHistory = 50

    public private(set) var tabs: [SidebarTab]
    public private(set) var recentTickets: [RecentTicket]
    public private(set) var pendingCommentFocus: CommentFocusRequest?
    public private(set) var backStack: [SidebarTab.ID] = []
    public private(set) var forwardStack: [SidebarTab.ID] = []
    public var selectedTabID: SidebarTab.ID? {
        didSet {
            guard !isHydrating, selectedTabID != oldValue else { return }
            if !isNavigatingHistory, !isSuppressingHistory,
               let oldValue,
               tabs.contains(where: { $0.id == oldValue })
            {
                if backStack.last != oldValue {
                    backStack.append(oldValue)
                    if backStack.count > Self.maxNavigationHistory {
                        backStack.removeFirst(backStack.count - Self.maxNavigationHistory)
                    }
                }
                forwardStack.removeAll()
            }
            persist()
        }
    }

    private let persistenceStore: PersistenceStore
    private var isHydrating = true
    private var isNavigatingHistory = false
    private var isSuppressingHistory = false

    public init(
        initialTabs: [SidebarTab]? = nil,
        persistenceStore: PersistenceStore = PersistenceStore()
    ) {
        self.persistenceStore = persistenceStore
        self.recentTickets = persistenceStore.loadRecentTickets()
        if let initialTabs {
            self.tabs = initialTabs
            self.selectedTabID = initialTabs.first(where: {
                if case .board = $0.kind { return true }
                return false
            })?.id ?? initialTabs.first?.id
        } else if let saved = persistenceStore.loadTabsState(), !saved.tabs.isEmpty {
            var restoredTabs = saved.tabs
            let hasTempoTab = restoredTabs.contains {
                if case .tempo = $0.kind { return true }
                return false
            }
            if !hasTempoTab {
                restoredTabs.insert(SidebarTab.tempoTab(), at: 0)
            }
            let hasBoardTab = restoredTabs.contains {
                if case .board = $0.kind { return true }
                return false
            }
            if !hasBoardTab {
                let insertIdx = restoredTabs.firstIndex(where: {
                    if case .tempo = $0.kind { return false }
                    return true
                }) ?? restoredTabs.count
                restoredTabs.insert(SidebarTab.boardTab(), at: insertIdx)
            }
            self.tabs = restoredTabs
            if let savedSelection = saved.selectedTabID,
               restoredTabs.contains(where: { $0.id == savedSelection })
            {
                self.selectedTabID = savedSelection
            } else {
                self.selectedTabID = restoredTabs.first(where: {
                    if case .board = $0.kind { return true }
                    return false
                })?.id ?? restoredTabs.first?.id
            }
        } else {
            let board = SidebarTab.boardTab()
            let defaultTabs = [SidebarTab.tempoTab(), board]
            self.tabs = defaultTabs
            self.selectedTabID = board.id
        }
        self.isHydrating = false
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

    public var backTab: SidebarTab? {
        for id in backStack.reversed() where id != selectedTabID {
            if let match = tabs.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    public var forwardTab: SidebarTab? {
        for id in forwardStack.reversed() where id != selectedTabID {
            if let match = tabs.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    public var canGoBack: Bool {
        backTab != nil
    }

    public var canGoForward: Bool {
        forwardTab != nil
    }

    public func goBack() {
        let current = selectedTabID
        var targetID: SidebarTab.ID?
        while let candidate = backStack.popLast() {
            if candidate != current, tabs.contains(where: { $0.id == candidate }) {
                targetID = candidate
                break
            }
        }
        guard let targetID else { return }
        if let current, tabs.contains(where: { $0.id == current }), forwardStack.last != current {
            forwardStack.append(current)
            if forwardStack.count > Self.maxNavigationHistory {
                forwardStack.removeFirst(forwardStack.count - Self.maxNavigationHistory)
            }
        }
        isNavigatingHistory = true
        selectedTabID = targetID
        isNavigatingHistory = false
    }

    public func goForward() {
        let current = selectedTabID
        var targetID: SidebarTab.ID?
        while let candidate = forwardStack.popLast() {
            if candidate != current, tabs.contains(where: { $0.id == candidate }) {
                targetID = candidate
                break
            }
        }
        guard let targetID else { return }
        if let current, tabs.contains(where: { $0.id == current }), backStack.last != current {
            backStack.append(current)
            if backStack.count > Self.maxNavigationHistory {
                backStack.removeFirst(backStack.count - Self.maxNavigationHistory)
            }
        }
        isNavigatingHistory = true
        selectedTabID = targetID
        isNavigatingHistory = false
    }

    private func pruneNavigationHistory(removing removedID: SidebarTab.ID) {
        backStack.removeAll { $0 == removedID }
        forwardStack.removeAll { $0 == removedID }
        backStack = collapseAdjacentDuplicates(backStack)
        forwardStack = collapseAdjacentDuplicates(forwardStack)
        while backStack.last == selectedTabID {
            backStack.removeLast()
        }
        while forwardStack.last == selectedTabID {
            forwardStack.removeLast()
        }
    }

    private func collapseAdjacentDuplicates(_ items: [SidebarTab.ID]) -> [SidebarTab.ID] {
        var result: [SidebarTab.ID] = []
        result.reserveCapacity(items.count)
        for item in items where result.last != item {
            result.append(item)
        }
        return result
    }

    public var tempoTabs: [SidebarTab] {
        tabs.filter {
            if case .tempo = $0.kind { return true }
            return false
        }
    }

    public var boardTabs: [SidebarTab] {
        tabs.filter {
            if case .board = $0.kind { return true }
            return false
        }
    }

    public var ticketTabs: [SidebarTab] {
        tabs.filter {
            if case .ticket = $0.kind { return true }
            return false
        }
    }

    public var canCloseSelectedTab: Bool {
        selectedTab?.isPinned == false
    }

    public func openTicket(_ ticket: Ticket) {
        recordRecentTicket(
            key: ticket.key,
            summary: ticket.summary,
            issueTypeName: ticket.issueTypeName
        )
        openOrSelect(SidebarTab.ticketTab(from: ticket))
    }

    public func openTicket(
        key: String,
        summary: String? = nil,
        issueTypeName: String = "Task",
        commentID: String? = nil
    ) {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalizedKey.isEmpty else { return }
        recordRecentTicket(
            key: normalizedKey,
            summary: summary,
            issueTypeName: issueTypeName
        )
        openOrSelect(
            SidebarTab.ticketTab(
                key: normalizedKey,
                summary: summary,
                issueTypeName: issueTypeName
            )
        )
        if let trimmedComment = commentID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedComment.isEmpty
        {
            pendingCommentFocus = CommentFocusRequest(
                ticketKey: normalizedKey,
                commentID: trimmedComment
            )
        }
    }

    public func focusComment(ticketKey: String, commentID: String) {
        let normalizedKey = ticketKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let trimmedComment = commentID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty, !trimmedComment.isEmpty else { return }
        pendingCommentFocus = CommentFocusRequest(
            ticketKey: normalizedKey,
            commentID: trimmedComment
        )
    }

    public func clearPendingCommentFocus(for ticketKey: String) {
        guard let current = pendingCommentFocus,
              current.ticketKey.caseInsensitiveCompare(ticketKey) == .orderedSame
        else {
            return
        }
        pendingCommentFocus = nil
    }

    public func updateTicketTab(from detail: TicketDetail) {
        updateTicketTab(key: detail.key, summary: detail.summary, issueTypeName: detail.issueTypeName)
    }

    public func updateTicketTab(key: String, summary: String, issueTypeName: String? = nil) {
        updateRecentTicketMetadata(key: key, summary: summary, issueTypeName: issueTypeName)

        let tabID = "ticket-\(key)"
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let resolvedIssueType = issueTypeName ?? tabs[index].issueTypeName ?? "Task"
        let updated = SidebarTab.ticketTab(
            key: key,
            summary: summary,
            issueTypeName: resolvedIssueType
        )
        guard tabs[index] != updated else { return }
        tabs[index] = updated
        persist()
    }

    public func clearRecentTickets() {
        recentTickets.removeAll()
        persistenceStore.saveRecentTickets([])
    }

    private func recordRecentTicket(key: String, summary: String?, issueTypeName: String) {
        let existing = recentTickets.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })
        recentTickets.removeAll { $0.key.caseInsensitiveCompare(key) == .orderedSame }

        let resolvedSummary = (summary?.isEmpty == false) ? summary : existing?.summary
        let resolvedType = (issueTypeName == "Task" && existing != nil) ? existing!.issueTypeName : issueTypeName
        let entry = RecentTicket(
            key: key,
            summary: resolvedSummary,
            issueTypeName: resolvedType,
            lastOpenedAt: Date()
        )
        recentTickets.insert(entry, at: 0)
        if recentTickets.count > Self.maxRecentTickets {
            recentTickets = Array(recentTickets.prefix(Self.maxRecentTickets))
        }
        persistenceStore.saveRecentTickets(recentTickets)
    }

    private func updateRecentTicketMetadata(key: String, summary: String, issueTypeName: String?) {
        guard let index = recentTickets.firstIndex(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) else {
            return
        }
        let existing = recentTickets[index]
        let updated = RecentTicket(
            key: existing.key,
            summary: summary,
            issueTypeName: issueTypeName ?? existing.issueTypeName,
            lastOpenedAt: existing.lastOpenedAt
        )
        guard existing != updated else { return }
        recentTickets[index] = updated
        persistenceStore.saveRecentTickets(recentTickets)
    }

    public func closeSelectedTab() {
        guard let selectedTabID else { return }
        closeTab(selectedTabID)
    }

    public func openOrSelect(_ tab: SidebarTab) {
        if let existing = tabs.first(where: { $0.id == tab.id }) {
            selectedTabID = existing.id
            return
        }
        tabs.append(tab)
        selectedTabID = tab.id
        persist()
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
        pruneNavigationHistory(removing: tabID)
        persist()
    }

    public func moveTicketTabs(fromOffsets source: IndexSet, toOffset destination: Int) {
        var reorderedTickets = ticketTabs
        let validOffsets = source.filter { reorderedTickets.indices.contains($0) }.sorted()
        guard !validOffsets.isEmpty else { return }

        let clampedDestination = max(0, min(destination, reorderedTickets.count))
        let moving = validOffsets.map { reorderedTickets[$0] }
        for offset in validOffsets.reversed() {
            reorderedTickets.remove(at: offset)
        }

        let removedBeforeDestination = validOffsets.filter { $0 < clampedDestination }.count
        let insertionIndex = max(0, min(clampedDestination - removedBeforeDestination, reorderedTickets.count))
        reorderedTickets.insert(contentsOf: moving, at: insertionIndex)

        let updatedTabs = tempoTabs + boardTabs + reorderedTickets
        guard updatedTabs != tabs else { return }
        tabs = updatedTabs
        persist()
    }

    public func canMoveTicketTabUp(_ tabID: SidebarTab.ID) -> Bool {
        guard let index = ticketTabs.firstIndex(where: { $0.id == tabID }) else { return false }
        return index > 0
    }

    public func canMoveTicketTabDown(_ tabID: SidebarTab.ID) -> Bool {
        let tickets = ticketTabs
        guard let index = tickets.firstIndex(where: { $0.id == tabID }) else { return false }
        return index < tickets.count - 1
    }

    public func moveTicketTabUp(_ tabID: SidebarTab.ID) {
        guard let index = ticketTabs.firstIndex(where: { $0.id == tabID }), index > 0 else { return }
        moveTicketTabs(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
    }

    public func moveTicketTabDown(_ tabID: SidebarTab.ID) {
        let tickets = ticketTabs
        guard let index = tickets.firstIndex(where: { $0.id == tabID }), index < tickets.count - 1 else {
            return
        }
        moveTicketTabs(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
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
            guard tabs[index] != updated else { return }
            let previousID = tabs[index].id
            let wasSelected = selectedTabID == previousID
            tabs[index] = updated
            if previousID != updated.id {
                backStack = collapseAdjacentDuplicates(backStack.map { $0 == previousID ? updated.id : $0 })
                forwardStack = collapseAdjacentDuplicates(forwardStack.map { $0 == previousID ? updated.id : $0 })
            }
            if wasSelected {
                isSuppressingHistory = true
                selectedTabID = updated.id
                isSuppressingHistory = false
            }
        } else {
            tabs.insert(updated, at: 0)
            if selectedTabID == nil {
                selectedTabID = updated.id
            }
        }
        persist()
    }

    private func persist() {
        persistenceStore.saveTabsState(
            PersistedTabsState(tabs: tabs, selectedTabID: selectedTabID)
        )
    }
}
