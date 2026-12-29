import Foundation

public enum DemoData {
    public static let demoBaseURL = URL(string: "https://savanna.jira.example.com")!

    public static let demoConfig = JiraConfig(
        baseURL: demoBaseURL,
        email: "grace@savanna.dev",
        boardId: 4242,
        apiToken: "demo-token",
        source: .environment
    )

    public static let grace = Assignee(accountId: "demo-grace", displayName: "Grace Hopper-Neck")
    public static let linus = Assignee(accountId: "demo-linus", displayName: "Linus Tallvalds")
    public static let ada = Assignee(accountId: "demo-ada", displayName: "Ada Leafelace")
    public static let ferris = Assignee(accountId: "demo-ferris", displayName: "Ferris Hoofman")
    public static let margaret = Assignee(accountId: "demo-margaret", displayName: "Margaret Hammock")
    public static let bjarne = Assignee(accountId: "demo-bjarne", displayName: "Bjarne Spotstrup")

    public static let allAssignees: [Assignee] = [grace, linus, ada, ferris, margaret, bjarne]

    public static func makeSnapshot(now: Date = Date()) -> BoardSnapshot {
        let day: TimeInterval = 86_400

        let activeSprint = Sprint(
            id: 2604,
            name: "Savanna - 26.4 (Tall Goals)",
            state: .active,
            startDate: now.addingTimeInterval(-6 * day),
            endDate: now.addingTimeInterval(8 * day),
            originBoardId: 4242,
            goal: "Ship u16 neck telemetry and keep DNS blameless"
        )

        let futureSprint = Sprint(
            id: 2605,
            name: "Savanna - 26.5 (Definitely Next Sprint)",
            state: .future,
            startDate: now.addingTimeInterval(9 * day),
            endDate: now.addingTimeInterval(23 * day),
            originBoardId: 4242,
            goal: "Coffee telemetry & standup time-boxing"
        )

        let activeTickets: [Ticket] = [
            Ticket(
                id: "10404",
                key: "JRF-404",
                summary: "Production giraffe height overflows u8 on tall acacia trees",
                issueTypeName: "Bug",
                status: TicketStatus(name: "In Progress", category: .inProgress),
                priorityName: "Critical",
                storyPoints: 5,
                assignee: grace,
                parentKey: "JRF-100"
            ),
            Ticket(
                id: "10512",
                key: "JRF-512",
                summary: "Stop blaming DNS when it is actually DNS",
                issueTypeName: "Story",
                status: TicketStatus(name: "In Review", category: .inProgress),
                priorityName: "High",
                storyPoints: 3,
                assignee: ferris,
                parentKey: "JRF-100"
            ),
            Ticket(
                id: "10389",
                key: "JRF-389",
                summary: "Replace 14-second Jira web spinner with native SwiftUI bliss",
                issueTypeName: "Story",
                status: TicketStatus(name: "Done", category: .done),
                priorityName: "Medium",
                storyPoints: 8,
                assignee: ada,
                parentKey: "JRF-100"
            ),
            Ticket(
                id: "10611",
                key: "JRF-611",
                summary: "Dark mode blinds nocturnal engineers during 2am deploys",
                issueTypeName: "Bug",
                status: TicketStatus(name: "Testing", category: .inProgress),
                priorityName: "High",
                storyPoints: 2,
                assignee: linus
            ),
            Ticket(
                id: "10577",
                key: "JRF-577",
                summary: "Convince PM that \"quick 5-min change\" is a 13-point epic",
                issueTypeName: "Task",
                status: TicketStatus(name: "To Do", category: .todo),
                priorityName: "Medium",
                storyPoints: 3,
                assignee: margaret
            ),
            Ticket(
                id: "10623",
                key: "JRF-623",
                summary: "Investigate why CI only passes when someone stares at the logs",
                issueTypeName: "Spike",
                status: TicketStatus(name: "Blocked", category: .todo),
                priorityName: "Low",
                storyPoints: 2,
                assignee: bjarne
            )
        ]

        let futureTickets: [Ticket] = [
            Ticket(
                id: "10701",
                key: "JRF-701",
                summary: "Add espresso-level telemetry to sprint velocity chart",
                issueTypeName: "Story",
                status: TicketStatus(name: "To Do", category: .todo),
                priorityName: "High",
                storyPoints: 5,
                assignee: ada
            ),
            Ticket(
                id: "10704",
                key: "JRF-704",
                summary: "Refactor legacy module named temp_final_v2_DO_NOT_TOUCH",
                issueTypeName: "Task",
                status: TicketStatus(name: "To Do", category: .todo),
                priorityName: "Medium",
                storyPoints: 2,
                assignee: grace
            ),
            Ticket(
                id: "10709",
                key: "JRF-709",
                summary: "Standup timer fails to mute Bob after minute 17",
                issueTypeName: "Bug",
                status: TicketStatus(name: "To Do", category: .todo),
                priorityName: "Low",
                storyPoints: 1,
                assignee: nil
            )
        ]

        let backlogTickets: [Ticket] = [
            Ticket(
                id: "10802",
                key: "JRF-802",
                summary: "Rewrite Jira itself in Rust before anyone notices",
                issueTypeName: "Story",
                status: TicketStatus(name: "To Do", category: .todo),
                priorityName: "Low",
                storyPoints: 3,
                assignee: ferris
            ),
            Ticket(
                id: "10815",
                key: "JRF-815",
                summary: "Delete TODO comments older than the new intern",
                issueTypeName: "Task",
                status: TicketStatus(name: "To Do", category: .todo),
                priorityName: "None",
                storyPoints: 1,
                assignee: nil
            )
        ]

        return BoardSnapshot(
            board: BoardSummary(
                id: 4242,
                name: "Savanna Core",
                projectKey: "JRF",
                projectName: "Jiraffe Savanna"
            ),
            estimationFieldId: JiraClient.fallbackEstimationFieldId,
            sections: [
                BacklogSection(kind: .sprint(activeSprint), tickets: activeTickets, boardId: 4242),
                BacklogSection(kind: .sprint(futureSprint), tickets: futureTickets, boardId: 4242),
                BacklogSection(kind: .backlog, tickets: backlogTickets, boardId: 4242)
            ],
            fetchedAt: now
        )
    }

