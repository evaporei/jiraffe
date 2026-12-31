import AppKit
import Foundation
import JiraffeCore
import SwiftUI

@main
enum JiraffeEntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--verify-live") {
            runLiveVerificationAndExit()
        } else if let idx = CommandLine.arguments.firstIndex(of: "--render-demo-media") {
            let dirPath = (idx + 1 < CommandLine.arguments.count)
                ? CommandLine.arguments[idx + 1]
                : "docs/screenshots"
            let url = URL(fileURLWithPath: dirPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            MainActor.assumeIsolated {
                do {
                    try DemoMediaRenderer.renderAll(to: url)
                    exit(0)
                } catch {
                    fputs("Demo media render failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
        } else {
            JiraffeApp.main()
        }
    }

    private static func runLiveVerificationAndExit() -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        final class ExitBox: @unchecked Sendable {
            var code: Int32 = 0
        }
        let exitBox = ExitBox()

        Task {
            do {
                let engine = JiraffeEngineProvider.shared
                await JiraffeEngineProvider.migrateLegacyUserDefaultsIfNeeded(using: engine)
                let config = try await engine.resolveConfig()
                let snapshot = try await engine.fetchBoardSnapshot()

                print("Board: \(snapshot.board.name) (id=\(snapshot.board.id), project=\(snapshot.board.projectKey ?? "n/a"))")
                print("Credential source: \(config.source.rawValue)")
                print("Estimation field: \(snapshot.estimationFieldId)")
                print("Sections: \(snapshot.sections.count), Total issues: \(snapshot.totalIssueCount)")
                for section in snapshot.sections {
                    let pts = section.pointsSummary
                    let tag = section.isActiveSprint ? " [ACTIVE]" : (section.isExternalSprint ? " [SHARED]" : "")
                    print(
                        "  - \(section.title)\(tag): \(section.tickets.count) issues "
                            + "(todo=\(StoryPointsFormatter.format(pts.todo)), "
                            + "inProgress=\(StoryPointsFormatter.format(pts.inProgress)), "
                            + "done=\(StoryPointsFormatter.format(pts.done)))"
                    )
                }
            } catch {
                let message = (error as? JiraffeError)?.localizedErrorMessage ?? error.localizedDescription
                fputs("Live verification failed: \(message)\n", stderr)
                exitBox.code = 1
            }
            semaphore.signal()
        }

        semaphore.wait()
        exit(exitBox.code)
    }
}

final class JiraffeAppDelegate: NSObject, NSApplicationDelegate {
    var onCommandEqualsZoomIn: (@MainActor () -> Void)?
    var onNavigateBack: (@MainActor () -> Void)?
    var onNavigateForward: (@MainActor () -> Void)?
    private var eventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        applyFallbackDockIconIfNeeded()
        installInputEventMonitor()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        JiraffeEngineProvider.flushPendingWrites()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @MainActor
    private func isEditingText(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if let textView = responder as? NSTextView {
            return textView.isEditable
        }
        if let textField = responder as? NSTextField {
            return textField.isEditable
        }
        return false
    }

    @MainActor
    private func installInputEventMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown]) { [weak self] event in
            if event.type == .keyDown {
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                // Handle `⌘=` (without Shift) as Zoom In alongside the menu item's `⌘+`.
                if flags == .command, event.charactersIgnoringModifiers == "=" {
                    self?.onCommandEqualsZoomIn?()
                    return nil
                }

                // Handle `⌘←` / `⌘→` for Back/Forward navigation when not typing in an editable field
                // and no modal sheet is presented (arrow keys include .numericPad / .function flags).
                let primaryModifiers = flags.intersection([.command, .option, .control, .shift])
                if primaryModifiers == .command, (event.keyCode == 123 || event.keyCode == 124) {
                    let window = event.window ?? NSApp.keyWindow
                    if window?.attachedSheet == nil, self?.isEditingText(in: window) == false {
                        if event.keyCode == 123 {
                            self?.onNavigateBack?()
                        } else {
                            self?.onNavigateForward?()
                        }
                        return nil
                    }
                }
            } else if event.type == .otherMouseDown {
                // Support standard mouse side Back/Forward buttons (buttons 3 & 4).
                if event.buttonNumber == 3 {
                    self?.onNavigateBack?()
                    return nil
                } else if event.buttonNumber == 4 {
                    self?.onNavigateForward?()
                    return nil
                }
            }
            return event
        }
    }

    @MainActor
    private func applyFallbackDockIconIfNeeded() {
        // When launched as a bundled .app, macOS reads CFBundleIconFile from Info.plist.
        // When launched via `swift run`, load the icon from Resources/ so the Dock still shows it.
        guard Bundle.main.bundleURL.pathExtension != "app" else { return }

        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/AppIcon.icns"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/AppIcon.png"),
        ]

        for url in candidates {
            if let image = NSImage(contentsOf: url) {
                NSApp.applicationIconImage = image
                return
            }
        }
    }
}

