import Foundation

public enum DemoData {
    public static let demoBundle: DemoBundle = loadDemoBundle()

    public static var demoBaseURL: URL {
        demoBundle.config.baseURL
    }

    public static var demoConfig: JiraConfig {
        demoBundle.config
    }

    public static var grace: Assignee {
        demoBundle.boardSnapshot.sections
            .flatMap(\.tickets)
            .compactMap(\.assignee)
            .first(where: { $0.displayName.localizedCaseInsensitiveContains("Grace") })
            ?? demoBundle.currentUser
    }

    @MainActor
    public static func makeDemoStores() -> (
        tabStore: TabWorkspaceStore,
        viewModel: BacklogViewModel,
        detailStore: TicketDetailStore,
        inspectorLayoutStore: InspectorLayoutStore,
        tempoViewModel: TempoViewModel
    ) {
        let bundle = loadDemoBundle()
        let engine = JiraffeEngineProvider.disabled()

        let viewModel = BacklogViewModel(engine: engine)
        viewModel.loadDemoData(snapshot: bundle.boardSnapshot, config: bundle.config)

        let detailStore = TicketDetailStore(engine: engine)
        let details = Array(bundle.ticketDetails.values)
        detailStore.seedDemoDetails(
            details,
            currentUserAccountId: bundle.currentUser.accountId ?? "acc-ada"
        )
        for ticket in bundle.boardSnapshot.sections.flatMap(\.tickets) {
            detailStore.seedPreview(ticket)
        }

        let boardTab = SidebarTab.boardTab(
            boardId: Int(bundle.boardSnapshot.board.id),
            title: bundle.boardSnapshot.board.name,
            subtitle: bundle.boardSnapshot.board.projectKey
        )
        let initialTicketTabs = bundle.boardSnapshot.sections
            .flatMap(\.tickets)
            .prefix(2)
            .map { SidebarTab.ticketTab(from: $0) }
        let tabStore = TabWorkspaceStore(
            initialTabs: [SidebarTab.tempoTab(), boardTab] + initialTicketTabs,
            engine: engine
        )

        let inspectorLayoutStore = InspectorLayoutStore(engine: engine)
        let tempoViewModel = TempoViewModel(
            engine: engine,
            calendarProvider: DisabledCalendarEventProvider(),
            demoSnapshot: bundle.tempoWeek
        )

        return (tabStore, viewModel, detailStore, inspectorLayoutStore, tempoViewModel)
    }
}
