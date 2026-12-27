import AppKit
import JiraffeCore
import SwiftUI

struct TicketDetailView: View {
    let ticketKey: String
    @Bindable var detailStore: TicketDetailStore
    @Bindable var boardViewModel: BacklogViewModel
    let estimationFieldId: String?
    let browseURL: URL?
    let pendingCommentFocus: CommentFocusRequest?
    let findTrigger: UUID
    let findNextTrigger: UUID
    let findPreviousTrigger: UUID
    var demoInitialFindQuery: String? = nil
    let onConsumeCommentFocus: () -> Void
    let onOpenRelatedTicket: (String, String?, String, String?) -> Void
    let onDetailLoaded: (TicketDetail) -> Void
    let onCloseTab: () -> Void

    @Environment(ZoomController.self) private var zoomController
    @Environment(InspectorLayoutStore.self) private var inspectorLayoutStore
    @State private var showMoreDetails = false
    @State private var isLinkedItemsExpanded = true
    @State private var highlightedCommentID: String?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var isFindBarVisible = false
    @State private var findQuery = ""
    @State private var currentFindMatchIndex = 0
    @State private var hasMountedFindTriggers = false
    @FocusState private var isFindFieldFocused: Bool
    @State private var draggedFieldID: String?
    @State private var dropTargetFieldID: String?
    @State private var showStatusPopover = false
    @State private var isStatusHovered = false
    @State private var activeEditorFieldID: String?
    @State private var newCommentText = ""
    @FocusState private var isCommentEditorFocused: Bool
    @State private var editingCommentID: String?
    @State private var editingCommentText = ""
    @FocusState private var isEditCommentFocused: Bool
    @State private var isEditingTitle = false
    @State private var draftTitle = ""
    @State private var isTitleHovered = false
    @FocusState private var isTitleFocused: Bool
    @State private var isEditingDescription = false
    @State private var draftDescription = ""
    @FocusState private var isDescriptionFocused: Bool
    @State private var editingRichFieldID: String?
    @State private var draftRichFieldText = ""
    @FocusState private var isRichFieldFocused: Bool

    private var hasActiveInlineEditor: Bool {
        isEditingTitle || isEditingDescription || editingRichFieldID != nil || editingCommentID != nil
    }