struct JiraffeApp: App {
    @NSApplicationDelegateAdaptor(JiraffeAppDelegate.self) private var appDelegate
    @State private var tabStore: TabWorkspaceStore
    @State private var viewModel: BacklogViewModel
    @State private var ticketDetailStore: TicketDetailStore
    @State private var inspectorLayoutStore: InspectorLayoutStore
    @State private var tempoViewModel: TempoViewModel
    @State private var zoomController = ZoomController()
    @State private var showSettingsSheet = false
    @State private var showQuickOpen = false
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var boardSearchTrigger = UUID()
    @State private var ticketFindTrigger = UUID()
    @State private var ticketFindNextTrigger = UUID()
    @State private var ticketFindPreviousTrigger = UUID()

    init() {
        if CommandLine.arguments.contains("--demo") {
            let demo = DemoData.makeDemoStores()
            _tabStore = State(initialValue: demo.tabStore)
            _viewModel = State(initialValue: demo.viewModel)
            _ticketDetailStore = State(initialValue: demo.detailStore)
            _inspectorLayoutStore = State(initialValue: demo.inspectorLayoutStore)
            _tempoViewModel = State(initialValue: demo.tempoViewModel)
        } else {
            _tabStore = State(initialValue: TabWorkspaceStore())
            _viewModel = State(initialValue: BacklogViewModel())
            _ticketDetailStore = State(initialValue: TicketDetailStore())
            _inspectorLayoutStore = State(initialValue: InspectorLayoutStore())
            _tempoViewModel = State(initialValue: TempoViewModel())
        }
    }

