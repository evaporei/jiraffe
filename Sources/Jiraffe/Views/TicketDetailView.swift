import AppKit
import JiraffeCore
import Observation
import SwiftUI

/// Per-tab controller owned by `WarmTicketTabContainerNSView` so commands (`⌘F`, `⌘G`, `⇧⌘G`,
/// comment deep-links, and comment batch pause/resume) reach only the target tab's hosted
/// `TicketDetailView` without replacing `rootView` or re-evaluating inactive tabs.
@MainActor
@Observable
final class TicketTabController {
    var isActive: Bool
    var findTrigger = UUID()
    var findNextTrigger = UUID()
    var findPreviousTrigger = UUID()
    var pendingCommentFocus: CommentFocusRequest?

    init(isActive: Bool, pendingCommentFocus: CommentFocusRequest? = nil) {
        self.isActive = isActive
        self.pendingCommentFocus = pendingCommentFocus
    }
}

struct TicketDetailView: View {
    let ticketKey: String
    let tabController: TicketTabController
    @Bindable var detailStore: TicketDetailStore
    @Bindable var boardViewModel: BacklogViewModel
    var demoInitialFindQuery: String? = nil
    let onConsumeCommentFocus: () -> Void
    let onOpenRelatedTicket: (String, String?, String, String?) -> Void
    let onDetailLoaded: (TicketDetail) -> Void
    let onCloseTab: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isLinkedItemsExpanded = true
    @State private var highlightedCommentID: String?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var isFindBarVisible = false
    @State private var findQuery = ""
    @State private var cachedFindMatches: [TicketFindMatch] = []
    @State private var currentFindMatchIndex = 0
    @FocusState private var isFindFieldFocused: Bool
    @State private var pendingTransitionPrompt: PendingTransitionPrompt?
    @State private var activeInlineEditorCount = 0

