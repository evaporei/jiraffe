import Foundation
import Observation

@MainActor
@Observable
public final class TicketDetailEntry {
    public let key: String
    public var preview: Ticket?
    public var detail: TicketDetail?
    public var isLoading = false
    public var errorMessage: String?

    public init(key: String, preview: Ticket? = nil, detail: TicketDetail? = nil) {
        self.key = key
        self.preview = preview
        self.detail = detail
    }
}

@MainActor
@Observable
public final class TicketDetailStore {
    public private(set) var entries: [String: TicketDetailEntry] = [:]

    private var refreshedKeysThisSession: Set<String> = []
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

        let cached = persistenceStore.loadTicketCache()
        for (key, item) in cached {
            entries[key] = TicketDetailEntry(
                key: item.key,
                preview: item.preview,
                detail: item.detail
            )
        }
    }

    public func entry(for key: String, preview: Ticket? = nil) -> TicketDetailEntry {
        if let existing = entries[key] {
            if existing.preview == nil, let preview {
                existing.preview = preview
                persistCache()
            }
            return existing
        }
        let created = TicketDetailEntry(key: key, preview: preview)
        entries[key] = created
        if preview != nil {
            persistCache()
        }
        return created
    }

    public func seedPreview(_ ticket: Ticket) {
        _ = entry(for: ticket.key, preview: ticket)
    }

    public func loadIfNeeded(key: String, estimationFieldId: String?) async {
        let item = entry(for: key)
        guard !refreshedKeysThisSession.contains(key) && !item.isLoading else { return }
        await refresh(key: key, estimationFieldId: estimationFieldId)
    }

    public func refresh(key: String, estimationFieldId: String?) async {
        let item = entry(for: key)
        item.isLoading = true
        item.errorMessage = nil
        defer { item.isLoading = false }

        do {
            let config = try credentialProvider.resolve()
            let client = clientFactory(config)
            item.detail = try await client.fetchTicketDetail(
                key: key,
                estimationFieldId: estimationFieldId
            )
            refreshedKeysThisSession.insert(key)
            persistCache()
        } catch {
            item.errorMessage = error.localizedDescription
        }
    }

    public func evict(key: String) {
        entries.removeValue(forKey: key)
        refreshedKeysThisSession.remove(key)
        persistCache()
    }

    /// Keeps any open/cached ticket tab immediately in sync when edited inline on the board.
    public func applyInlineBoardEdit(
        key: String,
        summary: String? = nil,
        status: TicketStatus? = nil,
        priorityName: String?? = nil,
        storyPoints: Double?? = nil,
        assignee: Assignee?? = nil
    ) {
        guard let item = entries[key] else { return }
        if let preview = item.preview {
            item.preview = preview.updating(
                summary: summary,
                status: status,
                priorityName: priorityName,
                storyPoints: storyPoints,
                assignee: assignee
            )
        }
        if let detail = item.detail {
            item.detail = TicketDetail(
                id: detail.id,
                key: detail.key,
                summary: summary ?? detail.summary,
                issueTypeName: detail.issueTypeName,
                status: status ?? detail.status,
                priorityName: priorityName ?? detail.priorityName,
                storyPoints: storyPoints ?? detail.storyPoints,
                assignee: assignee ?? detail.assignee,
                reporter: detail.reporter,
                labels: detail.labels,
                created: detail.created,
                updated: Date(),
                parent: detail.parent,
                subtasks: detail.subtasks,
                descriptionBlocks: detail.descriptionBlocks,
                comments: detail.comments,
                dynamicFields: detail.dynamicFields
            )
        }
        persistCache()
    }

    private func persistCache() {
        var payload: [String: PersistedTicketCacheEntry] = [:]
        payload.reserveCapacity(entries.count)
        for (key, item) in entries {
            payload[key] = PersistedTicketCacheEntry(
                key: item.key,
                preview: item.preview,
                detail: item.detail
            )
        }
        persistenceStore.saveTicketCache(payload)
    }
}
