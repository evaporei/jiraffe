import Foundation

public struct PersistedTabsState: Sendable, Equatable, Codable {
    public let tabs: [SidebarTab]
    public let selectedTabID: String?

    public init(tabs: [SidebarTab], selectedTabID: String?) {
        self.tabs = tabs
        self.selectedTabID = selectedTabID
    }
}

public struct PersistedBacklogState: Sendable, Equatable, Codable {
    public let expandedSectionIDs: [String]?
    public let hideEmptySprints: Bool
    public let selectedAssigneeIDs: [String]?
    public let selectedStatusNames: [String]?
    public let excludedStatusNames: [String]?

    public init(
        expandedSectionIDs: [String]?,
        hideEmptySprints: Bool,
        selectedAssigneeIDs: [String]? = nil,
        selectedStatusNames: [String]? = nil,
        excludedStatusNames: [String]? = nil
    ) {
        self.expandedSectionIDs = expandedSectionIDs
        self.hideEmptySprints = hideEmptySprints
        self.selectedAssigneeIDs = selectedAssigneeIDs
        self.selectedStatusNames = selectedStatusNames
        self.excludedStatusNames = excludedStatusNames
    }
}

public struct PersistedInspectorLayout: Sendable, Equatable, Codable {
    public let pinnedFieldIDs: [String]

    public init(pinnedFieldIDs: [String]) {
        self.pinnedFieldIDs = pinnedFieldIDs
    }
}

public struct PersistedTicketCacheEntry: Sendable, Equatable, Codable {
    public let key: String
    public let preview: Ticket?
    public let detail: TicketDetail?

    public init(key: String, preview: Ticket?, detail: TicketDetail?) {
        self.key = key
        self.preview = preview
        self.detail = detail
    }
}

public struct PersistenceStore: Sendable {
    public static let disabled = PersistenceStore(baseDirectoryURL: nil, isEnabled: false)

    public let baseDirectoryURL: URL?
    private let isEnabled: Bool

    public init(baseDirectoryURL: URL? = nil, isEnabled: Bool = true) {
        self.isEnabled = isEnabled
        if !isEnabled {
            self.baseDirectoryURL = nil
        } else if let baseDirectoryURL {
            self.baseDirectoryURL = baseDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.baseDirectoryURL = appSupport.appendingPathComponent("Jiraffe", isDirectory: true)
        }
    }

    // MARK: - Tabs State

    public func loadTabsState() -> PersistedTabsState? {
        load(PersistedTabsState.self, filename: "tabs-state.json")
    }

    public func saveTabsState(_ state: PersistedTabsState) {
        save(state, filename: "tabs-state.json")
    }

    // MARK: - Backlog UI State

    public func loadBacklogState() -> PersistedBacklogState? {
        load(PersistedBacklogState.self, filename: "backlog-state.json")
    }

    public func saveBacklogState(_ state: PersistedBacklogState) {
        save(state, filename: "backlog-state.json")
    }

    // MARK: - Board Cache

    public func loadBoardSnapshot() -> BoardSnapshot? {
        load(BoardSnapshot.self, filename: "board-cache.json")
    }

    public func saveBoardSnapshot(_ snapshot: BoardSnapshot) {
        save(snapshot, filename: "board-cache.json")
    }

    // MARK: - Ticket Cache

    public func loadTicketCache() -> [String: PersistedTicketCacheEntry] {
        load([String: PersistedTicketCacheEntry].self, filename: "tickets-cache.json") ?? [:]
    }

    public func saveTicketCache(_ cache: [String: PersistedTicketCacheEntry]) {
        save(cache, filename: "tickets-cache.json")
    }

    // MARK: - Inspector Field Layout

    public func loadInspectorLayout() -> PersistedInspectorLayout? {
        load(PersistedInspectorLayout.self, filename: "inspector-layout.json")
    }

    public func saveInspectorLayout(_ layout: PersistedInspectorLayout) {
        save(layout, filename: "inspector-layout.json")
    }

    public func clearInspectorLayout() {
        guard isEnabled, let dir = baseDirectoryURL else { return }
        let fileURL = dir.appendingPathComponent("inspector-layout.json")
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - Recent Tickets

    public func loadRecentTickets() -> [RecentTicket] {
        load([RecentTicket].self, filename: "recent-tickets.json") ?? []
    }

    public func saveRecentTickets(_ recents: [RecentTicket]) {
        save(recents, filename: "recent-tickets.json")
    }

    // MARK: - Ticket Activity (Tempo Suggestions)

    public func loadTicketActivity() -> [TempoActivityEvent] {
        load([TempoActivityEvent].self, filename: "ticket-activity.json") ?? []
    }

    public func saveTicketActivity(_ events: [TempoActivityEvent]) {
        save(events, filename: "ticket-activity.json")
    }

    // MARK: - Tempo Favorite Issues

    public func loadTempoFavorites() -> [TempoIssueSummary] {
        load([TempoIssueSummary].self, filename: "tempo-favorites.json") ?? []
    }

    public func saveTempoFavorites(_ favorites: [TempoIssueSummary]) {
        save(favorites, filename: "tempo-favorites.json")
    }

    // MARK: - File I/O

    private func load<T: Decodable>(_ type: T.Type, filename: String) -> T? {
        guard isEnabled, let dir = baseDirectoryURL else { return nil }
        let fileURL = dir.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, filename: String) {
        guard isEnabled, let dir = baseDirectoryURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(value)
            let fileURL = dir.appendingPathComponent(filename)
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            // Persistence failures shouldn't crash interactive UI flows.
        }
    }
}
