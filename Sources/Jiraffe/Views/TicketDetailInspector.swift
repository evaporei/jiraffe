import AppKit
import JiraffeCore
import SwiftUI

// MARK: - Isolated Inspector Column (Details + Development PRs)

struct TicketInspectorColumnView: View {
    let ticketKey: String
    let summary: String
    let entry: TicketDetailEntry?
    @Bindable var detailStore: TicketDetailStore
    @Bindable var boardViewModel: BacklogViewModel
    let estimationFieldId: String?
    @Binding var pendingTransitionPrompt: PendingTransitionPrompt?

    @Environment(\.zoomMetrics) private var metrics
    @Environment(InspectorLayoutStore.self) private var inspectorLayoutStore

    @State private var showMoreDetails = false
    @State private var draggedFieldID: String?
    @State private var dropTargetFieldID: String?
    @State private var activeEditorFieldID: String?

    private var status: TicketStatus? {
        entry?.detail?.status ?? entry?.preview?.status
    }

    private var priorityName: String? {
        entry?.detail?.priorityName ?? entry?.preview?.priorityName
    }

    private var formattedStoryPoints: String? {
        entry?.detail?.formattedStoryPoints ?? entry?.preview?.formattedStoryPoints
    }

    private var assignee: Assignee? {
        entry?.detail?.assignee ?? entry?.preview?.assignee
    }

    private var reporter: Assignee? {
        entry?.detail?.reporter
    }

    private var labels: [String] {
        entry?.detail?.labels ?? []
    }

    private var updatingFieldIDs: Set<String> {
        entry?.updatingFieldIDs ?? []
    }

    var body: some View {
        let dynamicFields = entry?.detail?.dynamicFields ?? []
        let dynamicFieldsByID = Dictionary(uniqueKeysWithValues: dynamicFields.map { ($0.id, $0) })
        let descriptors = buildInspectorDescriptors(dynamicFields: dynamicFields)
        let partitioned = inspectorLayoutStore.partition(descriptors)
        let visiblePinnedIDs = partitioned.pinned.map(\.id)

        VStack(alignment: .leading, spacing: metrics.pt(14)) {
            VStack(alignment: .leading, spacing: metrics.pt(10)) {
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

                if let status {
                    InspectorStatusSectionView(
                        status: status,
                        isUpdating: updatingFieldIDs.contains("status"),
                        fetchTransitions: {
                            try await boardViewModel.fetchTransitions(for: ticketKey)
                        },
                        onSelectTransition: { transition in
                            if transition.requiresPrompt {
                                pendingTransitionPrompt = PendingTransitionPrompt(
                                    ticketKey: ticketKey,
                                    ticketSummary: summary,
                                    currentStatus: status,
                                    transition: transition
                                )
                            } else {
                                Task {
                                    if await detailStore.updateStatus(key: ticketKey, transition: transition) {
                                        boardViewModel.applyExternalTicketEdit(
                                            key: ticketKey,
                                            status: transition.toStatus
                                        )
                                    }
                                }
                            }
                        }
                    )
                    Divider()
                }

                // 1. Pinned fields
                VStack(alignment: .leading, spacing: metrics.pt(6)) {
                    ForEach(Array(partitioned.pinned.enumerated()), id: \.element.id) { index, field in
                        inspectorFieldRow(
                            field: field,
                            isPinned: true,
                            canMoveUp: index > 0,
                            canMoveDown: index < partitioned.pinned.count - 1,
                            isDropTarget: dropTargetFieldID == field.id && draggedFieldID != field.id,
                            descriptors: descriptors,
                            visiblePinnedIDs: visiblePinnedIDs,
                            dynamicFieldsByID: dynamicFieldsByID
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

                // 2. Other populated (unpinned) fields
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
                                visiblePinnedIDs: visiblePinnedIDs,
                                dynamicFieldsByID: dynamicFieldsByID
                            )
                        }
                    }
                }

                // 3. Created / Updated timestamps
                if entry?.detail?.created != nil || entry?.detail?.updated != nil {
                    Divider()
                    VStack(alignment: .leading, spacing: metrics.pt(8)) {
                        if let created = entry?.detail?.created {
                            timestampRow(label: "Created", date: created)
                        }
                        if let updated = entry?.detail?.updated {
                            timestampRow(label: "Updated", date: updated)
                        }
                    }
                }

                // 4. "Show more details" / "Show less details"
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
                                    visiblePinnedIDs: visiblePinnedIDs,
                                    dynamicFieldsByID: dynamicFieldsByID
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

            if let detail = entry?.detail {
                DevelopmentCardView(pullRequests: detail.pullRequests)
                    .id("development-section")
            }
        }
    }

