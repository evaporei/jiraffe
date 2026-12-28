import Foundation
import Observation

@MainActor
@Observable
public final class TempoViewModel {
    public private(set) var weekStartDate: Date
    public private(set) var snapshot: TempoWeekSnapshot?
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var isMissingTempoToken = false

    private let credentialProvider: CredentialProvider
    private let transport: any HTTPTransport
    private let demoMode: Bool
    private var cachedUser: Assignee?
    private var cachedIssuesByID: [Int: TempoIssueSummary] = [:]
    private var weekCache: [String: TempoWeekSnapshot] = [:]
    private var activeLoadID = UUID()

    public init(
        initialDate: Date = Date(),
        credentialProvider: CredentialProvider = CredentialProvider(),
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        demoSnapshot: TempoWeekSnapshot? = nil
    ) {
        self.weekStartDate = TempoWeekMath.monday(containing: initialDate)
        self.credentialProvider = credentialProvider
        self.transport = transport
        self.demoMode = demoSnapshot != nil
        if let demoSnapshot {
            self.snapshot = demoSnapshot
            self.weekCache[demoSnapshot.weekStart] = demoSnapshot
        }
    }

    public var currentWeekKey: String {
        TempoWeekMath.dateKey(for: weekStartDate)
    }

    public var weekRangeLabel: String {
        TempoWeekMath.weekRangeLabel(startingMonday: weekStartDate)
    }

    public var isViewingCurrentWeek: Bool {
        TempoWeekMath.dateKey(for: weekStartDate) == TempoWeekMath.dateKey(for: TempoWeekMath.monday(containing: Date()))
    }

    public var displayDays: [TempoDayColumn] {
        if let snapshot, snapshot.weekStart == currentWeekKey {
            return snapshot.days
        }
        return TempoWeekMath.weekDates(startingMonday: weekStartDate).map { date in
            let key = TempoWeekMath.dateKey(for: date)
            let req = TempoWeekMath.defaultRequiredSeconds(for: date)
            return TempoDayColumn(
                dateKey: key,
                date: date,
                requiredSeconds: req,
                dayType: req == 0 ? "NON_WORKING_DAY" : "WORKING_DAY",
                worklogs: []
            )
        }
    }

    public var totalLoggedSeconds: Int {
        if let snapshot, snapshot.weekStart == currentWeekKey {
            return snapshot.totalLoggedSeconds
        }
        return 0
    }

    public var totalRequiredSeconds: Int {
        if let snapshot, snapshot.weekStart == currentWeekKey {
            return snapshot.totalRequiredSeconds
        }
        return displayDays.reduce(0) { $0 + $1.requiredSeconds }
    }

    public func loadIfNeeded(knownTickets: [Ticket] = []) async {
        guard !demoMode else { return }
        if snapshot?.weekStart == currentWeekKey { return }
        await refresh(knownTickets: knownTickets)
    }

    public func previousWeek(knownTickets: [Ticket] = []) async {
        weekStartDate = TempoWeekMath.shiftWeek(fromMonday: weekStartDate, byWeeks: -1)
        await selectCurrentWeek(knownTickets: knownTickets)
    }

    public func nextWeek(knownTickets: [Ticket] = []) async {
        weekStartDate = TempoWeekMath.shiftWeek(fromMonday: weekStartDate, byWeeks: 1)
        await selectCurrentWeek(knownTickets: knownTickets)
    }

    public func goToToday(knownTickets: [Ticket] = []) async {
        let todayMonday = TempoWeekMath.monday(containing: Date())
        if TempoWeekMath.dateKey(for: todayMonday) == currentWeekKey {
            await refresh(knownTickets: knownTickets)
            return
        }
        weekStartDate = todayMonday
        await selectCurrentWeek(knownTickets: knownTickets)
    }

    public func reloadAfterSettingsChange(knownTickets: [Ticket] = []) async {
        guard !demoMode else { return }
        cachedUser = nil
        weekCache.removeAll()
        await refresh(knownTickets: knownTickets)
    }

