import Foundation
import Observation

public struct AssigneeFilterOption: Sendable, Equatable, Identifiable {
    public let id: String
    public let assignee: Assignee
    public let issueCount: Int

    public init(id: String, assignee: Assignee, issueCount: Int) {
        self.id = id
        self.assignee = assignee
        self.issueCount = issueCount
    }
}

public struct StatusFilterOption: Sendable, Equatable, Identifiable {
    public let id: String
    public let status: TicketStatus
    public let issueCount: Int

    public init(id: String, status: TicketStatus, issueCount: Int) {
        self.id = id
        self.status = status
        self.issueCount = issueCount
    }
}

public struct SectionDestination: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

@MainActor
@Observable
public final class BacklogViewModel {
    public static let unassignedFilterID = "__unassigned__"

    public private(set) var snapshot: BoardSnapshot? {
        didSet {
            recomputeSnapshotCaches()
            recomputeFilteredSections()
        }
    }
    public private(set) var activeConfig: JiraConfig?
    public private(set) var availablePriorities: [JiraPriorityOption] = JiraPriorityOption.defaultFallbacks
    public private(set) var updatingTicketKeys: Set<String> = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?

    // Cached snapshot-derived collections (O(1) reads during SwiftUI body evaluation)
    public private(set) var availableAssignees: [AssigneeFilterOption] = []
    public private(set) var availableStatuses: [StatusFilterOption] = []
    public private(set) var unassignedTicketCount: Int = 0
    public private(set) var allTickets: [Ticket] = []
    public private(set) var availableSprints: [Sprint] = []
    public private(set) var sectionDestinations: [SectionDestination] = []
    public private(set) var filteredSections: [BacklogSection] = []
    public private(set) var totalVisibleTickets: Int = 0

    @ObservationIgnored private var ticketsByID: [String: Ticket] = [:]

    public var searchText: String = "" {
        didSet {
            guard !isHydrating, searchText != oldValue else { return }
            recomputeFilteredSections()
        }
    }
    public var selectedTicketID: String?
    public var selectedAssigneeIDs: Set<String> = [] {
        didSet {
            guard !isHydrating, selectedAssigneeIDs != oldValue else { return }
            recomputeFilteredSections()
        }
    }
    public var selectedStatusNames: Set<String> = [] {
        didSet {
            guard !isHydrating, selectedStatusNames != oldValue else { return }
            recomputeFilteredSections()
        }
    }
    public var excludedStatusNames: Set<String> = [] {
        didSet {
            guard !isHydrating, excludedStatusNames != oldValue else { return }
            recomputeFilteredSections()
        }
    }
    public var hideEmptySprints: Bool = false {
        didSet {
            guard !isHydrating, hideEmptySprints != oldValue else { return }
            recomputeFilteredSections()
            persistUIState()
        }
    }
    public var expandedSectionIDs: Set<String> = []

    private var hasInitializedExpansion = false
    private var hasRefreshedThisSession = false
    private var isHydrating = true
    private let engine: JiraffeEngine

