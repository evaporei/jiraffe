import JiraffeCore
import SwiftUI

struct TempoLogTimeDraft: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let startTimeSeconds: Int
    let durationSeconds: Int
    let preselectedIssue: TempoIssueSummary?
    let initialDescription: String
    let editingWorklog: TempoWorklog?

    init(
        date: Date,
        startTimeSeconds: Int,
        durationSeconds: Int,
        preselectedIssue: TempoIssueSummary? = nil,
        initialDescription: String = "",
        editingWorklog: TempoWorklog? = nil
    ) {
        self.date = date
        self.startTimeSeconds = max(0, min(86_100, startTimeSeconds))
        self.durationSeconds = max(900, min(24 * 3600, durationSeconds))
        self.preselectedIssue = preselectedIssue
        self.initialDescription = initialDescription
        self.editingWorklog = editingWorklog
    }
}

struct TempoLogTimeSheet: View {
    let draft: TempoLogTimeDraft
    @Bindable var viewModel: TempoViewModel
    let knownTickets: [Ticket]
    let onLogged: (TempoWorklog) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedIssue: TempoIssueSummary?
    @State private var issueQuery: String = ""
    @State private var remoteResults: [TempoIssueSummary] = []
    @State private var isSearchingIssues = false
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var isIssueSearchFocused: Bool

    @State private var date: Date
    @State private var startTimeSeconds: Int
    @State private var durationSeconds: Int
    @State private var durationText: String
    @State private var descriptionText: String

    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private static let quarterHourSlots: [Int] = stride(from: 0, to: 24 * 3600, by: 900).map { $0 }
    private static let endTimeSlots: [Int] = stride(from: 900, through: 24 * 3600, by: 900).map { $0 }
    private static let quickDurations: [(String, Int)] = [
        ("15m", 900),
        ("30m", 1800),
        ("1h", 3600),
        ("1h 30m", 5400),
        ("2h", 7200),
        ("4h", 14_400)
    ]

    init(
        draft: TempoLogTimeDraft,
        viewModel: TempoViewModel,
        knownTickets: [Ticket],
        onLogged: @escaping (TempoWorklog) -> Void
    ) {
        self.draft = draft
        self.viewModel = viewModel
        self.knownTickets = knownTickets
        self.onLogged = onLogged
        _selectedIssue = State(initialValue: draft.preselectedIssue)
        _date = State(initialValue: draft.date)
        _startTimeSeconds = State(initialValue: draft.startTimeSeconds)
        _durationSeconds = State(initialValue: draft.durationSeconds)
        _durationText = State(initialValue: TempoDurationFormatter.format(seconds: draft.durationSeconds))
        _descriptionText = State(initialValue: draft.initialDescription)
    }

    private var endTimeSeconds: Int {
        min(86_400, startTimeSeconds + durationSeconds)
    }