    public static func makeTicketDetails(now: Date = Date(), snapshot: BoardSnapshot? = nil) -> [TicketDetail] {
        let hour: TimeInterval = 3_600
        let day: TimeInterval = 86_400

        let jrf404 = TicketDetail(
            id: "10404",
            key: "JRF-404",
            summary: "Production giraffe height overflows u8 on tall acacia trees",
            issueTypeName: "Bug",
            status: TicketStatus(name: "In Progress", category: .inProgress),
            priorityName: "Critical",
            storyPoints: 5,
            assignee: grace,
            reporter: ada,
            labels: ["backend", "savanna-prod", "tall-bug"],
            created: now.addingTimeInterval(-3 * day),
            updated: now.addingTimeInterval(-2 * hour),
            parent: ParentReference(
                key: "JRF-100",
                summary: "Savanna Telemetry v2",
                issueTypeName: "Epic"
            ),
            subtasks: [
                LinkedSubtask(
                    id: "10405",
                    key: "JRF-405",
                    summary: "Audit all u8 height fields across savanna-core",
                    issueTypeName: "Sub-task",
                    status: TicketStatus(name: "Done", category: .done)
                ),
                LinkedSubtask(
                    id: "10406",
                    key: "JRF-406",
                    summary: "Add overflow alert before giraffe clips low-flying drones",
                    issueTypeName: "Sub-task",
                    status: TicketStatus(name: "In Progress", category: .inProgress)
                )
            ],
            linkedIssues: [
                LinkedIssue(
                    id: "link-1",
                    relationship: "blocks",
                    key: "JRF-512",
                    summary: "Stop blaming DNS when it is actually DNS",
                    issueTypeName: "Story",
                    status: TicketStatus(name: "In Review", category: .inProgress),
                    priorityName: "High",
                    assignee: ferris
                ),
                LinkedIssue(
                    id: "link-2",
                    relationship: "relates to",
                    key: "OPS-911",
                    summary: "PagerDuty woke everyone up because a giraffe sneezed",
                    issueTypeName: "Bug",
                    status: TicketStatus(name: "Testing", category: .inProgress),
                    priorityName: "Critical",
                    assignee: linus
                )
            ],
            pullRequests: [
                DevelopmentPullRequest(
                    id: "#404",
                    title: "[JRF-404] Widen giraffe neck height from u8 to u16",
                    status: .merged,
                    url: URL(string: "https://github.com/savanna-core/giraffe-telemetry/pull/404")!,
                    authorName: grace.displayName,
                    repositoryName: "savanna-core/giraffe-telemetry",
                    sourceBranch: "fix/neck-u16-overflow",
                    destinationBranch: "main",
                    lastUpdated: now.addingTimeInterval(-4 * hour),
                    approvedReviewerCount: 2,
                    totalReviewerCount: 2
                )
            ],
            descriptionBlocks: [
                .heading(id: "b-0", level: 3, markdown: "Problem"),
                .paragraph(
                    id: "b-1",
                    markdown: "When a senior giraffe reaches for leaves above **255 cm**, our height sensor wraps around to `0 cm` and classifies it as a meerkat. Related to [JRF-512](https://savanna.jira.example.com/browse/JRF-512) and the incident thread in [OPS-911 (comment)](https://savanna.jira.example.com/browse/OPS-911?focusedCommentId=c-901)."
                ),
                .codeBlock(
                    id: "b-2",
                    language: "rust",
                    code: """
                    // Previously: u8 maxed out at 255 cm
                    pub fn measure_neck_cm(reading: u16) -> Result<u16, NeckOverflowError> {
                        if reading > 600 { return Err(NeckOverflowError::CloudCollision); }
                        Ok(reading)
                    }
                    """
                ),
                .heading(id: "b-3", level: 3, markdown: "Acceptance Criteria"),
                .bulletList(
                    id: "b-4",
                    items: [
                        "Migrate `neck_height_cm` from `u8` to `u16` (future-proofed for brachiosaurs)",
                        "Add regression test with a **550 cm** giraffe standing on a stepladder",
                        "Notify Meerkat Analytics that their Q4 headcount was slightly inflated"
                    ]
                )
            ],
            comments: [
                TicketComment(
                    id: "c-401",
                    author: linus,
                    created: now.addingTimeInterval(-18 * hour),
                    updated: now.addingTimeInterval(-18 * hour),
                    blocks: [
                        .paragraph(
                            id: "c401-0",
                            markdown: "Reproduced locally with a 256 cm plush giraffe. Confirmed it immediately tried to dig a burrow."
                        )
                    ]
                ),
                TicketComment(
                    id: "c-402",
                    author: ferris,
                    created: now.addingTimeInterval(-3 * hour),
                    updated: now.addingTimeInterval(-3 * hour),
                    blocks: [
                        .paragraph(
                            id: "c402-0",
                            markdown: "LGTM! Checked `u16` upper bound — safe up to 655 meters, covering both giraffes and small skyscrapers."
                        )
                    ]
                ),
                TicketComment(
                    id: "c-403",
                    parentId: "c-402",
                    author: grace,
                    created: now.addingTimeInterval(-2 * hour),
                    updated: now.addingTimeInterval(-2 * hour),
                    blocks: [
                        .paragraph(
                            id: "c403-0",
                            markdown: "Thanks! Added a `u16` overflow guard for redwood trees too."
                        )
                    ]
                )
            ],
            dynamicFields: [
                DynamicIssueField(
                    id: "customfield_10693",
                    name: "Sprint",
                    value: .text("Savanna - 26.4 (Tall Goals)"),
                    isSprintField: true,
                    editKind: .sprint,
                    selectedOptionIDs: ["2604"]
                ),
                DynamicIssueField(
                    id: "duedate",
                    name: "Due date",
                    value: .date("2026-12-28"),
                    editKind: .date
                )
            ]
        )

        let jrf512 = TicketDetail(
            id: "10512",
            key: "JRF-512",
            summary: "Stop blaming DNS when it is actually DNS",
            issueTypeName: "Story",
            status: TicketStatus(name: "In Review", category: .inProgress),
            priorityName: "High",
            storyPoints: 3,
            assignee: ferris,
            reporter: margaret,
            labels: ["networking", "haiku"],
            created: now.addingTimeInterval(-4 * day),
            updated: now.addingTimeInterval(-5 * hour),
            descriptionBlocks: [
                .blockquote(
                    id: "b-0",
                    markdown: "It's not DNS. There's no way it's DNS. It was DNS."
                ),
                .paragraph(
                    id: "b-1",
                    markdown: "Add a pre-flight check to print a gentle reminder whenever `NXDOMAIN` appears three times in a row."
                )
            ],
            comments: [
                TicketComment(
                    id: "c-512",
                    author: grace,
                    created: now.addingTimeInterval(-6 * hour),
                    blocks: [.paragraph(id: "c512-0", markdown: "Wait, did we check `/etc/hosts` first?")]
                )
            ]
        )

        let ops911 = TicketDetail(
            id: "20911",
            key: "OPS-911",
            summary: "PagerDuty woke everyone up because a giraffe sneezed",
            issueTypeName: "Bug",
            status: TicketStatus(name: "Testing", category: .inProgress),
            priorityName: "Critical",
            storyPoints: 2,
            assignee: linus,
            reporter: bjarne,
            labels: ["oncall", "acoustics"],
            created: now.addingTimeInterval(-2 * day),
            updated: now.addingTimeInterval(-1 * hour),
            descriptionBlocks: [
                .paragraph(
                    id: "b-0",
                    markdown: "Acoustic anomaly detector triggered Sev-1 at 03:14 UTC after an unexpectedly enthusiastic sneeze near sensor #7."
                )
            ],
            comments: [
                TicketComment(
                    id: "c-901",
                    author: bjarne,
                    created: now.addingTimeInterval(-12 * hour),
                    blocks: [
                        .paragraph(
                            id: "c901-0",
                            markdown: "Post-mortem takeaway: raise sneeze threshold by 12 dB and keep tissues near the rack."
                        )
                    ]
                )
            ]
        )

        var details: [TicketDetail] = [jrf404, jrf512, ops911]
        let existingKeys = Set(details.map(\.key))

        let resolvedSnapshot = snapshot ?? makeSnapshot(now: now)
        for section in resolvedSnapshot.sections {
            for ticket in section.tickets where !existingKeys.contains(ticket.key) {
                details.append(
                    TicketDetail(
                        id: ticket.id,
                        key: ticket.key,
                        summary: ticket.summary,
                        issueTypeName: ticket.issueTypeName,
                        status: ticket.status,
                        priorityName: ticket.priorityName,
                        storyPoints: ticket.storyPoints,
                        assignee: ticket.assignee,
                        reporter: ada,
                        labels: ["savanna"],
                        created: now.addingTimeInterval(-5 * day),
                        updated: now.addingTimeInterval(-1 * day),
                        descriptionBlocks: [
                            .paragraph(
                                id: "b-0",
                                markdown: "Demo ticket for **\(ticket.key)**. Everything works locally without touching any live Jira workspace."
                            )
                        ]
                    )
                )
            }
        }

        return details
    }