    private func timestampRow(label: String, date: Date) -> some View {
        VStack(alignment: .leading, spacing: metrics.pt(2)) {
            Text(label)
                .font(metrics.font(11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(date.formatted(date: .abbreviated, time: .shortened))
                .font(metrics.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func buildInspectorDescriptors(dynamicFields: [DynamicIssueField]) -> [InspectorFieldDescriptor] {
        var descriptors: [InspectorFieldDescriptor] = [
            InspectorFieldDescriptor(id: InspectorBuiltinFieldID.priority, name: "Priority", hasValue: priorityName != nil),
            InspectorFieldDescriptor(id: InspectorBuiltinFieldID.labels, name: "Labels", hasValue: !labels.isEmpty),
            InspectorFieldDescriptor(id: InspectorBuiltinFieldID.assignee, name: "Assignee", hasValue: assignee != nil),
            InspectorFieldDescriptor(id: InspectorBuiltinFieldID.reporter, name: "Reporter", hasValue: reporter != nil),
            InspectorFieldDescriptor(id: InspectorBuiltinFieldID.storyPoints, name: "Story Points", hasValue: formattedStoryPoints != nil)
        ]

        for field in dynamicFields {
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

    private func isFieldEditable(
        _ field: InspectorFieldDescriptor,
        dynamicFieldsByID: [String: DynamicIssueField]
    ) -> Bool {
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
        visiblePinnedIDs: [String],
        dynamicFieldsByID: [String: DynamicIssueField]
    ) -> some View {
        let editable = isFieldEditable(field, dynamicFieldsByID: dynamicFieldsByID)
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
            isUpdating: updatingFieldIDs.contains(field.id),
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
            inspectorValueView(for: field, dynamicFieldsByID: dynamicFieldsByID)
        }
        .popover(isPresented: isPresentingBinding, arrowEdge: .leading) {
            editorPopover(for: field, dynamicFieldsByID: dynamicFieldsByID)
        }
    }

    @ViewBuilder
    private func editorPopover(
        for field: InspectorFieldDescriptor,
        dynamicFieldsByID: [String: DynamicIssueField]
    ) -> some View {
        let boardAssignees = boardViewModel.availableAssignees.map(\.assignee)
        let resolvedEstimationField = estimationFieldId ?? JiraConfig.fallbackEstimationFieldId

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
                currentPoints: entry?.detail?.storyPoints ?? entry?.preview?.storyPoints,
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
            let currentSprintID = field.selectedOptionIDs.first.flatMap(Int64.init)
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

        case .richText, .readOnly:
            EmptyView()
        }
    }

    @ViewBuilder
    private func inspectorValueView(
        for field: InspectorFieldDescriptor,
        dynamicFieldsByID: [String: DynamicIssueField]
    ) -> some View {
        switch field.id {
        case InspectorBuiltinFieldID.priority:
            if let priorityName {
                HStack(spacing: metrics.pt(6)) {
                    PriorityIconView(priorityName: priorityName, showsHoverTooltip: false)
                    Text(priorityName).font(metrics.callout)
                }
            } else {
                Text("None").font(metrics.callout).foregroundStyle(.tertiary)
            }

        case InspectorBuiltinFieldID.labels:
            if !labels.isEmpty {
                LabelWrapView(labels: labels)
            } else {
                Text("None").font(metrics.callout).foregroundStyle(.tertiary)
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
                Text("None").font(metrics.callout).foregroundStyle(.tertiary)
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
            Text(ISO8601DateOnlyFormatter.displayString(from: isoDate))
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
            Text("None").font(metrics.callout).foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Development Pull Requests Card

private struct DevelopmentCardView: View {
    let pullRequests: [DevelopmentPullRequest]

    @Environment(\.zoomMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(10)) {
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
                            onCopyLink: { copyTextToPasteboard(pr.url) },
                            onCopyBranch: pr.sourceBranch.map { branch in
                                { copyTextToPasteboard(branch) }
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
}

private struct PullRequestRowView: View {
    let pr: DevelopmentPullRequest
    let onCopyLink: () -> Void
    let onCopyBranch: (() -> Void)?

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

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
        case .open, .unknown: return "arrow.triangle.branch"
        case .declined: return "xmark.circle"
        }
    }

    var body: some View {
        Button {
            if let prURL = pr.prURL, JiraConfig.isAllowedExternalURL(prURL) {
                NSWorkspace.shared.open(prURL)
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
        .help("Open \(pr.id) in browser (\(pr.url))")
        .contextMenu {
            if let prURL = pr.prURL, JiraConfig.isAllowedExternalURL(prURL) {
                Button("Open Pull Request in Browser") {
                    NSWorkspace.shared.open(prURL)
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

// MARK: - Isolated Inspector Status Control

/// Isolates hover & popover state from the 1,000-line `TicketInspectorColumnView`, gives the entire
/// Status row a full-width click target, and disables nested `.help` tooltips inside the button so
/// macOS hit-testing opens the transitions popover reliably on the first click.
private struct InspectorStatusSectionView: View {
    let status: TicketStatus
    let isUpdating: Bool
    let fetchTransitions: () async throws -> [JiraTransition]
    let onSelectTransition: (JiraTransition) -> Void

    @Environment(\.zoomMetrics) private var metrics
    @State private var showStatusPopover = false
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(4)) {
            HStack(spacing: metrics.pt(6)) {
                Text("Status")
                    .font(metrics.font(11, weight: .medium))
                    .foregroundStyle(.secondary)
                if isUpdating {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
            }

            Button {
                showStatusPopover.toggle()
            } label: {
                HStack(spacing: metrics.pt(6)) {
                    StatusBadgeView(status: status, showsTooltip: false)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(metrics.font(9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .opacity(isHovered || showStatusPopover ? 1 : 0.55)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, metrics.pt(4))
                .padding(.horizontal, metrics.pt(5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (isHovered || showStatusPopover) ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        }
        .popover(isPresented: $showStatusPopover, arrowEdge: .leading) {
            StatusEditorPopover(
                currentStatusName: status.name,
                fetchTransitions: fetchTransitions,
                onSelect: onSelectTransition
            )
        }
    }
}

// MARK: - Inspector Field Row & Labels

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

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.pt(3)) {
            HStack(spacing: metrics.pt(4)) {
                Text(field.name)
                    .font(metrics.font(11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if isUpdating {
                    ProgressView().controlSize(.mini)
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
                                fieldMenuItems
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
            fieldMenuItems
        }
    }

    @ViewBuilder
    private var fieldMenuItems: some View {
        if let onEdit {
            Button("Edit \(field.name)…", action: onEdit)
            Divider()
        }
        if isPinned {
            Button("Move Up", action: onMoveUp).disabled(!canMoveUp)
            Button("Move Down", action: onMoveDown).disabled(!canMoveDown)
            Button("Move to Top", action: onMoveToTop).disabled(!canMoveUp)
            Divider()
            Button("Unpin Field", action: onPinToggle)
        } else {
            Button("Pin to Details", action: onPinToggle)
        }
    }
}

private struct LabelWrapView: View {
    let labels: [String]
    @Environment(\.zoomMetrics) private var metrics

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