    private var trimmedQuery: String {
        issueQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingFavorites: [TempoIssueSummary] {
        let all = viewModel.favoriteIssues
        let q = trimmedQuery.lowercased()
        if q.isEmpty { return all }
        return all.filter {
            $0.key.lowercased().contains(q) || $0.summary.lowercased().contains(q)
        }
    }

    private var nonFavoriteCandidates: [TempoIssueSummary] {
        let favKeys = Set(viewModel.favoriteIssues.map { $0.key.uppercased() })
        let allLocal = viewModel.candidateIssues(knownTickets: knownTickets)
        let q = trimmedQuery.lowercased()

        var seen = favKeys
        var combined: [TempoIssueSummary] = []

        let filteredLocal: [TempoIssueSummary]
        if q.isEmpty {
            filteredLocal = allLocal
        } else {
            filteredLocal = allLocal.filter {
                $0.key.lowercased().contains(q) || $0.summary.lowercased().contains(q)
            }
        }

        for item in filteredLocal + remoteResults {
            if seen.insert(item.key.uppercased()).inserted {
                combined.append(item)
            }
        }
        return Array(combined.prefix(q.isEmpty ? 8 : 10))
    }

    private var firstSelectableCandidate: TempoIssueSummary? {
        matchingFavorites.first ?? nonFavoriteCandidates.first
    }

    private var parsedDurationSeconds: Int? {
        TempoDurationFormatter.parseDurationSeconds(durationText)
    }

    private var isEditing: Bool {
        draft.editingWorklog != nil
    }

    private var canSubmit: Bool {
        (isEditing || selectedIssue != nil) && parsedDurationSeconds != nil && !isSubmitting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Sheet title header
            HStack(spacing: 8) {
                Image(systemName: isEditing ? "clock.arrow.2.circlepath" : "clock.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(isEditing ? "Edit Time Log" : "Log Time")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(TempoDurationFormatter.formatClock(secondsFromMidnight: startTimeSeconds)) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: endTimeSeconds))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider()

            // 1. Issue Picker
            VStack(alignment: .leading, spacing: 6) {
                Text("Issue")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let issue = selectedIssue {
                    HStack(spacing: 8) {
                        IssueTypeIconView(issueTypeName: issue.issueTypeName, size: 15, showsHoverTooltip: false)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(issue.key)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(issue.summary)
                                .font(.callout.weight(.medium))
                                .lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        let isFav = viewModel.isFavoriteIssue(key: issue.key)
                        Button {
                            viewModel.toggleFavoriteIssue(issue)
                        } label: {
                            Image(systemName: isFav ? "star.fill" : "star")
                                .font(.callout)
                                .foregroundStyle(isFav ? Color.yellow : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(isFav ? "Remove from Favorites" : "Add to Favorites")

                        if !isEditing {
                            Button {
                                selectedIssue = nil
                                issueQuery = ""
                                remoteResults = []
                                isIssueSearchFocused = true
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Change issue")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                    )
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Search by issue key (e.g. CORELXP-10410) or title…", text: $issueQuery)
                                .textFieldStyle(.plain)
                                .font(.callout)
                                .focused($isIssueSearchFocused)
                                .onChange(of: issueQuery) { _, newValue in
                                    scheduleRemoteSearch(for: newValue)
                                }
                                .onSubmit {
                                    if let first = firstSelectableCandidate {
                                        selectIssue(first)
                                    }
                                }
                            if isSearchingIssues {
                                ProgressView()
                                    .controlSize(.mini)
                            } else if !issueQuery.isEmpty {
                                Button {
                                    issueQuery = ""
                                    remoteResults = []
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            Color(nsColor: .textBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    isIssueSearchFocused
                                        ? Color.accentColor.opacity(0.8)
                                        : Color(nsColor: .separatorColor).opacity(0.6),
                                    lineWidth: isIssueSearchFocused ? 1.5 : 1
                                )
                        )

                        if !matchingFavorites.isEmpty || !nonFavoriteCandidates.isEmpty {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    if !matchingFavorites.isEmpty {
                                        HStack(spacing: 4) {
                                            Image(systemName: "star.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.yellow)
                                            Text("Favorites")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.top, 4)
                                        .padding(.bottom, 2)

                                        ForEach(matchingFavorites, id: \.key) { item in
                                            candidateRow(item, isFavorite: true)
                                        }
                                    }

                                    if !nonFavoriteCandidates.isEmpty {
                                        if !matchingFavorites.isEmpty {
                                            Divider()
                                                .padding(.vertical, 4)
                                                .padding(.horizontal, 6)
                                        }
                                        Text(trimmedQuery.isEmpty ? "Recent & Board" : "Search Results")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.top, matchingFavorites.isEmpty ? 4 : 0)
                                            .padding(.bottom, 2)

                                        ForEach(nonFavoriteCandidates, id: \.key) { item in
                                            candidateRow(item, isFavorite: false)
                                        }
                                    }
                                }
                                .padding(4)
                            }
                            .frame(maxHeight: 185)
                            .background(
                                Color(nsColor: .controlBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                            )
                        } else if !trimmedQuery.isEmpty && !isSearchingIssues {
                            Text("No matching Jira issues found.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                    }
                }
            }

            // 2. Date & Time Row
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Date")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    DatePicker("", selection: $date, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.field)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Start")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { snappedStartSlot },
                        set: { newStart in
                            startTimeSeconds = newStart
                            if startTimeSeconds + durationSeconds > 86_400 {
                                let clamped = max(900, 86_400 - startTimeSeconds)
                                durationSeconds = clamped
                                durationText = TempoDurationFormatter.format(seconds: clamped)
                            }
                        }
                    )) {
                        ForEach(Self.quarterHourSlots, id: \.self) { secs in
                            Text(TempoDurationFormatter.formatClock(secondsFromMidnight: secs))
                                .tag(secs)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 88)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("End")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { snappedEndSlot },
                        set: { newEnd in
                            let diff = max(900, newEnd - startTimeSeconds)
                            durationSeconds = diff
                            durationText = TempoDurationFormatter.format(seconds: diff)
                        }
                    )) {
                        ForEach(Self.endTimeSlots.filter { $0 > startTimeSeconds }, id: \.self) { secs in
                            Text(TempoDurationFormatter.formatClock(secondsFromMidnight: secs))
                                .tag(secs)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 88)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Duration")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("1h 30m", text: $durationText)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospacedDigit())
                        .frame(width: 88)
                        .onChange(of: durationText) { _, newValue in
                            if let parsed = TempoDurationFormatter.parseDurationSeconds(newValue) {
                                durationSeconds = min(parsed, max(900, 86_400 - startTimeSeconds))
                            }
                        }
                }
            }

            // Quick duration preset chips
            HStack(spacing: 6) {
                ForEach(Self.quickDurations, id: \.1) { label, secs in
                    let isActive = durationSeconds == secs
                    Button(label) {
                        let clamped = min(secs, max(900, 86_400 - startTimeSeconds))
                        durationSeconds = clamped
                        durationText = TempoDurationFormatter.format(seconds: clamped)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(isActive ? .semibold : .medium).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        isActive ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isActive ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor).opacity(0.5),
                                lineWidth: 1
                            )
                    )
                }
                Spacer()
            }

            // 3. Description
            VStack(alignment: .leading, spacing: 5) {
                Text("Description")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $descriptionText)
                        .font(.callout)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 74, maxHeight: 110)

                    if descriptionText.isEmpty {
                        Text("What did you work on? (optional)")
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

            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            // Footer buttons
            HStack {
                Text(isEditing ? "⌘↩ to save changes" : "⌘↩ to log time")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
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
                            Text(isEditing ? "Saving…" : "Logging…")
                        }
                    } else {
                        Text(isEditing ? "Save Changes" : "Log Time")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSubmit)
            }
        }
        .padding(18)
        .frame(width: 470)
        .onAppear {
            if selectedIssue == nil {
                isIssueSearchFocused = true
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private var snappedStartSlot: Int {
        max(0, min(85_500, (startTimeSeconds / 900) * 900))
    }

    private var snappedEndSlot: Int {
        let rawEnd = startTimeSeconds + durationSeconds
        let snapped = ((rawEnd + 450) / 900) * 900
        return max(snappedStartSlot + 900, min(86_400, snapped))
    }

    @ViewBuilder
    private func candidateRow(_ item: TempoIssueSummary, isFavorite: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                selectIssue(item)
            } label: {
                HStack(spacing: 7) {
                    IssueTypeIconView(
                        issueTypeName: item.issueTypeName,
                        size: 13,
                        showsHoverTooltip: false
                    )
                    Text(item.key)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text(item.summary)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(IssueCandidateRowStyle())

            Button {
                viewModel.toggleFavoriteIssue(item)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(isFavorite ? Color.yellow : Color.secondary.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isFavorite ? "Remove from Favorites" : "Star as Favorite")
        }
    }

    private func selectIssue(_ issue: TempoIssueSummary) {
        selectedIssue = issue
        issueQuery = ""
        remoteResults = []
        errorMessage = nil
    }

    private func scheduleRemoteSearch(for query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            remoteResults = []
            isSearchingIssues = false
            return
        }

        isSearchingIssues = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let hits = try await viewModel.searchIssues(query: trimmed)
                guard !Task.isCancelled else { return }
                remoteResults = hits
            } catch {
                // Keep local matches visible if remote search fails transiently
            }
            if !Task.isCancelled {
                isSearchingIssues = false
            }
        }
    }

    private func submit() {
        guard let seconds = parsedDurationSeconds else { return }
        errorMessage = nil
        isSubmitting = true

        Task {
            do {
                let result: TempoWorklog
                if let existing = draft.editingWorklog {
                    result = try await viewModel.updateWorklog(
                        existing,
                        date: date,
                        startTimeSeconds: startTimeSeconds,
                        timeSpentSeconds: seconds,
                        description: descriptionText
                    )
                } else {
                    guard let issue = selectedIssue else {
                        isSubmitting = false
                        return
                    }
                    result = try await viewModel.logWorklog(
                        issue: issue,
                        date: date,
                        startTimeSeconds: startTimeSeconds,
                        timeSpentSeconds: seconds,
                        description: descriptionText
                    )
                }
                isSubmitting = false
                onLogged(result)
                dismiss()
            } catch {
                isSubmitting = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct IssueCandidateRowStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed
                    ? Color.accentColor.opacity(0.22)
                    : (isHovered ? Color.primary.opacity(0.08) : Color.clear),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .onHover { isHovered = $0 }
    }
}
