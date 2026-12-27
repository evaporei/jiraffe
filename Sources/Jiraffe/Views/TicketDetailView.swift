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
    @Environment(InspectorLayoutStore.self) private var inspectorLayoutStore
    @State private var showMoreDetails = false
    @State private var draggedFieldID: String?
    @State private var dropTargetFieldID: String?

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

            ScrollView {
                HStack(alignment: .top, spacing: metrics.pt(20)) {
                    mainColumn
                        .frame(maxWidth: .infinity, alignment: .leading)

                    inspectorColumn
                        .frame(width: metrics.inspectorColumnWidth)
                }
                .padding(metrics.pt(20))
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
                                parent.issueTypeName ?? "Epic"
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

                Text(summary)
                    .font(metrics.title2)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }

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
                }
                .padding(metrics.pt(12))
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: metrics.pt(8)))
            }

            // Description
            detailCard(title: "Description", systemImage: "text.alignleft") {
                if entry.isLoading && entry.detail == nil {
                    HStack(spacing: metrics.pt(8)) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading ticket details…")
                            .font(metrics.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, metrics.pt(8))
                } else if let blocks = entry.detail?.descriptionBlocks, !blocks.isEmpty {
                    RichBlocksView(blocks: blocks)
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
                        detailCard(title: field.name, systemImage: "doc.plaintext") {
                            RichBlocksView(blocks: blocks)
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
                                onOpenRelatedTicket(subtask.key, subtask.summary, subtask.issueTypeName)
                            } label: {
                                HStack(spacing: metrics.pt(8)) {
                                    IssueTypeIconView(issueTypeName: subtask.issueTypeName, size: metrics.pt(14))
                                    Text(subtask.key)
                                        .font(metrics.mono(11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Text(subtask.summary)
                                        .font(metrics.callout)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    StatusBadgeView(status: subtask.status)
                                }
                                .padding(.vertical, metrics.pt(7))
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
                            .font(metrics.callout)
                            .foregroundStyle(.tertiary)
                    } else {
                        VStack(alignment: .leading, spacing: metrics.pt(14)) {
                            ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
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
                                        Spacer()
                                    }

                                    if comment.blocks.isEmpty {
                                        Text("_(Empty comment)_")
                                            .font(metrics.callout)
                                            .foregroundStyle(.tertiary)
                                    } else {
                                        RichBlocksView(blocks: comment.blocks)
                                            .padding(.leading, metrics.pt(30))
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

                // Status stays anchored at the top like Jira's sidebar
                if let status {
                    VStack(alignment: .leading, spacing: metrics.pt(4)) {
                        Text("Status")
                            .font(metrics.font(11, weight: .medium))
                            .foregroundStyle(.secondary)
                        StatusBadgeView(status: status)
                    }
                    Divider()
                }

                // 1. Pinned fields (always visible in user's exact drag/menu order, even when empty)
                VStack(alignment: .leading, spacing: metrics.pt(6)) {
                    ForEach(Array(partitioned.pinned.enumerated()), id: \.element.id) { index, field in
                        InspectorFieldRowView(
                            field: field,
                            isPinned: true,
                            canMoveUp: index > 0,
                            canMoveDown: index < partitioned.pinned.count - 1,
                            isDropTarget: dropTargetFieldID == field.id && draggedFieldID != field.id,
                            onPinToggle: {
                                inspectorLayoutStore.unpin(field.id, availableFields: descriptors)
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

                // 2. Other populated (unpinned) fields — visible with one-click Pin
                if !partitioned.otherPopulated.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: metrics.pt(6)) {
                        ForEach(partitioned.otherPopulated) { field in
                            InspectorFieldRowView(
                                field: field,
                                isPinned: false,
                                canMoveUp: false,
                                canMoveDown: false,
                                isDropTarget: false,
                                onPinToggle: {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        inspectorLayoutStore.pin(field.id, availableFields: descriptors)
                                    }
                                },
                                onMoveUp: {},
                                onMoveDown: {},
                                onMoveToTop: {}
                            ) {
                                inspectorValueView(for: field)
                            }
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
                                InspectorFieldRowView(
                                    field: field,
                                    isPinned: false,
                                    canMoveUp: false,
                                    canMoveDown: false,
                                    isDropTarget: false,
                                    onPinToggle: {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            inspectorLayoutStore.pin(field.id, availableFields: descriptors)
                                        }
                                    },
                                    onMoveUp: {},
                                    onMoveDown: {},
                                    onMoveToTop: {}
                                ) {
                                    Text("None")
                                        .font(metrics.callout)
                                        .foregroundStyle(.tertiary)
                                }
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
            Text(str)
                .font(metrics.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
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
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
            HStack(spacing: metrics.pt(6)) {
                Image(systemName: systemImage)
                    .font(metrics.font(11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(metrics.font(12, weight: .semibold))
                    .foregroundStyle(.secondary)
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

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

private struct InspectorFieldRowView<ValueContent: View>: View {
    let field: InspectorFieldDescriptor
    let isPinned: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isDropTarget: Bool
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

                Spacer(minLength: 4)

                if isHovered {
                    if isPinned {
                        HStack(spacing: metrics.pt(4)) {
                            Image(systemName: "line.3.horizontal")
                                .font(metrics.font(9.5, weight: .medium))
                                .foregroundStyle(.tertiary)
                                .help("Drag to reorder")

                            Menu {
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

            valueContent()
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

private struct RichBlocksView: View {
    let blocks: [RichBlock]
    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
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
                    Text(code)
                        .font(metrics.mono(12))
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
