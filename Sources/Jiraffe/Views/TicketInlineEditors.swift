import JiraffeCore
import SwiftUI

struct StatusEditorPopover: View {
    let currentStatusName: String
    let fetchTransitions: () async throws -> [JiraTransition]
    let onSelect: (JiraTransition) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var transitions: [JiraTransition] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Change Status")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading transitions…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(8)
                    .frame(maxWidth: 220, alignment: .leading)
            } else if transitions.isEmpty {
                Text("No available transitions")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(10)
            } else if transitions.count <= 14 {
                transitionList
            } else {
                ScrollView {
                    transitionList
                }
                .frame(height: 340)
            }
        }
        .padding(8)
        .frame(minWidth: 215)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            isLoading = true
            errorMessage = nil
            do {
                transitions = try await fetchTransitions()
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private var transitionList: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(transitions) { transition in
                let isCurrent = transition.toStatus.name.caseInsensitiveCompare(currentStatusName) == .orderedSame
                PopoverOptionRow(isSelected: isCurrent) {
                    HStack(spacing: 6) {
                        StatusBadgeView(status: transition.toStatus)
                        if transition.requiresPrompt && !isCurrent {
                            Image(systemName: "rectangle.and.pencil.and.ellipsis")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .help("Requires fields before transitioning")
                        }
                    }
                } action: {
                    dismiss()
                    if !isCurrent {
                        onSelect(transition)
                    }
                }
            }
        }
    }
}

struct PriorityEditorPopover: View {
    let currentPriorityName: String?
    let priorities: [JiraPriorityOption]
    let onSelect: (JiraPriorityOption) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Set Priority")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(priorities) { priority in
                    let isCurrent = currentPriorityName?.caseInsensitiveCompare(priority.name) == .orderedSame
                    PopoverOptionRow(isSelected: isCurrent) {
                        HStack(spacing: 8) {
                            PriorityIconView(priorityName: priority.name, showsHoverTooltip: false)
                            Text(priority.name)
                                .font(.callout)
                                .foregroundStyle(.primary)
                        }
                    } action: {
                        dismiss()
                        if !isCurrent {
                            onSelect(priority)
                        }
                    }
                }
            }
        }
        .padding(8)
        .frame(minWidth: 165)
    }
}

struct StoryPointsEditorPopover: View {
    let currentPoints: Double?
    let onSave: (Double?) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool
    @State private var inputText: String = ""
    @State private var validationError: String?

    private let presets: [Double] = [0.5, 1, 2, 3, 5, 8, 13]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Story Points")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField("Points (e.g. 3)", text: $inputText)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    commitTextField()
                }

            if let validationError {
                Text(validationError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            // Quick-pick Fibonacci presets
            HStack(spacing: 5) {
                ForEach(presets, id: \.self) { value in
                    let isCurrent = currentPoints == value
                    Button {
                        dismiss()
                        onSave(value)
                    } label: {
                        Text(StoryPointsFormatter.format(value))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .frame(minWidth: 26, minHeight: 22)
                            .background(
                                isCurrent
                                    ? Color.accentColor.opacity(0.2)
                                    : Color(nsColor: .quaternaryLabelColor).opacity(0.35),
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(isCurrent ? Color.accentColor : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                if currentPoints != nil {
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
                    commitTextField()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 248)
        .onAppear {
            if let currentPoints {
                inputText = StoryPointsFormatter.format(currentPoints)
            }
            isFieldFocused = true
        }
    }

    private func commitTextField() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            dismiss()
            onSave(nil)
            return
        }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let parsed = Double(normalized), parsed >= 0 else {
            validationError = "Enter a valid non-negative number."
            return
        }
        dismiss()
        onSave(parsed)
    }
}

struct AssigneeEditorPopover: View {
    let currentAssignee: Assignee?
    let boardAssignees: [Assignee]
    let searchRemoteUsers: (String) async throws -> [Assignee]
    let onSelect: (Assignee?) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isSearchFocused: Bool
    @State private var query: String = ""
    @State private var remoteUsers: [Assignee] = []
    @State private var isSearchingRemote = false
    @State private var searchError: String?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredBoardAssignees: [Assignee] {
        if trimmedQuery.isEmpty {
            return boardAssignees
        }
        return boardAssignees.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private func computeUniqueRemoteUsers(excluding boardMatches: [Assignee]) -> [Assignee] {
        let existingIDs = Set(boardMatches.map(\.filterID))
        return remoteUsers.filter { !existingIDs.contains($0.filterID) }
    }

    var body: some View {
        let boardMatches = filteredBoardAssignees
        let remoteMatches = computeUniqueRemoteUsers(excluding: boardMatches)

        VStack(alignment: .leading, spacing: 8) {
            TextField("Search people…", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if trimmedQuery.isEmpty || "unassigned".localizedCaseInsensitiveContains(trimmedQuery) {
                        PopoverOptionRow(isSelected: currentAssignee == nil) {
                            HStack(spacing: 8) {
                                AvatarView(assignee: nil, size: 20)
                                Text("Unassigned")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        } action: {
                            dismiss()
                            if currentAssignee != nil {
                                onSelect(nil)
                            }
                        }
                    }

                    if !boardMatches.isEmpty {
                        sectionHeader("Board Team")
                        ForEach(boardMatches, id: \.filterID) { person in
                            assigneeRow(person)
                        }
                    }

                    if !trimmedQuery.isEmpty {
                        if isSearchingRemote {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Searching Jira…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        } else if !remoteMatches.isEmpty {
                            sectionHeader("All Assignable Users")
                            ForEach(remoteMatches, id: \.filterID) { person in
                                assigneeRow(person)
                            }
                        } else if let searchError {
                            Text(searchError)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        } else if boardMatches.isEmpty {
                            Text("No matching users")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                    }
                }
            }
            .frame(height: 280)
        }
        .padding(10)
        .frame(width: 260)
        .onAppear {
            isSearchFocused = true
        }
        .task(id: trimmedQuery) {
            guard !trimmedQuery.isEmpty else {
                remoteUsers = []
                searchError = nil
                isSearchingRemote = false
                return
            }
            searchError = nil
            do {
                try await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                isSearchingRemote = true
                remoteUsers = try await searchRemoteUsers(trimmedQuery)
            } catch is CancellationError {
                isSearchingRemote = false
                return
            } catch {
                searchError = error.localizedDescription
            }
            isSearchingRemote = false
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func assigneeRow(_ person: Assignee) -> some View {
        let isCurrent = currentAssignee?.filterID == person.filterID
        return PopoverOptionRow(isSelected: isCurrent) {
            HStack(spacing: 8) {
                AvatarView(assignee: person, size: 20)
                Text(person.displayName)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } action: {
            dismiss()
            if !isCurrent {
                onSelect(person)
            }
        }
    }
}

struct PopoverOptionRow<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                content()
                Spacer(minLength: 6)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovered
                    ? Color.primary.opacity(0.08)
                    : (isSelected ? Color.accentColor.opacity(0.08) : Color.clear),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