    private var activeFindQuery: String {
        isFindBarVisible ? findQuery.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private var activeFindMatch: TicketFindMatch? {
        guard !cachedFindMatches.isEmpty else { return nil }
        let clamped = min(max(0, currentFindMatchIndex), cachedFindMatches.count - 1)
        return cachedFindMatches[clamped]
    }

    private var entry: TicketDetailEntry? {
        detailStore.existingEntry(for: ticketKey)
    }

    private var summary: String {
        entry?.detail?.summary ?? entry?.preview?.summary ?? ticketKey
    }

    private var issueTypeName: String {
        entry?.detail?.issueTypeName ?? entry?.preview?.issueTypeName ?? "Task"
    }

    private var estimationFieldId: String? {
        boardViewModel.snapshot?.estimationFieldId
    }

    private struct FindTaskKey: Equatable {
        let isVisible: Bool
        let query: String
        let updated: Date?
        let commentCount: Int
        let descriptionCount: Int
    }

    var body: some View {
        let currentEntry = entry
        let findKey = FindTaskKey(
            isVisible: isFindBarVisible,
            query: activeFindQuery,
            updated: currentEntry?.detail?.updated,
            commentCount: currentEntry?.detail?.comments.count ?? 0,
            descriptionCount: currentEntry?.detail?.descriptionBlocks.count ?? 0
        )
        let activeScrollTargetID = activeFindMatch?.scrollTargetID

        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    HStack(alignment: .top, spacing: metrics.pt(20)) {
                        mainColumn(
                            entry: currentEntry,
                            activeFindScrollTargetID: activeScrollTargetID
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        TicketInspectorColumnView(
                            ticketKey: ticketKey,
                            summary: summary,
                            entry: currentEntry,
                            detailStore: detailStore,
                            boardViewModel: boardViewModel,
                            estimationFieldId: estimationFieldId,
                            pendingTransitionPrompt: $pendingTransitionPrompt
                        )
                        .frame(width: metrics.inspectorColumnWidth)
                    }
                    .padding(metrics.pt(20))
                    .padding(.top, isFindBarVisible ? metrics.pt(40) : 0)
                }
                .overlay(alignment: .topTrailing) {
                    if isFindBarVisible {
                        ticketFindBar(scrollProxy: scrollProxy)
                            .padding(.top, 12)
                            .padding(.trailing, 18)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .onAppear {
                    if let demoQuery = demoInitialFindQuery, !demoQuery.isEmpty {
                        isFindBarVisible = true
                        findQuery = demoQuery
                        recomputeFindMatches(scrollProxy: scrollProxy)
                    }
                    attemptPendingCommentScroll(using: scrollProxy)
                }
                .onChange(of: tabController.pendingCommentFocus) { _, _ in
                    attemptPendingCommentScroll(using: scrollProxy)
                }
                .onChange(of: currentEntry?.detail?.comments) { _, _ in
                    attemptPendingCommentScroll(using: scrollProxy)
                }
                .onChange(of: currentEntry?.isLoading) { _, isLoading in
                    if isLoading == false {
                        attemptPendingCommentScroll(using: scrollProxy)
                    }
                }
                .onChange(of: tabController.findTrigger) { _, _ in
                    openFindBar()
                }
                .onChange(of: tabController.findNextTrigger) { _, _ in
                    guard isFindBarVisible else { return }
                    stepFindMatch(delta: 1, scrollProxy: scrollProxy)
                }
                .onChange(of: tabController.findPreviousTrigger) { _, _ in
                    guard isFindBarVisible else { return }
                    stepFindMatch(delta: -1, scrollProxy: scrollProxy)
                }
                .task(id: findKey) {
                    guard isFindBarVisible, !activeFindQuery.isEmpty else {
                        cachedFindMatches = []
                        currentFindMatchIndex = 0
                        return
                    }
                    if demoInitialFindQuery == nil {
                        try? await Task.sleep(for: .milliseconds(75))
                        guard !Task.isCancelled else { return }
                    }
                    recomputeFindMatches(scrollProxy: scrollProxy)
                }
            }
        }
        .animation(.easeOut(duration: 0.14), value: isFindBarVisible)
        .environment(\.openURL, OpenURLAction { url in
            handleOpenURL(url)
        })
        .onDisappear {
            highlightClearTask?.cancel()
            highlightClearTask = nil
        }
        .task(id: ticketKey) {
            await detailStore.loadIfNeeded(key: ticketKey, estimationFieldId: estimationFieldId)
            if let loaded = detailStore.existingEntry(for: ticketKey)?.detail {
                onDetailLoaded(loaded)
            }
        }
        .sheet(item: $pendingTransitionPrompt) { prompt in
            TransitionScreenSheet(
                prompt: prompt,
                availableSprints: boardViewModel.availableSprints,
                boardAssignees: boardViewModel.availableAssignees.map(\.assignee),
                fetchPrefill: { key, fields in
                    await boardViewModel.fetchTransitionPrefill(for: key, fields: fields)
                },
                searchAssignableUsers: { query in
                    try await boardViewModel.searchAssignableUsers(query: query)
                },
                onSubmit: { fields, comment in
                    try await boardViewModel.submitTransitionPrompt(
                        ticketKey: prompt.ticketKey,
                        transition: prompt.transition,
                        fields: fields,
                        comment: comment
                    )
                    await detailStore.syncAfterTransitionPrompt(
                        key: prompt.ticketKey,
                        status: prompt.transition.toStatus,
                        estimationFieldId: estimationFieldId
                    )
                    if let loaded = detailStore.existingEntry(for: ticketKey)?.detail {
                        onDetailLoaded(loaded)
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func mainColumn(
        entry currentEntry: TicketDetailEntry?,
        activeFindScrollTargetID: String?
    ) -> some View {
        let detail = currentEntry?.detail
        let updatingFields = currentEntry?.updatingFieldIDs ?? []

        VStack(alignment: .leading, spacing: metrics.pt(18)) {
            TicketTitleHeaderView(
                ticketKey: ticketKey,
                issueTypeName: issueTypeName,
                summary: summary,
                parent: detail?.parent,
                isUpdatingSummary: updatingFields.contains("summary"),
                activeFindQuery: activeFindQuery,
                activeInlineEditorCount: $activeInlineEditorCount,
                onOpenParent: { parent in
                    onOpenRelatedTicket(parent.key, parent.summary, parent.issueTypeName ?? "Epic", nil)
                },
                onSaveTitle: { trimmed in
                    let ok = await detailStore.updateSummary(key: ticketKey, summary: trimmed)
                    if ok {
                        boardViewModel.applyExternalTicketEdit(key: ticketKey, summary: trimmed)
                        if let loaded = detailStore.existingEntry(for: ticketKey)?.detail {
                            onDetailLoaded(loaded)
                        }
                    }
                    return ok
                }
            )
            .id("ticket-header")

            if let error = currentEntry?.errorMessage {
                HStack(spacing: metrics.pt(10)) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(metrics.callout)
                    Spacer()
                    Button("Retry") {
                        Task {
                            await detailStore.refresh(key: ticketKey, estimationFieldId: estimationFieldId)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        detailStore.dismissError(for: ticketKey)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                }
                .padding(metrics.pt(12))
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: metrics.pt(8)))
            }

            // Description (editable)
            EditableRichTextCardView(
                title: "Description",
                systemImage: "text.alignleft",
                placeholder: "Add a description…",
                emptyLabel: "No description provided.",
                editHelpText: "Edit description",
                blocks: detail?.descriptionBlocks,
                isLoadingInitial: (currentEntry?.isLoading == true) && detail == nil,
                isEditable: detail != nil,
                isSaving: updatingFields.contains("description"),
                highlightQuery: activeFindQuery,
                blockIDPrefix: "desc",
                activeScrollTargetID: activeFindScrollTargetID,
                activeInlineEditorCount: $activeInlineEditorCount,
                onSave: { draft in
                    await detailStore.updateDescription(key: ticketKey, text: draft)
                }
            )

            // Dynamic rich-text custom fields (e.g., Background Information, Implementation Details)
            if let richFields = detail?.populatedRichTextFields, !richFields.isEmpty {
                ForEach(richFields) { field in
                    if case .richText(let blocks) = field.value {
                        EditableRichTextCardView(
                            title: field.name,
                            systemImage: "doc.plaintext",
                            placeholder: "Edit \(field.name)…",
                            emptyLabel: "No content.",
                            editHelpText: "Edit \(field.name)",
                            blocks: blocks,
                            isLoadingInitial: false,
                            isEditable: true,
                            isSaving: updatingFields.contains(field.id),
                            highlightQuery: activeFindQuery,
                            blockIDPrefix: "rf-\(field.id)",
                            activeScrollTargetID: activeFindScrollTargetID,
                            activeInlineEditorCount: $activeInlineEditorCount,
                            onSave: { draft in
                                await detailStore.updateRichTextField(key: ticketKey, fieldID: field.id, text: draft)
                            }
                        )
                    }
                }
            }

            // Subtasks
            if let subtasks = detail?.subtasks, !subtasks.isEmpty {
                let lastSubtaskID = subtasks.last?.id
                TicketDetailCard(title: "Subtasks (\(subtasks.count))", systemImage: "checklist") {
                    VStack(spacing: 0) {
                        ForEach(subtasks) { subtask in
                            let isSubtaskMatch = activeFindScrollTargetID == "subtask-\(subtask.id)"
                            Button {
                                onOpenRelatedTicket(subtask.key, subtask.summary, subtask.issueTypeName, nil)
                            } label: {
                                HStack(spacing: metrics.pt(8)) {
                                    IssueTypeIconView(issueTypeName: subtask.issueTypeName, size: metrics.pt(14))
                                    Text(subtask.key)
                                        .font(metrics.mono(11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    highlightedPlainText(subtask.summary, query: activeFindQuery)
                                        .font(metrics.callout)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    StatusBadgeView(status: subtask.status)
                                }
                                .padding(.vertical, metrics.pt(7))
                                .padding(.horizontal, isSubtaskMatch ? metrics.pt(6) : 0)
                                .background(
                                    isSubtaskMatch ? Color.yellow.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id("subtask-\(subtask.id)")

                            if subtask.id != lastSubtaskID {
                                Divider()
                            }
                        }
                    }
                }
            }

            // Linked work items (before Comments)
            if let linkedIssues = detail?.linkedIssues, !linkedIssues.isEmpty {
                LinkedWorkItemsCardView(
                    linkedIssues: linkedIssues,
                    isExpanded: $isLinkedItemsExpanded,
                    highlightQuery: activeFindQuery,
                    activeFindScrollTargetID: activeFindScrollTargetID,
                    browseURLProvider: { relatedBrowseURL(forKey: $0) },
                    onOpenTicket: { key, summary, issueType in
                        onOpenRelatedTicket(key, summary, issueType, nil)
                    }
                )
            }

            // Comments (threaded tree, progressively batched inside VStack, isolated composer & per-row editors)
            let localMentionCandidates = MentionHelper.collectLocalCandidates(
                detail: detail,
                boardAssignees: boardViewModel.availableAssignees.map(\.assignee)
            )
            TicketCommentsSectionView(
                ticketKey: ticketKey,
                tabController: tabController,
                hasLoadedDetail: detail != nil,
                commentThreadItems: detail?.commentThreadItems ?? [],
                isPostingComment: currentEntry?.isPostingComment == true,
                replyingToCommentIDs: currentEntry?.replyingToCommentIDs ?? [],
                updatingCommentIDs: currentEntry?.updatingCommentIDs ?? [],
                highlightedCommentID: highlightedCommentID,
                hasPendingCommentFocus: tabController.pendingCommentFocus?.ticketKey.caseInsensitiveCompare(ticketKey) == .orderedSame,
                activeFindQuery: activeFindQuery,
                activeFindScrollTargetID: activeFindScrollTargetID,
                activeInlineEditorCount: $activeInlineEditorCount,
                localMentionCandidates: localMentionCandidates,
                searchMentionUsers: { query in
                    try await boardViewModel.searchMentionableUsers(query: query, ticketKey: ticketKey)
                },
                canEditComment: { detailStore.canEditComment($0) },
                commentBrowseURL: { commentBrowseURL(for: $0) },
                onAddComment: { draft, mentions in
                    await detailStore.addComment(key: ticketKey, text: draft, mentions: mentions)
                },
                onReplyComment: { parentID, draft, mentions in
                    await detailStore.addComment(key: ticketKey, text: draft, parentId: parentID, mentions: mentions)
                },
                onUpdateComment: { commentID, draft, mentions in
                    await detailStore.updateComment(key: ticketKey, commentId: commentID, text: draft, mentions: mentions)
                }
            )
            .id("comments-section")
        }
    }

    // MARK: - Links & Comment Focus

    private func relatedBrowseURL(forKey key: String) -> URL? {
        let baseURL = boardViewModel.activeConfig?.baseURL ?? JiraConfig.defaultBaseURL
        return baseURL.appendingPathComponent("browse").appendingPathComponent(key)
    }

    private func commentBrowseURL(for commentID: String) -> URL? {
        guard let base = relatedBrowseURL(forKey: ticketKey),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "focusedCommentId", value: commentID)]
        return components.url
    }

    private func handleOpenURL(_ url: URL) -> OpenURLAction.Result {
        let jiraHost = boardViewModel.activeConfig?.baseURL.host ?? JiraConfig.defaultBaseURL.host
        guard let target = TicketKeyParser.parseJiraURL(url, jiraHost: jiraHost) else {
            return JiraConfig.isAllowedExternalURL(url, allowMailto: true) ? .systemAction : .discarded
        }

        if let localMatch = boardViewModel.localBoardTicketMatches(query: target.ticketKey, limit: 1)
            .first(where: { $0.key.caseInsensitiveCompare(target.ticketKey) == .orderedSame })
        {
            detailStore.seedPreview(localMatch)
            onOpenRelatedTicket(
                localMatch.key,
                localMatch.summary,
                localMatch.issueTypeName,
                target.commentID
            )
        } else {
            onOpenRelatedTicket(target.ticketKey, nil, "Task", target.commentID)
        }
        return .handled
    }

    private func attemptPendingCommentScroll(using scrollProxy: ScrollViewProxy) {
        guard let request = tabController.pendingCommentFocus,
              request.ticketKey.caseInsensitiveCompare(ticketKey) == .orderedSame
        else {
            return
        }

        if let comments = entry?.detail?.comments,
           comments.contains(where: { $0.id == request.commentID })
        {
            let targetID = request.commentID
            // Set highlight immediately before consuming focus so TicketCommentsSectionView keeps
            // forceShowAll = true and mounts the target comment before scrollProxy.scrollTo runs.
            highlightedCommentID = targetID
            onConsumeCommentFocus()

            highlightClearTask?.cancel()
            highlightClearTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("comment-\(targetID)", anchor: .center)
                }
                try? await Task.sleep(for: .seconds(2.6))
                guard !Task.isCancelled else { return }
                if highlightedCommentID == targetID {
                    highlightedCommentID = nil
                }
            }
        } else if detailStore.hasRefreshedThisSession(ticketKey) && entry?.detail != nil && entry?.isLoading == false {
            onConsumeCommentFocus()
            withAnimation(.easeInOut(duration: 0.2)) {
                scrollProxy.scrollTo("comments-section", anchor: .top)
            }
        }
    }

    // MARK: - Cached In-Ticket Find (⌘F)

    private func recomputeFindMatches(scrollProxy: ScrollViewProxy) {
        guard isFindBarVisible, !activeFindQuery.isEmpty, let detail = entry?.detail else {
            cachedFindMatches = []
            currentFindMatchIndex = 0
            return
        }
        let matches = TicketFindHelper.findMatches(in: detail, query: activeFindQuery)
        cachedFindMatches = matches
        currentFindMatchIndex = 0
        scrollToActiveFindMatch(using: scrollProxy)
    }

    private func ticketFindBar(scrollProxy: ScrollViewProxy) -> some View {
        let matchCount = cachedFindMatches.count
        let displayIndex = matchCount == 0 ? 0 : min(max(0, currentFindMatchIndex), matchCount - 1) + 1

        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Find in ticket…", text: $findQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(width: 190)
                .focused($isFindFieldFocused)
                .onSubmit {
                    stepFindMatch(delta: 1, scrollProxy: scrollProxy)
                }
                .onExitCommand {
                    closeFindBar()
                }

            if !activeFindQuery.isEmpty {
                Text(matchCount == 0 ? "No matches" : "\(displayIndex) of \(matchCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(matchCount == 0 ? .orange : .secondary)
                    .fixedSize()
            }

            Divider()
                .frame(height: 14)

            Button {
                stepFindMatch(delta: -1, scrollProxy: scrollProxy)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(matchCount == 0)
            .help("Previous match (⇧⌘G)")

            Button {
                stepFindMatch(delta: 1, scrollProxy: scrollProxy)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(matchCount == 0)
            .help("Next match (⌘G)")

            Button {
                closeFindBar()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Find bar (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.8), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
    }

    private func openFindBar() {
        isFindBarVisible = true
        isFindFieldFocused = true
    }

    private func closeFindBar() {
        isFindBarVisible = false
        isFindFieldFocused = false
        findQuery = ""
        cachedFindMatches = []
        currentFindMatchIndex = 0
    }

    private func stepFindMatch(delta: Int, scrollProxy: ScrollViewProxy) {
        let count = cachedFindMatches.count
        guard count > 0 else { return }
        currentFindMatchIndex = (currentFindMatchIndex + delta + count) % count
        scrollToActiveFindMatch(using: scrollProxy)
    }

    private func scrollToActiveFindMatch(using scrollProxy: ScrollViewProxy) {
        guard let target = activeFindMatch else { return }
        if target.scrollTargetID.hasPrefix("linked-") && !isLinkedItemsExpanded {
            isLinkedItemsExpanded = true
        }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.2)) {
                scrollProxy.scrollTo(target.scrollTargetID, anchor: .center)
            }
        }
    }
}
