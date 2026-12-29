import AppKit
import JiraffeCore
import SwiftUI

// MARK: - Shared Card & Text Highlight Helpers

func highlightedPlainText(_ source: String, query: String) -> Text {
    guard !query.isEmpty else { return Text(source) }
    var attributed = AttributedString(source)
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return Text(source) }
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
    return Text(attributed)
}

func copyTextToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

struct TicketDetailCard<HeaderTrailing: View, Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content

    @Environment(\.zoomMetrics) private var metrics

    init(
        title: String,
        systemImage: String,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.headerTrailing = headerTrailing
        self.content = content
    }

    var body: some View {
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
}

extension TicketDetailCard where HeaderTrailing == EmptyView {
    init(
        title: String,
        systemImage: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title: title, systemImage: systemImage, headerTrailing: { EmptyView() }, content: content)
    }
}

struct InlineEditActionButton: View {
    let helpText: String
    let action: () -> Void

    @Environment(\.zoomMetrics) private var metrics

    var body: some View {
        Button(action: action) {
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
        .help(helpText)
    }
}

// MARK: - Isolated Title Header

struct TicketTitleHeaderView: View {
    let ticketKey: String
    let issueTypeName: String
    let summary: String
    let parent: ParentReference?
    let isUpdatingSummary: Bool
    let activeFindQuery: String
    @Binding var activeInlineEditorCount: Int
    let onOpenParent: (ParentReference) -> Void
    let onSaveTitle: (String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var isEditing = false
    @State private var draftTitle = ""
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(8)) {
            HStack(spacing: metrics.pt(8)) {
                IssueTypeIconView(issueTypeName: issueTypeName, size: metrics.pt(16))

                Text(ticketKey)
                    .font(metrics.mono(12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                if let parent {
                    Image(systemName: "chevron.right")
                        .font(metrics.caption2)
                        .foregroundStyle(.tertiary)

                    Button {
                        onOpenParent(parent)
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

            if isEditing {
                titleEditorView
            } else {
                HStack(alignment: .firstTextBaseline, spacing: metrics.pt(8)) {
                    highlightedPlainText(summary, query: activeFindQuery)
                        .font(metrics.title2)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)

                    if isUpdatingSummary {
                        ProgressView()
                            .controlSize(.small)
                    } else if isHovered {
                        Button {
                            beginEditing()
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
                .onHover { isHovered = $0 }
                .contextMenu {
                    Button("Edit Title") { beginEditing() }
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

    private var titleEditorView: some View {
        let canSave = !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isUpdatingSummary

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
                .focused($isFocused)
                .onSubmit { save() }
                .onExitCommand { cancel() }

            HStack(spacing: metrics.pt(6)) {
                Text("Return to save · Esc to cancel")
                    .font(metrics.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") { cancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isUpdatingSummary)

                Button { save() } label: {
                    if isUpdatingSummary {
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

    private func beginEditing() {
        guard !isEditing else { return }
        draftTitle = summary
        isEditing = true
        activeInlineEditorCount += 1
        isFocused = true
    }

    private func cancel() {
        guard isEditing else { return }
        isEditing = false
        activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
        isFocused = false
        draftTitle = summary
    }

    private func save() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == summary {
            cancel()
            return
        }
        Task {
            if await onSaveTitle(trimmed) {
                if isEditing {
                    isEditing = false
                    activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
                }
                isFocused = false
            }
        }
    }
}

// MARK: - Isolated Editable Rich-Text Card (Description & Custom Rich-Text Fields)

struct EditableRichTextCardView: View {
    let title: String
    let systemImage: String
    let placeholder: String
    let emptyLabel: String
    let editHelpText: String
    let blocks: [RichBlock]?
    let isLoadingInitial: Bool
    let isEditable: Bool
    let isSaving: Bool
    var canSubmitShortcuts: Bool = true
    let highlightQuery: String
    let blockIDPrefix: String
    let activeScrollTargetID: String?
    @Binding var activeInlineEditorCount: Int
    let onSave: (String) async -> Bool

    @Environment(\.zoomMetrics) private var metrics
    @State private var isEditing = false
    @State private var draftText = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TicketDetailCard(
            title: title,
            systemImage: systemImage,
            headerTrailing: {
                if isSaving {
                    ProgressView().controlSize(.mini)
                } else if !isEditing && isEditable {
                    InlineEditActionButton(helpText: editHelpText) {
                        beginEditing()
                    }
                }
            }
        ) {
            if isEditing {
                VStack(alignment: .leading, spacing: metrics.pt(8)) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $draftText)
                            .font(metrics.body)
                            .scrollContentBackground(.hidden)
                            .focused($isFocused)
                            .padding(metrics.pt(6))
                            .frame(minHeight: metrics.pt(150), maxHeight: metrics.pt(420))
                            .onExitCommand { cancel() }

                        if draftText.isEmpty {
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
                        Button("Cancel", action: cancel)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isSaving)

                        Button(action: save) {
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
                        .disabled(isSaving || !canSubmitShortcuts)
                    }
                }
            } else if isLoadingInitial {
                HStack(spacing: metrics.pt(8)) {
                    ProgressView().controlSize(.small)
                    Text("Loading ticket details…")
                        .font(metrics.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, metrics.pt(8))
            } else if let blocks, !blocks.isEmpty {
                RichBlocksView(
                    blocks: blocks,
                    highlightQuery: highlightQuery,
                    blockIDPrefix: blockIDPrefix,
                    activeScrollTargetID: activeScrollTargetID
                )
            } else {
                Text(emptyLabel)
                    .font(metrics.callout)
                    .foregroundStyle(.tertiary)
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
        draftText = ADFMarkdownSerializer.markdown(from: blocks ?? [])
        isEditing = true
        activeInlineEditorCount += 1
        isFocused = true
    }

    private func cancel() {
        guard isEditing else { return }
        isEditing = false
        activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
        isFocused = false
        draftText = ""
    }

    private func save() {
        let draft = draftText
        Task {
            if await onSave(draft) {
                if isEditing {
                    isEditing = false
                    activeInlineEditorCount = max(0, activeInlineEditorCount - 1)
                }
                isFocused = false
                draftText = ""
            }
        }
    }
}

// MARK: - Linked Work Items Card

struct LinkedWorkItemsCardView: View {
    let linkedIssues: [LinkedIssue]
    @Binding var isExpanded: Bool
    let highlightQuery: String
    let activeFindScrollTargetID: String?
    let browseURLProvider: (String) -> URL?
    let onOpenTicket: (String, String?, String) -> Void

    @Environment(\.zoomMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: metrics.pt(6)) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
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

            if isExpanded {
                let lastID = linkedIssues.last?.id
                VStack(spacing: 0) {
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

                    ForEach(linkedIssues) { item in
                        LinkedIssueRowView(
                            item: item,
                            browseURL: browseURLProvider(item.key),
                            highlightQuery: highlightQuery,
                            isFindActive: activeFindScrollTargetID == "linked-\(item.id)",
                            onOpen: {
                                onOpenTicket(item.key, item.summary, item.issueTypeName)
                            },
                            onCopyKey: {
                                copyTextToPasteboard(item.key)
                            }
                        )
                        .id("linked-\(item.id)")

                        if item.id != lastID {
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
}

private struct LinkedIssueRowView: View {
    let item: LinkedIssue
    let browseURL: URL?
    let highlightQuery: String
    let isFindActive: Bool
    let onOpen: () -> Void
    let onCopyKey: () -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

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
