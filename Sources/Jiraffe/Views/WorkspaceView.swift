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

    @Environment(ZoomController.self) private var zoomController
    @Environment(InspectorLayoutStore.self) private var inspectorLayoutStore

    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 320)
                .toolbar {
                    ToolbarItemGroup {
                        Button {
                            tabStore.goBack()
                        } label: {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .disabled(!tabStore.canGoBack)
                        .help(
                            tabStore.backTab.map { "Back to \($0.title) (⌘← / ⌘[)" } ?? "Back (⌘← / ⌘[)"
                        )

                        Button {
                            tabStore.goForward()
                        } label: {
                            Label("Forward", systemImage: "chevron.right")
                        }
                        .disabled(!tabStore.canGoForward)
                        .help(
                            tabStore.forwardTab.map { "Forward to \($0.title) (⌘→ / ⌘])" } ?? "Forward (⌘→ / ⌘])"
                        )
                    }
                }
                .background(
                    SidebarToolbarOrderAnchor(
                        selectedTabID: tabStore.selectedTabID,
                        columnVisibility: columnVisibility
                    )
                    .frame(width: 0, height: 0)
                )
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
        .task {
            await viewModel.ensureConfigLoaded()
        }
        .onChange(of: viewModel.snapshot?.board) { _, newBoard in
            if let board = newBoard {
                tabStore.syncPrimaryBoardTab(board: board)
            }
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

    private var activeTicketKey: String? {
        if case .ticket(let key) = tabStore.selectedTab?.kind {
            return key
        }
        return nil
    }

    private var openTicketKeys: Set<String> {
        Set(tabStore.tabs.compactMap { tab in
            if case .ticket(let key) = tab.kind { return key }
            return nil
        })
    }

    @ViewBuilder
    private var detailContent: some View {
        ZStack {
            // Host up to 5 recently visited open ticket tabs in independent AppKit NSHostingViews.
            // Switching between warm tabs only flips `isHidden` (~2-3ms) with zero SwiftUI diffing
            // or TextKit sizeThatFits probing across inactive tabs.
            WarmTicketTabHostView(
                activeTicketKey: activeTicketKey,
                openTicketKeys: openTicketKeys,
                detailStore: ticketDetailStore,
                boardViewModel: viewModel,
                zoomController: zoomController,
                inspectorLayoutStore: inspectorLayoutStore,
                pendingCommentFocus: tabStore.pendingCommentFocus,
                findTrigger: ticketFindTrigger,
                findNextTrigger: ticketFindNextTrigger,
                findPreviousTrigger: ticketFindPreviousTrigger,
                demoFindQuery: demoFindQuery,
                onConsumeCommentFocus: { key in
                    tabStore.clearPendingCommentFocus(for: key)
                },
                onOpenRelatedTicket: { sourceKey, relatedKey, relatedSummary, issueType, commentID in
                    if relatedKey.caseInsensitiveCompare(sourceKey) == .orderedSame, let commentID {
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
                },
                onCloseTab: { key in
                    closeTicketKey(key)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(activeTicketKey != nil)
            .accessibilityHidden(activeTicketKey == nil)
            .zIndex(activeTicketKey != nil ? 1 : 0)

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
                .zIndex(2)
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
                .zIndex(2)
            case .ticket(let key):
                let currentEntry = ticketDetailStore.existingEntry(for: key)
                let issueType = currentEntry?.detail?.issueTypeName ?? currentEntry?.preview?.issueTypeName ?? "Task"
                let ticketURL = browseURL(forKey: key)
                Color.clear
                    .allowsHitTesting(false)
                    .navigationTitle(key)
                    .navigationSubtitle(issueType)
                    .toolbar {
                        ToolbarItemGroup(placement: .primaryAction) {
                            ZoomToolbarBadge()

                            Button {
                                copyTextToPasteboard(key)
                            } label: {
                                Label("Copy Key", systemImage: "doc.on.doc")
                            }
                            .help("Copy ticket key (\(key))")

                            if let ticketURL, JiraConfig.isAllowedExternalURL(ticketURL) {
                                Button {
                                    NSWorkspace.shared.open(ticketURL)
                                } label: {
                                    Label("Open in Browser", systemImage: "safari")
                                }
                                .help("Open \(key) in Jira web")
                            }

                            Button {
                                Task {
                                    await ticketDetailStore.refresh(
                                        key: key,
                                        estimationFieldId: viewModel.snapshot?.estimationFieldId
                                    )
                                    if let loaded = ticketDetailStore.existingEntry(for: key)?.detail {
                                        tabStore.updateTicketTab(from: loaded)
                                    }
                                }
                            } label: {
                                if currentEntry?.isLoading == true {
                                    ProgressView()
                                        .controlSize(.small)
                                        .frame(width: 16, height: 16)
                                } else {
                                    Label("Refresh", systemImage: "arrow.clockwise")
                                }
                            }
                            .disabled(currentEntry?.isLoading == true)
                            .help("Refresh ticket (⌘R)")

                            Button {
                                closeTicketKey(key)
                            } label: {
                                Label("Close Tab", systemImage: "xmark")
                            }
                            .help("Close tab (⌘W)")
                        }
                    }
            case nil:
                ContentUnavailableView(
                    "No Tab Selected",
                    systemImage: "sidebar.left",
                    description: Text("Select a tab from the sidebar.")
                )
                .zIndex(2)
            }
        }
    }

    private func closeTicketKey(_ key: String) {
        tabStore.closeTab("ticket-\(key)")
        ticketDetailStore.evict(key: key)
    }

    private func openTicket(_ ticket: Ticket, commentID: String? = nil) {
        ticketDetailStore.seedPreview(ticket)
        tabStore.openTicket(ticket)
        if let commentID, !commentID.isEmpty {
            tabStore.focusComment(ticketKey: ticket.key, commentID: commentID)
        }
    }

    private func closeTicketTab(_ tab: SidebarTab) {
        if case .ticket(let key) = tab.kind {
            closeTicketKey(key)
        } else {
            tabStore.closeTab(tab.id)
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
        case .tempo, .board:
            Image(systemName: tab.systemImage)
                .font(metrics.font(12.5))
                .foregroundStyle(.secondary)
        case .ticket:
            if let issueTypeName = tab.issueTypeName {
                IssueTypeIconView(issueTypeName: issueTypeName, size: metrics.pt(14))
            } else {
                Image(systemName: tab.systemImage)
                    .font(metrics.font(12.5))
                    .foregroundStyle(IssueTypeIconView.fallbackColor(for: tab.issueTypeName ?? ""))
            }
        }
    }
}

// MARK: - AppKit Warm Ticket Tab Host (Instant Tab Switching)

private struct HostedTicketTabRoot: View {
    let zoomController: ZoomController
    let inspectorLayoutStore: InspectorLayoutStore
    let content: TicketDetailView

    var body: some View {
        content
            .environment(zoomController)
            .environment(\.zoomMetrics, zoomController.metrics)
            .environment(inspectorLayoutStore)
    }
}

private struct WarmTicketTabHostView: NSViewRepresentable {
    let activeTicketKey: String?
    let openTicketKeys: Set<String>
    let detailStore: TicketDetailStore
    let boardViewModel: BacklogViewModel
    let zoomController: ZoomController
    let inspectorLayoutStore: InspectorLayoutStore
    let pendingCommentFocus: CommentFocusRequest?
    let findTrigger: UUID
    let findNextTrigger: UUID
    let findPreviousTrigger: UUID
    let demoFindQuery: String?
    let onConsumeCommentFocus: (String) -> Void
    let onOpenRelatedTicket: (String, String, String?, String, String?) -> Void
    let onDetailLoaded: (TicketDetail) -> Void
    let onCloseTab: (String) -> Void

    func makeNSView(context: Context) -> WarmTicketTabContainerNSView {
        let container = WarmTicketTabContainerNSView(
            initialFindTrigger: findTrigger,
            initialFindNextTrigger: findNextTrigger,
            initialFindPreviousTrigger: findPreviousTrigger
        )
        apply(to: container)
        return container
    }

    func updateNSView(_ nsView: WarmTicketTabContainerNSView, context: Context) {
        apply(to: nsView)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: WarmTicketTabContainerNSView,
        context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    private func apply(to container: WarmTicketTabContainerNSView) {
        container.update(
            activeTicketKey: activeTicketKey,
            openTicketKeys: openTicketKeys,
            pendingCommentFocus: pendingCommentFocus,
            findTrigger: findTrigger,
            findNextTrigger: findNextTrigger,
            findPreviousTrigger: findPreviousTrigger,
            makeSlotView: { key, controller in
                HostedTicketTabRoot(
                    zoomController: zoomController,
                    inspectorLayoutStore: inspectorLayoutStore,
                    content: TicketDetailView(
                        ticketKey: key,
                        tabController: controller,
                        detailStore: detailStore,
                        boardViewModel: boardViewModel,
                        demoInitialFindQuery: demoFindQuery,
                        onConsumeCommentFocus: {
                            onConsumeCommentFocus(key)
                        },
                        onOpenRelatedTicket: { relatedKey, relatedSummary, issueType, commentID in
                            onOpenRelatedTicket(key, relatedKey, relatedSummary, issueType, commentID)
                        },
                        onDetailLoaded: onDetailLoaded,
                        onCloseTab: {
                            onCloseTab(key)
                        }
                    )
                )
            }
        )
    }
}

@MainActor
private final class WarmTicketTabContainerNSView: NSView {
    private static let maxWarmTicketTabs = 5

    private final class Slot {
        let controller: TicketTabController
        let hostingView: NSHostingView<HostedTicketTabRoot>

        init(controller: TicketTabController, hostingView: NSHostingView<HostedTicketTabRoot>) {
            self.controller = controller
            self.hostingView = hostingView
        }
    }

    private var slots: [String: Slot] = [:]
    private var lruKeys: [String] = []
    private var activeKey: String?
    private var lastFindTrigger: UUID
    private var lastFindNextTrigger: UUID
    private var lastFindPreviousTrigger: UUID

    init(
        initialFindTrigger: UUID,
        initialFindNextTrigger: UUID,
        initialFindPreviousTrigger: UUID
    ) {
        self.lastFindTrigger = initialFindTrigger
        self.lastFindNextTrigger = initialFindNextTrigger
        self.lastFindPreviousTrigger = initialFindPreviousTrigger
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        if let activeKey, let slot = slots[activeKey], slot.hostingView.frame != bounds {
            slot.hostingView.frame = bounds
        }
    }

    func update(
        activeTicketKey: String?,
        openTicketKeys: Set<String>,
        pendingCommentFocus: CommentFocusRequest?,
        findTrigger: UUID,
        findNextTrigger: UUID,
        findPreviousTrigger: UUID,
        makeSlotView: (String, TicketTabController) -> HostedTicketTabRoot
    ) {
        // 1. Immediately evict any closed ticket tabs
        let closedKeys = slots.keys.filter { !openTicketKeys.contains($0) }
        for key in closedKeys {
            evictSlot(forKey: key)
        }

        // 2. Switch active slot via pure AppKit `isHidden` toggle (zero SwiftUI diffing)
        if activeKey != activeTicketKey {
            if let prevKey = activeKey, let prevSlot = slots[prevKey] {
                if let responder = window?.firstResponder as? NSView,
                   responder.isDescendant(of: prevSlot.hostingView)
                {
                    window?.makeFirstResponder(nil)
                }
                prevSlot.hostingView.isHidden = true
                prevSlot.controller.isActive = false
            }

            if let nextKey = activeTicketKey {
                if let existing = slots[nextKey] {
                    if existing.hostingView.frame != bounds {
                        existing.hostingView.frame = bounds
                    }
                    existing.hostingView.isHidden = false
                    existing.controller.isActive = true
                } else {
                    let initialFocus = matchingFocus(pendingCommentFocus, for: nextKey)
                    let controller = TicketTabController(
                        isActive: true,
                        pendingCommentFocus: initialFocus
                    )
                    let hostingView = NSHostingView(rootView: makeSlotView(nextKey, controller))
                    hostingView.sizingOptions = []
                    hostingView.frame = bounds
                    addSubview(hostingView)
                    slots[nextKey] = Slot(controller: controller, hostingView: hostingView)
                }

                lruKeys.removeAll { $0 == nextKey }
                lruKeys.append(nextKey)
                while lruKeys.count > Self.maxWarmTicketTabs {
                    if let victim = lruKeys.first(where: { $0 != nextKey }) {
                        evictSlot(forKey: victim)
                    } else {
                        break
                    }
                }
                isHidden = false
            } else {
                isHidden = true
            }

            activeKey = activeTicketKey
        } else {
            isHidden = (activeTicketKey == nil)
        }

        // 3. Route pending comment focus only to the matching slot
        if let focus = pendingCommentFocus {
            for (key, slot) in slots {
                let target: CommentFocusRequest? =
                    focus.ticketKey.caseInsensitiveCompare(key) == .orderedSame ? focus : nil
                if slot.controller.pendingCommentFocus != target {
                    slot.controller.pendingCommentFocus = target
                }
            }
        } else {
            for slot in slots.values where slot.controller.pendingCommentFocus != nil {
                slot.controller.pendingCommentFocus = nil
            }
        }

        // 4. Route Cmd+F / Cmd+G / Shift+Cmd+G exclusively to the active slot
        if findTrigger != lastFindTrigger {
            lastFindTrigger = findTrigger
            if let activeKey {
                slots[activeKey]?.controller.findTrigger = findTrigger
            }
        }
        if findNextTrigger != lastFindNextTrigger {
            lastFindNextTrigger = findNextTrigger
            if let activeKey {
                slots[activeKey]?.controller.findNextTrigger = findNextTrigger
            }
        }
        if findPreviousTrigger != lastFindPreviousTrigger {
            lastFindPreviousTrigger = findPreviousTrigger
            if let activeKey {
                slots[activeKey]?.controller.findPreviousTrigger = findPreviousTrigger
            }
        }
    }

    private func matchingFocus(_ focus: CommentFocusRequest?, for key: String) -> CommentFocusRequest? {
        guard let focus, focus.ticketKey.caseInsensitiveCompare(key) == .orderedSame else {
            return nil
        }
        return focus
    }

    private func evictSlot(forKey key: String) {
        if let slot = slots.removeValue(forKey: key) {
            if let responder = window?.firstResponder as? NSView,
               responder.isDescendant(of: slot.hostingView)
            {
                window?.makeFirstResponder(nil)
            }
            slot.controller.isActive = false
            slot.hostingView.removeFromSuperview()
        }
        lruKeys.removeAll { $0 == key }
        if activeKey == key {
            activeKey = nil
        }
    }
}

/// Ensures macOS places the sidebar's Back/Forward buttons right after the system
/// "Hide Sidebar" toggle button on the left titlebar (`[sidebar] [< >]`), even when
/// SwiftUI rebuilds toolbar items across tab switches.
private struct SidebarToolbarOrderAnchor: NSViewRepresentable {
    let selectedTabID: SidebarTab.ID?
    let columnVisibility: NavigationSplitViewVisibility

    func makeNSView(context: Context) -> SidebarToolbarOrderNSView {
        SidebarToolbarOrderNSView()
    }

    func updateNSView(_ nsView: SidebarToolbarOrderNSView, context: Context) {
        nsView.scheduleReorder()
    }

    static func dismantleNSView(_ nsView: SidebarToolbarOrderNSView, coordinator: ()) {
        nsView.detachObservers()
    }
}

@MainActor
private final class SidebarToolbarOrderNSView: NSView {
    private weak var observedToolbar: NSToolbar?
    private var toolbarObservers: [NSObjectProtocol] = []
    private var isReordering = false
    private var reorderScheduled = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            detachObservers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachToolbarObserversIfNeeded()
        scheduleReorder()
    }

    func detachObservers() {
        let center = NotificationCenter.default
        for token in toolbarObservers {
            center.removeObserver(token)
        }
        toolbarObservers.removeAll()
        observedToolbar = nil
    }

    func scheduleReorder() {
        attachToolbarObserversIfNeeded()
        guard !isReordering, !reorderScheduled else { return }
        reorderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reorderScheduled = false
            self.reorderIfNeeded()
        }
    }

    private func attachToolbarObserversIfNeeded() {
        guard let toolbar = window?.toolbar else { return }
        guard observedToolbar !== toolbar else { return }
        let center = NotificationCenter.default
        for token in toolbarObservers {
            center.removeObserver(token)
        }
        toolbarObservers.removeAll()
        observedToolbar = toolbar

        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleReorder()
            }
        }
        toolbarObservers.append(
            center.addObserver(
                forName: NSToolbar.willAddItemNotification,
                object: toolbar,
                queue: .main,
                using: handler
            )
        )
        toolbarObservers.append(
            center.addObserver(
                forName: NSToolbar.didRemoveItemNotification,
                object: toolbar,
                queue: .main,
                using: handler
            )
        )
    }

    private func reorderIfNeeded() {
        guard !isReordering, let toolbar = window?.toolbar else { return }
        guard let toggleIdx = toolbar.items.firstIndex(where: {
            $0.itemIdentifier.rawValue.contains("toggleSidebar")
        }),
            let backIdx = toolbar.items.firstIndex(where: { $0.label == "Back" }),
            toggleIdx > backIdx
        else {
            return
        }

        isReordering = true
        let toggleID = toolbar.items[toggleIdx].itemIdentifier
        toolbar.removeItem(at: toggleIdx)
        toolbar.insertItem(withItemIdentifier: toggleID, at: backIdx)
        isReordering = false
    }
}
