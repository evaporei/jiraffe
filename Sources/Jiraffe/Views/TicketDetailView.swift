import AppKit
import JiraffeCore
import SwiftUI

struct TicketDetailView: View {
    let ticketKey: String
    @Bindable var detailStore: TicketDetailStore
    let estimationFieldId: String?
    let browseURL: URL?
    let onOpenRelatedTicket: (String, String?, String) -> Void
    let onDetailLoaded: (TicketDetail) -> Void
    let onCloseTab: () -> Void

    @Environment(ZoomController.self) private var zoomController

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

    private var formattedStoryPoints: String? {
        entry.detail?.formattedStoryPoints ?? entry.preview?.formattedStoryPoints
    }

    private var assignee: Assignee? {
        entry.detail?.assignee ?? entry.preview?.assignee
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            ZoomableContainer(scale: zoomController.scale) {
                ScrollView {
                    HStack(alignment: .top, spacing: 20) {
                        mainColumn
                            .frame(maxWidth: .infinity, alignment: .leading)

                        inspectorColumn
                            .frame(width: 260)
                    }
                    .padding(20)
                }
            }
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

                if let browseURL {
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
        VStack(alignment: .leading, spacing: 18) {
            // Header
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    IssueTypeIconView(issueTypeName: issueTypeName, size: 14)

                    Text(ticketKey)
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    if let parent = entry.detail?.parent {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)

                        Button {
                            onOpenRelatedTicket(
                                parent.key,
                                parent.summary,
                                parent.issueTypeName ?? "Epic"
                            )
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.turn.up.left")
                                    .font(.caption2)
                                Text(parent.key)
                                    .font(.system(.caption, design: .monospaced).weight(.medium))
                                if let parentSummary = parent.summary, !parentSummary.isEmpty {
                                    Text(parentSummary)
                                        .font(.caption)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Open parent \(parent.key) in a new tab")
                    }
                }

                Text(summary)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }

            if let error = entry.errorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.callout)
                    Spacer()
                    Button("Retry") {
                        Task {
                            await detailStore.refresh(key: ticketKey, estimationFieldId: estimationFieldId)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            // Description
            detailCard(title: "Description", systemImage: "text.alignleft") {
                if entry.isLoading && entry.detail == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading ticket details…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else if let blocks = entry.detail?.descriptionBlocks, !blocks.isEmpty {
                    RichBlocksView(blocks: blocks)
                } else {
                    Text("No description provided.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }

            // Subtasks
            if let subtasks = entry.detail?.subtasks, !subtasks.isEmpty {
                detailCard(title: "Subtasks (\(subtasks.count))", systemImage: "checklist") {
                    VStack(spacing: 0) {
                        ForEach(Array(subtasks.enumerated()), id: \.element.id) { index, subtask in
                            Button {
                                onOpenRelatedTicket(subtask.key, subtask.summary, subtask.issueTypeName)
                            } label: {
                                HStack(spacing: 8) {
                                    IssueTypeIconView(issueTypeName: subtask.issueTypeName, size: 12)
                                    Text(subtask.key)
                                        .font(.system(.caption, design: .monospaced).weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Text(subtask.summary)
                                        .font(.callout)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    StatusBadgeView(status: subtask.status)
                                }
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if index < subtasks.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }

            // Comments
            if let comments = entry.detail?.comments {
                detailCard(title: "Comments (\(comments.count))", systemImage: "bubble.left.and.bubble.right") {
                    if comments.isEmpty {
                        Text("No comments yet.")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        AvatarView(assignee: comment.author, size: 22)
                                        Text(comment.author?.displayName ?? "Unknown")
                                            .font(.callout.weight(.semibold))
                                        if let created = comment.created {
                                            Text(created.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }

                                    if comment.blocks.isEmpty {
                                        Text("_(Empty comment)_")
                                            .font(.callout)
                                            .foregroundStyle(.tertiary)
                                    } else {
                                        RichBlocksView(blocks: comment.blocks)
                                            .padding(.leading, 30)
                                    }
                                }

                                if index < comments.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var inspectorColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            detailCard(title: "Details", systemImage: "info.circle") {
                VStack(alignment: .leading, spacing: 12) {
                    if let status {
                        inspectorField("Status") {
                            StatusBadgeView(status: status)
                        }
                    }

                    inspectorField("Story Points") {
                        StoryPointsBadgeView(formattedPoints: formattedStoryPoints)
                    }

                    if let priority = entry.detail?.priorityName {
                        inspectorField("Priority") {
                            Text(priority)
                                .font(.callout)
                        }
                    }

                    inspectorField("Assignee") {
                        HStack(spacing: 7) {
                            AvatarView(assignee: assignee, size: 20)
                            Text(assignee?.displayName ?? "Unassigned")
                                .font(.callout)
                                .foregroundStyle(assignee == nil ? .tertiary : .primary)
                                .lineLimit(1)
                        }
                    }

                    if let reporter = entry.detail?.reporter {
                        inspectorField("Reporter") {
                            HStack(spacing: 7) {
                                AvatarView(assignee: reporter, size: 20)
                                Text(reporter.displayName)
                                    .font(.callout)
                                    .lineLimit(1)
                            }
                        }
                    }

                    if let labels = entry.detail?.labels, !labels.isEmpty {
                        inspectorField("Labels") {
                            LabelWrapView(labels: labels)
                        }
                    }

                    if let created = entry.detail?.created {
                        Divider()
                        inspectorField("Created") {
                            Text(created.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let updated = entry.detail?.updated {
                        inspectorField("Updated") {
                            Text(updated.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func detailCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

    private func inspectorField<Content: View>(
        _ label: String,
        @ViewBuilder value: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            value()
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct LabelWrapView: View {
    let labels: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(labels, id: \.self) { label in
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: .quaternaryLabelColor).opacity(0.35), in: Capsule())
            }
        }
    }
}

private struct RichBlocksView: View {
    let blocks: [RichBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                blockView(block)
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
                .padding(.top, 4)

        case .paragraph(_, let markdown):
            markdownText(markdown)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

        case .bulletList(_, let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .foregroundStyle(.secondary)
                        markdownText(item)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, 4)

        case .orderedList(_, let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                        markdownText(item)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, 4)

        case .codeBlock(_, let language, let code):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(code)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
            )

        case .blockquote(_, let markdown):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 3)
                markdownText(markdown)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

        case .panel(_, let panelType, let nested):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(nested) { inner in
                    AnyView(blockView(inner))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panelTint(panelType).opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(panelTint(panelType).opacity(0.28), lineWidth: 1)
            )

        case .rule:
            Divider()
                .padding(.vertical, 2)

        case .table(_, let rows):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            markdownText(cell)
                                .font(rowIdx == 0 ? .callout.weight(.semibold) : .callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(rowIdx == 0 ? Color(nsColor: .quaternaryLabelColor).opacity(0.2) : Color.clear)

                    if rowIdx < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
            )
        }
    }

    private func markdownText(_ source: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attributed)
        }
        return Text(source)
    }

    private func headingFont(level: Int) -> Font {
        switch level {
        case 1: return .title3.weight(.bold)
        case 2: return .headline.weight(.bold)
        case 3: return .headline.weight(.semibold)
        default: return .subheadline.weight(.semibold)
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
