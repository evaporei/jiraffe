import Foundation
import Observation

@MainActor
@Observable
public final class BacklogViewModel {
    public private(set) var snapshot: BoardSnapshot?
    public private(set) var activeConfig: JiraConfig?
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?

    public var searchText: String = ""
    public var selectedTicketID: String?
    public var hideEmptySprints: Bool = false {
        didSet {
            guard !isHydrating, hideEmptySprints != oldValue else { return }
            persistUIState()
        }
    }
    public var expandedSectionIDs: Set<String> = []

    private var hasInitializedExpansion = false
    private var hasRefreshedThisSession = false
    private var isHydrating = true
    private let credentialProvider: CredentialProvider
    private let persistenceStore: PersistenceStore
    private let clientFactory: @Sendable (JiraConfig) -> JiraClient

    public init(
        credentialProvider: CredentialProvider = CredentialProvider(),
        persistenceStore: PersistenceStore = PersistenceStore(),
        clientFactory: @escaping @Sendable (JiraConfig) -> JiraClient = { JiraClient(config: $0) }
    ) {
        self.credentialProvider = credentialProvider
        self.persistenceStore = persistenceStore
        self.clientFactory = clientFactory

        if let cachedSnapshot = persistenceStore.loadBoardSnapshot() {
            self.snapshot = cachedSnapshot
        }
        if let savedUI = persistenceStore.loadBacklogState() {
            self.hideEmptySprints = savedUI.hideEmptySprints
            if let savedExpanded = savedUI.expandedSectionIDs {
                self.expandedSectionIDs = Set(savedExpanded)
                self.hasInitializedExpansion = true
            }
        } else if let cachedSnapshot = self.snapshot {
            self.expandedSectionIDs = Self.defaultExpandedSectionIDs(for: cachedSnapshot.sections)
            self.hasInitializedExpansion = true
        }
        self.isHydrating = false
    }

    public var boardTitle: String {
        snapshot?.board.name ?? "Scrum Board"
    }

    public var boardSubtitle: String {
        let project = snapshot?.board.projectKey ?? "DEMO"
        if let snapshot {
            return "\(project) · \(snapshot.totalIssueCount) issues"
        }
        return "\(project) · Backlog"
    }

    public var lastUpdated: Date? {
        snapshot?.fetchedAt
    }

    public var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var filteredSections: [BacklogSection] {
        guard let snapshot else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return snapshot.sections.compactMap { section in
            if query.isEmpty {
                if hideEmptySprints && !section.isBacklog && section.tickets.isEmpty {
                    return nil
                }
                return section
            }

            let matchingTickets = section.tickets.filter { ticket in
                Self.ticketMatches(ticket, query: query)
            }
            if matchingTickets.isEmpty {
                return nil
            }
            return BacklogSection(
                kind: section.kind,
                tickets: matchingTickets,
                boardId: snapshot.board.id
            )
        }
    }

    public var totalVisibleTickets: Int {
        filteredSections.reduce(0) { $0 + $1.tickets.count }
    }

    public func isSectionExpanded(_ section: BacklogSection) -> Bool {
        if isSearching {
            return true
        }
        return expandedSectionIDs.contains(section.id)
    }

    public func selectTicket(_ ticketID: String) {
        selectedTicketID = ticketID
    }

    public func isTicketSelected(_ ticketID: String) -> Bool {
        selectedTicketID == ticketID
    }

    /// Jira backlog interaction: first click highlights the ticket; clicking its text while already highlighted opens it.
    /// Returns `true` when the ticket should be opened.
    @discardableResult
    public func handleTicketTextClick(_ ticketID: String) -> Bool {
        if selectedTicketID == ticketID {
            return true
        }
        selectedTicketID = ticketID
        return false
    }

    public func toggleSection(_ sectionID: String) {
        if expandedSectionIDs.contains(sectionID) {
            expandedSectionIDs.remove(sectionID)
        } else {
            expandedSectionIDs.insert(sectionID)
        }
        hasInitializedExpansion = true
        persistUIState()
    }

    public func expandAll() {
        guard let snapshot else { return }
        expandedSectionIDs = Set(snapshot.sections.map(\.id))
        hasInitializedExpansion = true
        persistUIState()
    }

    public func collapseAll() {
        expandedSectionIDs.removeAll()
        hasInitializedExpansion = true
        persistUIState()
    }

    public func loadIfNeeded() async {
        guard !hasRefreshedThisSession && !isLoading else { return }
        await refresh()
    }

    public func refresh() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let config = try credentialProvider.resolve()
            self.activeConfig = config
            let client = clientFactory(config)
            let fetched = try await client.fetchBoardSnapshot()
            self.snapshot = fetched
            self.hasRefreshedThisSession = true
            persistenceStore.saveBoardSnapshot(fetched)

            if !hasInitializedExpansion {
                expandedSectionIDs = Self.defaultExpandedSectionIDs(for: fetched.sections)
                hasInitializedExpansion = true
                persistUIState()
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    public func browseURL(for ticket: Ticket) -> URL? {
        let baseURL = activeConfig?.baseURL ?? JiraConfig.defaultBaseURL
        return baseURL.appendingPathComponent("browse").appendingPathComponent(ticket.key)
    }

    public func reloadCredentialsAfterSettingsChange() async {
        hasInitializedExpansion = false
        hasRefreshedThisSession = false
        await refresh()
    }

    private func persistUIState() {
        persistenceStore.saveBacklogState(
            PersistedBacklogState(
                expandedSectionIDs: hasInitializedExpansion ? expandedSectionIDs.sorted() : nil,
                hideEmptySprints: hideEmptySprints
            )
        )
    }

    // MARK: - Helpers

    public static func defaultExpandedSectionIDs(for sections: [BacklogSection]) -> Set<String> {
        var ids: Set<String> = []
        for section in sections {
            // Expand active sprint and populated future sprints; keep empty future sprints & Backlog collapsed initially.
            if !section.isBacklog && (!section.tickets.isEmpty || section.isActiveSprint) {
                ids.insert(section.id)
            }
        }
        return ids
    }

    public static func ticketMatches(_ ticket: Ticket, query: String) -> Bool {
        if ticket.key.localizedCaseInsensitiveContains(query) { return true }
        if ticket.summary.localizedCaseInsensitiveContains(query) { return true }
        if ticket.status.name.localizedCaseInsensitiveContains(query) { return true }
        if ticket.issueTypeName.localizedCaseInsensitiveContains(query) { return true }
        if let assigneeName = ticket.assignee?.displayName,
           assigneeName.localizedCaseInsensitiveContains(query)
        {
            return true
        }
        if ticket.assignee == nil && "unassigned".localizedCaseInsensitiveContains(query) {
            return true
        }
        return false
    }
}
