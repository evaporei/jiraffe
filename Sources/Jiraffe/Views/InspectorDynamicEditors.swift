import JiraffeCore
import SwiftUI

struct LabelsEditorPopover: View {
    let currentLabels: [String]
    let searchLabels: (String) async throws -> [String]
    let onSave: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool
    @State private var labels: [String] = []
    @State private var queryText: String = ""
    @State private var suggestions: [String] = []
    @State private var isSearching = false
    @State private var searchError: String?

    private var normalizedQuery: String {
        queryText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
    }

    private var availableSuggestions: [String] {
        let existingLower = Set(labels.map { $0.lowercased() })
        return suggestions.filter { !existingLower.contains($0.lowercased()) }
    }

    private var canCreateTypedLabel: Bool {
        guard !normalizedQuery.isEmpty else { return false }
        let alreadyAdded = labels.contains { $0.caseInsensitiveCompare(normalizedQuery) == .orderedSame }
        let inSuggestions = suggestions.contains { $0.caseInsensitiveCompare(normalizedQuery) == .orderedSame }
        return !alreadyAdded && !inSuggestions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit Labels")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField("Search or create label…", text: $queryText)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    if let exact = availableSuggestions.first(where: {
                        $0.caseInsensitiveCompare(normalizedQuery) == .orderedSame
                    }) {
                        addLabel(exact)
                    } else if availableSuggestions.count == 1 && !canCreateTypedLabel {
                        addLabel(availableSuggestions[0])
                    } else {
                        addLabel(normalizedQuery)
                    }
                }

            // Live Jira label autocomplete results
            if !normalizedQuery.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    if isSearching && availableSuggestions.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Searching labels…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                    } else if let searchError {
                        Text(searchError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 6)
                    } else {
                        if !availableSuggestions.isEmpty {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(availableSuggestions, id: \.self) { match in
                                        PopoverOptionRow(isSelected: false) {
                                            Text(match)
                                                .font(.callout)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                        } action: {
                                            addLabel(match)
                                        }
                                    }
                                }
                            }
                            .frame(height: min(160, max(32, CGFloat(availableSuggestions.count) * 28)))
                        }

                        if canCreateTypedLabel {
                            PopoverOptionRow(isSelected: false) {
                                HStack(spacing: 6) {
                                    Image(systemName: "plus.circle")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                    Text("Create \"\(normalizedQuery)\"")
                                        .font(.callout)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                            } action: {
                                addLabel(normalizedQuery)
                            }
                        }
                    }
                }
                .padding(4)
                .background(
                    Color(nsColor: .textBackgroundColor).opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                )
            }

            // Currently selected labels
            VStack(alignment: .leading, spacing: 4) {
                Text("Selected (\(labels.count))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                if labels.isEmpty {
                    Text("No labels")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 2)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(labels, id: \.self) { label in
                                HStack(spacing: 6) {
                                    Text(label)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        labels.removeAll { $0 == label }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Remove \(label)")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Color(nsColor: .quaternaryLabelColor).opacity(0.35),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                        }
                    }
                    .frame(height: min(140, max(32, CGFloat(labels.count) * 28)))
                }
            }

            Divider()

            HStack {
                if !labels.isEmpty {
                    Button("Clear All") {
                        labels.removeAll()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                Spacer()
                Button("Save") {
                    if !normalizedQuery.isEmpty,
                       availableSuggestions.first(where: { $0.caseInsensitiveCompare(normalizedQuery) == .orderedSame }) != nil
                        || canCreateTypedLabel
                    {
                        addLabel(normalizedQuery)
                    }
                    dismiss()
                    onSave(labels)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 285)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            labels = currentLabels
            isFieldFocused = true
        }
        .task(id: normalizedQuery) {
            guard !normalizedQuery.isEmpty else {
                suggestions = []
                searchError = nil
                isSearching = false
                return
            }
            isSearching = true
            searchError = nil
            do {
                try await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                suggestions = try await searchLabels(normalizedQuery)
            } catch is CancellationError {
                return
            } catch {
                searchError = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func addLabel(_ raw: String) {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        guard !trimmed.isEmpty else { return }
        if !labels.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            labels.append(trimmed)
        }
        queryText = ""
        suggestions = []
    }
}

struct SingleOptionEditorPopover: View {
    let title: String
    let options: [DynamicFieldOption]
    let selectedID: String?
    let onSelect: (DynamicFieldOption?) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isSearchFocused: Bool
    @State private var query = ""

    private var filteredOptions: [DynamicFieldOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return options }
        return options.filter { $0.label.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            if options.count > 7 {
                TextField("Filter…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearchFocused)
            }

            if filteredOptions.count <= 10 && options.count <= 10 {
                optionRows
            } else {
                ScrollView {
                    optionRows
                }
                .frame(height: 250)
            }
        }
        .padding(10)
        .frame(width: 245)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if options.count > 7 {
                isSearchFocused = true
            }
        }
    }

    private var optionRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                PopoverOptionRow(isSelected: selectedID == nil) {
                    Text("None")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } action: {
                    dismiss()
                    if selectedID != nil {
                        onSelect(nil)
                    }
                }
            }

            ForEach(filteredOptions) { option in
                let isCurrent = selectedID == option.id
                PopoverOptionRow(isSelected: isCurrent) {
                    Text(option.label)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } action: {
                    dismiss()
                    if !isCurrent {
                        onSelect(option)
                    }
                }
            }
        }
    }
}

struct MultiOptionEditorPopover: View {
    let title: String
    let options: [DynamicFieldOption]
    let initialSelectedIDs: [String]
    let onSave: ([DynamicFieldOption]) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isSearchFocused: Bool
    @State private var selectedIDs: Set<String> = []
    @State private var query = ""

