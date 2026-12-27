import JiraffeCore
import SwiftUI

private struct QuickOpenItem: Identifiable, Equatable {
    enum Source: Equatable {
        case directKey
        case recent
        case board
        case remote
    }

    let id: String
    let key: String
    let summary: String?
    let issueTypeName: String
    let status: TicketStatus?
    let source: Source
    let previewTicket: Ticket?
}

struct QuickOpenOverlay: View {
    @Binding var isPresented: Bool
    @Bindable var tabStore: TabWorkspaceStore
    @Bindable var boardViewModel: BacklogViewModel
    let onOpenTicket: (Ticket, String?) -> Void
    let onOpenByKey: (String, String?, String, String?) -> Void
    var initialQuery: String = ""

    @FocusState private var isInputFocused: Bool
    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var remoteMatches: [Ticket] = []
    @State private var isSearchingRemote = false
    @State private var remoteError: String?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedDirectTarget: JiraLinkTarget? {
        TicketKeyParser.extractLinkTarget(from: trimmedQuery)
    }

    private var parsedDirectKey: String? {
        parsedDirectTarget?.ticketKey
    }

    private var isPastedURL: Bool {
        trimmedQuery.lowercased().hasPrefix("http://") || trimmedQuery.lowercased().hasPrefix("https://")
    }