    public func refresh(knownTickets: [Ticket] = []) async {
        guard !demoMode else { return }

        let targetMonday = weekStartDate
        let dates = TempoWeekMath.weekDates(startingMonday: targetMonday)
        guard let firstDate = dates.first, let lastDate = dates.last else { return }
        let startKey = TempoWeekMath.dateKey(for: firstDate)
        let endKey = TempoWeekMath.dateKey(for: lastDate)

        let loadID = UUID()
        activeLoadID = loadID
        isLoading = true
        errorMessage = nil
        isMissingTempoToken = false

        // Seed issue cache from already-loaded board tickets to avoid redundant Jira lookups.
        for ticket in knownTickets {
            if let numericID = Int(ticket.id) {
                cachedIssuesByID[numericID] = TempoIssueSummary(
                    id: numericID,
                    key: ticket.key,
                    summary: ticket.summary,
                    issueTypeName: ticket.issueTypeName,
                    statusName: ticket.status.name
                )
            }
        }

        do {
            let config = try credentialProvider.resolve()
            guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
                guard activeLoadID == loadID else { return }
                isMissingTempoToken = true
                errorMessage = TempoClientError.missingToken.localizedDescription
                isLoading = false
                return
            }

            let jiraClient = JiraClient(config: config, transport: transport)
            let tempoClient = TempoClient(apiToken: tempoToken, transport: transport)

            let user: Assignee
            if let cachedUser {
                user = cachedUser
            } else {
                let fetchedUser = try await jiraClient.fetchCurrentUser()
                self.cachedUser = fetchedUser
                user = fetchedUser
            }

            guard let accountId = user.accountId, !accountId.isEmpty else {
                throw TempoClientError.decodingError("Current Jira user does not have an accountId.")
            }

            async let worklogsTask = tempoClient.fetchWorklogs(
                accountId: accountId,
                from: startKey,
                to: endKey
            )
            async let scheduleTask: [String: TempoDaySchedule] = {
                (try? await tempoClient.fetchUserSchedule(
                    accountId: accountId,
                    from: startKey,
                    to: endKey
                )) ?? [:]
            }()

            let rawWorklogs = try await worklogsTask
            let scheduleByDate = await scheduleTask

            let missingIssueIDs = Set(rawWorklogs.map(\.issueId)).filter { cachedIssuesByID[$0] == nil }
            if !missingIssueIDs.isEmpty {
                if let fetched = try? await jiraClient.fetchIssueSummaries(byIDs: Array(missingIssueIDs)) {
                    for (id, summary) in fetched {
                        cachedIssuesByID[id] = summary
                    }
                }
            }

            let enrichedWorklogs = rawWorklogs.map { worklog in
                worklog.withIssue(cachedIssuesByID[worklog.issueId])
            }
            let worklogsByDate = Dictionary(grouping: enrichedWorklogs, by: \.startDate)

            let columns: [TempoDayColumn] = dates.map { date in
                let key = TempoWeekMath.dateKey(for: date)
                let schedule = scheduleByDate[key]
                let required = schedule?.requiredSeconds ?? TempoWeekMath.defaultRequiredSeconds(for: date)
                let dayType = schedule?.dayType ?? (required == 0 ? "NON_WORKING_DAY" : "WORKING_DAY")
                let dayWorklogs = (worklogsByDate[key] ?? []).sorted { lhs, rhs in
                    if lhs.startTimeSeconds != rhs.startTimeSeconds {
                        return lhs.startTimeSeconds < rhs.startTimeSeconds
                    }
                    return lhs.id < rhs.id
                }
                return TempoDayColumn(
                    dateKey: key,
                    date: date,
                    requiredSeconds: required,
                    dayType: dayType,
                    worklogs: dayWorklogs
                )
            }

            let built = TempoWeekSnapshot(
                weekStart: startKey,
                weekEnd: endKey,
                user: user,
                days: columns,
                fetchedAt: Date()
            )

            guard activeLoadID == loadID else { return }
            weekCache[startKey] = built
            snapshot = built
            isLoading = false
        } catch {
            guard activeLoadID == loadID else { return }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func selectCurrentWeek(knownTickets: [Ticket]) async {
        if let cached = weekCache[currentWeekKey] {
            snapshot = cached
        }
        guard !demoMode else { return }
        await refresh(knownTickets: knownTickets)
    }
}