    public init(engine: JiraffeEngine = JiraffeEngineProvider.shared) {
        self.engine = engine

        if let cachedSnapshot = engine.loadBoardSnapshotSync() {
            self.snapshot = cachedSnapshot
        }
        if let savedUI = engine.loadBacklogStateSync() {
            self.hideEmptySprints = savedUI.hideEmptySprints
            if let savedAssignees = savedUI.selectedAssigneeIds {
                self.selectedAssigneeIDs = Set(savedAssignees)
            }
            if let savedStatuses = savedUI.selectedStatusNames {
                self.selectedStatusNames = Set(savedStatuses)
            }
            if let savedExcluded = savedUI.excludedStatusNames {
                self.excludedStatusNames = Set(savedExcluded)
            }
            if let savedExpanded = savedUI.expandedSectionIds {
                self.expandedSectionIDs = Set(savedExpanded)
                self.hasInitializedExpansion = true
            }
        } else if let cachedSnapshot = self.snapshot {
            self.expandedSectionIDs = Set(defaultExpandedSections(snapshot: cachedSnapshot))
            self.hasInitializedExpansion = true
        }
        self.isHydrating = false
        recomputeSnapshotCaches()
        recomputeFilteredSections()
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

    public var isFilteringByAssignee: Bool {
        !selectedAssigneeIDs.isEmpty
    }

    public var isFilteringByStatus: Bool {
        !selectedStatusNames.isEmpty || !excludedStatusNames.isEmpty
    }

    public var hasIncludedStatusFilter: Bool {
        !selectedStatusNames.isEmpty
    }

    public var isFiltering: Bool {
        isSearching || isFilteringByAssignee || isFilteringByStatus
    }

    private var shouldAutoExpandSections: Bool {
        isSearching || isFilteringByAssignee || hasIncludedStatusFilter
    }

    private func recomputeSnapshotCaches() {
        guard let snapshot else {
            availableAssignees = []
            availableStatuses = []
            unassignedTicketCount = 0
            allTickets = []
            availableSprints = []
            sectionDestinations = []
            ticketsByID = [:]
            return
        }

        var assigneeCounts: [String: Int] = [:]
        var assigneesByID: [String: Assignee] = [:]
        var statusCounts: [String: Int] = [:]
        var statusesByName: [String: TicketStatus] = [:]
        var unassigned = 0
        var flattened: [Ticket] = []
        flattened.reserveCapacity(snapshot.totalIssueCount)
        var byID: [String: Ticket] = [:]
        byID.reserveCapacity(snapshot.totalIssueCount)
        var sprints: [Sprint] = []
        var destinations: [SectionDestination] = []
        destinations.reserveCapacity(snapshot.sections.count)

        for section in snapshot.sections {
            destinations.append(SectionDestination(id: section.id, title: section.title))
            if let sprint = section.sprint {
                sprints.append(sprint)
            }
            for ticket in section.tickets {
                flattened.append(ticket)
                byID[ticket.id] = ticket

                if let assignee = ticket.assignee {
                    let id = assignee.filterID
                    assigneeCounts[id, default: 0] += 1
                    if assigneesByID[id] == nil || (assigneesByID[id]?.avatarURL == nil && assignee.avatarURL != nil) {
                        assigneesByID[id] = assignee
                    }
                } else {
                    unassigned += 1
                }

                let statusName = ticket.status.name
                statusCounts[statusName, default: 0] += 1
                if statusesByName[statusName] == nil {
                    statusesByName[statusName] = ticket.status
                }
            }
        }

        availableAssignees = assigneesByID.map { id, assignee in
            AssigneeFilterOption(id: id, assignee: assignee, issueCount: assigneeCounts[id] ?? 0)
        }
        .sorted {
            $0.assignee.displayName.localizedCaseInsensitiveCompare($1.assignee.displayName) == .orderedAscending
        }

        availableStatuses = statusesByName.map { name, status in
            StatusFilterOption(id: name, status: status, issueCount: statusCounts[name] ?? 0)
        }
        .sorted { lhs, rhs in
            let lKey = Self.statusSortKey(lhs.status)
            let rKey = Self.statusSortKey(rhs.status)
            if lKey != rKey {
                return lKey < rKey
            }
            return lhs.status.name.localizedCaseInsensitiveCompare(rhs.status.name) == .orderedAscending
        }

        unassignedTicketCount = unassigned
        allTickets = flattened
        availableSprints = sprints
        sectionDestinations = destinations
        ticketsByID = byID
    }

    private func recomputeFilteredSections() {
        guard let snapshot else {
            filteredSections = []
            totalVisibleTickets = 0
            return
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeAssignees = selectedAssigneeIDs
        let activeStatuses = selectedStatusNames
        let excludedStatuses = excludedStatusNames
        let autoExpand = !query.isEmpty || !activeAssignees.isEmpty || !activeStatuses.isEmpty

        let hasAnyTicketFilter = !query.isEmpty
            || !activeAssignees.isEmpty
            || !activeStatuses.isEmpty
            || !excludedStatuses.isEmpty

        var visibleCount = 0
        let computed: [BacklogSection] = snapshot.sections.compactMap { section in
            if !hasAnyTicketFilter {
                if hideEmptySprints && !section.isBacklog && section.tickets.isEmpty {
                    return nil
                }
                visibleCount += section.tickets.count
                return section
            }

            let matchingTickets = section.tickets.filter { ticket in
                if !excludedStatuses.isEmpty && excludedStatuses.contains(ticket.status.name) {
                    return false
                }
                if !activeAssignees.isEmpty {
                    let ticketAssigneeID = ticket.assignee?.filterID ?? Self.unassignedFilterID
                    if !activeAssignees.contains(ticketAssigneeID) {
                        return false
                    }
                }
                if !activeStatuses.isEmpty && !activeStatuses.contains(ticket.status.name) {
                    return false
                }
                if !query.isEmpty && !Self.ticketMatches(ticket, query: query) {
                    return false
                }
                return true
            }

            if matchingTickets.isEmpty {
                if autoExpand || (hideEmptySprints && !section.isBacklog) {
                    return nil
                }
                return BacklogSection(
                    kind: section.kind,
                    tickets: [],
                    boardId: snapshot.board.id
                )
            }
            visibleCount += matchingTickets.count
            return BacklogSection(
                kind: section.kind,
                tickets: matchingTickets,
                boardId: snapshot.board.id
            )
        }

        filteredSections = computed
        totalVisibleTickets = visibleCount
    }

    public func isSectionExpanded(_ section: BacklogSection) -> Bool {
        if shouldAutoExpandSections {
            return true
        }
        return expandedSectionIDs.contains(section.id)
    }

    public func toggleAssigneeFilter(_ assigneeID: String) {
        if selectedAssigneeIDs.contains(assigneeID) {
            selectedAssigneeIDs.remove(assigneeID)
        } else {
            selectedAssigneeIDs.insert(assigneeID)
        }
        persistUIState()
    }

    public func clearAssigneeFilter() {
        guard !selectedAssigneeIDs.isEmpty else { return }
        selectedAssigneeIDs.removeAll()
        persistUIState()
    }

    public func isAssigneeSelected(_ assigneeID: String) -> Bool {
        selectedAssigneeIDs.contains(assigneeID)
    }

    public func toggleStatusFilter(_ statusName: String) {
        if excludedStatusNames.contains(statusName) {
            excludedStatusNames.remove(statusName)
            persistUIState()
            return
        }

        if selectedStatusNames.contains(statusName) {
            selectedStatusNames.remove(statusName)
        } else {
            selectedStatusNames.insert(statusName)
        }
        persistUIState()
    }

    public func toggleExcludeStatusFilter(_ statusName: String) {
        if excludedStatusNames.contains(statusName) {
            excludedStatusNames.remove(statusName)
        } else {
            selectedStatusNames.remove(statusName)
            excludedStatusNames.insert(statusName)
        }
        persistUIState()
    }

    public func clearStatusFilter() {
        guard isFilteringByStatus else { return }
        selectedStatusNames.removeAll()
        excludedStatusNames.removeAll()
        persistUIState()
    }

    public func isStatusSelected(_ statusName: String) -> Bool {
        selectedStatusNames.contains(statusName)
    }

    public func isStatusExcluded(_ statusName: String) -> Bool {
        excludedStatusNames.contains(statusName)
    }

    public func clearAllFilters() {
        let hadFilters = isFilteringByAssignee || isFilteringByStatus
        selectedAssigneeIDs.removeAll()
        selectedStatusNames.removeAll()
        excludedStatusNames.removeAll()
        searchText = ""
        if hadFilters {
            persistUIState()
        }
    }

    public func selectTicket(_ ticketID: String) {
        selectedTicketID = ticketID
    }

    public func isTicketSelected(_ ticketID: String) -> Bool {
        selectedTicketID == ticketID
    }

    public func loadDemoData(snapshot: BoardSnapshot, config: JiraConfig) {
        self.activeConfig = config
        self.snapshot = snapshot
        self.hasRefreshedThisSession = true
        self.expandedSectionIDs = Set(snapshot.sections.map(\.id))
        self.hasInitializedExpansion = true
        self.errorMessage = nil
    }

    public var selectedTicket: Ticket? {
        guard let selectedTicketID else { return nil }
        return ticketsByID[selectedTicketID]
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

    public func ensureConfigLoaded() async {
        guard activeConfig == nil else { return }
        await JiraffeEngineProvider.migrateLegacyUserDefaultsIfNeeded(using: engine)
        if let resolved = try? await engine.resolveConfig() {
            self.activeConfig = resolved
        }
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
            await JiraffeEngineProvider.migrateLegacyUserDefaultsIfNeeded(using: engine)
            let config = try await engine.resolveConfig()
            self.activeConfig = config

            async let snapshotTask = engine.fetchBoardSnapshot()
            async let prioritiesTask: [JiraPriorityOption]? = try? await engine.fetchPriorities()

            let fetched = try await snapshotTask
            if let fetchedPriorities = await prioritiesTask, !fetchedPriorities.isEmpty {
                self.availablePriorities = fetchedPriorities
            }
            self.snapshot = fetched
            self.hasRefreshedThisSession = true

            if !hasInitializedExpansion {
                expandedSectionIDs = Set(defaultExpandedSections(snapshot: fetched))
                hasInitializedExpansion = true
                persistUIState()
            }
        } catch {
            self.errorMessage = Self.errorText(error)
        }
    }

    public func browseURL(for ticket: Ticket) -> URL? {
        let baseURL = activeConfig?.baseURL ?? JiraConfig.defaultBaseURL
        return baseURL.appendingPathComponent("browse").appendingPathComponent(ticket.key)
    }

    public func reloadCredentialsAfterSettingsChange() async {
        activeConfig = nil
        hasInitializedExpansion = false
        hasRefreshedThisSession = false
        await engine.invalidateConfigCache()
        await refresh()
    }

    // MARK: - Inline Ticket Editing

    public func isUpdatingTicket(_ key: String) -> Bool {
        updatingTicketKeys.contains(key)
    }

    public func fetchTransitions(for ticketKey: String) async throws -> [JiraTransition] {
        let raw = try await engine.fetchTransitions(issueKey: ticketKey)
        return raw.sorted { lhs, rhs in
            let lKey = Self.statusSortKey(lhs.toStatus)
            let rKey = Self.statusSortKey(rhs.toStatus)
            if lKey != rKey {
                return lKey < rKey
            }
            return lhs.toStatus.name.localizedCaseInsensitiveCompare(rhs.toStatus.name) == .orderedAscending
        }
    }

    public func fetchTransitionPrefill(
        for ticketKey: String,
        fields: [JiraTransitionField]
    ) async -> [String: DynamicFieldUpdatePayload] {
        guard !fields.isEmpty else { return [:] }
        do {
            return try await engine.fetchTransitionPrefill(
                issueKey: ticketKey,
                fields: fields,
                availableSprints: availableSprints
            )
        } catch {
            return [:]
        }
    }

    public func searchAssignableUsers(query: String) async throws -> [Assignee] {
        let projectKey = snapshot?.board.projectKey ?? "DEMO"
        return try await engine.searchAssignableUsers(
            projectKey: projectKey,
            query: query,
            maxResults: 25
        )
    }

    public func searchMentionableUsers(query: String, ticketKey: String? = nil) async throws -> [Assignee] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let users = try? await engine.searchUsers(query: trimmed, maxResults: 15), !users.isEmpty {
            return users
        }
        let fallbackProject: String = {
            if let ticketKey, let dash = ticketKey.firstIndex(of: "-") {
                return String(ticketKey[..<dash])
            }
            return snapshot?.board.projectKey ?? "DEMO"
        }()
        return try await engine.searchAssignableUsers(
            projectKey: fallbackProject,
            query: trimmed,
            maxResults: 15
        )
    }

    public func searchLabels(query: String) async throws -> [String] {
        try await engine.searchLabels(query: query)
    }

    public func searchRemoteIssues(query: String, maxResults: Int = 10) async throws -> [Ticket] {
        try await engine.searchIssues(
            query: query,
            maxResults: UInt32(max(1, maxResults)),
            estimationFieldId: snapshot?.estimationFieldId
        )
    }

    public func localBoardTicketMatches(query: String, limit: Int = 8) -> [Ticket] {
        guard let snapshot else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let extractedKey = TicketKeyParser.extractKey(from: trimmed)
        var seen = Set<String>()
        var matches: [Ticket] = []

        for section in snapshot.sections {
            for ticket in section.tickets {
                guard seen.insert(ticket.key).inserted else { continue }
                if let extractedKey, ticket.key.caseInsensitiveCompare(extractedKey) == .orderedSame {
                    matches.insert(ticket, at: 0)
                } else if ticket.key.localizedCaseInsensitiveContains(trimmed)
                    || ticket.summary.localizedCaseInsensitiveContains(trimmed)
                {
                    matches.append(ticket)
                }
                if matches.count >= limit {
                    return matches
                }
            }
        }
        return matches
    }

    @discardableResult
    public func updateSummary(ticketKey: String, summary: String) async -> Bool {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return await performOptimisticTicketUpdate(
            ticketKey: ticketKey,
            transform: { $0.updating(summary: trimmed) },
            remoteUpdate: { _ in
                try await self.engine.updateIssueSummary(key: ticketKey, summary: trimmed)
            }
        )
    }

    @discardableResult
    public func updateStatus(
        ticketKey: String,
        transition: JiraTransition,
        fields: [String: DynamicFieldUpdatePayload] = [:],
        comment: String? = nil
    ) async -> Bool {
        await performOptimisticTicketUpdate(
            ticketKey: ticketKey,
            transform: { $0.updating(status: transition.toStatus) },
            remoteUpdate: { _ in
                try await self.engine.transitionIssue(
                    key: ticketKey,
                    transitionId: transition.id,
                    fields: fields,
                    comment: comment
                )
            }
        )
    }

    public func submitTransitionPrompt(
        ticketKey: String,
        transition: JiraTransition,
        fields: [String: DynamicFieldUpdatePayload],
        comment: String?
    ) async throws {
        try await engine.transitionIssue(
            key: ticketKey,
            transitionId: transition.id,
            fields: fields,
            comment: comment
        )
        applyExternalTicketEdit(key: ticketKey, status: transition.toStatus)

        if fields.values.contains(where: { if case .sprint = $0 { return true }; return false }) {
            await refresh()
        }
    }

    @discardableResult
    public func updatePriority(ticketKey: String, priority: JiraPriorityOption) async -> Bool {
        await performOptimisticTicketUpdate(
            ticketKey: ticketKey,
            transform: { $0.updating(priorityName: .some(priority.name)) },
            remoteUpdate: { _ in
                try await self.engine.updateIssuePriority(key: ticketKey, priority: priority)
            }
        )
    }

    @discardableResult
    public func updateStoryPoints(ticketKey: String, points: Double?) async -> Bool {
        await performOptimisticTicketUpdate(
            ticketKey: ticketKey,
            transform: { $0.updating(storyPoints: .some(points)) },
            remoteUpdate: { estimationFieldId in
                try await self.engine.updateIssueStoryPoints(
                    key: ticketKey,
                    points: points,
                    estimationFieldId: estimationFieldId
                )
            }
        )
    }

    @discardableResult
    public func updateAssignee(ticketKey: String, assignee: Assignee?) async -> Bool {
        await performOptimisticTicketUpdate(
            ticketKey: ticketKey,
            transform: { $0.updating(assignee: .some(assignee)) },
            remoteUpdate: { _ in
                try await self.engine.updateIssueAssignee(
                    key: ticketKey,
                    accountId: assignee?.accountId
                )
            }
        )
    }

    @discardableResult
    public func moveTicket(key: String, toSectionID destinationSectionID: String) async -> Bool {
        guard let previousSnapshot = snapshot,
              let sourceSection = previousSnapshot.sections.first(where: { $0.tickets.contains(where: { $0.key == key }) }),
              sourceSection.id != destinationSectionID,
              let destSection = previousSnapshot.sections.first(where: { $0.id == destinationSectionID }),
              let updatedSnapshot = moveTicketOptimistically(
                  snapshot: previousSnapshot,
                  ticketKey: key,
                  destinationSectionId: destinationSectionID,
                  beforeTicketKey: nil
              )
        else {
            return false
        }

        errorMessage = nil
        updatingTicketKeys.insert(key)
        defer { updatingTicketKeys.remove(key) }

        self.snapshot = updatedSnapshot

        do {
            switch destSection.kind {
            case .sprint(let sprint):
                try await engine.moveIssueToSprint(
                    key: key,
                    sprintId: sprint.id,
                    rankBeforeIssue: nil
                )
            case .backlog:
                try await engine.moveIssueToBacklog(key: key)
            }
            engine.saveBoardSnapshotSync(snapshot: updatedSnapshot)
            return true
        } catch {
            self.snapshot = previousSnapshot
            self.errorMessage = "Couldn't move \(key) to \(destSection.title): \(Self.errorText(error))"
            return false
        }
    }

    public func section(forID sectionID: String) -> BacklogSection? {
        snapshot?.sections.first(where: { $0.id == sectionID })
    }

    public func applyExternalTicketEdit(
        key: String,
        summary: String? = nil,
        status: TicketStatus? = nil,
        priorityName: String?? = nil,
        storyPoints: Double?? = nil,
        assignee: Assignee?? = nil
    ) {
        guard let currentSnapshot = snapshot else { return }
        let updated = Self.replacingTicket(in: currentSnapshot, key: key) { ticket in
            ticket.updating(
                summary: summary,
                status: status,
                priorityName: priorityName,
                storyPoints: storyPoints,
                assignee: assignee
            )
        }
        guard updated != currentSnapshot else { return }
        self.snapshot = updated
        engine.saveBoardSnapshotSync(snapshot: updated)
    }

    public func dismissError() {
        errorMessage = nil
    }

    private func performOptimisticTicketUpdate(
        ticketKey: String,
        transform: (Ticket) -> Ticket,
        remoteUpdate: (String) async throws -> Void
    ) async -> Bool {
        guard let previousSnapshot = snapshot else { return false }
        errorMessage = nil
        updatingTicketKeys.insert(ticketKey)
        defer { updatingTicketKeys.remove(ticketKey) }

        let updatedSnapshot = Self.replacingTicket(
            in: previousSnapshot,
            key: ticketKey,
            transform: transform
        )
        self.snapshot = updatedSnapshot

        do {
            try await remoteUpdate(previousSnapshot.estimationFieldId)
            engine.saveBoardSnapshotSync(snapshot: updatedSnapshot)
            return true
        } catch {
            self.snapshot = previousSnapshot
            self.errorMessage = "Couldn't update \(ticketKey): \(Self.errorText(error))"
            return false
        }
    }

    private static func replacingTicket(
        in snapshot: BoardSnapshot,
        key: String,
        transform: (Ticket) -> Ticket
    ) -> BoardSnapshot {
        let updatedSections = snapshot.sections.map { section in
            let updatedTickets = section.tickets.map { ticket in
                ticket.key == key ? transform(ticket) : ticket
            }
            return BacklogSection(
                kind: section.kind,
                tickets: updatedTickets,
                boardId: snapshot.board.id
            )
        }
        return BoardSnapshot(
            board: snapshot.board,
            estimationFieldId: snapshot.estimationFieldId,
            sections: updatedSections,
            fetchedAtMs: snapshot.fetchedAtMs
        )
    }

    private func persistUIState() {
        engine.saveBacklogStateSync(
            state: PersistedBacklogState(
                expandedSectionIds: hasInitializedExpansion ? expandedSectionIDs.sorted() : nil,
                hideEmptySprints: hideEmptySprints,
                selectedAssigneeIds: selectedAssigneeIDs.isEmpty ? nil : selectedAssigneeIDs.sorted(),
                selectedStatusNames: selectedStatusNames.isEmpty ? nil : selectedStatusNames.sorted(),
                excludedStatusNames: excludedStatusNames.isEmpty ? nil : excludedStatusNames.sorted()
            )
        )
    }

    private static func errorText(_ error: Error) -> String {
        (error as? JiraffeError)?.localizedErrorMessage ?? error.localizedDescription
    }

    private static let preferredStatusOrder: [String: Int] = [
        "backlog": 0,
        "open": 1,
        "to do": 2,
        "ready": 3,
        "blocked": 4,
        "discovery": 10,
        "in progress": 11,
        "code review": 12,
        "ready for deployment": 13,
        "ready for qa": 14,
        "testing": 15,
        "done": 20
    ]

    private static func statusSortKey(_ status: TicketStatus) -> (Int, Int) {
        let categoryRank: Int = switch status.category {
        case .todo: 0
        case .inProgress: 1
        case .done: 2
        }
        let workflowRank = preferredStatusOrder[status.name.lowercased()] ?? 50
        return (categoryRank, workflowRank)
    }

    public static func defaultExpandedSectionIDs(for sections: [BacklogSection]) -> Set<String> {
        var ids: Set<String> = []
        for section in sections {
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
        if let priorityName = ticket.priorityName,
           priorityName.localizedCaseInsensitiveContains(query)
        {
            return true
        }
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
