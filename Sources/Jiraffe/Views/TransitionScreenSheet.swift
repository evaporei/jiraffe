import JiraffeCore
import SwiftUI

struct PendingTransitionPrompt: Identifiable, Equatable {
    let id = UUID()
    let ticketKey: String
    let ticketSummary: String
    let currentStatus: TicketStatus
    let transition: JiraTransition
}

struct TransitionScreenSheet: View {
    let prompt: PendingTransitionPrompt
    let availableSprints: [Sprint]
    let boardAssignees: [Assignee]
    let fetchPrefill: (String, [JiraTransitionField]) async -> [String: DynamicFieldUpdatePayload]
    let searchAssignableUsers: (String) async throws -> [Assignee]
    let onSubmit: ([String: DynamicFieldUpdatePayload], String?) async throws -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var fieldValues: [String: DynamicFieldUpdatePayload] = [:]
    @State private var modifiedFieldIDs: Set<String> = []
    @State private var commentText: String = ""
    @State private var isLoadingPrefill = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var measuredContentHeight: CGFloat?

    private static let maxScrollAreaHeight: CGFloat = 560
    private static let minScrollAreaHeight: CGFloat = 220

    private var transition: JiraTransition {
        prompt.transition
    }

    private var estimatedContentHeight: CGFloat {
        let fieldsHeight: CGFloat = transition.fields.reduce(0) { partial, field in
            let rowHeight: CGFloat
            switch field.editKind {
            case .richText:
                rowHeight = 120
            case .cascadingOption:
                rowHeight = 96
            case .multiOption:
                rowHeight = 76
            case .singleOption, .sprint, .date, .user, .number, .text, .readOnly:
                rowHeight = 60
            }
            return partial + rowHeight + 14
        }
        // Comment editor (header + 62..100pt editor) + vertical breathing room
        return fieldsHeight + 116
    }

    private var scrollAreaHeight: CGFloat {
        let raw = measuredContentHeight ?? estimatedContentHeight
        return min(Self.maxScrollAreaHeight, max(Self.minScrollAreaHeight, ceil(raw)))
    }

    private var missingRequiredFields: [JiraTransitionField] {
        transition.fields.filter { field in
            guard field.isRequired, field.editKind != .readOnly else { return false }
            guard let payload = fieldValues[field.id] else { return true }
            return payload.isEmptyValue
        }
    }

