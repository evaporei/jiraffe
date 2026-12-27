import Foundation
import Observation

@MainActor
@Observable
public final class TicketDetailEntry {
    public let key: String
    public var preview: Ticket?
    public var detail: TicketDetail?
    public var isLoading = false
    public var isPostingComment = false
    public var updatingCommentIDs: Set<String> = []
    public var updatingFieldIDs: Set<String> = []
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
    public private(set) var currentUserAccountId: String?

    private var refreshedKeysThisSession: Set<String> = []
    private var hasFetchedCurrentUser = false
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
        async let userTask: Void = ensureCurrentUserLoaded()
        let item = entry(for: key)
        if !refreshedKeysThisSession.contains(key) && !item.isLoading {
            await refresh(key: key, estimationFieldId: estimationFieldId)
        }
        await userTask
    }

    public func ensureCurrentUserLoaded() async {
        guard !hasFetchedCurrentUser else { return }
        hasFetchedCurrentUser = true
        do {
            let config = try credentialProvider.resolve()
            let client = clientFactory(config)
            let me = try await client.fetchCurrentUser()
            currentUserAccountId = me.accountId
        } catch {
            hasFetchedCurrentUser = false
        }
    }

    public func canEditComment(_ comment: TicketComment) -> Bool {
        guard let myID = currentUserAccountId, !myID.isEmpty,
              let authorID = comment.author?.accountId, !authorID.isEmpty
        else {
            return false
        }
        return authorID == myID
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

    public func dismissError(for key: String) {
        entries[key]?.errorMessage = nil
    }

    // MARK: - Inspector & Content Mutations

    @discardableResult
    public func updateSummary(
        key: String,
        summary: String
    ) async -> Bool {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return await performOptimisticDetailUpdate(
            key: key,
            fieldID: "summary",
            transformPreview: { $0.updating(summary: trimmed) },
            transformDetail: { $0.updating(summary: trimmed, updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssueSummary(key: key, summary: trimmed)
            }
        )
    }

    @discardableResult
    public func updateDescription(
        key: String,
        text: String
    ) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedBlocks: [RichBlock]
        if trimmed.isEmpty {
            parsedBlocks = []
        } else if let data = try? JSONSerialization.data(withJSONObject: ADFBuilder.documentObject(from: trimmed)) {
            parsedBlocks = ADFParser.parseDocument(from: data)
        } else {
            parsedBlocks = [.paragraph(id: "desc-0", markdown: trimmed)]
        }

        return await performOptimisticDetailUpdate(
            key: key,
            fieldID: "description",
            transformPreview: { $0 },
            transformDetail: { $0.updating(descriptionBlocks: parsedBlocks, updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssueDescription(key: key, text: trimmed)
            }
        )
    }

    @discardableResult
    public func updateRichTextField(
        key: String,
        fieldID: String,
        text: String
    ) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedBlocks: [RichBlock]
        if trimmed.isEmpty {
            parsedBlocks = []
        } else if let data = try? JSONSerialization.data(withJSONObject: ADFBuilder.documentObject(from: trimmed)) {
            parsedBlocks = ADFParser.parseDocument(from: data)
        } else {
            parsedBlocks = [.paragraph(id: "\(fieldID)-0", markdown: trimmed)]
        }

        return await performOptimisticDetailUpdate(
            key: key,
            fieldID: fieldID,
            transformPreview: { $0 },
            transformDetail: { detail in
                let updatedFields = detail.dynamicFields.map { field in
                    guard field.id == fieldID else { return field }
                    return DynamicIssueField(
                        id: field.id,
                        name: field.name,
                        value: parsedBlocks.isEmpty ? nil : .richText(parsedBlocks),
                        isRichTextField: field.isRichTextField,
                        isSprintField: field.isSprintField,
                        editKind: field.editKind,
                        allowedOptions: field.allowedOptions,
                        selectedOptionIDs: field.selectedOptionIDs,
                        selectedChildOptionID: field.selectedChildOptionID
                    )
                }
                return detail.updating(dynamicFields: updatedFields, updated: Date())
            },
            remoteUpdate: { client in
                try await client.updateIssueRichTextField(key: key, fieldId: fieldID, text: trimmed)
            }
        )
    }

    @discardableResult
    public func updateStatus(
        key: String,
        transition: JiraTransition
    ) async -> Bool {
        await performOptimisticDetailUpdate(
            key: key,
            fieldID: "status",
            transformPreview: { $0.updating(status: transition.toStatus) },
            transformDetail: { $0.updating(status: transition.toStatus, updated: Date()) },
            remoteUpdate: { client in
                try await client.transitionIssue(key: key, transitionId: transition.id)
            }
        )
    }

    @discardableResult
    public func updatePriority(
        key: String,
        priority: JiraPriorityOption
    ) async -> Bool {
        await performOptimisticDetailUpdate(
            key: key,
            fieldID: InspectorBuiltinFieldID.priority,
            transformPreview: { $0.updating(priorityName: .some(priority.name)) },
            transformDetail: { $0.updating(priorityName: .some(priority.name), updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssuePriority(key: key, priority: priority)
            }
        )
    }

    @discardableResult
    public func updateStoryPoints(
        key: String,
        points: Double?,
        estimationFieldId: String
    ) async -> Bool {
        await performOptimisticDetailUpdate(
            key: key,
            fieldID: InspectorBuiltinFieldID.storyPoints,
            transformPreview: { $0.updating(storyPoints: .some(points)) },
            transformDetail: { $0.updating(storyPoints: .some(points), updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssueStoryPoints(
                    key: key,
                    points: points,
                    estimationFieldId: estimationFieldId
                )
            }
        )
    }

    @discardableResult
    public func updateAssignee(
        key: String,
        assignee: Assignee?
    ) async -> Bool {
        await performOptimisticDetailUpdate(
            key: key,
            fieldID: InspectorBuiltinFieldID.assignee,
            transformPreview: { $0.updating(assignee: .some(assignee)) },
            transformDetail: { $0.updating(assignee: .some(assignee), updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssueAssignee(key: key, accountId: assignee?.accountId)
            }
        )
    }

    @discardableResult
    public func updateReporter(
        key: String,
        reporter: Assignee?
    ) async -> Bool {
        await performOptimisticDetailUpdate(
            key: key,
            fieldID: InspectorBuiltinFieldID.reporter,
            transformPreview: { $0 },
            transformDetail: { $0.updating(reporter: .some(reporter), updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssueReporter(key: key, accountId: reporter?.accountId)
            }
        )
    }

    @discardableResult
    public func updateLabels(
        key: String,
        labels: [String]
    ) async -> Bool {
        let cleaned = Array(
            NSOrderedSet(
                array: labels
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        ) as? [String] ?? []

        return await performOptimisticDetailUpdate(
            key: key,
            fieldID: InspectorBuiltinFieldID.labels,
            transformPreview: { $0 },
            transformDetail: { $0.updating(labels: cleaned, updated: Date()) },
            remoteUpdate: { client in
                try await client.updateIssueLabels(key: key, labels: cleaned)
            }
        )
    }

    @discardableResult
    public func addComment(key: String, text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let item = entry(for: key)
        item.isPostingComment = true
        item.errorMessage = nil
        defer { item.isPostingComment = false }

        do {
            let config = try credentialProvider.resolve()
            let client = clientFactory(config)
            let createdComment = try await client.addComment(issueKey: key, text: trimmed)
            if let existingDetail = item.detail {
                var updatedComments = existingDetail.comments
                updatedComments.append(createdComment)
                item.detail = TicketDetail(
                    id: existingDetail.id,
                    key: existingDetail.key,
                    summary: existingDetail.summary,
                    issueTypeName: existingDetail.issueTypeName,
                    status: existingDetail.status,
                    priorityName: existingDetail.priorityName,
                    storyPoints: existingDetail.storyPoints,
                    assignee: existingDetail.assignee,
                    reporter: existingDetail.reporter,
                    labels: existingDetail.labels,
                    created: existingDetail.created,
                    updated: createdComment.created ?? Date(),
                    parent: existingDetail.parent,
                    subtasks: existingDetail.subtasks,
                    descriptionBlocks: existingDetail.descriptionBlocks,
                    comments: updatedComments,
                    dynamicFields: existingDetail.dynamicFields
                )
                persistCache()
            }
            return true
        } catch {
            item.errorMessage = "Couldn't post comment on \(key): \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    public func updateComment(
        key: String,
        commentId: String,
        text: String
    ) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let item = entry(for: key)
        item.updatingCommentIDs.insert(commentId)
        item.errorMessage = nil
        defer { item.updatingCommentIDs.remove(commentId) }

        do {
            let config = try credentialProvider.resolve()
            let client = clientFactory(config)
            let updatedComment = try await client.updateComment(
                issueKey: key,
                commentId: commentId,
                text: trimmed
            )
            if let existingDetail = item.detail {
                let replacedComments = existingDetail.comments.map { comment in
                    comment.id == commentId ? updatedComment : comment
                }
                item.detail = TicketDetail(
                    id: existingDetail.id,
                    key: existingDetail.key,
                    summary: existingDetail.summary,
                    issueTypeName: existingDetail.issueTypeName,
                    status: existingDetail.status,
                    priorityName: existingDetail.priorityName,
                    storyPoints: existingDetail.storyPoints,
                    assignee: existingDetail.assignee,
                    reporter: existingDetail.reporter,
                    labels: existingDetail.labels,
                    created: existingDetail.created,
                    updated: updatedComment.updated ?? Date(),
                    parent: existingDetail.parent,
                    subtasks: existingDetail.subtasks,
                    descriptionBlocks: existingDetail.descriptionBlocks,
                    comments: replacedComments,
                    dynamicFields: existingDetail.dynamicFields
                )
                persistCache()
            }
            return true
        } catch {
            item.errorMessage = "Couldn't update comment on \(key): \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    public func updateDynamicField(
        key: String,
        fieldID: String,
        payload: DynamicFieldUpdatePayload
    ) async -> Bool {
        await performOptimisticDetailUpdate(
            key: key,
            fieldID: fieldID,
            transformPreview: { $0 },
            transformDetail: { detail in
                let updatedFields = detail.dynamicFields.map { field in
                    field.id == fieldID ? field.applying(payload) : field
                }
                return detail.updating(dynamicFields: updatedFields, updated: Date())
            },
            remoteUpdate: { client in
                try await client.updateIssueDynamicField(
                    key: key,
                    fieldId: fieldID,
                    payload: payload
                )
            }
        )
    }

    private func performOptimisticDetailUpdate(
        key: String,
        fieldID: String,
        transformPreview: (Ticket) -> Ticket,
        transformDetail: (TicketDetail) -> TicketDetail,
        remoteUpdate: (JiraClient) async throws -> Void
    ) async -> Bool {
        let item = entry(for: key)
        let previousPreview = item.preview
        let previousDetail = item.detail

        item.errorMessage = nil
        item.updatingFieldIDs.insert(fieldID)
        defer { item.updatingFieldIDs.remove(fieldID) }

        if let preview = item.preview {
            item.preview = transformPreview(preview)
        }
        if let detail = item.detail {
            item.detail = transformDetail(detail)
        }

        do {
            let config = try credentialProvider.resolve()
            let client = clientFactory(config)
            try await remoteUpdate(client)
            persistCache()
            return true
        } catch {
            item.preview = previousPreview
            item.detail = previousDetail
            item.errorMessage = "Couldn't update \(key): \(error.localizedDescription)"
            return false
        }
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
