import AppKit
import JiraffeCore
import SwiftUI

struct WorkspaceView: View {
    @Bindable var tabStore: TabWorkspaceStore
    @Bindable var viewModel: BacklogViewModel
    @Bindable var ticketDetailStore: TicketDetailStore
    @Bindable var tempoViewModel: TempoViewModel
    @Binding var showSettingsSheet: Bool
    @Binding var showQuickOpen: Bool
    let toastMessage: String?
    let boardSearchTrigger: UUID
    let ticketFindTrigger: UUID
    let ticketFindNextTrigger: UUID
    let ticketFindPreviousTrigger: UUID
    var demoQuickOpenQuery: String = ""
    var demoFindQuery: String? = nil

    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 235, max: 320)
        } detail: {
            detailContent
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            Group {
                if showQuickOpen {
                    QuickOpenOverlay(
                        isPresented: $showQuickOpen,
                        tabStore: tabStore,
                        boardViewModel: viewModel,
                        onOpenTicket: { ticket, commentID in
                            openTicket(ticket, commentID: commentID)
                        },
                        onOpenByKey: { key, summary, issueType, commentID in
                            tabStore.openTicket(
                                key: key,
                                summary: summary,
                                issueTypeName: issueType,
                                commentID: commentID
                            )
                        },
                        initialQuery: demoQuickOpenQuery
                    )
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: showQuickOpen)
        }
        .overlay(alignment: .bottom) {
            Group {
                if let toastMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(toastMessage)
                            .font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 12, x: 0, y: 4)
                    .padding(.bottom, 22)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: toastMessage)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView(
                activeConfig: viewModel.activeConfig,
                onSaved: {
                    ticketDetailStore.invalidateCredentialsCache()
                    Task {
                        await viewModel.reloadCredentialsAfterSettingsChange()
                        await tempoViewModel.reloadAfterSettingsChange(knownTickets: viewModel.allTickets)
                    }
                }
            )
        }
        .onChange(of: viewModel.snapshot?.board) { _, newBoard in
            if let board = newBoard {
                tabStore.syncPrimaryBoardTab(board: board)
            }
        }
        .onChange(of: tabStore.selectedTabID) { _, newTabID in
            guard let newTabID,
                  let tab = tabStore.tabs.first(where: { $0.id == newTabID }),
                  case .ticket(let key) = tab.kind
            else { return }
            let cached = ticketDetailStore.existingEntry(for: key)
            let issueId = (cached?.detail?.id ?? cached?.preview?.id).flatMap(Int.init)
            tempoViewModel.recordTicketActivity(
                key: key,
                issueId: issueId,
                summary: cached?.detail?.summary ?? cached?.preview?.summary ?? tab.subtitle,
                issueTypeName: cached?.detail?.issueTypeName ?? cached?.preview?.issueTypeName ?? tab.issueTypeName ?? "Task",
                kind: .viewed
            )
        }
    }

    private var sidebar: some View {
        let ticketTabs = tabStore.ticketTabs
        let ticketTabCount = ticketTabs.count
        let boardCountText = viewModel.snapshot.map { "\($0.totalIssueCount)" }

        return List(selection: $tabStore.selectedTabID) {
            Section("Tempo") {
                ForEach(tabStore.tempoTabs) { tab in
                    SidebarTabRowView(
                        tab: tab,
                        isSelected: tabStore.selectedTabID == tab.id,
                        badgeText: tempoViewModel.snapshot?.sidebarBadgeText,
                        onClose: nil
                    )
                    .tag(tab.id)
                }
            }

            Section("Boards") {
                ForEach(tabStore.boardTabs) { tab in
                    SidebarTabRowView(
                        tab: tab,
                        isSelected: tabStore.selectedTabID == tab.id,
                        badgeText: boardCountText,
                        onClose: nil
                    )
                    .tag(tab.id)
                }
            }

            Section {
                ForEach(Array(ticketTabs.enumerated()), id: \.element.id) { index, tab in
                    SidebarTabRowView(
                        tab: tab,
                        isSelected: tabStore.selectedTabID == tab.id,
                        badgeText: nil,
                        onClose: {
                            closeTicketTab(tab)
                        }
                    )
                    .tag(tab.id)
                    .contextMenu {
                        if ticketTabCount > 1 {
                            Button("Move Up") {
                                tabStore.moveTicketTabUp(tab.id)
                            }
                            .disabled(index == 0)

                            Button("Move Down") {
                                tabStore.moveTicketTabDown(tab.id)
                            }
                            .disabled(index >= ticketTabCount - 1)

                            Divider()
                        }

                        Button("Close Tab") {
                            closeTicketTab(tab)
                        }
                        if case .ticket(let key) = tab.kind,
                           let url = browseURL(forKey: key),
                           JiraConfig.isAllowedExternalURL(url)
                        {
                            Button("Open in Browser") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                .onMove { source, destination in
                    tabStore.moveTicketTabs(fromOffsets: source, toOffset: destination)
                }
            } header: {
                HStack {
                    Text("Tickets")
                    Spacer()
                    Button {
                        showQuickOpen = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open ticket (⌘T)")
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch tabStore.selectedTab?.kind {
        case .tempo:
            TempoWeekView(
                viewModel: tempoViewModel,
                knownTickets: viewModel.allTickets,
                baseURL: viewModel.activeConfig?.baseURL ?? JiraConfig.defaultBaseURL,
                showSettingsSheet: $showSettingsSheet,
                onOpenTicket: { issue in
                    tabStore.openTicket(
                        key: issue.key,
                        summary: issue.summary,
                        issueTypeName: issue.issueTypeName
                    )
                }
            )
        case .board:
            BacklogView(
                viewModel: viewModel,
                ticketDetailStore: ticketDetailStore,
                tabStore: tabStore,
                showSettingsSheet: $showSettingsSheet,
                focusSearchTrigger: boardSearchTrigger,
                onOpenTicket: { ticket in
                    openTicket(ticket)
                }
            )
        case .ticket(let key):
            TicketDetailView(
                ticketKey: key,
                detailStore: ticketDetailStore,
                boardViewModel: viewModel,
                estimationFieldId: viewModel.snapshot?.estimationFieldId,
                browseURL: browseURL(forKey: key),
                pendingCommentFocus: tabStore.pendingCommentFocus,
                findTrigger: ticketFindTrigger,
                findNextTrigger: ticketFindNextTrigger,
                findPreviousTrigger: ticketFindPreviousTrigger,
                demoInitialFindQuery: demoFindQuery,
                onConsumeCommentFocus: {
                    tabStore.clearPendingCommentFocus(for: key)
                },
                onOpenRelatedTicket: { relatedKey, relatedSummary, issueType, commentID in
                    if relatedKey.caseInsensitiveCompare(key) == .orderedSame, let commentID {
                        tabStore.focusComment(ticketKey: relatedKey, commentID: commentID)
                    } else {
                        tabStore.openTicket(
                            key: relatedKey,
                            summary: relatedSummary,
                            issueTypeName: issueType,
                            commentID: commentID
                        )
                    }
                },
                onDetailLoaded: { detail in
                    tabStore.updateTicketTab(from: detail)
                    tempoViewModel.recordTicketActivity(
                        key: detail.key,
                        issueId: Int(detail.id),
                        summary: detail.summary,
                        issueTypeName: detail.issueTypeName,
                        kind: .viewed
                    )
                },
                onCloseTab: {
                    tabStore.closeTab("ticket-\(key)")
                    ticketDetailStore.evict(key: key)
                }
            )
            .id(key)
        case nil:
            ContentUnavailableView(
                "No Tab Selected",
                systemImage: "sidebar.left",
                description: Text("Select a tab from the sidebar.")
            )
        }
    }

    private func openTicket(_ ticket: Ticket, commentID: String? = nil) {
        ticketDetailStore.seedPreview(ticket)
        tempoViewModel.recordTicketActivity(
            key: ticket.key,
            issueId: Int(ticket.id),
            summary: ticket.summary,
            issueTypeName: ticket.issueTypeName,
            kind: .viewed
        )
        tabStore.openTicket(ticket)
        if let commentID, !commentID.isEmpty {
            tabStore.focusComment(ticketKey: ticket.key, commentID: commentID)
        }
    }

    private func closeTicketTab(_ tab: SidebarTab) {
        tabStore.closeTab(tab.id)
        if case .ticket(let key) = tab.kind {
            ticketDetailStore.evict(key: key)
        }
    }

    private func browseURL(forKey key: String) -> URL? {
        let baseURL = viewModel.activeConfig?.baseURL ?? JiraConfig.defaultBaseURL
        return baseURL.appendingPathComponent("browse").appendingPathComponent(key)
    }
}

private struct SidebarTabRowView: View {
    let tab: SidebarTab
    let isSelected: Bool
    let badgeText: String?
    let onClose: (() -> Void)?

    @Environment(\.zoomMetrics) private var metrics
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: metrics.pt(8)) {
            tabIcon
                .frame(width: metrics.pt(18))

            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title)
                    .font(
                        isTicketTab
                            ? metrics.mono(12, weight: .medium)
                            : metrics.body
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = tab.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(metrics.font(10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: metrics.pt(4))

            if let onClose, isHovered || isSelected {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(metrics.font(10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: metrics.pt(16), height: metrics.pt(16))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close tab")
            } else if let badgeText, !badgeText.isEmpty {
                Text(badgeText)
                    .font(metrics.font(10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, metrics.pt(2))
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var isTicketTab: Bool {
        if case .ticket = tab.kind { return true }
        return false
    }

    @ViewBuilder
    private var tabIcon: some View {
        switch tab.kind {
        case .tempo:
            Image(systemName: tab.systemImage)
                .font(metrics.font(12.5))
                .foregroundStyle(.secondary)
        case .board:
            Image(systemName: tab.systemImage)
                .font(metrics.font(12.5))
                .foregroundStyle(.secondary)
        case .ticket:
            if let issueTypeName = tab.issueTypeName {
                IssueTypeIconView(issueTypeName: issueTypeName, size: metrics.pt(14))
            } else {
                Image(systemName: tab.systemImage)
                    .font(metrics.font(12.5))
                    .foregroundStyle(fallbackIconColor)
            }
        }
    }

    private var fallbackIconColor: Color {
        switch tab.systemImage {
        case "ladybug.fill": return .red
        case "bookmark.fill": return .green
        case "bolt.fill": return .purple
        case "sparkles": return .indigo
        case "checkmark.square.fill": return .blue
        default: return .secondary
        }
    }
}