    var body: some View {
        let missing = missingRequiredFields
        let canSubmit = !isSubmitting && !isLoadingPrefill && missing.isEmpty

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(prompt.ticketKey)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 6) {
                        StatusBadgeView(status: prompt.currentStatus)
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        StatusBadgeView(status: transition.toStatus)
                    }
                }

                Text(prompt.ticketSummary)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            if isLoadingPrefill {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading current field values…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: scrollAreaHeight, alignment: .center)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(transition.fields) { field in
                            transitionFieldRow(field)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            PopoverHeader(title: "Comment (optional)")
                            PlaceholderTextEditor(
                                text: $commentText,
                                placeholder: "Add a transition comment…",
                                minHeight: 72,
                                maxHeight: 120
                            )
                        }
                    }
                    .padding(.vertical, 4)
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .preference(
                                    key: TransitionContentHeightPreferenceKey.self,
                                    value: proxy.size.height
                                )
                        }
                    )
                }
                .frame(height: scrollAreaHeight)
                .onPreferenceChange(TransitionContentHeightPreferenceKey.self) { height in
                    guard height > 0 else { return }
                    if abs((measuredContentHeight ?? 0) - height) > 1 {
                        measuredContentHeight = height
                    }
                }
            }

            if let errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            Divider()

            HStack(spacing: 8) {
                if !missing.isEmpty && !isLoadingPrefill {
                    Text("Required: \(missing.map(\.name).joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("⌘↩ to transition")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSubmitting)

                Button {
                    submit(canSubmit: canSubmit)
                } label: {
                    if isSubmitting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Updating…")
                        }
                    } else {
                        Text("Move to \(transition.toStatus.name)")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSubmit)
            }
        }
        .padding(18)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            await loadInitialValues()
        }
    }

    // MARK: - Field Row Builder

    @ViewBuilder
    private func transitionFieldRow(_ field: JiraTransitionField) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                PopoverHeader(title: field.name)
                if field.isRequired {
                    Text("*")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                }
            }

            switch field.editKind {
            case .singleOption(let isNumericID):
                TransitionSingleOptionControl(
                    field: field,
                    selected: selectedSingleOption(for: field.id),
                    onSelect: { option in
                        setValue(.singleOption(option: option, isNumericID: isNumericID), for: field.id)
                    }
                )

            case .multiOption:
                TransitionMultiOptionControl(
                    field: field,
                    selected: selectedMultiOptions(for: field.id),
                    onChange: { options in
                        setValue(.multiOption(options: options), for: field.id)
                    }
                )

            case .cascadingOption:
                TransitionCascadingOptionControl(
                    field: field,
                    selectedParent: selectedCascading(for: field.id).0,
                    selectedChild: selectedCascading(for: field.id).1,
                    onChange: { parent, child in
                        setValue(.cascadingOption(parent: parent, child: child), for: field.id)
                    }
                )

            case .sprint:
                TransitionSprintControl(
                    availableSprints: availableSprints,
                    selectedSprint: selectedSprint(for: field.id),
                    isRequired: field.isRequired,
                    onSelect: { sprint in
                        setValue(.sprint(sprint), for: field.id)
                    }
                )

            case .date:
                TransitionDateControl(
                    isoDate: selectedDate(for: field.id),
                    isRequired: field.isRequired,
                    onChange: { iso in
                        setValue(.date(iso), for: field.id)
                    }
                )

            case .user:
                TransitionUserControl(
                    selectedUser: selectedUser(for: field.id),
                    boardAssignees: boardAssignees,
                    isRequired: field.isRequired,
                    searchAssignableUsers: searchAssignableUsers,
                    onSelect: { user in
                        setValue(.user(user), for: field.id)
                    }
                )

            case .number:
                TransitionNumberControl(
                    value: selectedNumber(for: field.id),
                    placeholder: "Enter \(field.name.lowercased())…",
                    onChange: { num in
                        setValue(.number(num), for: field.id)
                    }
                )

            case .text:
                TextField(
                    "Enter \(field.name.lowercased())…",
                    text: Binding(
                        get: { selectedText(for: field.id) },
                        set: { setValue(.text($0), for: field.id) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(.callout)

            case .richText:
                PlaceholderTextEditor(
                    text: Binding(
                        get: { selectedText(for: field.id) },
                        set: { setValue(.richText($0), for: field.id) }
                    ),
                    placeholder: "Enter \(field.name.lowercased())…",
                    minHeight: 60,
                    maxHeight: 110
                )

            case .readOnly:
                Text("This field cannot be edited directly in Jiraffe.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Helpers & Submission

    private func loadInitialValues() async {
        isLoadingPrefill = true
        var initial = await fetchPrefill(prompt.ticketKey, transition.fields)

        for field in transition.fields where initial[field.id] == nil {
            if let defaultPayload = Self.defaultPayload(for: field) {
                initial[field.id] = defaultPayload
            }
        }

        fieldValues = initial
        isLoadingPrefill = false
    }

    private static func defaultPayload(for field: JiraTransitionField) -> DynamicFieldUpdatePayload? {
        switch field.editKind {
        case .singleOption(let isNumericID):
            guard let firstID = field.defaultOptionIDs.first,
                  let match = field.allowedOptions.first(where: { $0.id == firstID })
            else { return nil }
            return .singleOption(option: match, isNumericID: isNumericID)
        case .multiOption:
            let idSet = Set(field.defaultOptionIDs)
            let matches = field.allowedOptions.filter { idSet.contains($0.id) }
            return matches.isEmpty ? nil : .multiOption(options: matches)
        case .cascadingOption:
            guard let parentID = field.defaultOptionIDs.first,
                  let parent = field.allowedOptions.first(where: { $0.id == parentID })
            else { return nil }
            let child = field.defaultChildOptionID.flatMap { cid in
                parent.children.first(where: { $0.id == cid })
            }
            return .cascadingOption(parent: parent, child: child)
        case .text:
            return (field.defaultText?.isEmpty == false) ? .text(field.defaultText) : nil
        case .richText:
            return (field.defaultText?.isEmpty == false) ? .richText(field.defaultText) : nil
        case .number:
            return field.defaultText.flatMap(Double.init).map { .number($0) }
        case .date:
            return (field.defaultText?.isEmpty == false) ? .date(field.defaultText) : nil
        case .sprint, .user, .readOnly:
            return nil
        }
    }

    private func setValue(_ payload: DynamicFieldUpdatePayload, for fieldID: String) {
        fieldValues[fieldID] = payload
        modifiedFieldIDs.insert(fieldID)
        errorMessage = nil
    }

    private func submit(canSubmit: Bool) {
        guard canSubmit else { return }
        errorMessage = nil
        isSubmitting = true

        var fieldsToSend: [String: DynamicFieldUpdatePayload] = [:]
        for field in transition.fields where field.editKind != .readOnly {
            guard let payload = fieldValues[field.id],
                  field.isRequired || modifiedFieldIDs.contains(field.id)
            else { continue }
            fieldsToSend[field.id] = payload
        }

        let trimmedComment = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let commentToSend = trimmedComment.isEmpty ? nil : trimmedComment

        Task {
            do {
                try await onSubmit(fieldsToSend, commentToSend)
                isSubmitting = false
                dismiss()
            } catch {
                isSubmitting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func selectedSingleOption(for id: String) -> DynamicFieldOption? {
        if case .singleOption(let option, _) = fieldValues[id] { return option }
        return nil
    }

    private func selectedMultiOptions(for id: String) -> [DynamicFieldOption] {
        if case .multiOption(let options) = fieldValues[id] { return options }
        return []
    }

    private func selectedCascading(for id: String) -> (DynamicFieldOption?, DynamicFieldChildOption?) {
        if case .cascadingOption(let parent, let child) = fieldValues[id] { return (parent, child) }
        return (nil, nil)
    }

    private func selectedSprint(for id: String) -> Sprint? {
        if case .sprint(let sprint) = fieldValues[id] { return sprint }
        return nil
    }

    private func selectedDate(for id: String) -> String? {
        if case .date(let iso) = fieldValues[id] { return iso }
        return nil
    }

    private func selectedUser(for id: String) -> Assignee? {
        if case .user(let user) = fieldValues[id] { return user }
        return nil
    }

    private func selectedNumber(for id: String) -> Double? {
        if case .number(let num) = fieldValues[id] { return num }
        return nil
    }

    private func selectedText(for id: String) -> String {
        switch fieldValues[id] {
        case .text(let s), .richText(let s): return s ?? ""
        default: return ""
        }
    }
}

// MARK: - Field Controls (Reusing Inspector Popovers & Shared Dropdown Chrome)

private struct TransitionSingleOptionControl: View {
    let field: JiraTransitionField
    let selected: DynamicFieldOption?
    let onSelect: (DynamicFieldOption?) -> Void

    @State private var showSearchPopover = false

    var body: some View {
        let placeholder = "Select \(field.name.lowercased())…"
        if field.allowedOptions.count <= 10 {
            Menu {
                if !field.isRequired {
                    Button("None") { onSelect(nil) }
                    Divider()
                }
                ForEach(field.allowedOptions) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        if option.id == selected?.id {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                FieldDropdownTrigger(text: selected?.label, placeholder: placeholder)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        } else {
            Button {
                showSearchPopover = true
            } label: {
                FieldDropdownTrigger(text: selected?.label, placeholder: placeholder)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
                SingleOptionEditorPopover(
                    title: field.name,
                    options: field.allowedOptions,
                    selectedID: selected?.id,
                    allowsClear: !field.isRequired,
                    onSelect: onSelect
                )
            }
        }
    }
}

private struct TransitionMultiOptionControl: View {
    let field: JiraTransitionField
    let selected: [DynamicFieldOption]
    let onChange: ([DynamicFieldOption]) -> Void

    @State private var showPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !selected.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(selected) { option in
                        HStack(spacing: 5) {
                            Text(option.label)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Button {
                                onChange(selected.filter { $0.id != option.id })
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }
            }

            Button {
                showPicker = true
            } label: {
                FieldDropdownTrigger(
                    text: selected.isEmpty ? nil : "Add or edit \(field.name.lowercased())…",
                    placeholder: "Select \(field.name.lowercased())…"
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                MultiOptionEditorPopover(
                    title: field.name,
                    options: field.allowedOptions,
                    initialSelectedIDs: selected.map(\.id),
                    onSave: onChange
                )
            }
        }
    }
}

private struct TransitionCascadingOptionControl: View {
    let field: JiraTransitionField
    let selectedParent: DynamicFieldOption?
    let selectedChild: DynamicFieldChildOption?
    let onChange: (DynamicFieldOption?, DynamicFieldChildOption?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                if !field.isRequired {
                    Button("None") { onChange(nil, nil) }
                    Divider()
                }
                ForEach(field.allowedOptions) { parent in
                    Button(parent.label) { onChange(parent, parent.children.first) }
                }
            } label: {
                FieldDropdownTrigger(text: selectedParent?.label, placeholder: "Select…", showsChevron: false)
            }
            .menuStyle(.borderlessButton)

            if let parent = selectedParent, !parent.children.isEmpty {
                Menu {
                    Button("None") { onChange(parent, nil) }
                    Divider()
                    ForEach(parent.children) { child in
                        Button(child.label) { onChange(parent, child) }
                    }
                } label: {
                    FieldDropdownTrigger(text: selectedChild?.label, placeholder: "Sub-option…", showsChevron: false)
                }
                .menuStyle(.borderlessButton)
            }
        }
    }
}

private struct TransitionSprintControl: View {
    let availableSprints: [Sprint]
    let selectedSprint: Sprint?
    let isRequired: Bool
    let onSelect: (Sprint?) -> Void

    var body: some View {
        Menu {
            if !isRequired {
                Button("Backlog (No Sprint)") { onSelect(nil) }
                Divider()
            }
            ForEach(availableSprints) { sprint in
                Button {
                    onSelect(sprint)
                } label: {
                    if sprint.id == selectedSprint?.id {
                        Label(sprint.name, systemImage: "checkmark")
                    } else {
                        Text(sprint.name)
                    }
                }
            }
        } label: {
            FieldDropdownTrigger(text: selectedSprint?.name, placeholder: "Select sprint…")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }
}

private struct TransitionDateControl: View {
    let isoDate: String?
    let isRequired: Bool
    let onChange: (String?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let isoDate, let parsed = ISO8601DateOnlyFormatter.date(from: isoDate) {
                DatePicker(
                    "",
                    selection: Binding(
                        get: { parsed },
                        set: { onChange(ISO8601DateOnlyFormatter.string(from: $0)) }
                    ),
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.field)

                if !isRequired {
                    Button("Clear") { onChange(nil) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button("Set Date") {
                    onChange(ISO8601DateOnlyFormatter.string(from: Date()))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Spacer()
        }
    }
}

private struct TransitionUserControl: View {
    let selectedUser: Assignee?
    let boardAssignees: [Assignee]
    let isRequired: Bool
    let searchAssignableUsers: (String) async throws -> [Assignee]
    let onSelect: (Assignee?) -> Void

    @State private var showPicker = false

    var body: some View {
        Button {
            showPicker = true
        } label: {
            FieldDropdownTrigger(text: selectedUser?.displayName, placeholder: "Select user…") {
                if let user = selectedUser {
                    AvatarView(assignee: user, size: 18)
                }
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPicker, arrowEdge: .bottom) {
            AssigneeEditorPopover(
                currentAssignee: selectedUser,
                boardAssignees: boardAssignees,
                searchRemoteUsers: searchAssignableUsers,
                onSelect: { assignee in
                    if !isRequired || assignee != nil {
                        onSelect(assignee)
                    }
                }
            )
        }
    }
}

private struct TransitionNumberControl: View {
    let value: Double?
    let placeholder: String
    let onChange: (Double?) -> Void

    @State private var text: String = ""

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospacedDigit())
            .onAppear {
                if let value {
                    text = StoryPointsFormatter.format(value)
                }
            }
            .onChange(of: text) { _, newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    onChange(nil)
                } else if let num = Double(trimmed.replacingOccurrences(of: ",", with: ".")) {
                    onChange(num)
                }
            }
    }
}

private struct TransitionContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