    public static func makeTempoSnapshot(now: Date = Date()) -> TempoWeekSnapshot {
        let monday = TempoWeekMath.monday(containing: now)
        let dates = TempoWeekMath.weekDates(startingMonday: monday)
        let keys = dates.map { TempoWeekMath.dateKey(for: $0) }

        let jrf404 = TempoIssueSummary(
            id: 10404,
            key: "JRF-404",
            summary: "Production giraffe height overflows u8 on tall acacia trees",
            issueTypeName: "Bug",
            statusName: "In Progress"
        )
        let jrf512 = TempoIssueSummary(
            id: 10512,
            key: "JRF-512",
            summary: "Stop blaming DNS when it is actually DNS",
            issueTypeName: "Story",
            statusName: "In Review"
        )
        let jrf895 = TempoIssueSummary(
            id: 10895,
            key: "JRF-895",
            summary: "[Technical Sync] Savanna Core weekly architecture review",
            issueTypeName: "Task",
            statusName: "In Progress"
        )
        let ops911 = TempoIssueSummary(
            id: 20911,
            key: "OPS-911",
            summary: "PagerDuty woke everyone up because a giraffe sneezed",
            issueTypeName: "Bug",
            statusName: "Testing"
        )

        let byDay: [String: [TempoWorklog]] = [
            keys[0]: [
                TempoWorklog(
                    id: 9001,
                    issueId: jrf404.id,
                    issue: jrf404,
                    startDate: keys[0],
                    startTimeSeconds: 9 * 3600,
                    timeSpentSeconds: 2 * 3600 + 30 * 60,
                    description: "Widen neck_height_cm to u16 and update telemetry parser"
                ),
                TempoWorklog(
                    id: 9002,
                    issueId: ops911.id,
                    issue: ops911,
                    startDate: keys[0],
                    startTimeSeconds: 12 * 3600,
                    timeSpentSeconds: 15 * 60,
                    description: "Quick triage of sneeze alert thresholds"
                ),
                TempoWorklog(
                    id: 9003,
                    issueId: jrf404.id,
                    issue: jrf404,
                    startDate: keys[0],
                    startTimeSeconds: 12 * 3600 + 15 * 60,
                    timeSpentSeconds: 3600,
                    description: "Stepladder regression test & PR review"
                )
            ],
            keys[1]: [
                TempoWorklog(
                    id: 9004,
                    issueId: jrf895.id,
                    issue: jrf895,
                    startDate: keys[1],
                    startTimeSeconds: 10 * 3600,
                    timeSpentSeconds: 3600,
                    description: "Weekly technical sync"
                ),
                TempoWorklog(
                    id: 9005,
                    issueId: jrf512.id,
                    issue: jrf512,
                    startDate: keys[1],
                    startTimeSeconds: 13 * 3600 + 30 * 60,
                    timeSpentSeconds: 3 * 3600,
                    description: "Verify resolver caching and TTL telemetry"
                )
            ],
            keys[2]: [
                TempoWorklog(
                    id: 9006,
                    issueId: jrf512.id,
                    issue: jrf512,
                    startDate: keys[2],
                    startTimeSeconds: 9 * 3600 + 30 * 60,
                    timeSpentSeconds: 2 * 3600,
                    description: "Pairing on DNS failover metrics"
                )
            ],
            keys[3]: [
                TempoWorklog(
                    id: 9007,
                    issueId: jrf895.id,
                    issue: jrf895,
                    startDate: keys[3],
                    startTimeSeconds: 10 * 3600,
                    timeSpentSeconds: 3600,
                    description: "Sprint refinement & telemetry planning"
                )
            ]
        ]

        let suggestionsByDay: [String: [TempoSuggestion]] = [
            keys[0]: [
                TempoSuggestion(
                    id: "demo-s-1",
                    issue: TempoIssueSummary(
                        id: 10611,
                        key: "JRF-611",
                        summary: "Dark mode blinds nocturnal engineers during 2am deploys",
                        issueTypeName: "Bug"
                    ),
                    startDate: keys[0],
                    startTimeSeconds: 14 * 3600 + 30 * 60,
                    durationSeconds: 3600,
                    events: [
                        TempoActivityEvent(
                            issueKey: "JRF-611",
                            issueId: 10611,
                            summary: "Dark mode blinds nocturnal engineers during 2am deploys",
                            issueTypeName: "Bug",
                            timestamp: dates[0].addingTimeInterval(14 * 3600 + 32 * 60),
                            kind: .viewed,
                            detail: "Viewed in Jiraffe"
                        ),
                        TempoActivityEvent(
                            issueKey: "JRF-611",
                            issueId: 10611,
                            summary: "Dark mode blinds nocturnal engineers during 2am deploys",
                            issueTypeName: "Bug",
                            timestamp: dates[0].addingTimeInterval(15 * 3600 + 18 * 60),
                            kind: .commented,
                            detail: "Commented on ticket"
                        )
                    ]
                )
            ],
            keys[2]: [
                TempoSuggestion(
                    id: "demo-s-2",
                    issue: jrf404,
                    startDate: keys[2],
                    startTimeSeconds: 13 * 3600,
                    durationSeconds: 1800,
                    events: [
                        TempoActivityEvent(
                            issueKey: "JRF-404",
                            issueId: 10404,
                            summary: jrf404.summary,
                            issueTypeName: "Bug",
                            timestamp: dates[2].addingTimeInterval(13 * 3600 + 5 * 60),
                            kind: .edited,
                            detail: "Updated Status"
                        )
                    ]
                )
            ]
        ]

        let columns: [TempoDayColumn] = zip(dates, keys).map { date, key in
            let req = TempoWeekMath.defaultRequiredSeconds(for: date)
            return TempoDayColumn(
                dateKey: key,
                date: date,
                requiredSeconds: req,
                dayType: req == 0 ? "NON_WORKING_DAY" : "WORKING_DAY",
                worklogs: byDay[key] ?? [],
                suggestions: suggestionsByDay[key] ?? []
            )
        }

        return TempoWeekSnapshot(
            weekStart: keys[0],
            weekEnd: keys[6],
            user: grace,
            days: columns,
            fetchedAt: now
        )
    }

