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

    private var transition: JiraTransition {
        prompt.transition
    }

    private var missingRequiredFields: [JiraTransitionField] {
        transition.fields.filter { field in
            guard field.isRequired, field.editKind != .readOnly else { return false }
            guard let payload = fieldValues[field.id] else { return true }
            return payload.isEmptyValue
        }
    }

    private var canSubmit: Bool {
        !isSubmitting && !isLoadingPrefill && missingRequiredFields.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header: ticket key + status transition arrow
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
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading current field values…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(transition.fields) { field in
                            transitionFieldRow(field)
                        }

                        // Optional transition comment (just like Jira web transition modal)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Comment (optional)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            ZStack(alignment: .topLeading) {
                                TextEditor(text: $commentText)
                                    .font(.callout)
                                    .scrollContentBackground(.hidden)
                                    .padding(6)
                                    .frame(minHeight: 62, maxHeight: 100)

                                if commentText.isEmpty {
                                    Text("Add a transition comment…")
                                        .font(.callout)
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 8)
                                        .allowsHitTesting(false)
                                }
                            }
                            .background(
                                Color(nsColor: .textBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 420)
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

            // Footer
            HStack(spacing: 8) {
                if !missingRequiredFields.isEmpty && !isLoadingPrefill {
                    Text("Required: \(missingRequiredFields.map(\.name).joined(separator: ", "))")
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

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSubmitting)

                Button {
                    submit()
                } label: {
                    if isSubmitting {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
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
        .frame(width: 480)
        .task {
            await loadInitialValues()
        }
    }

    // MARK: - Field Row Builder

    @ViewBuilder
    private func transitionFieldRow(_ field: JiraTransitionField) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                Text(field.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                    isNumericID: isNumericID,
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
                TextEditor(
                    text: Binding(
                        get: { selectedText(for: field.id) },
                        set: { setValue(.richText($0), for: field.id) }
                    )
                )
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 60, maxHeight: 110)
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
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
        let prefill = await fetchPrefill(prompt.ticketKey, transition.fields)
        var initial = prefill

        // Apply Jira field defaults for any field not already populated on the ticket
        for field in transition.fields where initial[field.id] == nil {
            switch field.editKind {
            case .singleOption(let isNumericID):
                if let firstID = field.defaultOptionIDs.first,
                   let match = field.allowedOptions.first(where: { $0.id == firstID })
                {
                    initial[field.id] = .singleOption(option: match, isNumericID: isNumericID)
                }
            case .multiOption:
                let idSet = Set(field.defaultOptionIDs)
                let matches = field.allowedOptions.filter { idSet.contains($0.id) }
                if !matches.isEmpty {
                    initial[field.id] = .multiOption(options: matches)
                }
            case .cascadingOption:
                if let parentID = field.defaultOptionIDs.first,
                   let parent = field.allowedOptions.first(where: { $0.id == parentID })
                {
                    let child = field.defaultChildOptionID.flatMap { cid in
                        parent.children.first(where: { $0.id == cid })
                    }
                    initial[field.id] = .cascadingOption(parent: parent, child: child)
                }
            case .text:
                if let text = field.defaultText, !text.isEmpty {
                    initial[field.id] = .text(text)
                }
            case .richText:
                if let text = field.defaultText, !text.isEmpty {
                    initial[field.id] = .richText(text)
                }
            case .number:
                if let text = field.defaultText, let num = Double(text) {
                    initial[field.id] = .number(num)
                }
            case .date:
                if let text = field.defaultText, !text.isEmpty {
                    initial[field.id] = .date(text)
                }
            case .sprint, .user, .readOnly:
                break
            }
        }

        fieldValues = initial
        isLoadingPrefill = false
    }

    private func setValue(_ payload: DynamicFieldUpdatePayload, for fieldID: String) {
        fieldValues[fieldID] = payload
        modifiedFieldIDs.insert(fieldID)
        errorMessage = nil
    }

    private func submit() {
        guard canSubmit else { return }
        errorMessage = nil
        isSubmitting = true

        var fieldsToSend: [String: DynamicFieldUpdatePayload] = [:]
        for field in transition.fields {
            guard field.editKind != .readOnly else { continue }
            guard let payload = fieldValues[field.id] else { continue }
            // Send required fields always, plus any optional field the user explicitly modified
            // (or pre-filled non-empty values for required fields).
            if field.isRequired || modifiedFieldIDs.contains(field.id) {
                fieldsToSend[field.id] = payload
            }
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

    private func selectedCascading(for id: String) -> (DynamicFieldOption?, DynamicFieldOption?) {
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

// MARK: - Field Controls

private struct TransitionSingleOptionControl: View {
    let field: JiraTransitionField
    let isNumericID: Bool
    let selected: DynamicFieldOption?
    let onSelect: (DynamicFieldOption?) -> Void

    @State private var showSearchPopover = false
    @State private var filterText = ""

    private var filteredOptions: [DynamicFieldOption] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return field.allowedOptions }
        return field.allowedOptions.filter { $0.label.lowercased().contains(q) }
    }

    var body: some View {
        if field.allowedOptions.count <= 10 {
            Menu {
                if !field.isRequired {
                    Button("None") {
                        onSelect(nil)
                    }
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
                dropdownLabel(text: selected?.label, placeholder: "Select \(field.name.lowercased())…")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        } else {
            Button {
                filterText = ""
                showSearchPopover = true
            } label: {
                dropdownLabel(text: selected?.label, placeholder: "Select \(field.name.lowercased())…")
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Filter \(field.name.lowercased())…", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if !field.isRequired {
                                PopoverOptionRow(isSelected: selected == nil) {
                                    Text("None")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                } action: {
                                    onSelect(nil)
                                    showSearchPopover = false
                                }
                            }
                            ForEach(filteredOptions) { option in
                                PopoverOptionRow(isSelected: option.id == selected?.id) {
                                    Text(option.label)
                                        .font(.callout)
                                        .foregroundStyle(.primary)
                                } action: {
                                    onSelect(option)
                                    showSearchPopover = false
                                }
                            }
                        }
                    }
                    .frame(height: 240)
                }
                .padding(10)
                .frame(width: 280)
            }
        }
    }

    private func dropdownLabel(text: String?, placeholder: String) -> some View {
        HStack {
            Text(text ?? placeholder)
                .font(.callout)
                .foregroundStyle(text == nil ? .tertiary : .primary)
                .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

private struct TransitionMultiOptionControl: View {
    let field: JiraTransitionField
    let selected: [DynamicFieldOption]
    let onChange: ([DynamicFieldOption]) -> Void

    @State private var showPicker = false
    @State private var filterText = ""

    private var selectedIDs: Set<String> {
        Set(selected.map(\.id))
    }

    private var filteredOptions: [DynamicFieldOption] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return field.allowedOptions }
        return field.allowedOptions.filter { $0.label.lowercased().contains(q) }
    }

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
                filterText = ""
                showPicker = true
            } label: {
                HStack {
                    Text(selected.isEmpty ? "Select \(field.name.lowercased())…" : "Add or edit \(field.name.lowercased())…")
                        .font(.callout)
                        .foregroundStyle(selected.isEmpty ? .tertiary : .secondary)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showPicker, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Search \(field.name.lowercased())…", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(filteredOptions) { option in
                                let isChosen = selectedIDs.contains(option.id)
                                Button {
                                    toggle(option)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isChosen ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(isChosen ? Color.accentColor : .secondary)
                                        Text(option.label)
                                            .font(.callout)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(height: 220)
                }
                .padding(10)
                .frame(width: 280)
            }
        }
    }

    private func toggle(_ option: DynamicFieldOption) {
        if selectedIDs.contains(option.id) {
            onChange(selected.filter { $0.id != option.id })
        } else {
            onChange(selected + [option])
        }
    }
}