    private var filteredOptions: [DynamicFieldOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return options }
        return options.filter { $0.label.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if options.count > 7 {
                TextField("Filter…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearchFocused)
            }

            if options.count <= 9 {
                rows
            } else {
                ScrollView {
                    rows
                }
                .frame(height: 230)
            }

            Divider()

            HStack {
                if !selectedIDs.isEmpty {
                    Button("Clear") {
                        selectedIDs.removeAll()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                Spacer()
                Button("Save") {
                    let chosen = options.filter { selectedIDs.contains($0.id) }
                    dismiss()
                    onSave(chosen)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(width: 255)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            selectedIDs = Set(initialSelectedIDs)
            if options.count > 7 {
                isSearchFocused = true
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(filteredOptions) { option in
                let isPicked = selectedIDs.contains(option.id)
                PopoverOptionRow(isSelected: isPicked) {
                    Text(option.label)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } action: {
                    if isPicked {
                        selectedIDs.remove(option.id)
                    } else {
                        selectedIDs.insert(option.id)
                    }
                }
            }
        }
    }
}

struct CascadingOptionEditorPopover: View {
    let title: String
    let options: [DynamicFieldOption]
    let initialParentID: String?
    let initialChildID: String?
    let onSave: (DynamicFieldOption?, DynamicFieldOption?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedParentID: String?
    @State private var selectedChildID: String?

    private var selectedParent: DynamicFieldOption? {
        options.first(where: { $0.id == selectedParentID })
    }

    private var selectedChild: DynamicFieldOption? {
        selectedParent?.children.first(where: { $0.id == selectedChildID })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Category", selection: $selectedParentID) {
                Text("None").tag(String?.none)
                ForEach(options) { opt in
                    Text(opt.label).tag(Optional(opt.id))
                }
            }
            .labelsHidden()
            .onChange(of: selectedParentID) { _, newParent in
                let children = options.first(where: { $0.id == newParent })?.children ?? []
                if !children.contains(where: { $0.id == selectedChildID }) {
                    selectedChildID = nil
                }
            }

            if let parent = selectedParent, !parent.children.isEmpty {
                Picker("Sub-category", selection: $selectedChildID) {
                    Text("None").tag(String?.none)
                    ForEach(parent.children) { child in
                        Text(child.label).tag(Optional(child.id))
                    }
                }
                .labelsHidden()
            }

            HStack {
                if selectedParentID != nil {
                    Button("Clear") {
                        dismiss()
                        onSave(nil, nil)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                Spacer()
                Button("Save") {
                    dismiss()
                    onSave(selectedParent, selectedChild)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 250)
        .onAppear {
            selectedParentID = initialParentID
            selectedChildID = initialChildID
        }
    }
}

struct DateFieldEditorPopover: View {
    let title: String
    let currentISODate: String?
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pickedDate = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Today") {
                    pickedDate = Date()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            DatePicker(
                title,
                selection: $pickedDate,
                displayedComponents: [.date]
            )
            .datePickerStyle(.graphical)
            .labelsHidden()

            HStack {
                if currentISODate != nil {
                    Button("Clear") {
                        dismiss()
                        onSave(nil)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                Spacer()
                Button("Save") {
                    dismiss()
                    onSave(Self.formatISO(pickedDate))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .onAppear {
            if let currentISODate, let parsed = Self.parseISO(currentISODate) {
                pickedDate = parsed
            } else {
                pickedDate = Date()
            }
        }
    }

    private static func parseISO(_ iso: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: iso)
    }

    private static func formatISO(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

struct SprintEditorPopover: View {
    let currentSprintID: Int?
    let sprints: [Sprint]
    let onSelect: (Sprint?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Move to Sprint")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.top, 2)

            if sprints.count <= 11 {
                sprintRows
            } else {
                ScrollView {
                    sprintRows
                }
                .frame(height: 280)
            }
        }
        .padding(8)
        .frame(width: 265)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sprintRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopoverOptionRow(isSelected: currentSprintID == nil) {
                Text("Backlog (No Sprint)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } action: {
                dismiss()
                if currentSprintID != nil {
                    onSelect(nil)
                }
            }

            Divider()
                .padding(.vertical, 2)

            ForEach(sprints) { sprint in
                let isCurrent = currentSprintID == sprint.id
                PopoverOptionRow(isSelected: isCurrent) {
                    HStack(spacing: 6) {
                        Text(sprint.name)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if sprint.state == .active {
                            Text("ACTIVE")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }
                } action: {
                    dismiss()
                    if !isCurrent {
                        onSelect(sprint)
                    }
                }
            }
        }
    }
}

struct NumberFieldEditorPopover: View {
    let title: String
    let currentText: String?
    let onSave: (Double?) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool
    @State private var input = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField("Number", text: $input)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { commit() }

            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            HStack {
                if currentText != nil {
                    Button("Clear") {
                        dismiss()
                        onSave(nil)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                Spacer()
                Button("Save") { commit() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 220)
        .onAppear {
            input = currentText ?? ""
            isFocused = true
        }
    }

    private func commit() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            dismiss()
            onSave(nil)
            return
        }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized) else {
            error = "Enter a valid number."
            return
        }
        dismiss()
        onSave(value)
    }
}

struct TextFieldEditorPopover: View {
    let title: String
    let currentText: String?
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool
    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(title, text: $input)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { commit() }

            HStack {
                if currentText != nil {
                    Button("Clear") {
                        dismiss()
                        onSave(nil)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                Spacer()
                Button("Save") { commit() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear {
            input = currentText ?? ""
            isFocused = true
        }
    }

    private func commit() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        onSave(trimmed.isEmpty ? nil : trimmed)
    }
}