    private var activeFindQuery: String {
        isFindBarVisible ? findQuery.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private var findMatches: [TicketFindMatch] {
        guard isFindBarVisible, !activeFindQuery.isEmpty, let detail = entry.detail else {
            return []
        }
        return TicketFindHelper.findMatches(in: detail, query: activeFindQuery)
    }

    private var activeFindMatch: TicketFindMatch? {
        let matches = findMatches
        guard !matches.isEmpty else { return nil }
        let clamped = min(max(0, currentFindMatchIndex), matches.count - 1)
        return matches[clamped]
    }

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var entry: TicketDetailEntry {
        detailStore.entry(for: ticketKey)
    }

    private var summary: String {
        entry.detail?.summary ?? entry.preview?.summary ?? ticketKey
    }

    private var issueTypeName: String {
        entry.detail?.issueTypeName ?? entry.preview?.issueTypeName ?? "Task"
    }

    private var status: TicketStatus? {
        entry.detail?.status ?? entry.preview?.status
    }

    private var priorityName: String? {
        entry.detail?.priorityName ?? entry.preview?.priorityName
    }

    private var formattedStoryPoints: String? {
        entry.detail?.formattedStoryPoints ?? entry.preview?.formattedStoryPoints
    }

    private var assignee: Assignee? {
        entry.detail?.assignee ?? entry.preview?.assignee
    }

    private var reporter: Assignee? {
        entry.detail?.reporter
    }

    private var labels: [String] {
        entry.detail?.labels ?? []
    }

    private var dynamicFieldsByID: [String: DynamicIssueField] {
        Dictionary(
            uniqueKeysWithValues: (entry.detail?.dynamicFields ?? []).map { ($0.id, $0) }
        )
    }

    private var allInspectorDescriptors: [InspectorFieldDescriptor] {
        var descriptors: [InspectorFieldDescriptor] = [
            InspectorFieldDescriptor(
                id: InspectorBuiltinFieldID.priority,
                name: "Priority",
                hasValue: priorityName != nil
            ),
            InspectorFieldDescriptor(
                id: InspectorBuiltinFieldID.labels,
                name: "Labels",
                hasValue: !labels.isEmpty
            ),
            InspectorFieldDescriptor(
                id: InspectorBuiltinFieldID.assignee,
                name: "Assignee",
                hasValue: assignee != nil
            ),
            InspectorFieldDescriptor(
                id: InspectorBuiltinFieldID.reporter,
                name: "Reporter",
                hasValue: reporter != nil
            ),
            InspectorFieldDescriptor(
                id: InspectorBuiltinFieldID.storyPoints,
                name: "Story Points",
                hasValue: formattedStoryPoints != nil
            )
        ]

        for field in entry.detail?.dynamicFields ?? [] {
            // Populated rich-text fields render as full-width cards in the main column.
            if field.value?.isRichText == true { continue }
            descriptors.append(
                InspectorFieldDescriptor(
                    id: field.id,
                    name: field.name,
                    hasValue: field.hasValue,
                    isSprintField: field.isSprintField
                )
            )
        }
        return descriptors
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    HStack(alignment: .top, spacing: metrics.pt(20)) {
                        mainColumn
                            .frame(maxWidth: .infinity, alignment: .leading)

                        inspectorColumn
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
                    hasMountedFindTriggers = true
                    if let demoQuery = demoInitialFindQuery, !demoQuery.isEmpty {
                        isFindBarVisible = true
                        findQuery = demoQuery
                    }
                    attemptPendingCommentScroll(using: scrollProxy)
                }
                .onChange(of: pendingCommentFocus) { _, _ in
                    attemptPendingCommentScroll(using: scrollProxy)
                }
                .onChange(of: entry.detail?.comments) { _, _ in
                    attemptPendingCommentScroll(using: scrollProxy)
                }
                .onChange(of: entry.isLoading) { _, isLoading in
                    if !isLoading {
                        attemptPendingCommentScroll(using: scrollProxy)
                    }
                }
                .onChange(of: findTrigger) { _, _ in
                    guard hasMountedFindTriggers else { return }
                    openFindBar()
                }
                .onChange(of: findNextTrigger) { _, _ in
                    guard hasMountedFindTriggers, isFindBarVisible else { return }
                    stepFindMatch(delta: 1, scrollProxy: scrollProxy)
                }
                .onChange(of: findPreviousTrigger) { _, _ in
                    guard hasMountedFindTriggers, isFindBarVisible else { return }
                    stepFindMatch(delta: -1, scrollProxy: scrollProxy)
                }
                .onChange(of: findQuery) { _, _ in
                    currentFindMatchIndex = 0
                    scrollToActiveFindMatch(using: scrollProxy)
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
        .navigationTitle(ticketKey)
        .navigationSubtitle(issueTypeName)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ZoomToolbarBadge()

                Button {
                    copyToPasteboard(ticketKey)
                } label: {
                    Label("Copy Key", systemImage: "doc.on.doc")
                }
                .help("Copy ticket key (\(ticketKey))")

                if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                    Button {
                        NSWorkspace.shared.open(browseURL)
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                    .help("Open \(ticketKey) in Jira web")
                }

                Button {
                    Task {
                        await detailStore.refresh(key: ticketKey, estimationFieldId: estimationFieldId)
                        if let loaded = detailStore.entry(for: ticketKey).detail {
                            onDetailLoaded(loaded)
                        }
                    }
                } label: {
                    if entry.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 16, height: 16)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(entry.isLoading)
                .help("Refresh ticket (⌘R)")

                Button(action: onCloseTab) {
                    Label("Close Tab", systemImage: "xmark")
                }
                .help("Close tab (⌘W)")
            }
        }
        .task(id: ticketKey) {
            await detailStore.loadIfNeeded(key: ticketKey, estimationFieldId: estimationFieldId)
            if let loaded = detailStore.entry(for: ticketKey).detail {
                onDetailLoaded(loaded)
            }
        }
    }

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: metrics.pt(18)) {
            // Header
            VStack(alignment: .leading, spacing: metrics.pt(8)) {
                HStack(spacing: metrics.pt(8)) {
                    IssueTypeIconView(issueTypeName: issueTypeName, size: metrics.pt(16))

                    Text(ticketKey)
                        .font(metrics.mono(12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    if let parent = entry.detail?.parent {
                        Image(systemName: "chevron.right")
                            .font(metrics.caption2)
                            .foregroundStyle(.tertiary)

                        Button {
                            onOpenRelatedTicket(
                                parent.key,
                                parent.summary,
                                parent.issueTypeName ?? "Epic",
                                nil
                            )
                        } label: {
                            HStack(spacing: metrics.pt(4)) {
                                Image(systemName: "arrow.turn.up.left")
                                    .font(metrics.caption2)
                                Text(parent.key)
                                    .font(metrics.mono(11, weight: .medium))
                                if let parentSummary = parent.summary, !parentSummary.isEmpty {
                                    Text(parentSummary)
                                        .font(metrics.caption)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, metrics.pt(8))
                            .padding(.vertical, metrics.pt(3))
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Open parent \(parent.key) in a new tab")
                    }
                }

                if isEditingTitle {
                    titleEditorView
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: metrics.pt(8)) {
                        highlightedPlainText(summary, query: activeFindQuery)
                            .font(metrics.title2)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)

                        if entry.updatingFieldIDs.contains("summary") {
                            ProgressView()
                                .controlSize(.small)
                        } else if isTitleHovered {
                            Button {
                                beginEditingTitle()
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(metrics.font(13, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(metrics.pt(4))
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: metrics.pt(5)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Edit title")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onHover { isTitleHovered = $0 }
                    .contextMenu {
                        Button("Edit Title") {
                            beginEditingTitle()
                        }
                    }
                }
            }
            .id("ticket-header")

            if let error = entry.errorMessage {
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
            detailCard(
                title: "Description",
                systemImage: "text.alignleft",
                headerTrailing: {
                    if entry.updatingFieldIDs.contains("description") {
                        ProgressView()
                            .controlSize(.mini)
                    } else if !isEditingDescription && entry.detail != nil {
                        Button {
                            beginEditingDescription()
                        } label: {
                            HStack(spacing: metrics.pt(3)) {
                                Image(systemName: "square.and.pencil")
                                    .font(metrics.font(10.5, weight: .medium))
                                Text("Edit")
                                    .font(metrics.caption)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, metrics.pt(6))
                            .padding(.vertical, metrics.pt(2))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Edit description")
                    }
                }
            ) {
                if isEditingDescription {
                    richTextEditorView(
                        text: $draftDescription,
                        placeholder: "Add a description…",
                        isSaving: entry.updatingFieldIDs.contains("description"),
                        focusBinding: $isDescriptionFocused,
                        onCancel: { cancelEditingDescription() },
                        onSave: { saveDescription() }
                    )
                } else if entry.isLoading && entry.detail == nil {
                    HStack(spacing: metrics.pt(8)) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading ticket details…")
                            .font(metrics.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, metrics.pt(8))
                } else if let blocks = entry.detail?.descriptionBlocks, !blocks.isEmpty {
                    RichBlocksView(
                        blocks: blocks,
                        highlightQuery: activeFindQuery,
                        blockIDPrefix: "desc",
                        activeScrollTargetID: activeFindMatch?.scrollTargetID
                    )
                } else {
                    Text("No description provided.")
                        .font(metrics.callout)
                        .foregroundStyle(.tertiary)
                }
            }

            // Dynamic rich-text custom fields (e.g., Background Information, Implementation Details)
            if let richFields = entry.detail?.populatedRichTextFields, !richFields.isEmpty {
                ForEach(richFields) { field in
                    if case .richText(let blocks) = field.value {
                        let isEditingThisField = editingRichFieldID == field.id
                        detailCard(
                            title: field.name,
                            systemImage: "doc.plaintext",
                            headerTrailing: {
                                if entry.updatingFieldIDs.contains(field.id) {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else if !isEditingThisField {
                                    Button {
                                        beginEditingRichField(field, blocks: blocks)
                                    } label: {
                                        HStack(spacing: metrics.pt(3)) {
                                            Image(systemName: "square.and.pencil")
                                                .font(metrics.font(10.5, weight: .medium))
                                            Text("Edit")
                                                .font(metrics.caption)
                                        }
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, metrics.pt(6))
                                        .padding(.vertical, metrics.pt(2))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Edit \(field.name)")
                                }
                            }
                        ) {
                            if isEditingThisField {
                                richTextEditorView(
                                    text: $draftRichFieldText,
                                    placeholder: "Edit \(field.name)…",
                                    isSaving: entry.updatingFieldIDs.contains(field.id),
                                    focusBinding: $isRichFieldFocused,
                                    onCancel: { cancelEditingRichField() },
                                    onSave: { saveRichField(field.id) }
                                )
                            } else {
                                RichBlocksView(
                                    blocks: blocks,
                                    highlightQuery: activeFindQuery,
                                    blockIDPrefix: "rf-\(field.id)",
                                    activeScrollTargetID: activeFindMatch?.scrollTargetID
                                )
                            }
                        }
                    }
                }
            }

            // Subtasks
            if let subtasks = entry.detail?.subtasks, !subtasks.isEmpty {
                detailCard(title: "Subtasks (\(subtasks.count))", systemImage: "checklist") {
                    VStack(spacing: 0) {
                        ForEach(Array(subtasks.enumerated()), id: \.element.id) { index, subtask in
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
                                .padding(.horizontal, activeFindMatch?.scrollTargetID == "subtask-\(subtask.id)" ? metrics.pt(6) : 0)
                                .background(
                                    activeFindMatch?.scrollTargetID == "subtask-\(subtask.id)"
                                        ? Color.yellow.opacity(0.16)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id("subtask-\(subtask.id)")

                            if index < subtasks.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }

            // Linked work items (before Comments)
            if let linkedIssues = entry.detail?.linkedIssues, !linkedIssues.isEmpty {
                linkedWorkItemsCard(linkedIssues)
            }

            // Comments + New Comment Composer
            let comments = entry.detail?.comments ?? []
            detailCard(title: "Comments (\(comments.count))", systemImage: "bubble.left.and.bubble.right") {
                VStack(alignment: .leading, spacing: metrics.pt(14)) {
                    if comments.isEmpty {
                        if entry.detail != nil {
                            Text("No comments yet.")
                                .font(metrics.callout)
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                            commentRowView(comment)
                                .id("comment-\(comment.id)")

                            if index < comments.count - 1 {
                                Divider()
                            }
                        }
                    }

                    Divider()

                    commentComposer
                }
            }
            .id("comments-section")
        }
    }

    @ViewBuilder
    private func commentRowView(_ comment: TicketComment) -> some View {
        let isEditingThis = editingCommentID == comment.id
        let isSavingThis = entry.updatingCommentIDs.contains(comment.id)
        let isAnchorHighlighted = highlightedCommentID == comment.id
        let isFindHighlighted = activeFindMatch?.scrollTargetID == "comment-\(comment.id)"
        let isHighlighted = isAnchorHighlighted || isFindHighlighted
        let isEdited: Bool = {
            guard let created = comment.created, let updated = comment.updated else { return false }
            return updated.timeIntervalSince(created) > 5
        }()

        VStack(alignment: .leading, spacing: metrics.pt(8)) {
            HStack(spacing: metrics.pt(8)) {
                AvatarView(assignee: comment.author, size: metrics.pt(22))
                Text(comment.author?.displayName ?? "Unknown")
                    .font(metrics.font(12, weight: .semibold))
                if let created = comment.created {
                    Text(created.formatted(date: .abbreviated, time: .shortened))
                        .font(metrics.caption)
                        .foregroundStyle(.secondary)
                }
                if isEdited {
                    Text("(edited)")
                        .font(metrics.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()

                if !isEditingThis && detailStore.canEditComment(comment) {
                    Button {
                        beginEditingComment(comment)
                    } label: {
                        HStack(spacing: metrics.pt(3)) {
                            Image(systemName: "square.and.pencil")
                                .font(metrics.font(10.5, weight: .medium))
                            Text("Edit")
                                .font(metrics.caption)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, metrics.pt(6))
                        .padding(.vertical, metrics.pt(2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Edit your comment")
                }
            }

            if isEditingThis {
                let canSave = !editingCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !isSavingThis

                VStack(alignment: .leading, spacing: metrics.pt(8)) {
                    TextEditor(text: $editingCommentText)
                        .font(metrics.body)
                        .scrollContentBackground(.hidden)
                        .focused($isEditCommentFocused)
                        .padding(metrics.pt(6))
                        .frame(minHeight: metrics.pt(76), maxHeight: metrics.pt(220))
                        .background(
                            Color(nsColor: .textBackgroundColor),
                            in: RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.5)
                        )
                        .onExitCommand {
                            cancelEditingComment()
                        }

                    HStack(spacing: metrics.pt(8)) {
                        Text("Markdown supported · ⌘↩ to save · Esc to cancel")
                            .font(metrics.caption2)
                            .foregroundStyle(.tertiary)

                        Spacer()

                        Button("Cancel") {
                            cancelEditingComment()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSavingThis)

                        Button {
                            saveEditedComment(comment)
                        } label: {
                            if isSavingThis {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Saving…")
                                }
                            } else {
                                Text("Save")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSave)
                    }
                }
                .padding(.leading, metrics.pt(30))
            } else if comment.blocks.isEmpty {
                Text("_(Empty comment)_")
                    .font(metrics.callout)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, metrics.pt(30))
            } else {
                RichBlocksView(
                    blocks: comment.blocks,
                    highlightQuery: activeFindQuery
                )
                .padding(.leading, metrics.pt(30))
            }
        }
        .padding(isHighlighted ? metrics.pt(8) : 0)
        .background(
            isAnchorHighlighted
                ? Color.accentColor.opacity(0.11)
                : (isFindHighlighted ? Color.yellow.opacity(0.12) : Color.clear),
            in: RoundedRectangle(cornerRadius: metrics.pt(8), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(8), style: .continuous)
                .strokeBorder(
                    isAnchorHighlighted
                        ? Color.accentColor.opacity(0.65)
                        : (isFindHighlighted ? Color.orange.opacity(0.55) : Color.clear),
                    lineWidth: 1.5
                )
        )
        .animation(.easeInOut(duration: 0.25), value: isHighlighted)
        .contextMenu {
            if detailStore.canEditComment(comment) && !isEditingThis {
                Button("Edit Comment") {
                    beginEditingComment(comment)
                }
            }
            if let commentURL = commentBrowseURL(for: comment.id) {
                Button("Copy Link to Comment") {
                    copyToPasteboard(commentURL.absoluteString)
                }
            }
        }
    }

    private func beginEditingComment(_ comment: TicketComment) {
        editingCommentText = ADFMarkdownSerializer.markdown(from: comment.blocks)
        editingCommentID = comment.id
        isEditCommentFocused = true
    }

    private func cancelEditingComment() {
        editingCommentID = nil
        editingCommentText = ""
        isEditCommentFocused = false
    }

    private func saveEditedComment(_ comment: TicketComment) {
        let draft = editingCommentText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await detailStore.updateComment(key: ticketKey, commentId: comment.id, text: draft) {
                editingCommentID = nil
                editingCommentText = ""
                isEditCommentFocused = false
            }
        }
    }

    private var titleEditorView: some View {
        let isSaving = entry.updatingFieldIDs.contains("summary")
        let canSave = !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving

        return VStack(alignment: .trailing, spacing: metrics.pt(8)) {
            TextField("Ticket title", text: $draftTitle, axis: .vertical)
                .textFieldStyle(.plain)
                .font(metrics.title2)
                .lineLimit(1...4)
                .padding(.horizontal, metrics.pt(10))
                .padding(.vertical, metrics.pt(7))
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                )
                .focused($isTitleFocused)
                .onSubmit {
                    saveTitle()
                }
                .onExitCommand {
                    cancelEditingTitle()
                }

            HStack(spacing: metrics.pt(6)) {
                Text("Return to save · Esc to cancel")
                    .font(metrics.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") {
                    cancelEditingTitle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSaving)

                Button {
                    saveTitle()
                } label: {
                    if isSaving {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Saving…")
                        }
                    } else {
                        Text("Save")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canSave)
            }
        }
    }

    private func richTextEditorView(
        text: Binding<String>,
        placeholder: String,
        isSaving: Bool,
        focusBinding: FocusState<Bool>.Binding,
        onCancel: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: metrics.pt(8)) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: text)
                    .font(metrics.body)
                    .scrollContentBackground(.hidden)
                    .focused(focusBinding)
                    .padding(metrics.pt(6))
                    .frame(minHeight: metrics.pt(150), maxHeight: metrics.pt(420))
                    .onExitCommand {
                        onCancel()
                    }

                if text.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(metrics.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, metrics.pt(11))
                        .padding(.vertical, metrics.pt(7))
                        .allowsHitTesting(false)
                }
            }
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.5)
            )

            HStack(spacing: metrics.pt(8)) {
                Text("Markdown supported · ⌘↩ to save · Esc to cancel")
                    .font(metrics.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isSaving)

                Button(action: onSave) {
                    if isSaving {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Saving…")
                        }
                    } else {
                        Text("Save")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(isSaving)
            }
        }
    }

    private func beginEditingTitle() {
        draftTitle = summary
        isEditingTitle = true
        isTitleFocused = true
    }

    private func cancelEditingTitle() {
        isEditingTitle = false
        isTitleFocused = false
        draftTitle = summary
    }

    private func saveTitle() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == summary {
            cancelEditingTitle()
            return
        }
        Task {
            if await detailStore.updateSummary(key: ticketKey, summary: trimmed) {
                boardViewModel.applyExternalTicketEdit(key: ticketKey, summary: trimmed)
                if let loaded = detailStore.entry(for: ticketKey).detail {
                    onDetailLoaded(loaded)
                }
                isEditingTitle = false
                isTitleFocused = false
            }
        }
    }

    private func beginEditingDescription() {
        draftDescription = ADFMarkdownSerializer.markdown(from: entry.detail?.descriptionBlocks ?? [])
        isEditingDescription = true
        isDescriptionFocused = true
    }

    private func cancelEditingDescription() {
        isEditingDescription = false
        isDescriptionFocused = false
        draftDescription = ""
    }

    private func saveDescription() {
        let draft = draftDescription
        Task {
            if await detailStore.updateDescription(key: ticketKey, text: draft) {
                isEditingDescription = false
                isDescriptionFocused = false
                draftDescription = ""
            }
        }
    }

    private func beginEditingRichField(_ field: DynamicIssueField, blocks: [RichBlock]) {
        draftRichFieldText = ADFMarkdownSerializer.markdown(from: blocks)
        editingRichFieldID = field.id
        isRichFieldFocused = true
    }

    private func cancelEditingRichField() {
        editingRichFieldID = nil
        draftRichFieldText = ""
        isRichFieldFocused = false
    }

    private func saveRichField(_ fieldID: String) {
        let draft = draftRichFieldText
        Task {
            if await detailStore.updateRichTextField(key: ticketKey, fieldID: fieldID, text: draft) {
                editingRichFieldID = nil
                draftRichFieldText = ""
                isRichFieldFocused = false
            }
        }
    }

    private var commentComposer: some View {
        let canPost = !newCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !entry.isPostingComment
            && !hasActiveInlineEditor

        return VStack(alignment: .leading, spacing: metrics.pt(8)) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $newCommentText)
                    .font(metrics.body)
                    .scrollContentBackground(.hidden)
                    .focused($isCommentEditorFocused)
                    .padding(metrics.pt(6))
                    .frame(minHeight: metrics.pt(76), maxHeight: metrics.pt(180))

                if newCommentText.isEmpty {
                    Text("Add a comment…")
                        .font(metrics.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, metrics.pt(11))
                        .padding(.vertical, metrics.pt(7))
                        .allowsHitTesting(false)
                }
            }
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                    .strokeBorder(
                        isCommentEditorFocused
                            ? Color.accentColor.opacity(0.85)
                            : Color(nsColor: .separatorColor).opacity(0.6),
                        lineWidth: isCommentEditorFocused ? 1.5 : 1
                    )
            )

            HStack(spacing: metrics.pt(8)) {
                Text("Markdown supported · ⌘↩ to post")
                    .font(metrics.caption2)
                    .foregroundStyle(.tertiary)

                Spacer()

                if !newCommentText.isEmpty {
                    Button("Clear") {
                        newCommentText = ""
                    }
                    .buttonStyle(.borderless)
                    .font(metrics.callout)
                    .foregroundStyle(.secondary)
                    .disabled(entry.isPostingComment)
                }

                Button {
                    submitComment()
                } label: {
                    if entry.isPostingComment {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Posting…")
                        }
                    } else {
                        Text("Comment")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canPost)
            }
        }
    }

    private func submitComment() {
        let draft = newCommentText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await detailStore.addComment(key: ticketKey, text: draft) {
                newCommentText = ""
            }
        }
    }

    private var inspectorColumn: some View {
        let descriptors = allInspectorDescriptors
        let partitioned = inspectorLayoutStore.partition(descriptors)
        let visiblePinnedIDs = partitioned.pinned.map(\.id)

        return VStack(alignment: .leading, spacing: metrics.pt(14)) {
            VStack(alignment: .leading, spacing: metrics.pt(10)) {
                // Details header + layout reset menu
                HStack(spacing: metrics.pt(6)) {
                    Image(systemName: "info.circle")
                        .font(metrics.font(11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Details")
                        .font(metrics.font(12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if inspectorLayoutStore.hasCustomizedLayout {
                        Menu {
                            Button("Reset Default Field Order") {
                                inspectorLayoutStore.resetToDefaults()
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(metrics.font(11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: metrics.pt(20), height: metrics.pt(18))
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Details layout options")
                    }
                }

                // Status stays anchored at the top like Jira's sidebar (editable)
                if let status {
                    VStack(alignment: .leading, spacing: metrics.pt(4)) {
                        HStack(spacing: metrics.pt(6)) {
                            Text("Status")
                                .font(metrics.font(11, weight: .medium))
                                .foregroundStyle(.secondary)
                            if entry.updatingFieldIDs.contains("status") {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                        }

                        Button {
                            showStatusPopover = true
                        } label: {
                            HStack(spacing: metrics.pt(5)) {
                                StatusBadgeView(status: status)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(metrics.font(9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .opacity(isStatusHovered || showStatusPopover ? 1 : 0.45)
                            }
                            .padding(.vertical, metrics.pt(2))
                            .padding(.horizontal, metrics.pt(3))
                            .background(
                                (isStatusHovered || showStatusPopover) ? Color.primary.opacity(0.06) : Color.clear,
                                in: RoundedRectangle(cornerRadius: metrics.pt(6))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isStatusHovered = $0 }
                        .popover(isPresented: $showStatusPopover, arrowEdge: .leading) {
                            StatusEditorPopover(
                                currentStatusName: status.name,
                                fetchTransitions: {
                                    try await boardViewModel.fetchTransitions(for: ticketKey)
                                },
                                onSelect: { transition in
                                    Task {
                                        if await detailStore.updateStatus(key: ticketKey, transition: transition) {
                                            boardViewModel.applyExternalTicketEdit(
                                                key: ticketKey,
                                                status: transition.toStatus
                                            )
                                        }
                                    }
                                }
                            )
                        }
                    }
                    Divider()
                }

                // 1. Pinned fields (always visible in user's exact drag/menu order, even when empty)
                VStack(alignment: .leading, spacing: metrics.pt(6)) {
                    ForEach(Array(partitioned.pinned.enumerated()), id: \.element.id) { index, field in
                        inspectorFieldRow(
                            field: field,
                            isPinned: true,
                            canMoveUp: index > 0,
                            canMoveDown: index < partitioned.pinned.count - 1,
                            isDropTarget: dropTargetFieldID == field.id && draggedFieldID != field.id,
                            descriptors: descriptors,
                            visiblePinnedIDs: visiblePinnedIDs
                        )
                        .draggable(field.id) {
                            Text(field.name)
                                .font(metrics.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                                .onAppear { draggedFieldID = field.id }
                        }
                        .dropDestination(for: String.self) { items, _ in
                            defer {
                                draggedFieldID = nil
                                dropTargetFieldID = nil
                            }
                            guard let sourceID = items.first, sourceID != field.id else { return false }
                            withAnimation(.easeInOut(duration: 0.15)) {
                                inspectorLayoutStore.move(
                                    fromID: sourceID,
                                    toID: field.id,
                                    availableFields: descriptors
                                )
                            }
                            return true
                        } isTargeted: { targeted in
                            if targeted {
                                dropTargetFieldID = field.id
                            } else if dropTargetFieldID == field.id {
                                dropTargetFieldID = nil
                            }
                        }
                    }
                }

                // 2. Other populated (unpinned) fields — visible with one-click Pin & Edit
                if !partitioned.otherPopulated.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: metrics.pt(6)) {
                        ForEach(partitioned.otherPopulated) { field in
                            inspectorFieldRow(
                                field: field,
                                isPinned: false,
                                canMoveUp: false,
                                canMoveDown: false,
                                isDropTarget: false,
                                descriptors: descriptors,
                                visiblePinnedIDs: visiblePinnedIDs
                            )
                        }
                    }
                }

                // 3. Created / Updated timestamps
                if entry.detail?.created != nil || entry.detail?.updated != nil {
                    Divider()
                    VStack(alignment: .leading, spacing: metrics.pt(8)) {
                        if let created = entry.detail?.created {
                            VStack(alignment: .leading, spacing: metrics.pt(2)) {
                                Text("Created")
                                    .font(metrics.font(11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Text(created.formatted(date: .abbreviated, time: .shortened))
                                    .font(metrics.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let updated = entry.detail?.updated {
                            VStack(alignment: .leading, spacing: metrics.pt(2)) {
                                Text("Updated")
                                    .font(metrics.font(11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Text(updated.formatted(date: .abbreviated, time: .shortened))
                                    .font(metrics.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // 4. "Show more details" / "Show less details" (matching Jira web)
                if !partitioned.moreEmpty.isEmpty {
                    Divider()
                    if showMoreDetails {
                        VStack(alignment: .leading, spacing: metrics.pt(6)) {
                            ForEach(partitioned.moreEmpty) { field in
                                inspectorFieldRow(
                                    field: field,
                                    isPinned: false,
                                    canMoveUp: false,
                                    canMoveDown: false,
                                    isDropTarget: false,
                                    descriptors: descriptors,
                                    visiblePinnedIDs: visiblePinnedIDs
                                )
                            }
                        }
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showMoreDetails.toggle()
                        }
                    } label: {
                        HStack(spacing: metrics.pt(4)) {
                            Text(showMoreDetails ? "Show less details" : "Show more details (\(partitioned.moreEmpty.count))")
                                .font(metrics.font(11.5, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.vertical, metrics.pt(2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(metrics.pt(14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )

            // Development section (Pull Requests) below Details
            if entry.detail != nil {
                developmentCard
                    .id("development-section")
            }
        }
    }

    private var developmentCard: some View {
        let pullRequests = entry.detail?.pullRequests ?? []

        return VStack(alignment: .leading, spacing: metrics.pt(10)) {
            HStack(spacing: metrics.pt(6)) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(metrics.font(11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Development")
                    .font(metrics.font(12, weight: .semibold))
                    .foregroundStyle(.secondary)
                if !pullRequests.isEmpty {
                    Text("\(pullRequests.count)")
                        .font(metrics.font(10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, metrics.pt(6))
                        .padding(.vertical, metrics.pt(1))
                        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.35), in: Capsule())
                }
                Spacer()
            }

            if pullRequests.isEmpty {
                Text("No pull requests linked.")
                    .font(metrics.callout)
                    .foregroundStyle(.tertiary)
            } else {
                VStack(alignment: .leading, spacing: metrics.pt(8)) {
                    ForEach(pullRequests) { pr in
                        PullRequestRowView(
                            pr: pr,
                            onCopyLink: { copyToPasteboard(pr.url.absoluteString) },
                            onCopyBranch: pr.sourceBranch.map { branch in
                                { copyToPasteboard(branch) }
                            }
                        )
                    }
                }
            }
        }
        .padding(metrics.pt(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

    private func isFieldEditable(_ field: InspectorFieldDescriptor) -> Bool {
        switch field.id {
        case InspectorBuiltinFieldID.priority,
             InspectorBuiltinFieldID.labels,
             InspectorBuiltinFieldID.assignee,
             InspectorBuiltinFieldID.reporter,
             InspectorBuiltinFieldID.storyPoints:
            return true
        default:
            return dynamicFieldsByID[field.id]?.isEditable == true
        }
    }

    private func inspectorFieldRow(
        field: InspectorFieldDescriptor,
        isPinned: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool,
        isDropTarget: Bool,
        descriptors: [InspectorFieldDescriptor],
        visiblePinnedIDs: [String]
    ) -> some View {
        let editable = isFieldEditable(field)
        let isPresentingBinding = Binding<Bool>(
            get: { activeEditorFieldID == field.id },
            set: { isPresented in
                if !isPresented && activeEditorFieldID == field.id {
                    activeEditorFieldID = nil
                }
            }
        )

        return InspectorFieldRowView(
            field: field,
            isPinned: isPinned,
            isEditable: editable,
            isUpdating: entry.updatingFieldIDs.contains(field.id),
            canMoveUp: canMoveUp,
            canMoveDown: canMoveDown,
            isDropTarget: isDropTarget,
            onEdit: editable ? { activeEditorFieldID = field.id } : nil,
            onPinToggle: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isPinned {
                        inspectorLayoutStore.unpin(field.id, availableFields: descriptors)
                    } else {
                        inspectorLayoutStore.pin(field.id, availableFields: descriptors)
                    }
                }
            },
            onMoveUp: {
                inspectorLayoutStore.moveUp(
                    field.id,
                    visiblePinnedIDs: visiblePinnedIDs,
                    availableFields: descriptors
                )
            },
            onMoveDown: {
                inspectorLayoutStore.moveDown(
                    field.id,
                    visiblePinnedIDs: visiblePinnedIDs,
                    availableFields: descriptors
                )
            },
            onMoveToTop: {
                inspectorLayoutStore.moveToTop(field.id, availableFields: descriptors)
            }
        ) {
            inspectorValueView(for: field)
        }
        .popover(isPresented: isPresentingBinding, arrowEdge: .leading) {
            editorPopover(for: field)
        }
    }

    @ViewBuilder
    private func editorPopover(for field: InspectorFieldDescriptor) -> some View {
        let boardAssignees = boardViewModel.availableAssignees.map(\.assignee)
        let resolvedEstimationField = estimationFieldId ?? JiraClient.fallbackEstimationFieldId

        switch field.id {
        case InspectorBuiltinFieldID.priority:
            PriorityEditorPopover(
                currentPriorityName: priorityName,
                priorities: boardViewModel.availablePriorities,
                onSelect: { priority in
                    Task {
                        if await detailStore.updatePriority(key: ticketKey, priority: priority) {
                            boardViewModel.applyExternalTicketEdit(
                                key: ticketKey,
                                priorityName: .some(priority.name)
                            )
                        }
                    }
                }
            )

        case InspectorBuiltinFieldID.labels:
            LabelsEditorPopover(
                currentLabels: labels,
                searchLabels: { query in
                    try await boardViewModel.searchLabels(query: query)
                },
                onSave: { newLabels in
                    Task {
                        await detailStore.updateLabels(key: ticketKey, labels: newLabels)
                    }
                }
            )

        case InspectorBuiltinFieldID.assignee:
            AssigneeEditorPopover(
                currentAssignee: assignee,
                boardAssignees: boardAssignees,
                searchRemoteUsers: { query in
                    try await boardViewModel.searchAssignableUsers(query: query)
                },
                onSelect: { person in
                    Task {
                        if await detailStore.updateAssignee(key: ticketKey, assignee: person) {
                            boardViewModel.applyExternalTicketEdit(
                                key: ticketKey,
                                assignee: .some(person)
                            )
                        }
                    }
                }
            )

        case InspectorBuiltinFieldID.reporter:
            AssigneeEditorPopover(
                currentAssignee: reporter,
                boardAssignees: boardAssignees,
                searchRemoteUsers: { query in
                    try await boardViewModel.searchAssignableUsers(query: query)
                },
                onSelect: { person in
                    Task {
                        await detailStore.updateReporter(key: ticketKey, reporter: person)
                    }
                }
            )

        case InspectorBuiltinFieldID.storyPoints:
            StoryPointsEditorPopover(
                currentPoints: entry.detail?.storyPoints ?? entry.preview?.storyPoints,
                onSave: { points in
                    Task {
                        if await detailStore.updateStoryPoints(
                            key: ticketKey,
                            points: points,
                            estimationFieldId: resolvedEstimationField
                        ) {
                            boardViewModel.applyExternalTicketEdit(
                                key: ticketKey,
                                storyPoints: .some(points)
                            )
                        }
                    }
                }
            )

        default:
            if let dynamicField = dynamicFieldsByID[field.id] {
                dynamicEditorPopover(for: dynamicField, boardAssignees: boardAssignees)
            }
        }
    }

    @ViewBuilder
    private func dynamicEditorPopover(
        for field: DynamicIssueField,
        boardAssignees: [Assignee]
    ) -> some View {
        switch field.editKind {
        case .singleOption(let isNumericID):
            SingleOptionEditorPopover(
                title: field.name,
                options: field.allowedOptions,
                selectedID: field.selectedOptionIDs.first,
                onSelect: { chosen in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .singleOption(option: chosen, isNumericID: isNumericID)
                        )
                    }
                }
            )

        case .multiOption:
            MultiOptionEditorPopover(
                title: field.name,
                options: field.allowedOptions,
                initialSelectedIDs: field.selectedOptionIDs,
                onSave: { chosen in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .multiOption(options: chosen)
                        )
                    }
                }
            )

        case .cascadingOption:
            CascadingOptionEditorPopover(
                title: field.name,
                options: field.allowedOptions,
                initialParentID: field.selectedOptionIDs.first,
                initialChildID: field.selectedChildOptionID,
                onSave: { parent, child in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .cascadingOption(parent: parent, child: child)
                        )
                    }
                }
            )

        case .date:
            let currentISO: String? = {
                if case .date(let iso) = field.value { return iso }
                return nil
            }()
            DateFieldEditorPopover(
                title: field.name,
                currentISODate: currentISO,
                onSave: { newISO in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .date(newISO)
                        )
                    }
                }
            )

        case .sprint:
            let currentSprintID = field.selectedOptionIDs.first.flatMap(Int.init)
            SprintEditorPopover(
                currentSprintID: currentSprintID,
                sprints: boardViewModel.availableSprints,
                onSelect: { sprint in
                    Task {
                        if await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .sprint(sprint)
                        ) {
                            await boardViewModel.refresh()
                        }
                    }
                }
            )

        case .user:
            let currentUser: Assignee? = {
                if case .user(let u) = field.value { return u }
                return nil
            }()
            AssigneeEditorPopover(
                currentAssignee: currentUser,
                boardAssignees: boardAssignees,
                searchRemoteUsers: { query in
                    try await boardViewModel.searchAssignableUsers(query: query)
                },
                onSelect: { person in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .user(person)
                        )
                    }
                }
            )

        case .number:
            let currentText: String? = {
                if case .text(let s) = field.value { return s }
                return nil
            }()
            NumberFieldEditorPopover(
                title: field.name,
                currentText: currentText,
                onSave: { num in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .number(num)
                        )
                    }
                }
            )

        case .text:
            let currentText: String? = {
                if case .text(let s) = field.value { return s }
                return nil
            }()
            TextFieldEditorPopover(
                title: field.name,
                currentText: currentText,
                onSave: { str in
                    Task {
                        await detailStore.updateDynamicField(
                            key: ticketKey,
                            fieldID: field.id,
                            payload: .text(str)
                        )
                    }
                }
            )

        case .readOnly:
            EmptyView()
        }
    }

    @ViewBuilder
    private func inspectorValueView(for field: InspectorFieldDescriptor) -> some View {
        switch field.id {
        case InspectorBuiltinFieldID.priority:
            if let priorityName {
                HStack(spacing: metrics.pt(6)) {
                    PriorityIconView(priorityName: priorityName, showsHoverTooltip: false)
                    Text(priorityName)
                        .font(metrics.callout)
                }
            } else {
                Text("None")
                    .font(metrics.callout)
                    .foregroundStyle(.tertiary)
            }

        case InspectorBuiltinFieldID.labels:
            if !labels.isEmpty {
                LabelWrapView(labels: labels)
            } else {
                Text("None")
                    .font(metrics.callout)
                    .foregroundStyle(.tertiary)
            }

        case InspectorBuiltinFieldID.assignee:
            HStack(spacing: metrics.pt(7)) {
                AvatarView(assignee: assignee, size: metrics.pt(20))
                Text(assignee?.displayName ?? "Unassigned")
                    .font(metrics.callout)
                    .foregroundStyle(assignee == nil ? .tertiary : .primary)
                    .lineLimit(1)
            }

        case InspectorBuiltinFieldID.reporter:
            if let reporter {
                HStack(spacing: metrics.pt(7)) {
                    AvatarView(assignee: reporter, size: metrics.pt(20))
                    Text(reporter.displayName)
                        .font(metrics.callout)
                        .lineLimit(1)
                }
            } else {
                Text("None")
                    .font(metrics.callout)
                    .foregroundStyle(.tertiary)
            }

        case InspectorBuiltinFieldID.storyPoints:
            StoryPointsBadgeView(formattedPoints: formattedStoryPoints)

        default:
            dynamicFieldValueView(dynamicFieldsByID[field.id]?.value)
        }
    }

    @ViewBuilder
    private func dynamicFieldValueView(_ value: DynamicFieldValue?) -> some View {
        switch value {
        case .text(let str):
            if let url = URL(string: str),
               let scheme = url.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               url.host != nil
            {
                let linkText = (try? AttributedString(markdown: "[\(str)](\(str))")) ?? AttributedString(str)
                Text(linkText)
                    .font(metrics.callout)
                    .textSelection(.enabled)
            } else {
                Text(str)
                    .font(metrics.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        case .tags(let tags):
            LabelWrapView(labels: tags)
        case .date(let isoDate):
            Text(Self.formatISODate(isoDate))
                .font(metrics.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        case .user(let person):
            HStack(spacing: metrics.pt(7)) {
                AvatarView(assignee: person, size: metrics.pt(20))
                Text(person.displayName)
                    .font(metrics.callout)
                    .lineLimit(1)
            }
        case .richText, nil:
            Text("None")
                .font(metrics.callout)
                .foregroundStyle(.tertiary)
        }
    }

    private static func formatISODate(_ isoDate: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        if let date = parser.date(from: isoDate) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return isoDate
    }

    private func detailCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        detailCard(title: title, systemImage: systemImage, headerTrailing: { EmptyView() }, content: content)
    }

    private func detailCard<HeaderTrailing: View, Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder headerTrailing: () -> HeaderTrailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
            HStack(spacing: metrics.pt(6)) {
                Image(systemName: systemImage)
                    .font(metrics.font(11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(metrics.font(12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                headerTrailing()
            }

            content()
        }
        .padding(metrics.pt(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

    private func linkedWorkItemsCard(_ linkedIssues: [LinkedIssue]) -> some View {
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isLinkedItemsExpanded.toggle()
                }
            } label: {
                HStack(spacing: metrics.pt(6)) {
                    Image(systemName: isLinkedItemsExpanded ? "chevron.down" : "chevron.right")
                        .font(metrics.font(10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: metrics.pt(12))
                    Image(systemName: "link")
                        .font(metrics.font(11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Linked work items (\(linkedIssues.count))")
                        .font(metrics.font(12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isLinkedItemsExpanded {
                VStack(spacing: 0) {
                    // Table header
                    HStack(spacing: metrics.pt(10)) {
                        Text("Relationship")
                            .frame(width: metrics.pt(92), alignment: .leading)
                        Text("Work")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Priority")
                            .frame(width: metrics.pt(78), alignment: .leading)
                        Text("Assignee")
                            .frame(width: metrics.pt(122), alignment: .leading)
                        Text("Status")
                            .frame(width: metrics.pt(92), alignment: .trailing)
                    }
                    .font(metrics.font(11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, metrics.pt(10))
                    .padding(.vertical, metrics.pt(7))
                    .background(Color(nsColor: .quaternaryLabelColor).opacity(0.18))

                    Divider()

                    ForEach(Array(linkedIssues.enumerated()), id: \.element.id) { index, item in
                        LinkedIssueRowView(
                            item: item,
                            browseURL: relatedBrowseURL(forKey: item.key),
                            highlightQuery: activeFindQuery,
                            isFindActive: activeFindMatch?.scrollTargetID == "linked-\(item.id)",
                            onOpen: {
                                onOpenRelatedTicket(item.key, item.summary, item.issueTypeName, nil)
                            },
                            onCopyKey: {
                                copyToPasteboard(item.key)
                            }
                        )
                        .id("linked-\(item.id)")

                        if index < linkedIssues.count - 1 {
                            Divider()
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
            }
        }
        .padding(metrics.pt(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(10), style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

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
        guard let request = pendingCommentFocus,
              request.ticketKey.caseInsensitiveCompare(ticketKey) == .orderedSame
        else {
            return
        }

        if let comments = entry.detail?.comments,
           comments.contains(where: { $0.id == request.commentID })
        {
            let targetID = request.commentID
            onConsumeCommentFocus()

            highlightClearTask?.cancel()
            highlightClearTask = Task { @MainActor in
                // Allow SwiftUI a brief layout pass before scrolling so the target comment frame exists.
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("comment-\(targetID)", anchor: .center)
                }
                highlightedCommentID = targetID
                try? await Task.sleep(for: .seconds(2.6))
                guard !Task.isCancelled else { return }
                if highlightedCommentID == targetID {
                    highlightedCommentID = nil
                }
            }
        } else if detailStore.hasRefreshedThisSession(ticketKey) && entry.detail != nil && !entry.isLoading {
            // Finished loading fresh detail and the anchored comment wasn't found; jump to comments section.
            onConsumeCommentFocus()
            withAnimation(.easeInOut(duration: 0.2)) {
                scrollProxy.scrollTo("comments-section", anchor: .top)
            }
        }
    }

    private func ticketFindBar(scrollProxy: ScrollViewProxy) -> some View {
        let matches = findMatches
        let matchCount = matches.count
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
        currentFindMatchIndex = 0
    }

    private func stepFindMatch(delta: Int, scrollProxy: ScrollViewProxy) {
        let count = findMatches.count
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

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct PullRequestRowView: View {
    let pr: DevelopmentPullRequest
    let onCopyLink: () -> Void
    let onCopyBranch: (() -> Void)?

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var statusColor: Color {
        switch pr.status {
        case .merged: return .green
        case .open: return .blue
        case .declined: return .red
        case .unknown: return .secondary
        }
    }

    private var statusSymbol: String {
        switch pr.status {
        case .merged: return "arrow.triangle.merge"
        case .open: return "arrow.triangle.branch"
        case .declined: return "xmark.circle"
        case .unknown: return "arrow.triangle.branch"
        }
    }

    var body: some View {
        Button {
            if JiraConfig.isAllowedExternalURL(pr.url) {
                NSWorkspace.shared.open(pr.url)
            }
        } label: {
            VStack(alignment: .leading, spacing: metrics.pt(6)) {
                HStack(alignment: .top, spacing: metrics.pt(6)) {
                    Image(systemName: statusSymbol)
                        .font(metrics.font(12, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .padding(.top, metrics.pt(1))

                    VStack(alignment: .leading, spacing: metrics.pt(3)) {
                        HStack(alignment: .firstTextBaseline, spacing: metrics.pt(4)) {
                            Text(pr.id)
                                .font(metrics.mono(11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text(pr.status.displayLabel)
                                .font(metrics.font(10, weight: .semibold))
                                .foregroundStyle(statusColor)
                                .padding(.horizontal, metrics.pt(6))
                                .padding(.vertical, metrics.pt(1.5))
                                .background(statusColor.opacity(0.14), in: Capsule())
                        }

                        Text(pr.title)
                            .font(metrics.font(12, weight: .medium))
                            .foregroundStyle(.primary)
                            .underline(isHovered)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }

                if let repo = pr.repositoryName, !repo.isEmpty {
                    HStack(spacing: metrics.pt(5)) {
                        Image(systemName: "shippingbox")
                            .font(metrics.font(10))
                            .foregroundStyle(.tertiary)
                        Text(repo)
                            .font(metrics.font(10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right.square")
                            .font(metrics.font(10.5))
                            .foregroundStyle(isHovered ? Color.accentColor : .secondary)
                    }
                }

                if let source = pr.sourceBranch, !source.isEmpty {
                    HStack(spacing: metrics.pt(4)) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(metrics.font(9.5))
                            .foregroundStyle(.tertiary)
                        Text(branchLabel(source: source, destination: pr.destinationBranch))
                            .font(metrics.mono(10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if pr.authorName != nil || pr.lastUpdated != nil || pr.totalReviewerCount > 0 {
                    HStack(spacing: metrics.pt(5)) {
                        if let author = pr.authorName {
                            AvatarView(
                                assignee: Assignee(displayName: author, avatarURL: pr.authorAvatarURL),
                                size: metrics.pt(15)
                            )
                            Text(author)
                                .font(metrics.font(10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if pr.totalReviewerCount > 0 {
                            Text("· \(pr.approvedReviewerCount)/\(pr.totalReviewerCount) approved")
                                .font(metrics.font(10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(metrics.pt(9))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovered ? Color.primary.opacity(0.07) : Color(nsColor: .textBackgroundColor).opacity(0.65),
                in: RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                    .strokeBorder(
                        isHovered ? Color.accentColor.opacity(0.45) : Color(nsColor: .separatorColor).opacity(0.55),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Open \(pr.id) in browser (\(pr.url.absoluteString))")
        .contextMenu {
            if JiraConfig.isAllowedExternalURL(pr.url) {
                Button("Open Pull Request in Browser") {
                    NSWorkspace.shared.open(pr.url)
                }
            }
            Button("Copy PR Link", action: onCopyLink)
            if let onCopyBranch {
                Button("Copy Source Branch", action: onCopyBranch)
            }
        }
    }

    private func branchLabel(source: String, destination: String?) -> String {
        if let destination, !destination.isEmpty {
            return "\(source) → \(destination)"
        }
        return source
    }
}

private struct LinkedIssueRowView: View {
    let item: LinkedIssue
    let browseURL: URL?
    let highlightQuery: String
    let isFindActive: Bool
    let onOpen: () -> Void
    let onCopyKey: () -> Void

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: metrics.pt(10)) {
                Text(item.relationship)
                    .font(metrics.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: metrics.pt(92), alignment: .leading)

                HStack(spacing: metrics.pt(6)) {
                    IssueTypeIconView(
                        issueTypeName: item.issueTypeName,
                        size: metrics.pt(14),
                        showsHoverTooltip: false
                    )
                    Text(item.key)
                        .font(metrics.mono(11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .underline(isHovered)
                        .fixedSize()
                    if !item.summary.isEmpty {
                        highlightedPlainText(item.summary, query: highlightQuery)
                            .font(metrics.callout)
                            .foregroundStyle(item.status.category == .done ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: metrics.pt(5)) {
                    if let priorityName = item.priorityName {
                        PriorityIconView(priorityName: priorityName, showsHoverTooltip: false)
                        Text(priorityName)
                            .font(metrics.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } else {
                        Text("—")
                            .font(metrics.callout)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: metrics.pt(78), alignment: .leading)

                HStack(spacing: metrics.pt(6)) {
                    if let assignee = item.assignee {
                        AvatarView(assignee: assignee, size: metrics.pt(18))
                        Text(assignee.displayName)
                            .font(metrics.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        AvatarView(assignee: nil, size: metrics.pt(18))
                        Text("Unassigned")
                            .font(metrics.callout)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .frame(width: metrics.pt(122), alignment: .leading)

                HStack {
                    Spacer(minLength: 0)
                    StatusBadgeView(status: item.status)
                }
                .frame(width: metrics.pt(92), alignment: .trailing)
            }
            .padding(.horizontal, metrics.pt(10))
            .padding(.vertical, metrics.pt(8))
            .background(
                isFindActive
                    ? Color.yellow.opacity(0.16)
                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(item.key): \(item.summary)")
        .contextMenu {
            Button("Open in New Tab", action: onOpen)
            Button("Copy Key", action: onCopyKey)
            if let browseURL, JiraConfig.isAllowedExternalURL(browseURL) {
                Button("Open in Browser") {
                    NSWorkspace.shared.open(browseURL)
                }
            }
        }
    }
}

private struct InspectorFieldRowView<ValueContent: View>: View {
    let field: InspectorFieldDescriptor
    let isPinned: Bool
    let isEditable: Bool
    let isUpdating: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isDropTarget: Bool
    let onEdit: (() -> Void)?
    let onPinToggle: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onMoveToTop: () -> Void
    @ViewBuilder let valueContent: () -> ValueContent

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(3)) {
            HStack(spacing: metrics.pt(4)) {
                Text(field.name)
                    .font(metrics.font(11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if isUpdating {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer(minLength: 4)

                if isHovered {
                    if isPinned {
                        HStack(spacing: metrics.pt(4)) {
                            Image(systemName: "line.3.horizontal")
                                .font(metrics.font(9.5, weight: .medium))
                                .foregroundStyle(.tertiary)
                                .help("Drag to reorder")

                            Menu {
                                if let onEdit {
                                    Button("Edit \(field.name)…", action: onEdit)
                                    Divider()
                                }
                                Button("Move Up", action: onMoveUp)
                                    .disabled(!canMoveUp)
                                Button("Move Down", action: onMoveDown)
                                    .disabled(!canMoveDown)
                                Button("Move to Top", action: onMoveToTop)
                                    .disabled(!canMoveUp)
                                Divider()
                                Button("Unpin Field", action: onPinToggle)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(metrics.font(10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: metrics.pt(18), height: metrics.pt(14))
                                    .contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Reorder or unpin \(field.name)")
                        }
                    } else {
                        Button(action: onPinToggle) {
                            Image(systemName: "pin")
                                .font(metrics.font(10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: metrics.pt(18), height: metrics.pt(14))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Pin \(field.name) to Details")
                    }
                }
            }

            if let onEdit {
                Button(action: onEdit) {
                    HStack(spacing: metrics.pt(6)) {
                        valueContent()
                        Spacer(minLength: 0)
                        if isHovered {
                            Image(systemName: "pencil")
                                .font(metrics.font(9.5, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to edit \(field.name)")
            } else {
                valueContent()
            }
        }
        .padding(.horizontal, metrics.pt(6))
        .padding(.vertical, metrics.pt(4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isHovered ? Color.primary.opacity(0.05) : Color.clear,
            in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
        )
        .overlay(alignment: .top) {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            if let onEdit {
                Button("Edit \(field.name)…", action: onEdit)
                Divider()
            }
            if isPinned {
                Button("Move Up", action: onMoveUp)
                    .disabled(!canMoveUp)
                Button("Move Down", action: onMoveDown)
                    .disabled(!canMoveDown)
                Button("Move to Top", action: onMoveToTop)
                    .disabled(!canMoveUp)
                Divider()
                Button("Unpin Field", action: onPinToggle)
            } else {
                Button("Pin to Details", action: onPinToggle)
            }
        }
    }
}

private struct LabelWrapView: View {
    let labels: [String]
    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(5)) {
            ForEach(labels, id: \.self) { label in
                Text(label)
                    .font(metrics.font(11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, metrics.pt(7))
                    .padding(.vertical, metrics.pt(2))
                    .background(Color(nsColor: .quaternaryLabelColor).opacity(0.35), in: Capsule())
            }
        }
    }
}

private func applyFindHighlight(to attributed: inout AttributedString, query: String) {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return }
    var searchStart = attributed.startIndex
    while searchStart < attributed.endIndex,
          let range = attributed[searchStart..<attributed.endIndex].range(
              of: needle,
              options: [.caseInsensitive, .diacriticInsensitive]
          )
    {
        attributed[range].backgroundColor = Color.yellow.opacity(0.42)
        attributed[range].foregroundColor = Color.primary
        searchStart = range.upperBound
    }
}

private func highlightedPlainText(_ source: String, query: String) -> Text {
    guard !query.isEmpty else { return Text(source) }
    var attributed = AttributedString(source)
    applyFindHighlight(to: &attributed, query: query)
    return Text(attributed)
}

private struct RichBlocksView: View {
    let blocks: [RichBlock]
    var highlightQuery: String = ""
    var blockIDPrefix: String? = nil
    var activeScrollTargetID: String? = nil
    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
            ForEach(blocks) { block in
                let targetID = blockIDPrefix.map { "\($0)-\(block.id)" }
                let isActiveBlock = targetID != nil && targetID == activeScrollTargetID
                blockView(block)
                    .padding(isActiveBlock ? metrics.pt(4) : 0)
                    .background(
                        isActiveBlock ? Color.yellow.opacity(0.1) : Color.clear,
                        in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                    )
                    .id(targetID ?? block.id)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: RichBlock) -> some View {
        switch block {
        case .heading(_, let level, let markdown):
            markdownText(markdown)
                .font(headingFont(level: level))
                .padding(.top, metrics.pt(4))

        case .paragraph(_, let markdown):
            markdownText(markdown)
                .font(metrics.body)
                .fixedSize(horizontal: false, vertical: true)

        case .bulletList(_, let items):
            VStack(alignment: .leading, spacing: metrics.pt(5)) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: metrics.pt(8)) {
                        Text("•")
                            .font(metrics.body)
                            .foregroundStyle(.secondary)
                        markdownText(item)
                            .font(metrics.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, metrics.pt(4))

        case .orderedList(_, let items):
            VStack(alignment: .leading, spacing: metrics.pt(5)) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .top, spacing: metrics.pt(8)) {
                        Text("\(idx + 1).")
                            .font(metrics.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                        markdownText(item)
                            .font(metrics.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, metrics.pt(4))

        case .codeBlock(_, let language, let code):
            VStack(alignment: .leading, spacing: metrics.pt(4)) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(metrics.font(10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    highlightedPlainText(code, query: highlightQuery)
                        .font(metrics.mono(12))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(metrics.pt(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: metrics.pt(6)))
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(6))
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
            )

        case .blockquote(_, let markdown):
            HStack(spacing: metrics.pt(10)) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 3)
                markdownText(markdown)
                    .font(metrics.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, metrics.pt(2))

        case .panel(_, let panelType, let nested):
            VStack(alignment: .leading, spacing: metrics.pt(6)) {
                ForEach(nested) { inner in
                    AnyView(blockView(inner))
                }
            }
            .padding(metrics.pt(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panelTint(panelType).opacity(0.1), in: RoundedRectangle(cornerRadius: metrics.pt(8)))
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(8))
                    .strokeBorder(panelTint(panelType).opacity(0.28), lineWidth: 1)
            )

        case .rule:
            Divider()
                .padding(.vertical, metrics.pt(2))

        case .table(_, let rows):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    HStack(alignment: .top, spacing: metrics.pt(12)) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            markdownText(cell)
                                .font(rowIdx == 0 ? metrics.font(12, weight: .semibold) : metrics.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, metrics.pt(8))
                    .padding(.vertical, metrics.pt(6))
                    .background(rowIdx == 0 ? Color(nsColor: .quaternaryLabelColor).opacity(0.2) : Color.clear)

                    if rowIdx < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: metrics.pt(6)))
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(6))
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
            )
        }
    }

    private func markdownText(_ source: String) -> Text {
        let linkified = ADFParser.linkifyBareURLs(source)
        if var attributed = try? AttributedString(
            markdown: linkified,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            applyFindHighlight(to: &attributed, query: highlightQuery)
            return Text(attributed)
        }
        return highlightedPlainText(source, query: highlightQuery)
    }

    private func headingFont(level: Int) -> Font {
        switch level {
        case 1: return metrics.font(17, weight: .bold)
        case 2: return metrics.font(15, weight: .bold)
        case 3: return metrics.font(13.5, weight: .semibold)
        default: return metrics.font(12.5, weight: .semibold)
        }
    }

    private func panelTint(_ type: String) -> Color {
        switch type.lowercased() {
        case "warning": return .orange
        case "error": return .red
        case "success": return .green
        case "note": return .purple
        default: return .blue
        }
    }
}
