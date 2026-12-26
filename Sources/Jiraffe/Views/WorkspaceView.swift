import JiraffeCore
import SwiftUI

struct WorkspaceView: View {
    @Bindable var tabStore: TabWorkspaceStore
    @Bindable var viewModel: BacklogViewModel
    @Binding var showSettingsSheet: Bool

    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 225, max: 300)
        } detail: {
            detailContent
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView(
                activeConfig: viewModel.activeConfig,
                onSaved: {
                    Task { await viewModel.reloadCredentialsAfterSettingsChange() }
                }
            )
        }
        .onChange(of: viewModel.snapshot) { _, newSnapshot in
            if let board = newSnapshot?.board {
                tabStore.syncPrimaryBoardTab(board: board)
            }
        }
    }

    private var sidebar: some View {
        List(selection: $tabStore.selectedTabID) {
            Section("Tabs") {
                ForEach(tabStore.tabs) { tab in
                    SidebarTabRowView(
                        tab: tab,
                        badgeCount: badgeCount(for: tab),
                        onClose: tab.isPinned ? nil : {
                            tabStore.closeTab(tab.id)
                        }
                    )
                    .tag(tab.id)
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch tabStore.selectedTab?.kind {
        case .board:
            BacklogView(viewModel: viewModel, showSettingsSheet: $showSettingsSheet)
        case nil:
            ContentUnavailableView(
                "No Tab Selected",
                systemImage: "sidebar.left",
                description: Text("Select a tab from the sidebar.")
            )
        }
    }

    private func badgeCount(for tab: SidebarTab) -> Int? {
        switch tab.kind {
        case .board:
            return viewModel.snapshot?.totalIssueCount
        }
    }
}

private struct SidebarTabRowView: View {
    let tab: SidebarTab
    let badgeCount: Int?
    let onClose: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: tab.systemImage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = tab.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if let onClose, isHovered {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close tab")
            } else if let badgeCount {
                Text("\(badgeCount)")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
