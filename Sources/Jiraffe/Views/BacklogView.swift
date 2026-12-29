import AppKit
import JiraffeCore
import SwiftUI

struct BacklogView: View {
    @Bindable var viewModel: BacklogViewModel
    @Bindable var ticketDetailStore: TicketDetailStore
    @Bindable var tabStore: TabWorkspaceStore
    @Binding var showSettingsSheet: Bool
    let focusSearchTrigger: UUID
    let onOpenTicket: (Ticket) -> Void

    @Environment(ZoomController.self) private var zoomController
    @Environment(\.zoomMetrics) private var metrics
    @State private var isSearchPresented = false
    @State private var searchInput = ""
    @State private var draggedTicketKey: String?
    @State private var pendingTransitionPrompt: PendingTransitionPrompt?

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            content
        }
        .navigationTitle(viewModel.boardTitle)
        .navigationSubtitle(viewModel.boardSubtitle)
        .searchable(
            text: $searchInput,
            isPresented: $isSearchPresented,
            placement: .toolbar,
            prompt: "Filter by key, summary, status, or assignee (⌘F)"
        )
        .onAppear {
            if searchInput != viewModel.searchText {
                searchInput = viewModel.searchText
            }
        }
        .onChange(of: viewModel.searchText) { _, newValue in
            if searchInput != newValue {
                searchInput = newValue
            }
        }
        .task(id: searchInput) {
            let trimmed = searchInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                viewModel.searchText = ""
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            viewModel.searchText = searchInput
        }
        .sheet(item: $pendingTransitionPrompt) { prompt in
            TransitionScreenSheet(
                prompt: prompt,
                availableSprints: viewModel.availableSprints,
                boardAssignees: viewModel.availableAssignees.map(\.assignee),
                fetchPrefill: { key, fields in
                    await viewModel.fetchTransitionPrefill(for: key, fields: fields)
                },
                searchAssignableUsers: { query in
                    try await viewModel.searchAssignableUsers(query: query)
                },
                onSubmit: { fields, comment in
                    try await viewModel.submitTransitionPrompt(
                        ticketKey: prompt.ticketKey,
                        transition: prompt.transition,
                        fields: fields,
                        comment: comment
                    )
                    await ticketDetailStore.syncAfterTransitionPrompt(
                        key: prompt.ticketKey,
                        status: prompt.transition.toStatus,
                        estimationFieldId: viewModel.snapshot?.estimationFieldId
                    )
                }
            )
        }
        .onChange(of: focusSearchTrigger) { _, _ in
            focusToolbarSearchField()
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ZoomToolbarBadge()

                Toggle(isOn: $viewModel.hideEmptySprints) {
                    Label("Hide Empty Sprints", systemImage: "line.3.horizontal.decrease.circle")
                }
                .toggleStyle(.button)
                .help("Hide future sprints with 0 issues")

                Menu {
                    Button("Expand All Sections") {
                        viewModel.expandAll()
                    }
                    Button("Collapse All Sections") {
                        viewModel.collapseAll()
                    }
                    Divider()
                    Button("Zoom In (⌘+)") {
                        zoomController.zoomIn()
                    }
                    .disabled(!zoomController.canZoomIn)
                    Button("Zoom Out (⌘-)") {
                        zoomController.zoomOut()
                    }
                    .disabled(!zoomController.canZoomOut)
                    Button("Actual Size (⌘0)") {
                        zoomController.reset()
                    }
                    .disabled(zoomController.isDefault)
                    if let url = (viewModel.activeConfig ?? JiraConfig(apiToken: ""))
                        .backlogWebURL(projectKey: viewModel.snapshot?.board.projectKey),
                       JiraConfig.isAllowedExternalURL(url)
                    {
                        Divider()
                        Button("Open Board in Browser") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                } label: {
                    Label("View Options", systemImage: "ellipsis.circle")
                }
                .help("Section and browser options")

                if let updated = viewModel.lastUpdated {
                    Text(updated, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .help("Last refreshed at \(updated.formatted(date: .abbreviated, time: .shortened))")
                }

                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    if viewModel.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 16, height: 16)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.isLoading)
                .help("Refresh board (⌘R)")

                Button {
                    showSettingsSheet = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Jira connection settings (⌘,)")
            }
        }
        .task {
            await viewModel.loadIfNeeded()
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.snapshot == nil {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Loading \(viewModel.boardTitle) backlog…")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = viewModel.errorMessage, viewModel.snapshot == nil {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.orange)
                Text("Unable to Load Board")
                    .font(.title3.weight(.semibold))
                Text(error)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                HStack(spacing: 10) {
                    Button("Retry") {
                        Task { await viewModel.refresh() }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Settings…") {
                        showSettingsSheet = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                if let error = viewModel.errorMessage {
                    errorBanner(error)
                }

                AssigneeFilterBar(viewModel: viewModel)
                    .zIndex(10)

                let sections = viewModel.filteredSections
                if sections.isEmpty {
                    if viewModel.isSearching {
                        ContentUnavailableView.search(text: viewModel.searchText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if viewModel.isFilteringByAssignee || viewModel.isFilteringByStatus {
                        VStack(spacing: 12) {
                            ContentUnavailableView(
                                "No Matching Issues",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("No tickets match the selected filters on this board.")
                            )
                            Button("Clear Filters") {
                                viewModel.clearAllFilters()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            "No Sprints or Backlog Items",
                            systemImage: "tray",
                            description: Text("This board currently has no active sprints or backlog issues.")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    let destinations = viewModel.sectionDestinations
                    let callbacks = rowEditCallbacks
                    ScrollView {
                        LazyVStack(spacing: metrics.pt(12)) {
                            ForEach(sections) { section in
                                SprintSectionView(
                                    section: section,
                                    destinations: destinations,
                                    isExpanded: viewModel.isSectionExpanded(section),
                                    selectedTicketID: viewModel.selectedTicketID,
                                    updatingTicketKeys: viewModel.updatingTicketKeys,
                                    draggedTicketKey: $draggedTicketKey,
                                    editCallbacks: callbacks,
                                    onToggle: { viewModel.toggleSection(section.id) },
                                    browseURLProvider: { ticket in
                                        viewModel.browseURL(for: ticket)
                                    },
                                    onSelectTicket: { ticket in
                                        viewModel.selectTicket(ticket.id)
                                    },
                                    onOpenTicket: onOpenTicket,
                                    onMoveTicket: { ticketKey, destinationSectionID in
                                        Task {
                                            if await viewModel.moveTicket(
                                                key: ticketKey,
                                                toSectionID: destinationSectionID
                                            ) {
                                                let destSprint = viewModel.section(forID: destinationSectionID)?.sprint
                                                ticketDetailStore.applyExternalSprintMove(
                                                    key: ticketKey,
                                                    sprint: destSprint
                                                )
                                            }
                                        }
                                    }
                                )
                            }
                        }
                        .padding(metrics.pt(16))
                    }
                }
            }
        }
    }

    private var rowEditCallbacks: TicketRowEditCallbacks {
        TicketRowEditCallbacks(
            availablePriorities: viewModel.availablePriorities,
            boardAssignees: viewModel.availableAssignees.map(\.assignee),
            fetchTransitions: { key in
                try await viewModel.fetchTransitions(for: key)
            },
            searchAssignableUsers: { query in
                try await viewModel.searchAssignableUsers(query: query)
            },
            onUpdateSummary: { ticket, newSummary in
                Task {
                    if await viewModel.updateSummary(ticketKey: ticket.key, summary: newSummary) {
                        ticketDetailStore.applyInlineBoardEdit(
                            key: ticket.key,
                            summary: newSummary
                        )
                        tabStore.updateTicketTab(
                            key: ticket.key,
                            summary: newSummary,
                            issueTypeName: ticket.issueTypeName
                        )
                    }
                }
            },
            onUpdateStatus: { ticket, transition in
                if transition.requiresPrompt {
                    pendingTransitionPrompt = PendingTransitionPrompt(
                        ticketKey: ticket.key,
                        ticketSummary: ticket.summary,
                        currentStatus: ticket.status,
                        transition: transition
                    )
                } else {
                    Task {
                        if await viewModel.updateStatus(ticketKey: ticket.key, transition: transition) {
                            ticketDetailStore.applyInlineBoardEdit(
                                key: ticket.key,
                                status: transition.toStatus
                            )
                        }
                    }
                }
            },
            onUpdatePriority: { ticket, priority in
                Task {
                    if await viewModel.updatePriority(ticketKey: ticket.key, priority: priority) {
                        ticketDetailStore.applyInlineBoardEdit(
                            key: ticket.key,
                            priorityName: .some(priority.name)
                        )
                    }
                }
            },
            onUpdateStoryPoints: { ticket, points in
                Task {
                    if await viewModel.updateStoryPoints(ticketKey: ticket.key, points: points) {
                        ticketDetailStore.applyInlineBoardEdit(
                            key: ticket.key,
                            storyPoints: .some(points)
                        )
                    }
                }
            },
            onUpdateAssignee: { ticket, assignee in
                Task {
                    if await viewModel.updateAssignee(ticketKey: ticket.key, assignee: assignee) {
                        ticketDetailStore.applyInlineBoardEdit(
                            key: ticket.key,
                            assignee: .some(assignee)
                        )
                    }
                }
            }
        )
    }

    private func focusToolbarSearchField() {
        isSearchPresented = true
        DispatchQueue.main.async {
            guard let toolbarItems = NSApp.keyWindow?.toolbar?.items else { return }
            for item in toolbarItems {
                if let searchItem = item as? NSSearchToolbarItem {
                    searchItem.beginSearchInteraction()
                    searchItem.searchField.selectText(nil)
                    return
                }
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button("Retry") {
                Task { await viewModel.refresh() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                viewModel.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
