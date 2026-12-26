import AppKit
import Foundation
import JiraffeCore
import SwiftUI

@main
enum JiraffeEntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--verify-live") {
            runLiveVerificationAndExit()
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
                let provider = CredentialProvider()
                let config = try provider.resolve()
                let client = JiraClient(config: config)
                let snapshot = try await client.fetchBoardSnapshot()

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
                fputs("Live verification failed: \(error.localizedDescription)\n", stderr)
                exitBox.code = 1
            }
            semaphore.signal()
        }

        semaphore.wait()
        exit(exitBox.code)
    }
}

final class JiraffeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        applyFallbackDockIconIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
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
    @State private var tabStore = TabWorkspaceStore()
    @State private var viewModel = BacklogViewModel()
    @State private var ticketDetailStore = TicketDetailStore()
    @State private var showSettingsSheet = false

    var body: some Scene {
        WindowGroup {
            WorkspaceView(
                tabStore: tabStore,
                viewModel: viewModel,
                ticketDetailStore: ticketDetailStore,
                showSettingsSheet: $showSettingsSheet
            )
            .frame(minWidth: 920, minHeight: 520)
        }
        .defaultSize(width: 1260, height: 780)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appSettings) {
                Button("Settings…") {
                    showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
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
    private func refreshActiveTab() async {
        switch tabStore.selectedTab?.kind {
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
