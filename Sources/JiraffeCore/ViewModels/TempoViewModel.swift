import Foundation
import Observation

@MainActor
@Observable
public final class TempoViewModel {
    private static let maxLocalActivityAgeDays = 60
    private static let viewThrottleSeconds: TimeInterval = 600 // 10 minutes

    public private(set) var weekStartDate: Date
    public private(set) var snapshot: TempoWeekSnapshot?
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var isMissingTempoToken = false
    public var showSuggestions = true

    private let credentialProvider: CredentialProvider
    private let persistenceStore: PersistenceStore
    private let transport: any HTTPTransport
    private let demoMode: Bool
    private var cachedUser: Assignee?
    private var cachedIssuesByID: [Int: TempoIssueSummary] = [:]
    private var weekCache: [String: TempoWeekSnapshot] = [:]
    private var serverActivityByWeek: [String: [TempoActivityEvent]] = [:]
    private var localActivityEvents: [TempoActivityEvent]
    private var activeLoadID = UUID()

    public init(
        initialDate: Date = Date(),
        credentialProvider: CredentialProvider = CredentialProvider(),
        persistenceStore: PersistenceStore = PersistenceStore(),
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        demoSnapshot: TempoWeekSnapshot? = nil
    ) {
        self.weekStartDate = TempoWeekMath.monday(containing: initialDate)
        self.credentialProvider = credentialProvider
        self.persistenceStore = persistenceStore
        self.transport = transport
        self.demoMode = demoSnapshot != nil
        self.localActivityEvents = demoSnapshot == nil ? persistenceStore.loadTicketActivity() : []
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
        let dates = TempoWeekMath.weekDates(startingMonday: weekStartDate)
        let weekKeys = Set(dates.map { TempoWeekMath.dateKey(for: $0) })
        let localSuggestions = TempoSuggestionBuilder.buildSuggestions(
            from: localActivityEvents,
            loggedWorklogs: [],
            weekDateKeys: weekKeys
        )
        return dates.map { date in
            let key = TempoWeekMath.dateKey(for: date)
            let req = TempoWeekMath.defaultRequiredSeconds(for: date)
            return TempoDayColumn(
                dateKey: key,
                date: date,
                requiredSeconds: req,
                dayType: req == 0 ? "NON_WORKING_DAY" : "WORKING_DAY",
                worklogs: [],
                suggestions: localSuggestions[key] ?? []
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

    public var totalSuggestedSeconds: Int {
        displayDays.reduce(0) { $0 + $1.suggestedSeconds }
    }

    public var hasSuggestionsInCurrentWeek: Bool {
        displayDays.contains { !$0.suggestions.isEmpty }
    }

    /// Records a local Jira ticket interaction inside Jiraffe (opening/viewing a ticket,
    /// editing a field/title/description, or posting a comment) so Tempo suggestions include
    /// tickets you actively worked on in Jiraffe.
    public func recordTicketActivity(
        key: String,
        issueId: Int? = nil,
        summary: String? = nil,
        issueTypeName: String = "Task",
        kind: TempoActivityEventKind = .viewed,
        detail: String? = nil,
        at timestamp: Date = Date()
    ) {
        guard !demoMode else { return }
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalizedKey.isEmpty else { return }

        // Throttle repeated `.viewed` events on the same ticket within 10 minutes
        if kind == .viewed {
            if let recent = localActivityEvents.last(where: {
                $0.issueKey == normalizedKey && $0.kind == .viewed
            }), abs(timestamp.timeIntervalSince(recent.timestamp)) < Self.viewThrottleSeconds {
                // Still refresh metadata if we now have a real summary
                if let summary, !summary.isEmpty, recent.summary == recent.issueKey,
                   let idx = localActivityEvents.lastIndex(where: { $0.id == recent.id })
                {
                    localActivityEvents[idx] = TempoActivityEvent(
                        id: recent.id,
                        issueKey: recent.issueKey,
                        issueId: issueId ?? recent.issueId,
                        summary: summary,
                        issueTypeName: issueTypeName,
                        timestamp: recent.timestamp,
                        kind: recent.kind,
                        detail: recent.detail
                    )
                    persistenceStore.saveTicketActivity(localActivityEvents)
                    rebuildCurrentSnapshotSuggestions()
                }
                return
            }
        }

        let resolvedSummary = (summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? summary!.trimmingCharacters(in: .whitespacesAndNewlines)
            : normalizedKey

        let event = TempoActivityEvent(
            issueKey: normalizedKey,
            issueId: issueId,
            summary: resolvedSummary,
            issueTypeName: issueTypeName,
            timestamp: timestamp,
            kind: kind,
            detail: detail ?? kind.displayVerb
        )
        localActivityEvents.append(event)

        // Prune events older than 60 days
        let cutoff = timestamp.addingTimeInterval(-Double(Self.maxLocalActivityAgeDays) * 86_400)
        localActivityEvents.removeAll { $0.timestamp < cutoff }

        persistenceStore.saveTicketActivity(localActivityEvents)
        rebuildCurrentSnapshotSuggestions()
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
        serverActivityByWeek.removeAll()
        await refresh(knownTickets: knownTickets)
    }

    public func refresh(knownTickets: [Ticket] = []) async {
        guard !demoMode else { return }

        let targetMonday = weekStartDate
        let dates = TempoWeekMath.weekDates(startingMonday: targetMonday)
        guard let firstDate = dates.first, let lastDate = dates.last else { return }
        let startKey = TempoWeekMath.dateKey(for: firstDate)
        let endKey = TempoWeekMath.dateKey(for: lastDate)
        let weekKeys = Set(dates.map { TempoWeekMath.dateKey(for: $0) })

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
            async let activityTask: [TempoActivityEvent] = {
                (try? await jiraClient.fetchUserActivityEvents(
                    accountId: accountId,
                    from: startKey,
                    to: endKey
                )) ?? []
            }()

            let rawWorklogs = try await worklogsTask
            let scheduleByDate = await scheduleTask
            let serverEvents = await activityTask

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

            let combinedEvents = serverEvents + localActivityEvents
            let suggestionsByDate = TempoSuggestionBuilder.buildSuggestions(
                from: combinedEvents,
                loggedWorklogs: enrichedWorklogs,
                weekDateKeys: weekKeys
            )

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
                    worklogs: dayWorklogs,
                    suggestions: suggestionsByDate[key] ?? []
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
            serverActivityByWeek[startKey] = serverEvents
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

    private func rebuildCurrentSnapshotSuggestions() {
        guard let current = snapshot, current.weekStart == currentWeekKey else { return }
        let weekKeys = Set(current.days.map(\.dateKey))
        let allWorklogs = current.days.flatMap(\.worklogs)
        let serverEvents = serverActivityByWeek[current.weekStart] ?? []
        let suggestionsByDate = TempoSuggestionBuilder.buildSuggestions(
            from: serverEvents + localActivityEvents,
            loggedWorklogs: allWorklogs,
            weekDateKeys: weekKeys
        )
        let updatedDays = current.days.map { day in
            TempoDayColumn(
                dateKey: day.dateKey,
                date: day.date,
                requiredSeconds: day.requiredSeconds,
                dayType: day.dayType,
                worklogs: day.worklogs,
                suggestions: suggestionsByDate[day.dateKey] ?? []
            )
        }
        let updated = TempoWeekSnapshot(
            weekStart: current.weekStart,
            weekEnd: current.weekEnd,
            user: current.user,
            days: updatedDays,
            fetchedAt: current.fetchedAt
        )
        weekCache[current.weekStart] = updated
        snapshot = updated
    }
}
