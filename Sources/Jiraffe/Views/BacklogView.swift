import AppKit
import JiraffeCore
import SwiftUI

struct BacklogView: View {
    @Bindable var viewModel: BacklogViewModel
    @Binding var showSettingsSheet: Bool
    let onOpenTicket: (Ticket) -> Void

    @Environment(ZoomController.self) private var zoomController

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            content
        }
        .navigationTitle(viewModel.boardTitle)
        .navigationSubtitle(viewModel.boardSubtitle)
        .searchable(
            text: $viewModel.searchText,
            placement: .toolbar,
            prompt: "Filter by key, summary, status, or assignee"
        )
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
                    if let url = viewModel.activeConfig?.backlogWebURL ?? JiraConfig(apiToken: "").backlogWebURL {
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

                if viewModel.filteredSections.isEmpty {
                    if viewModel.isSearching {
                        ContentUnavailableView.search(text: viewModel.searchText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if viewModel.isFilteringByAssignee {
                        VStack(spacing: 12) {
                            ContentUnavailableView(
                                "No Matching Issues",
                                systemImage: "person.crop.circle.badge.xmark",
                                description: Text("None of the selected assignees have tickets on this board.")
                            )
                            Button("Clear Assignee Filter") {
                                viewModel.clearAssigneeFilter()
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
                    ScrollView {
                        LazyVStack(spacing: metrics.pt(12)) {
                            ForEach(viewModel.filteredSections) { section in
                                SprintSectionView(
                                    section: section,
                                    isExpanded: viewModel.isSectionExpanded(section),
                                    selectedTicketID: viewModel.selectedTicketID,
                                    onToggle: { viewModel.toggleSection(section.id) },
                                    browseURLProvider: { ticket in
                                        viewModel.browseURL(for: ticket)
                                    },
                                    onSelectTicket: { ticket in
                                        viewModel.selectTicket(ticket.id)
                                    },
                                    onClickTicketText: { ticket in
                                        if viewModel.handleTicketTextClick(ticket.id) {
                                            onOpenTicket(ticket)
                                        }
                                    },
                                    onOpenTicket: onOpenTicket
                                )
                            }
                        }
                        .padding(metrics.pt(16))
                    }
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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