    var body: some Scene {
        WindowGroup {
            WorkspaceView(
                tabStore: tabStore,
                viewModel: viewModel,
                ticketDetailStore: ticketDetailStore,
                tempoViewModel: tempoViewModel,
                showSettingsSheet: $showSettingsSheet,
                showQuickOpen: $showQuickOpen,
                toastMessage: toastMessage,
                boardSearchTrigger: boardSearchTrigger,
                ticketFindTrigger: ticketFindTrigger,
                ticketFindNextTrigger: ticketFindNextTrigger,
                ticketFindPreviousTrigger: ticketFindPreviousTrigger
            )
            .environment(zoomController)
            .environment(\.zoomMetrics, zoomController.metrics)
            .environment(inspectorLayoutStore)
            .frame(minWidth: 920, minHeight: 520)
            .onAppear {
                appDelegate.onCommandEqualsZoomIn = { [zoomController] in
                    zoomController.zoomIn()
                }
                appDelegate.onNavigateBack = { [tabStore] in
                    tabStore.goBack()
                }
                appDelegate.onNavigateForward = { [tabStore] in
                    tabStore.goForward()
                }
            }
        }
        .defaultSize(width: 1260, height: 780)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) {
                Button("Open Ticket…") {
                    showQuickOpen = true
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Copy Link") {
                    copyActiveLink()
                }
                .keyboardShortcut("l", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Divider()

                Button("Find…") {
                    triggerFind()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Find Next") {
                    if case .ticket = tabStore.selectedTab?.kind {
                        ticketFindNextTrigger = UUID()
                    }
                }
                .keyboardShortcut("g", modifiers: .command)

                Button("Find Previous") {
                    if case .ticket = tabStore.selectedTab?.kind {
                        ticketFindPreviousTrigger = UUID()
                    }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") {
                    showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Divider()

                Button("Zoom In") {
                    zoomController.zoomIn()
                }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!zoomController.canZoomIn)

                Button("Zoom Out") {
                    zoomController.zoomOut()
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!zoomController.canZoomOut)

                Button("Actual Size") {
                    zoomController.reset()
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(zoomController.isDefault)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Close Tab") {
                    if let selected = tabStore.selectedTab, !selected.isPinned {
                        tabStore.closeTab(selected.id)
                        if case .ticket(let key) = selected.kind {
                            ticketDetailStore.evict(key: key)
                        }
                    } else {
                        NSApp.keyWindow?.performClose(nil)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
            }
            CommandMenu("Navigate") {
                Button("Back") {
                    tabStore.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!tabStore.canGoBack)

                Button("Forward") {
                    tabStore.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!tabStore.canGoForward)
            }
            CommandMenu("Board") {
                Button("Refresh") {
                    Task { await refreshActiveTab() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Expand All Sections") {
                    viewModel.expandAll()
                }
                .keyboardShortcut("e", modifiers: [.command, .option])

                Button("Collapse All Sections") {
                    viewModel.collapseAll()
                }
                .keyboardShortcut("c", modifiers: [.command, .option])
            }
        }
    }

    @MainActor
    private func triggerFind() {
        if showQuickOpen {
            showQuickOpen = false
        }
        switch tabStore.selectedTab?.kind {
        case .tempo:
            break
        case .board:
            boardSearchTrigger = UUID()
        case .ticket:
            ticketFindTrigger = UUID()
        case nil:
            break
        }
    }

    @MainActor
    private func copyActiveLink() {
        let baseURL = viewModel.activeConfig?.baseURL ?? JiraConfig.defaultBaseURL
        let urlString: String
        let confirmation: String

        switch tabStore.selectedTab?.kind {
        case .tempo:
            let config = JiraConfig(baseURL: baseURL, apiToken: "")
            urlString = config.tempoWebURL?.absoluteString ?? baseURL.absoluteString
            confirmation = "Copied Tempo link"
        case .ticket(let key):
            urlString = baseURL.appendingPathComponent("browse").appendingPathComponent(key).absoluteString
            confirmation = "Copied link for \(key)"
        case .board(let boardId):
            if let selectedTicket = viewModel.selectedTicket {
                urlString = baseURL.appendingPathComponent("browse").appendingPathComponent(selectedTicket.key).absoluteString
                confirmation = "Copied link for \(selectedTicket.key)"
            } else {
                let config = JiraConfig(baseURL: baseURL, boardId: Int(boardId), apiToken: "")
                urlString = config.backlogWebURL(projectKey: viewModel.snapshot?.board.projectKey)?.absoluteString
                    ?? "\(baseURL.absoluteString)/jira/software/boards/\(boardId)/backlog"
                confirmation = "Copied board link"
            }
        case nil:
            return
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urlString, forType: .string)

        showToast(confirmation)
    }

    @MainActor
    private func showToast(_ message: String) {
        toastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            toastMessage = message
        }
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                toastMessage = nil
            }
        }
    }

    @MainActor
    private func refreshActiveTab() async {
        switch tabStore.selectedTab?.kind {
        case .tempo:
            let knownTickets = viewModel.snapshot?.sections.flatMap(\.tickets) ?? []
            await tempoViewModel.refresh(knownTickets: knownTickets)
        case .ticket(let key):
            await ticketDetailStore.refresh(
                key: key,
                estimationFieldId: viewModel.snapshot?.estimationFieldId
            )
            if let detail = ticketDetailStore.entry(for: key).detail {
                tabStore.updateTicketTab(from: detail)
            }
        case .board, nil:
            await viewModel.refresh()
        }
    }
}
