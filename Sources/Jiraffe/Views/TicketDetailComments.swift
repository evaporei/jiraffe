import AppKit
import JiraffeCore
import SwiftUI

// MARK: - Comments Section (Threaded Tree + Progressive Batching + Isolated Composer & Row Editors)

struct TicketCommentsSectionView: View {
    private static let initialBatchSize = 10
    private static let batchStepSize = 12
    private static let maxVisualDepth = 4

    let ticketKey: String
    let tabController: TicketTabController
    let hasLoadedDetail: Bool
    let commentThreadItems: [CommentThreadItem]
    let isPostingComment: Bool
    let replyingToCommentIDs: Set<String>
    let updatingCommentIDs: Set<String>
    let highlightedCommentID: String?
    let hasPendingCommentFocus: Bool
    let activeFindQuery: String
    let activeFindScrollTargetID: String?
    @Binding var activeInlineEditorCount: Int
    let canEditComment: (TicketComment) -> Bool
    let commentBrowseURL: (String) -> URL?
    let onAddComment: (String) async -> Bool
    let onReplyComment: (String, String) async -> Bool
    let onUpdateComment: (String, String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var visibleCommentCount: Int = TicketCommentsSectionView.initialBatchSize

    private var forceShowAll: Bool {
        !activeFindQuery.isEmpty || highlightedCommentID != nil || hasPendingCommentFocus
    }

    var body: some View {
        let totalCount = commentThreadItems.count
        let effectiveCount = forceShowAll ? totalCount : min(totalCount, visibleCommentCount)
        let displayedItems = effectiveCount < totalCount
            ? Array(commentThreadItems.prefix(effectiveCount))
            : commentThreadItems
        let remainingCount = max(0, totalCount - displayedItems.count)
        let firstID = displayedItems.first?.id

        TicketDetailCard(title: "Comments (\(totalCount))", systemImage: "bubble.left.and.bubble.right") {
            VStack(alignment: .leading, spacing: metrics.pt(14)) {
                TicketCommentComposerView(
                    isPostingComment: isPostingComment,
                    isBlockedByInlineEditor: activeInlineEditorCount > 0,
                    onSubmit: onAddComment
                )

                if commentThreadItems.isEmpty {
                    if hasLoadedDetail {
                        Divider()
                        Text("No comments yet.")
                            .font(metrics.callout)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Divider()

                    // Mount threaded comments progressively in small batches inside a VStack so frame 1 stays
                    // non-blocking without hitting macOS ScrollView + clipped LazyVStack height glitches.
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(displayedItems) { item in
                            let comment = item.comment
                            if item.isRoot && item.id != firstID {
                                Divider()
                                    .padding(.vertical, metrics.pt(14))
                            }

                            TicketCommentRowView(
                                comment: comment,
                                depth: item.depth,
                                maxVisualDepth: Self.maxVisualDepth,
                                canEdit: canEditComment(comment),
                                isSaving: updatingCommentIDs.contains(comment.id),
                                isPostingReply: replyingToCommentIDs.contains(comment.id),
                                isAnchorHighlighted: highlightedCommentID == comment.id,
                                isFindHighlighted: activeFindScrollTargetID == "comment-\(comment.id)",
                                activeFindQuery: activeFindQuery,
                                commentURL: commentBrowseURL(comment.id),
                                activeInlineEditorCount: $activeInlineEditorCount,
                                onReply: { draft in
                                    let ok = await onReplyComment(comment.id, draft)
                                    if ok && visibleCommentCount < commentThreadItems.count + 1 {
                                        visibleCommentCount = max(visibleCommentCount + 1, commentThreadItems.count + 1)
                                    }
                                    return ok
                                },
                                onSaveEdit: { draft in
                                    await onUpdateComment(comment.id, draft)
                                }
                            )
                            .id("comment-\(comment.id)")
                        }

                        if remainingCount > 0 {
                            HStack(spacing: metrics.pt(8)) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Loading \(remainingCount) more \(remainingCount == 1 ? "comment" : "comments")…")
                                    .font(metrics.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.top, metrics.pt(12))
                            .background {
                                CommentBatchProgressDriver(
                                    tabController: tabController,
                                    totalCount: totalCount,
                                    visibleCount: $visibleCommentCount,
                                    stepSize: Self.batchStepSize
                                )
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: forceShowAll) { _, shouldShowAll in
            if shouldShowAll && visibleCommentCount < totalCount {
                visibleCommentCount = totalCount
            }
        }
    }
}

/// Isolated zero-size helper that observes `tabController.isActive` ONLY while comments are still
/// streaming in, so switching between warm tabs never invalidates `TicketCommentsSectionView.body`.
private struct CommentBatchProgressDriver: View {
    let tabController: TicketTabController
    let totalCount: Int
    @Binding var visibleCount: Int
    let stepSize: Int

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: tabController.isActive) {
                guard tabController.isActive else { return }
                while visibleCount < totalCount {
                    try? await Task.sleep(for: .milliseconds(35))
                    guard !Task.isCancelled else { return }
                    visibleCount = min(totalCount, visibleCount + stepSize)
                }
            }
    }
}

// MARK: - Isolated Comment Composer

private struct TicketCommentComposerView: View {
    let isPostingComment: Bool
    let isBlockedByInlineEditor: Bool
    let onSubmit: (String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var newCommentText = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let canPost = !newCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isPostingComment
            && !isBlockedByInlineEditor

        VStack(alignment: .leading, spacing: metrics.pt(8)) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $newCommentText)
                    .font(metrics.body)
                    .scrollContentBackground(.hidden)
                    .focused($isFocused)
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
                        isFocused
                            ? Color.accentColor.opacity(0.85)
                            : Color(nsColor: .separatorColor).opacity(0.6),
                        lineWidth: isFocused ? 1.5 : 1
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
                    .disabled(isPostingComment)
                }

                Button {
                    submit()
                } label: {
                    if isPostingComment {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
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

    private func submit() {
        let draft = newCommentText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await onSubmit(draft) {
                newCommentText = ""
            }
        }
    }
}

// MARK: - Isolated Comment Row (Own Edit & Reply Draft State)

private struct TicketCommentRowView: View {
    let comment: TicketComment
    let depth: Int
    let maxVisualDepth: Int
    let canEdit: Bool
    let isSaving: Bool
    let isPostingReply: Bool
    let isAnchorHighlighted: Bool
    let isFindHighlighted: Bool
    let activeFindQuery: String
    let commentURL: URL?
    @Binding var activeInlineEditorCount: Int
    let onReply: (String) async -> Bool
    let onSaveEdit: (String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var isEditing = false
    @State private var editingText = ""
    @State private var isReplying = false
    @State private var replyText = ""
    @FocusState private var isEditFocused: Bool
    @FocusState private var isReplyFocused: Bool

    private var isEdited: Bool {
        guard let created = comment.created, let updated = comment.updated else { return false }
        return updated.timeIntervalSince(created) > 5
    }

    var body: some View {
        let isHighlighted = isAnchorHighlighted || isFindHighlighted
        let visualDepth = min(max(0, depth), maxVisualDepth)
        let indentStep = metrics.pt(24)
        let railOffset = metrics.pt(10)
        let avatarSize = depth == 0 ? metrics.pt(22) : metrics.pt(18)
        let bodyIndent = avatarSize + metrics.pt(8)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: metrics.pt(depth == 0 ? 8 : 6)) {
                HStack(spacing: metrics.pt(8)) {
                    AvatarView(assignee: comment.author, size: avatarSize)
                    Text(comment.author?.displayName ?? "Unknown")
                        .font(metrics.font(depth == 0 ? 12 : 11.5, weight: .semibold))
                    if let created = comment.created {
                        if let commentURL {
                            CommentDateLinkButton(
                                dateText: created.formatted(date: .abbreviated, time: .shortened),
                                onCopy: { copyTextToPasteboard(commentURL.absoluteString) }
                            )
                        } else {
                            Text(created.formatted(date: .abbreviated, time: .shortened))
                                .font(metrics.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let commentURL {
                        CommentDateLinkButton(
                            dateText: nil,
                            onCopy: { copyTextToPasteboard(commentURL.absoluteString) }
                        )
                    }
                    if isEdited {
                        Text("(edited)")
                            .font(metrics.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()

                    if !isEditing && !isReplying {
                        CommentReplyActionButton {
                            beginReplying()
                        }
                        if canEdit {
                            InlineEditActionButton(helpText: "Edit your comment") {
                                beginEditing()
                            }
                        }
                    }
                }

                if isEditing {
                    let canSave = !editingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving

                    VStack(alignment: .leading, spacing: metrics.pt(8)) {
                        TextEditor(text: $editingText)
                            .font(metrics.body)
                            .scrollContentBackground(.hidden)
                            .focused($isEditFocused)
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
                            .onExitCommand { cancelEditing() }

                        HStack(spacing: metrics.pt(8)) {
                            Text("Markdown supported · ⌘↩ to save · Esc to cancel")
                                .font(metrics.caption2)
                                .foregroundStyle(.tertiary)

                            Spacer()

                            Button("Cancel") { cancelEditing() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isSaving)

                            Button { saveEdit() } label: {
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
                            .disabled(!canSave)
                        }
                    }
                    .padding(.leading, bodyIndent)
                } else if comment.blocks.isEmpty {
                    Text("_(Empty comment)_")
                        .font(metrics.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, bodyIndent)
                } else {
                    RichBlocksView(
                        blocks: comment.blocks,
                        highlightQuery: activeFindQuery
                    )
                    .padding(.leading, bodyIndent)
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

            if isReplying {
                let canPostReply = !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !isPostingReply
                let replyIndent = visualDepth < maxVisualDepth ? indentStep : 0

                VStack(alignment: .leading, spacing: metrics.pt(8)) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $replyText)
                            .font(metrics.body)
                            .scrollContentBackground(.hidden)
                            .focused($isReplyFocused)
                            .padding(metrics.pt(6))
                            .frame(minHeight: metrics.pt(64), maxHeight: metrics.pt(180))
                            .onExitCommand { cancelReplying() }

                        if replyText.isEmpty {
                            Text("Write a reply…")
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
                        Text("Markdown supported · ⌘↩ to reply · Esc to cancel")
                            .font(metrics.caption2)
                            .foregroundStyle(.tertiary)

                        Spacer()

                        Button("Cancel") { cancelReplying() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isPostingReply)

                        Button { submitReply() } label: {
                            if isPostingReply {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Replying…")
                                }
                            } else {
                                Text("Reply")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canPostReply)
                    }
                }
                .padding(.top, metrics.pt(10))
                .padding(.leading, replyIndent)
                .background(alignment: .leading) {
                    if replyIndent > 0 {
                        ThreadGuideLines(depth: 1, indentStep: indentStep, railOffset: railOffset)
                    }
                }
            }
        }
        .padding(.top, visualDepth > 0 ? metrics.pt(10) : 0)
        .padding(.leading, CGFloat(visualDepth) * indentStep)
        .background(alignment: .leading) {
            if visualDepth > 0 {
                ThreadGuideLines(depth: visualDepth, indentStep: indentStep, railOffset: railOffset)
            }
        }
        .contextMenu {
            if !isEditing && !isReplying {
                Button("Reply") { beginReplying() }
            }
            if canEdit && !isEditing {
                Button("Edit Comment") { beginEditing() }
            }
            if let commentURL {
                Button("Copy Link to Comment") {
                    copyTextToPasteboard(commentURL.absoluteString)
                }
            }
        }
        .onDisappear {
            if isEditing {
                isEditing = false
                activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
            }
            if isReplying {
                isReplying = false
                activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
            }
        }
    }

    private func beginEditing() {
        guard !isEditing else { return }
        if isReplying { cancelReplying() }
        editingText = ADFMarkdownSerializer.markdown(from: comment.blocks)
        isEditing = true
        activeInlineEditorCount += 1
        isEditFocused = true
    }

    private func cancelEditing() {
        guard isEditing else { return }
        isEditing = false
        activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
        editingText = ""
        isEditFocused = false
    }

    private func saveEdit() {
        let draft = editingText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await onSaveEdit(draft) {
                if isEditing {
                    isEditing = false
                    activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
                }
                editingText = ""
                isEditFocused = false
            }
        }
    }

    private func beginReplying() {
        guard !isReplying else { return }
        if isEditing { cancelEditing() }
        replyText = ""
        isReplying = true
        activeInlineEditorCount += 1
        isReplyFocused = true
    }

    private func cancelReplying() {
        guard isReplying else { return }
        isReplying = false
        activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
        replyText = ""
        isReplyFocused = false
    }

    private func submitReply() {
        let draft = replyText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task {
            if await onReply(draft) {
                if isReplying {
                    isReplying = false
                    activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
                }
                replyText = ""
                isReplyFocused = false
            }
        }
    }
}

/// Draws vertical thread guide rails in a non-layout-affecting background layer so nested replies
/// show clean Jira-style tree connectors without affecting `RichBlocksView` height measurement.
private struct ThreadGuideLines: View {
    let depth: Int
    let indentStep: CGFloat
    let railOffset: CGFloat

    var body: some View {
        Canvas { context, size in
            guard size.height > 0 else { return }
            let railColor = Color(nsColor: .separatorColor).opacity(0.55)
            for level in 0..<depth {
                let x = CGFloat(level) * indentStep + railOffset
                let rect = CGRect(x: x, y: 0, width: 1.5, height: size.height)
                context.fill(Path(rect), with: .color(railColor))
            }
        }
        .frame(width: CGFloat(depth) * indentStep)
        .allowsHitTesting(false)
    }
}

private struct CommentReplyActionButton: View {
    let action: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.pt(3)) {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(metrics.font(10, weight: .medium))
                Text("Reply")
                    .font(metrics.font(11, weight: .medium))
            }
            .foregroundStyle(isHovered ? Color.primary : Color.secondary)
            .padding(.horizontal, metrics.pt(6))
            .padding(.vertical, metrics.pt(2))
            .background(
                isHovered ? Color.primary.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Reply to this comment")
    }
}

// MARK: - Comment Date Copy Link Button

private struct CommentDateLinkButton: View {
    let dateText: String?
    let onCopy: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false
    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            onCopy()
            showCopiedFeedback()
        } label: {
            HStack(spacing: metrics.pt(4)) {
                if let dateText {
                    Text(dateText)
                        .font(metrics.caption)
                        .underline(isHovered)
                        .foregroundStyle(isHovered ? Color.accentColor : .secondary)
                }

                if didCopy {
                    HStack(spacing: metrics.pt(2)) {
                        Image(systemName: "checkmark")
                            .font(metrics.font(9.5, weight: .semibold))
                        Text("Copied")
                            .font(metrics.caption2.weight(.medium))
                    }
                    .foregroundStyle(.green)
                    .transition(.opacity)
                } else {
                    Image(systemName: "link")
                        .font(metrics.font(10, weight: .medium))
                        .foregroundStyle(isHovered ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
                }
            }
            .padding(.horizontal, metrics.pt(3))
            .padding(.vertical, metrics.pt(1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Copy link to comment")
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }

    private func showCopiedFeedback() {
        resetTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            didCopy = true
        }
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.18)) {
                didCopy = false
            }
        }
    }
}
