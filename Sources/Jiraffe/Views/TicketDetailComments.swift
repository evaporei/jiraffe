import AppKit
import JiraffeCore
import SwiftUI

// MARK: - Comments Section (Progressive Batching + Isolated Composer & Row Editors)

struct TicketCommentsSectionView: View {
    private static let initialBatchSize = 10
    private static let batchStepSize = 12

    let ticketKey: String
    let tabController: TicketTabController
    let hasLoadedDetail: Bool
    let comments: [TicketComment]
    let isPostingComment: Bool
    let updatingCommentIDs: Set<String>
    let highlightedCommentID: String?
    let hasPendingCommentFocus: Bool
    let activeFindQuery: String
    let activeFindScrollTargetID: String?
    @Binding var activeInlineEditorCount: Int
    let canEditComment: (TicketComment) -> Bool
    let commentBrowseURL: (String) -> URL?
    let onAddComment: (String) async -> Bool
    let onUpdateComment: (String, String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var visibleCommentCount: Int = TicketCommentsSectionView.initialBatchSize

    private var forceShowAll: Bool {
        !activeFindQuery.isEmpty || highlightedCommentID != nil || hasPendingCommentFocus
    }

    var body: some View {
        let effectiveCount = forceShowAll ? comments.count : min(comments.count, visibleCommentCount)
        let displayedComments = effectiveCount < comments.count ? Array(comments.prefix(effectiveCount)) : comments
        let remainingCount = max(0, comments.count - displayedComments.count)
        let lastID = displayedComments.last?.id

        TicketDetailCard(title: "Comments (\(comments.count))", systemImage: "bubble.left.and.bubble.right") {
            VStack(alignment: .leading, spacing: metrics.pt(14)) {
                TicketCommentComposerView(
                    isPostingComment: isPostingComment,
                    isBlockedByInlineEditor: activeInlineEditorCount > 0,
                    onSubmit: onAddComment
                )

                if comments.isEmpty {
                    if hasLoadedDetail {
                        Divider()
                        Text("No comments yet.")
                            .font(metrics.callout)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Divider()

                    // Mount comments progressively in small batches inside a VStack so frame 1 stays
                    // non-blocking without hitting macOS ScrollView + clipped LazyVStack height glitches.
                    VStack(alignment: .leading, spacing: metrics.pt(14)) {
                        ForEach(displayedComments) { comment in
                            TicketCommentRowView(
                                comment: comment,
                                canEdit: canEditComment(comment),
                                isSaving: updatingCommentIDs.contains(comment.id),
                                isAnchorHighlighted: highlightedCommentID == comment.id,
                                isFindHighlighted: activeFindScrollTargetID == "comment-\(comment.id)",
                                activeFindQuery: activeFindQuery,
                                commentURL: commentBrowseURL(comment.id),
                                activeInlineEditorCount: $activeInlineEditorCount,
                                onSaveEdit: { draft in
                                    await onUpdateComment(comment.id, draft)
                                }
                            )
                            .id("comment-\(comment.id)")

                            if comment.id != lastID {
                                Divider()
                            }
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
                            .padding(.top, metrics.pt(4))
                            .background {
                                CommentBatchProgressDriver(
                                    tabController: tabController,
                                    totalCount: comments.count,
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
            if shouldShowAll && visibleCommentCount < comments.count {
                visibleCommentCount = comments.count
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

// MARK: - Isolated Comment Row (Own Edit Draft State)

private struct TicketCommentRowView: View {
    let comment: TicketComment
    let canEdit: Bool
    let isSaving: Bool
    let isAnchorHighlighted: Bool
    let isFindHighlighted: Bool
    let activeFindQuery: String
    let commentURL: URL?
    @Binding var activeInlineEditorCount: Int
    let onSaveEdit: (String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var isEditing = false
    @State private var editingText = ""
    @FocusState private var isFocused: Bool

    private var isEdited: Bool {
        guard let created = comment.created, let updated = comment.updated else { return false }
        return updated.timeIntervalSince(created) > 5
    }

    var body: some View {
        let isHighlighted = isAnchorHighlighted || isFindHighlighted

        VStack(alignment: .leading, spacing: metrics.pt(8)) {
            HStack(spacing: metrics.pt(8)) {
                AvatarView(assignee: comment.author, size: metrics.pt(22))
                Text(comment.author?.displayName ?? "Unknown")
                    .font(metrics.font(12, weight: .semibold))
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

                if !isEditing && canEdit {
                    InlineEditActionButton(helpText: "Edit your comment") {
                        beginEditing()
                    }
                }
            }

            if isEditing {
                let canSave = !editingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving

                VStack(alignment: .leading, spacing: metrics.pt(8)) {
                    TextEditor(text: $editingText)
                        .font(metrics.body)
                        .scrollContentBackground(.hidden)
                        .focused($isFocused)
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
        }
    }

    private func beginEditing() {
        guard !isEditing else { return }
        editingText = ADFMarkdownSerializer.markdown(from: comment.blocks)
        isEditing = true
        activeInlineEditorCount += 1
        isFocused = true
    }

    private func cancelEditing() {
        guard isEditing else { return }
        isEditing = false
        activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
        editingText = ""
        isFocused = false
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
                isFocused = false
            }
        }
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