private struct TransitionCascadingOptionControl: View {
    let field: JiraTransitionField
    let selectedParent: DynamicFieldOption?
    let selectedChild: DynamicFieldOption?
    let onChange: (DynamicFieldOption?, DynamicFieldOption?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                if !field.isRequired {
                    Button("None") { onChange(nil, nil) }
                    Divider()
                }
                ForEach(field.allowedOptions) { parent in
                    Button(parent.label) {
                        onChange(parent, parent.children.first)
                    }
                }
            } label: {
                Text(selectedParent?.label ?? "Select…")
                    .font(.callout)
                    .foregroundStyle(selectedParent == nil ? .tertiary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                    )
            }
            .menuStyle(.borderlessButton)

            if let parent = selectedParent, !parent.children.isEmpty {
                Menu {
                    Button("None") { onChange(parent, nil) }
                    Divider()
                    ForEach(parent.children) { child in
                        Button(child.label) {
                            onChange(parent, child)
                        }
                    }
                } label: {
                    Text(selectedChild?.label ?? "Sub-option…")
                        .font(.callout)
                        .foregroundStyle(selectedChild == nil ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                        )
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
                Button("Backlog (No Sprint)") {
                    onSelect(nil)
                }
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
            HStack {
                Text(selectedSprint?.name ?? "Select sprint…")
                    .font(.callout)
                    .foregroundStyle(selectedSprint == nil ? .tertiary : .primary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }
}

private struct TransitionDateControl: View {
    let isoDate: String?
    let isRequired: Bool
    let onChange: (String?) -> Void

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    var body: some View {
        HStack(spacing: 8) {
            if let isoDate, let parsed = Self.formatter.date(from: isoDate) {
                DatePicker(
                    "",
                    selection: Binding(
                        get: { parsed },
                        set: { onChange(Self.formatter.string(from: $0)) }
                    ),
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.field)

                if !isRequired {
                    Button("Clear") {
                        onChange(nil)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } else {
                Button("Set Date") {
                    onChange(Self.formatter.string(from: Date()))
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
            HStack(spacing: 6) {
                if let user = selectedUser {
                    AvatarView(assignee: user, size: 18)
                    Text(user.displayName)
                        .font(.callout)
                        .foregroundStyle(.primary)
                } else {
                    Text("Select user…")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )
            .contentShape(Rectangle())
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
