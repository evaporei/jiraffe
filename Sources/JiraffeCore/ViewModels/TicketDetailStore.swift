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

    public init(key: String, preview: Ticket? = nil) {
        self.key = key
        self.preview = preview
    }
}

@MainActor
@Observable
public final class TicketDetailStore {
    public private(set) var entries: [String: TicketDetailEntry] = [:]

    private let credentialProvider: CredentialProvider
    private let clientFactory: @Sendable (JiraConfig) -> JiraClient

    public init(
        credentialProvider: CredentialProvider = CredentialProvider(),
        clientFactory: @escaping @Sendable (JiraConfig) -> JiraClient = { JiraClient(config: $0) }
    ) {
        self.credentialProvider = credentialProvider
        self.clientFactory = clientFactory
    }

    public func entry(for key: String, preview: Ticket? = nil) -> TicketDetailEntry {
        if let existing = entries[key] {
            if existing.preview == nil, let preview {
                existing.preview = preview
            }
            return existing
        }
        let created = TicketDetailEntry(key: key, preview: preview)
        entries[key] = created
        return created
    }

    public func seedPreview(_ ticket: Ticket) {
        _ = entry(for: ticket.key, preview: ticket)
    }

    public func loadIfNeeded(key: String, estimationFieldId: String?) async {
        let item = entry(for: key)
        guard item.detail == nil && !item.isLoading else { return }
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
        } catch {
            item.errorMessage = error.localizedDescription
        }
    }

    public func evict(key: String) {
        entries.removeValue(forKey: key)
    }
}