    @MainActor
    public static func makeDemoStores() -> (
        tabStore: TabWorkspaceStore,
        viewModel: BacklogViewModel,
        detailStore: TicketDetailStore,
        inspectorLayoutStore: InspectorLayoutStore,
        tempoViewModel: TempoViewModel
    ) {
        let snapshot = makeSnapshot()
        let details = makeTicketDetails(snapshot: snapshot)
        let transport = DemoHTTPTransport()

        let ticketsByKey = Dictionary(
            uniqueKeysWithValues: snapshot.sections.flatMap(\.tickets).map { ($0.key, $0) }
        )
        let tempoTab = SidebarTab.tempoTab()
        let boardTab = SidebarTab.boardTab(
            boardId: snapshot.board.id,
            title: snapshot.board.name,
            subtitle: snapshot.board.projectKey
        )
        let initialTicketTabs = ["JRF-404", "JRF-512", "OPS-911"].compactMap { key -> SidebarTab? in
            guard let ticket = ticketsByKey[key] else { return nil }
            return SidebarTab.ticketTab(from: ticket)
        }
        let tabStore = TabWorkspaceStore(
            initialTabs: [tempoTab, boardTab] + initialTicketTabs,
            persistenceStore: .disabled
        )
        tabStore.select(boardTab.id)

        let viewModel = BacklogViewModel(
            persistenceStore: .disabled,
            clientFactory: { JiraClient(config: $0, transport: transport) }
        )
        viewModel.loadDemoData(snapshot: snapshot, config: demoConfig)

        let detailStore = TicketDetailStore(
            persistenceStore: .disabled,
            clientFactory: { JiraClient(config: $0, transport: transport) }
        )
        detailStore.seedDemoDetails(details, currentUserAccountId: grace.accountId ?? "demo-grace")

        let inspectorLayoutStore = InspectorLayoutStore(persistenceStore: .disabled)
        let tempoViewModel = TempoViewModel(demoSnapshot: makeTempoSnapshot())

        return (tabStore, viewModel, detailStore, inspectorLayoutStore, tempoViewModel)
    }
}