    private var displayedItems: [QuickOpenItem] {
        if trimmedQuery.isEmpty {
            return tabStore.recentTickets.map { recent in
                QuickOpenItem(
                    id: "recent-\(recent.key)",
                    key: recent.key,
                    summary: recent.summary,
                    issueTypeName: recent.issueTypeName,
                    status: nil,
                    source: .recent,
                    previewTicket: nil
                )
            }
        }

        var items: [QuickOpenItem] = []
        var seenKeys = Set<String>()

        let localMatches = boardViewModel.localBoardTicketMatches(query: trimmedQuery, limit: 8)

        // If the user typed/pasted an exact ticket key or Jira URL, put it at the very top immediately.
        if let directKey = parsedDirectKey {
            if let localExact = localMatches.first(where: { $0.key.caseInsensitiveCompare(directKey) == .orderedSame }) {
                seenKeys.insert(localExact.key.uppercased())
                items.append(
                    QuickOpenItem(
                        id: "direct-\(localExact.key)",
                        key: localExact.key,
                        summary: localExact.summary,
                        issueTypeName: localExact.issueTypeName,
                        status: localExact.status,
                        source: .directKey,
                        previewTicket: localExact
                    )
                )
            } else if let remoteExact = remoteMatches.first(where: { $0.key.caseInsensitiveCompare(directKey) == .orderedSame }) {
                seenKeys.insert(remoteExact.key.uppercased())
                items.append(
                    QuickOpenItem(
                        id: "direct-\(remoteExact.key)",
                        key: remoteExact.key,
                        summary: remoteExact.summary,
                        issueTypeName: remoteExact.issueTypeName,
                        status: remoteExact.status,
                        source: .directKey,
                        previewTicket: remoteExact
                    )
                )
            } else {
                let recentExact = tabStore.recentTickets.first(where: { $0.key.caseInsensitiveCompare(directKey) == .orderedSame })
                seenKeys.insert(directKey)
                let fallbackSummary: String
                if parsedDirectTarget?.commentID != nil {
                    fallbackSummary = "Jump to comment from Jira URL"
                } else if isPastedURL {
                    fallbackSummary = "Extracted from Jira URL"
                } else {
                    fallbackSummary = "Open ticket in new tab"
                }
                items.append(
                    QuickOpenItem(
                        id: "direct-\(directKey)",
                        key: directKey,
                        summary: recentExact?.summary ?? fallbackSummary,
                        issueTypeName: recentExact?.issueTypeName ?? "Task",
                        status: nil,
                        source: .directKey,
                        previewTicket: nil
                    )
                )
            }
        }

        // Local board matches (instant)
        for ticket in localMatches where seenKeys.insert(ticket.key.uppercased()).inserted {
            items.append(
                QuickOpenItem(
                    id: "board-\(ticket.key)",
                    key: ticket.key,
                    summary: ticket.summary,
                    issueTypeName: ticket.issueTypeName,
                    status: ticket.status,
                    source: .board,
                    previewTicket: ticket
                )
            )
        }

        // Remote Jira matches across all projects (DEMO, ENG, DEVOPS, etc.)
        for ticket in remoteMatches where seenKeys.insert(ticket.key.uppercased()).inserted {
            items.append(
                QuickOpenItem(
                    id: "remote-\(ticket.key)",
                    key: ticket.key,
                    summary: ticket.summary,
                    issueTypeName: ticket.issueTypeName,
                    status: ticket.status,
                    source: .remote,
                    previewTicket: ticket
                )
            )
        }

        return items
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture {
                    dismissOverlay()
                }

            VStack(spacing: 0) {
                // Search Input
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("Open ticket (e.g. DEMO-10567), paste Jira URL, or search…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($isInputFocused)
                        .onSubmit {
                            openSelectedOrDirect()
                        }

                    if isSearchingRemote {
                        ProgressView()
                            .controlSize(.small)
                    } else if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider()

                // Results / Recent Tickets
                resultsBody

                Divider()

                // Footer hints
                HStack(spacing: 14) {
                    Text("↑↓ Navigate")
                    Text("↩ Open in Tab")
                    Text("Esc Close")
                    Spacer()
                    if trimmedQuery.isEmpty && !tabStore.recentTickets.isEmpty {
                        Button("Clear Recents") {
                            tabStore.clearRecentTickets()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            }
            .frame(width: 580)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.8), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 24, x: 0, y: 12)
            .padding(.top, 72)
        }
        .onAppear {
            if !initialQuery.isEmpty && query.isEmpty {
                query = initialQuery
            }
            selectedIndex = 0
            isInputFocused = true
        }
        .onChange(of: trimmedQuery) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            guard !displayedItems.isEmpty else { return .ignored }
            selectedIndex = max(0, selectedIndex - 1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !displayedItems.isEmpty else { return .ignored }
            selectedIndex = min(displayedItems.count - 1, selectedIndex + 1)
            return .handled
        }
        .onKeyPress(.escape) {
            dismissOverlay()
            return .handled
        }
        .task(id: trimmedQuery) {
            await runRemoteSearchIfNeeded()
        }
    }

    @ViewBuilder
    private var resultsBody: some View {
        let items = displayedItems

        if items.isEmpty {
            VStack(spacing: 6) {
                if trimmedQuery.isEmpty {
                    Text("No recent tickets yet")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Type a ticket key like DEMO-10567 or DEVOPS-45, paste a Jira URL, or search by title.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                } else if isSearchingRemote {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching Jira…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if let remoteError {
                    Text(remoteError)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    Text("No matching tickets found")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Use an exact ticket key (e.g. DEMO-123, ENG-456) to open directly.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 20)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if trimmedQuery.isEmpty {
                    Text("Recent Tickets")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                quickOpenRow(item: item, isSelected: index == clampedIndex(for: items))
                                    .id(item.id)
                                    .onTapGesture {
                                        openItem(item)
                                    }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 320)
                    .onChange(of: selectedIndex) { _, newIdx in
                        if items.indices.contains(newIdx) {
                            proxy.scrollTo(items[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func quickOpenRow(item: QuickOpenItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            IssueTypeIconView(issueTypeName: item.issueTypeName, size: 15)
                .frame(width: 18, height: 18)

            Text(item.key)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                .fixedSize()

            if let summary = item.summary, !summary.isEmpty {
                Text(summary)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let status = item.status {
                StatusBadgeView(status: status)
            } else if item.source == .directKey {
                Text("Open")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            } else if item.source == .recent {
                Text("Recent")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private func clampedIndex(for items: [QuickOpenItem]) -> Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, selectedIndex), items.count - 1)
    }

    private func openSelectedOrDirect() {
        let items = displayedItems
        if !items.isEmpty {
            openItem(items[clampedIndex(for: items)])
        } else if let target = parsedDirectTarget {
            dismissOverlay()
            onOpenByKey(target.ticketKey, nil, "Task", target.commentID)
        }
    }

    private func openItem(_ item: QuickOpenItem) {
        let commentID = item.source == .directKey ? parsedDirectTarget?.commentID : nil
        dismissOverlay()
        if let preview = item.previewTicket {
            onOpenTicket(preview, commentID)
        } else {
            let syntheticSummaries: Set<String> = [
                "Open ticket in new tab",
                "Extracted from Jira URL",
                "Jump to comment from Jira URL"
            ]
            let summary = item.source == .directKey && item.summary.map(syntheticSummaries.contains) == true
                ? nil
                : item.summary
            onOpenByKey(item.key, summary, item.issueTypeName, commentID)
        }
    }

    private func dismissOverlay() {
        isPresented = false
    }

    private func runRemoteSearchIfNeeded() async {
        let q = trimmedQuery
        guard q.count >= 2 else {
            remoteMatches = []
            remoteError = nil
            isSearchingRemote = false
            return
        }

        // If user pasted/typed an exact key already present on the board, skip remote search.
        if let directKey = parsedDirectKey,
           boardViewModel.localBoardTicketMatches(query: directKey, limit: 1).contains(where: {
               $0.key.caseInsensitiveCompare(directKey) == .orderedSame
           })
        {
            remoteMatches = []
            remoteError = nil
            isSearchingRemote = false
            return
        }

        isSearchingRemote = true
        remoteError = nil
        do {
            try await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            remoteMatches = try await boardViewModel.searchRemoteIssues(query: q, maxResults: 10)
        } catch is CancellationError {
            return
        } catch {
            remoteError = error.localizedDescription
        }
        isSearchingRemote = false
    }
}