private final class DemoHTTPTransport: HTTPTransport, @unchecked Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? DemoData.demoBaseURL
        let path = url.path

        func respond(_ json: String, status: Int = 200) -> (Data, HTTPURLResponse) {
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(json.utf8), response)
        }

        if path.hasSuffix("/transitions") {
            return respond("""
            {
              "transitions": [
                { "id": "11", "name": "To Do", "to": { "name": "To Do", "statusCategory": { "key": "new" } } },
                { "id": "21", "name": "In Progress", "to": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } } },
                { "id": "31", "name": "In Review", "to": { "name": "In Review", "statusCategory": { "key": "indeterminate" } } },
                { "id": "41", "name": "Testing", "to": { "name": "Testing", "statusCategory": { "key": "indeterminate" } } },
                { "id": "51", "name": "Done", "to": { "name": "Done", "statusCategory": { "key": "done" } } }
              ]
            }
            """)
        }

        if path == "/rest/api/3/priority" {
            return respond("""
            [
              { "id": "1", "name": "Critical" },
              { "id": "2", "name": "High" },
              { "id": "3", "name": "Medium" },
              { "id": "4", "name": "Low" },
              { "id": "5", "name": "None" }
            ]
            """)
        }

        if path == "/rest/api/3/myself" {
            return respond("""
            { "accountId": "demo-grace", "displayName": "Grace Hopper-Neck" }
            """)
        }

        if path == "/rest/api/3/search/jql" {
            return respond("""
            {
              "issues": [
                {
                  "id": "20911",
                  "key": "OPS-911",
                  "fields": {
                    "summary": "PagerDuty woke everyone up because a giraffe sneezed",
                    "issuetype": { "name": "Bug", "subtask": false },
                    "status": { "name": "Testing", "statusCategory": { "key": "indeterminate" } },
                    "priority": { "name": "Critical" },
                    "assignee": { "accountId": "demo-linus", "displayName": "Linus Tallvalds" }
                  }
                }
              ]
            }
            """)
        }

        if path == "/rest/api/3/jql/autocompletedata/suggestions" {
            return respond("""
            { "results": [{ "value": "backend" }, { "value": "savanna-prod" }, { "value": "tall-bug" }, { "value": "qa-not-testable" }] }
            """)
        }

        if request.httpMethod == "PUT" || request.httpMethod == "POST" {
            return respond("{}", status: 204)
        }

        return respond("{}", status: 200)
    }
}
