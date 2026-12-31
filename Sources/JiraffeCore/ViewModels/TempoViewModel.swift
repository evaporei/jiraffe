import Foundation
import Observation

@MainActor
@Observable
public final class TempoViewModel {
    private static let maxLocalActivityAgeDays = 60
    private static let viewThrottleSeconds: TimeInterval = 600 // 10 minutes

    public private(set) var weekStartDate: Date {
        didSet {
            if weekStartDate != oldValue {
                recomputeDisplayCaches()
            }
        }
    }
    public private(set) var snapshot: TempoWeekSnapshot? {
        didSet {
            recomputeDisplayCaches()
        }
    }
    public private(set) var isLoading = false
    public private(set) var isLoadingSuggestions = false
    public private(set) var errorMessage: String?
    public private(set) var isMissingTempoToken = false
    public private(set) var favoriteIssues: [TempoIssueSummary]
    public var showSuggestions = true {
        didSet {
            if showSuggestions != oldValue {
                recomputePositionedEntriesCache()
            }
        }
    }

    // Cached derived properties (O(1) reads during TempoWeekView body & drag frames)
    public private(set) var currentWeekKey: String = ""
    public private(set) var weekRangeLabel: String = ""
    public private(set) var displayDays: [TempoDayColumn] = []
    public private(set) var totalLoggedSeconds: Int = 0
    public private(set) var totalRequiredSeconds: Int = 0
    public private(set) var totalSuggestedSeconds: Int = 0
    public private(set) var hasSuggestionsInCurrentWeek: Bool = false
    public private(set) var positionedEntriesByDay: [String: [TempoPositionedEntry]] = [:]

    private let credentialProvider: CredentialProvider
    private let persistenceStore: PersistenceStore
    private let transport: any HTTPTransport
    private let calendarProvider: any CalendarEventsProviding
    private let demoMode: Bool
    private var cachedConfig: JiraConfig?
    private var cachedUser: Assignee?
    private var cachedIssuesByID: [Int: TempoIssueSummary] = [:]
    private var cachedIssuesByKey: [String: TempoIssueSummary] = [:]
    private var weekCache: [String: TempoWeekSnapshot] = [:]
    private var serverActivityByWeek: [String: [TempoActivityEvent]] = [:]
    private var calendarEventsByWeek: [String: [TempoCalendarSourceEvent]] = [:]
    private var localActivityEvents: [TempoActivityEvent]
    private var activeLoadID = UUID()

    public init(
        initialDate: Date = Date(),
        credentialProvider: CredentialProvider = CredentialProvider(),
        persistenceStore: PersistenceStore = PersistenceStore(),
        transport: any HTTPTransport = URLSessionHTTPTransport.shared,
        calendarProvider: any CalendarEventsProviding = SystemCalendarEventProvider(),
        demoSnapshot: TempoWeekSnapshot? = nil
    ) {
        self.weekStartDate = TempoWeekMath.monday(containing: initialDate)
        self.credentialProvider = credentialProvider
        self.persistenceStore = persistenceStore
        self.transport = transport
        self.calendarProvider = calendarProvider
        self.demoMode = demoSnapshot != nil
        if demoSnapshot == nil {
            let loaded = persistenceStore.loadTicketActivity()
            let filtered = loaded.filter { $0.kind != .viewed }
            self.localActivityEvents = filtered
            if filtered.count != loaded.count {
                persistenceStore.saveTicketActivity(filtered)
            }
        } else {
            self.localActivityEvents = []
        }
        self.favoriteIssues = demoSnapshot == nil ? persistenceStore.loadTempoFavorites() : []
        if let demoSnapshot {
            self.snapshot = demoSnapshot
            self.weekCache[demoSnapshot.weekStart] = demoSnapshot
        }
        recomputeDisplayCaches()
    }

    public var isViewingCurrentWeek: Bool {
        currentWeekKey == TempoWeekMath.dateKey(for: TempoWeekMath.monday(containing: Date()))
    }

    public func positionedEntries(forDayKey dateKey: String) -> [TempoPositionedEntry] {
        positionedEntriesByDay[dateKey] ?? []
    }

    private func recomputeDisplayCaches() {
        let weekKey = TempoWeekMath.dateKey(for: weekStartDate)
        currentWeekKey = weekKey
        weekRangeLabel = TempoWeekMath.weekRangeLabel(startingMonday: weekStartDate)

        let days: [TempoDayColumn]
        if let snapshot, snapshot.weekStart == weekKey {
            days = snapshot.days
            totalLoggedSeconds = snapshot.totalLoggedSeconds
            totalRequiredSeconds = snapshot.totalRequiredSeconds
        } else {
            let dates = TempoWeekMath.weekDates(startingMonday: weekStartDate)
            let weekKeys = Set(dates.map { TempoWeekMath.dateKey(for: $0) })
            let localSuggestions = TempoSuggestionBuilder.buildSuggestions(
                from: localActivityEvents,
                loggedWorklogs: [],
                weekDateKeys: weekKeys
            )
            days = dates.map { date in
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
            totalLoggedSeconds = 0
            totalRequiredSeconds = days.reduce(0) { $0 + $1.requiredSeconds }
        }

        displayDays = days
        totalSuggestedSeconds = days.reduce(0) { $0 + $1.suggestedSeconds }
        hasSuggestionsInCurrentWeek = days.contains { !$0.suggestions.isEmpty }
        recomputePositionedEntriesCache()
    }

    private func recomputePositionedEntriesCache() {
        var layoutByDay: [String: [TempoPositionedEntry]] = [:]
        layoutByDay.reserveCapacity(displayDays.count)
        for day in displayDays {
            var entries: [TempoCalendarEntry] = day.worklogs.map { .worklog($0) }
            if showSuggestions {
                entries.append(contentsOf: day.suggestions.map { .suggestion($0) })
            }
            layoutByDay[day.dateKey] = TempoWeekMath.layoutEntries(entries)
        }
        positionedEntriesByDay = layoutByDay
    }

    public func isFavoriteIssue(key: String) -> Bool {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return false }
        return favoriteIssues.contains { $0.key.caseInsensitiveCompare(normalized) == .orderedSame }
    }

    public func toggleFavoriteIssue(_ issue: TempoIssueSummary) {
        let normalizedKey = issue.key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalizedKey.isEmpty else { return }

        if let existingIndex = favoriteIssues.firstIndex(where: {
            $0.key.caseInsensitiveCompare(normalizedKey) == .orderedSame
        }) {
            favoriteIssues.remove(at: existingIndex)
        } else {
            let normalized = TempoIssueSummary(
                id: issue.id,
                key: normalizedKey,
                summary: issue.summary,
                issueTypeName: issue.issueTypeName,
                statusName: issue.statusName
            )
            favoriteIssues.append(normalized)
        }

        if !demoMode {
            persistenceStore.saveTempoFavorites(favoriteIssues)
        }
    }

    /// Records an active local Jira ticket interaction inside Jiraffe (editing a field/title/description
    /// or posting a comment). Passive tab views (`.viewed`) are intentionally ignored so opening or
    /// switching tabs never floods Tempo with spurious suggestions.
    public func recordTicketActivity(
        key: String,
        issueId: Int? = nil,
        summary: String? = nil,
        issueTypeName: String = "Task",
        kind: TempoActivityEventKind = .edited,
        detail: String? = nil,
        at timestamp: Date = Date()
    ) {
        guard !demoMode, kind != .viewed else { return }
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalizedKey.isEmpty else { return }

        // Throttle repeated identical activity events on the same ticket within 10 minutes
        if let recent = localActivityEvents.last(where: {
            $0.issueKey == normalizedKey && $0.kind == kind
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
        cachedConfig = nil
        cachedUser = nil
        weekCache.removeAll()
        serverActivityByWeek.removeAll()
        calendarEventsByWeek.removeAll()
        await refresh(knownTickets: knownTickets)
    }

    private func resolveConfig() async throws -> JiraConfig {
        if let cachedConfig {
            return cachedConfig
        }
        let resolved = try await credentialProvider.resolveAsync()
        cachedConfig = resolved
        return resolved
    }

    /// Returns deduplicated candidate issues (from cached Tempo worklogs, suggestions, and board tickets)
    /// for instant type-ahead in the Log Time sheet.
    public func candidateIssues(knownTickets: [Ticket] = []) -> [TempoIssueSummary] {
        var seenKeys = Set<String>()
        var result: [TempoIssueSummary] = []

        func appendIfNew(_ item: TempoIssueSummary) {
            let key = item.key.uppercased()
            guard !key.isEmpty, seenKeys.insert(key).inserted else { return }
            result.append(item)
        }

        // 1. Current week's logged worklogs & suggestions (most likely targets)
        for day in displayDays {
            for wl in day.worklogs {
                if let issue = wl.issue {
                    appendIfNew(issue)
                }
            }
            for suggestion in day.suggestions {
                appendIfNew(suggestion.issue)
            }
        }

        // 2. Previously cached Tempo issues across other visited weeks
        for issue in cachedIssuesByID.values.sorted(by: { $0.key < $1.key }) {
            appendIfNew(issue)
        }

        // 3. Board tickets
        for ticket in knownTickets {
            let numericID = Int(ticket.id) ?? 0
            appendIfNew(
                TempoIssueSummary(
                    id: numericID,
                    key: ticket.key,
                    summary: ticket.summary,
                    issueTypeName: ticket.issueTypeName,
                    statusName: ticket.status.name
                )
            )
        }

        return result
    }

    /// Live Jira issue search for the Log Time issue picker (supports any Jira project/key/summary).
    public func searchIssues(query: String) async throws -> [TempoIssueSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if demoMode {
            let q = trimmed.lowercased()
            return candidateIssues().filter {
                $0.key.lowercased().contains(q) || $0.summary.lowercased().contains(q)
            }
        }

        let config = try await resolveConfig()
        let jiraClient = JiraClient(config: config, transport: transport)
        let tickets = try await jiraClient.searchIssues(query: trimmed, maxResults: 12)
        return tickets.compactMap { ticket in
            guard let numericID = Int(ticket.id) else { return nil }
            let summary = TempoIssueSummary(
                id: numericID,
                key: ticket.key,
                summary: ticket.summary,
                issueTypeName: ticket.issueTypeName,
                statusName: ticket.status.name
            )
            cachedIssuesByID[numericID] = summary
            return summary
        }
    }

    /// Logs a new worklog entry to Tempo v4 and immediately inserts it into the visible calendar week.
    @discardableResult
    public func logWorklog(
        issue: TempoIssueSummary,
        date: Date,
        startTimeSeconds: Int,
        timeSpentSeconds: Int,
        description: String?
    ) async throws -> TempoWorklog {
        let clampedDuration = max(60, timeSpentSeconds)
        let clampedStart = max(0, min(86_340, startTimeSeconds))
        let startDateKey = TempoWeekMath.dateKey(for: date)
        let trimmedDesc = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDesc = (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil

        if demoMode {
            let created = TempoWorklog(
                id: Int.random(in: 100_000...999_999),
                issueId: issue.id,
                issue: issue,
                startDate: startDateKey,
                startTimeSeconds: clampedStart,
                timeSpentSeconds: clampedDuration,
                billableSeconds: clampedDuration,
                description: normalizedDesc
            )
            insertWorklogIntoCache(created)
            return created
        }

        let config = try await resolveConfig()
        guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
            isMissingTempoToken = true
            throw TempoClientError.missingToken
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

        // Resolve numeric Jira issueId if needed (e.g. from a local view event before detail load)
        let resolvedIssue = try await resolveNumericIssue(issue, using: jiraClient)

        let rawCreated = try await tempoClient.createWorklog(
            authorAccountId: accountId,
            issueId: resolvedIssue.id,
            startDate: startDateKey,
            startTimeSeconds: clampedStart,
            timeSpentSeconds: clampedDuration,
            description: normalizedDesc
        )
        let enriched = rawCreated.withIssue(resolvedIssue)
        insertWorklogIntoCache(enriched)
        return enriched
    }

    /// Clones an existing Tempo worklog on the same day, start time, duration, issue, and description
    /// so the user can immediately drag the duplicate to another slot or day.
    @discardableResult
    public func duplicateWorklog(_ existing: TempoWorklog) async throws -> TempoWorklog {
        let clampedDuration = max(60, existing.timeSpentSeconds)
        let clampedStart = max(0, min(86_340, existing.startTimeSeconds))
        let trimmedDesc = existing.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDesc = (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil

        if demoMode {
            var nextID = Int.random(in: 100_000...999_999)
            while nextID == existing.id {
                nextID = Int.random(in: 100_000...999_999)
            }
            let created = TempoWorklog(
                id: nextID,
                issueId: existing.issueId,
                issue: existing.issue,
                startDate: existing.startDate,
                startTimeSeconds: clampedStart,
                timeSpentSeconds: clampedDuration,
                billableSeconds: clampedDuration,
                description: normalizedDesc
            )
            insertWorklogIntoCache(created)
            return created
        }

        let config = try await resolveConfig()
        guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
            isMissingTempoToken = true
            throw TempoClientError.missingToken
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

        let rawCreated = try await tempoClient.createWorklog(
            authorAccountId: accountId,
            issueId: existing.issueId,
            startDate: existing.startDate,
            startTimeSeconds: clampedStart,
            timeSpentSeconds: clampedDuration,
            description: normalizedDesc
        )
        let resolvedIssue = existing.issue ?? cachedIssuesByID[rawCreated.issueId]
        let enriched = rawCreated.withIssue(resolvedIssue)
        insertWorklogIntoCache(enriched)
        return enriched
    }

    private func resolveNumericIssue(
        _ issue: TempoIssueSummary,
        using jiraClient: JiraClient
    ) async throws -> TempoIssueSummary {
        var resolvedIssue = issue
        if resolvedIssue.id <= 0 {
            let matches = try await jiraClient.searchIssues(query: issue.key, maxResults: 1)
            if let match = matches.first, let numericID = Int(match.id) {
                resolvedIssue = TempoIssueSummary(
                    id: numericID,
                    key: match.key,
                    summary: match.summary,
                    issueTypeName: match.issueTypeName,
                    statusName: match.status.name
                )
            } else {
                throw TempoClientError.httpError(
                    statusCode: 400,
                    message: "Could not resolve numeric Jira issue ID for \(issue.key)."
                )
            }
        }

        cachedIssuesByID[resolvedIssue.id] = resolvedIssue
        if let favIdx = favoriteIssues.firstIndex(where: {
            $0.key.caseInsensitiveCompare(resolvedIssue.key) == .orderedSame
        }), favoriteIssues[favIdx] != resolvedIssue {
            favoriteIssues[favIdx] = resolvedIssue
            if !demoMode {
                persistenceStore.saveTempoFavorites(favoriteIssues)
            }
        }
        return resolvedIssue
    }

    /// Updates an existing Tempo worklog's issue, date, start time, duration, or description optimistically,
    /// rolling back if Tempo rejects the update.
    @discardableResult
    public func updateWorklog(
        _ existing: TempoWorklog,
        issue: TempoIssueSummary? = nil,
        date: Date? = nil,
        startTimeSeconds: Int,
        timeSpentSeconds: Int,
        description: String?
    ) async throws -> TempoWorklog {
        let clampedDuration = max(60, timeSpentSeconds)
        let clampedStart = max(0, min(86_340, startTimeSeconds))
        let newDateKey = date.map { TempoWeekMath.dateKey(for: $0) } ?? existing.startDate
        let trimmedDesc = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDesc = (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil

        let optimisticIssue = issue ?? existing.issue
        let optimisticIssueId = (issue?.id).flatMap { $0 > 0 ? $0 : nil } ?? existing.issueId

        let optimistic = TempoWorklog(
            id: existing.id,
            issueId: optimisticIssueId,
            issue: optimisticIssue,
            startDate: newDateKey,
            startTimeSeconds: clampedStart,
            timeSpentSeconds: clampedDuration,
            billableSeconds: clampedDuration,
            description: normalizedDesc
        )

        if demoMode {
            if let optimisticIssue, optimisticIssue.id > 0 {
                cachedIssuesByID[optimisticIssue.id] = optimisticIssue
            }
            if newDateKey != existing.startDate {
                removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
            }
            insertWorklogIntoCache(optimistic)
            return optimistic
        }

        let previousSnapshot = snapshot
        let previousCache = weekCache

        // Apply optimistic resize/edit immediately for instant visual feedback
        if newDateKey != existing.startDate {
            removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
        }
        insertWorklogIntoCache(optimistic)

        do {
            let config = try await resolveConfig()
            guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
                isMissingTempoToken = true
                throw TempoClientError.missingToken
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

            let targetIssue: TempoIssueSummary?
            let targetIssueId: Int
            if let requestedIssue = issue {
                let resolved = try await resolveNumericIssue(requestedIssue, using: jiraClient)
                targetIssue = resolved
                targetIssueId = resolved.id
            } else {
                targetIssue = existing.issue
                targetIssueId = existing.issueId
            }

            if targetIssueId != existing.issueId {
                // Tempo REST API v4 PUT /4/worklogs/{id} ignores issueId changes because a Jira
                // worklog is bound to its parent issue. Create on the target issue first so time
                // is never lost on error, then delete the old worklog.
                let rawCreated = try await tempoClient.createWorklog(
                    authorAccountId: accountId,
                    issueId: targetIssueId,
                    startDate: newDateKey,
                    startTimeSeconds: clampedStart,
                    timeSpentSeconds: clampedDuration,
                    description: normalizedDesc
                )
                do {
                    try await tempoClient.deleteWorklog(id: existing.id)
                } catch {
                    try? await tempoClient.deleteWorklog(id: rawCreated.id)
                    throw error
                }

                let resolvedIssue = (targetIssue?.id == rawCreated.issueId ? targetIssue : nil)
                    ?? cachedIssuesByID[rawCreated.issueId]
                let enriched = rawCreated.withIssue(resolvedIssue)
                removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
                if newDateKey != existing.startDate {
                    removeWorklogFromCache(id: existing.id, startDate: newDateKey)
                }
                insertWorklogIntoCache(enriched)
                return enriched
            }

            let rawUpdated = try await tempoClient.updateWorklog(
                id: existing.id,
                authorAccountId: accountId,
                issueId: existing.issueId,
                startDate: newDateKey,
                startTimeSeconds: clampedStart,
                timeSpentSeconds: clampedDuration,
                description: normalizedDesc
            )
            let resolvedIssue = (targetIssue?.id == rawUpdated.issueId ? targetIssue : nil)
                ?? cachedIssuesByID[rawUpdated.issueId]
                ?? existing.issue
            let enriched = rawUpdated.withIssue(resolvedIssue)
            if enriched.startDate != existing.startDate {
                removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
            }
            insertWorklogIntoCache(enriched)
            return enriched
        } catch {
            // Roll back on failure
            weekCache = previousCache
            snapshot = previousSnapshot
            throw error
        }
    }

    /// Deletes a logged worklog from Tempo v4 and removes it from the calendar.
    public func deleteWorklog(_ worklog: TempoWorklog) async throws {
        if !demoMode {
            let config = try await resolveConfig()
            guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
                isMissingTempoToken = true
                throw TempoClientError.missingToken
            }
            let tempoClient = TempoClient(apiToken: tempoToken, transport: transport)
            try await tempoClient.deleteWorklog(id: worklog.id)
        }

        removeWorklogFromCache(id: worklog.id, startDate: worklog.startDate)
    }

    private func insertWorklogIntoCache(_ worklog: TempoWorklog) {
        let targetWeekKeys = weekCache.keys.filter { weekKey in
            weekCache[weekKey]?.days.contains(where: { $0.dateKey == worklog.startDate }) == true
        }
        for weekKey in targetWeekKeys {
            guard let existing = weekCache[weekKey] else { continue }
            let updatedDays = existing.days.map { day -> TempoDayColumn in
                guard day.dateKey == worklog.startDate else { return day }
                var nextWorklogs = day.worklogs.filter { $0.id != worklog.id }
                nextWorklogs.append(worklog)
                nextWorklogs.sort { lhs, rhs in
                    if lhs.startTimeSeconds != rhs.startTimeSeconds {
                        return lhs.startTimeSeconds < rhs.startTimeSeconds
                    }
                    return lhs.id < rhs.id
                }
                return TempoDayColumn(
                    dateKey: day.dateKey,
                    date: day.date,
                    requiredSeconds: day.requiredSeconds,
                    dayType: day.dayType,
                    worklogs: nextWorklogs,
                    suggestions: day.suggestions
                )
            }
            let rebuilt = rebuildSuggestions(for: TempoWeekSnapshot(
                weekStart: existing.weekStart,
                weekEnd: existing.weekEnd,
                user: existing.user,
                days: updatedDays,
                fetchedAt: Date()
            ))
            weekCache[weekKey] = rebuilt
            if snapshot?.weekStart == weekKey {
                snapshot = rebuilt
            }
        }
    }

    private func removeWorklogFromCache(id: Int, startDate: String) {
        for weekKey in weekCache.keys {
            guard let existing = weekCache[weekKey],
                  existing.days.contains(where: { $0.dateKey == startDate })
            else { continue }
            let updatedDays = existing.days.map { day -> TempoDayColumn in
                guard day.dateKey == startDate else { return day }
                return TempoDayColumn(
                    dateKey: day.dateKey,
                    date: day.date,
                    requiredSeconds: day.requiredSeconds,
                    dayType: day.dayType,
                    worklogs: day.worklogs.filter { $0.id != id },
                    suggestions: day.suggestions
                )
            }
            let rebuilt = rebuildSuggestions(for: TempoWeekSnapshot(
                weekStart: existing.weekStart,
                weekEnd: existing.weekEnd,
                user: existing.user,
                days: updatedDays,
                fetchedAt: Date()
            ))
            weekCache[weekKey] = rebuilt
            if snapshot?.weekStart == weekKey {
                snapshot = rebuilt
            }
        }
    }

    private func rebuildSuggestions(for target: TempoWeekSnapshot) -> TempoWeekSnapshot {
        if demoMode {
            // In demo mode, filter out any demo suggestion now covered by a newly logged worklog
            let updatedDays = target.days.map { day -> TempoDayColumn in
                let remaining = day.suggestions.filter { s in
                    !day.worklogs.contains { wl in
                        let same = (wl.issue?.key.caseInsensitiveCompare(s.displayKey) == .orderedSame)
                            || (s.issue.id > 0 && wl.issueId == s.issue.id)
                        guard same else { return false }
                        return s.startTimeSeconds < (wl.endTimeSeconds + 1800)
                            && s.endTimeSeconds > (wl.startTimeSeconds - 1800)
                    }
                }
                return TempoDayColumn(
                    dateKey: day.dateKey,
                    date: day.date,
                    requiredSeconds: day.requiredSeconds,
                    dayType: day.dayType,
                    worklogs: day.worklogs,
                    suggestions: remaining
                )
            }
            return TempoWeekSnapshot(
                weekStart: target.weekStart,
                weekEnd: target.weekEnd,
                user: target.user,
                days: updatedDays,
                fetchedAt: target.fetchedAt
            )
        }

        let weekKeys = Set(target.days.map(\.dateKey))
        let allWorklogs = target.days.flatMap(\.worklogs)
        let serverEvents = serverActivityByWeek[target.weekStart] ?? []
        let calendarEvents = calendarEventsByWeek[target.weekStart] ?? []
        let jiraSuggestions = TempoSuggestionBuilder.buildSuggestions(
            from: serverEvents + localActivityEvents,
            loggedWorklogs: allWorklogs,
            weekDateKeys: weekKeys
        )
        let calendarSuggestions = TempoSuggestionBuilder.buildCalendarSuggestions(
            from: calendarEvents,
            loggedWorklogs: allWorklogs,
            weekDateKeys: weekKeys,
            knownIssuesByKey: cachedIssuesByKey
        )
        let suggestionsByDate = TempoSuggestionBuilder.mergeSuggestions(
            jira: jiraSuggestions,
            calendar: calendarSuggestions
        )
        let updatedDays = target.days.map { day in
            TempoDayColumn(
                dateKey: day.dateKey,
                date: day.date,
                requiredSeconds: day.requiredSeconds,
                dayType: day.dayType,
                worklogs: day.worklogs,
                suggestions: suggestionsByDate[day.dateKey] ?? []
            )
        }
        return TempoWeekSnapshot(
            weekStart: target.weekStart,
            weekEnd: target.weekEnd,
            user: target.user,
            days: updatedDays,
            fetchedAt: target.fetchedAt
        )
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
        isLoadingSuggestions = true
        errorMessage = nil
        isMissingTempoToken = false

        // Seed issue cache from already-loaded board tickets to avoid redundant Jira lookups.
        for ticket in knownTickets {
            if let numericID = Int(ticket.id) {
                let summary = TempoIssueSummary(
                    id: numericID,
                    key: ticket.key,
                    summary: ticket.summary,
                    issueTypeName: ticket.issueTypeName,
                    statusName: ticket.status.name
                )
                cachedIssuesByID[numericID] = summary
                cachedIssuesByKey[ticket.key.uppercased()] = summary
            }
        }

        do {
            let config = try await resolveConfig()
            guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
                guard activeLoadID == loadID else { return }
                isMissingTempoToken = true
                errorMessage = TempoClientError.missingToken.localizedDescription
                isLoading = false
                isLoadingSuggestions = false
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

            // Start Jira activity & @company Calendar fetches concurrently so both run in parallel
            // while allowing fast Tempo worklogs + schedule to render first.
            let activityTask = Task { () -> [TempoActivityEvent] in
                (try? await jiraClient.fetchUserActivityEvents(
                    accountId: accountId,
                    from: startKey,
                    to: endKey
                )) ?? []
            }
            let weekEndExclusive = TempoWeekMath.isoCalendar.date(byAdding: .day, value: 7, to: firstDate) ?? lastDate
            let calendarProvider = self.calendarProvider
            let userEmail = config.email
            let calendarTask = Task { () -> [TempoCalendarSourceEvent] in
                await calendarProvider.fetchCompanyEvents(
                    from: firstDate,
                    to: weekEndExclusive,
                    userEmail: userEmail
                )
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
                        cachedIssuesByKey[summary.key.uppercased()] = summary
                    }
                }
            }

            let enrichedWorklogs = rawWorklogs.map { worklog in
                worklog.withIssue(cachedIssuesByID[worklog.issueId])
            }
            let worklogsByDate = Dictionary(grouping: enrichedWorklogs, by: \.startDate)

            func makeSnapshot(
                serverEvents: [TempoActivityEvent],
                calendarEvents: [TempoCalendarSourceEvent]
            ) -> TempoWeekSnapshot {
                let combinedEvents = serverEvents + localActivityEvents
                let jiraSuggestions = TempoSuggestionBuilder.buildSuggestions(
                    from: combinedEvents,
                    loggedWorklogs: enrichedWorklogs,
                    weekDateKeys: weekKeys
                )
                let calendarSuggestions = TempoSuggestionBuilder.buildCalendarSuggestions(
                    from: calendarEvents,
                    loggedWorklogs: enrichedWorklogs,
                    weekDateKeys: weekKeys,
                    knownIssuesByKey: cachedIssuesByKey
                )
                let suggestionsByDate = TempoSuggestionBuilder.mergeSuggestions(
                    jira: jiraSuggestions,
                    calendar: calendarSuggestions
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
                return TempoWeekSnapshot(
                    weekStart: startKey,
                    weekEnd: endKey,
                    user: user,
                    days: columns,
                    fetchedAt: Date()
                )
            }

            // Phase 1: publish worklogs & schedule immediately (with any cached/local suggestions)
            guard activeLoadID == loadID else {
                activityTask.cancel()
                calendarTask.cancel()
                return
            }
            let initialSnapshot = makeSnapshot(
                serverEvents: serverActivityByWeek[startKey] ?? [],
                calendarEvents: calendarEventsByWeek[startKey] ?? []
            )
            weekCache[startKey] = initialSnapshot
            snapshot = initialSnapshot
            isLoading = false

            // Phase 2: await Jira changelog/comment + @company Calendar events and merge them in
            async let resolvedServerEvents = activityTask.value
            async let resolvedCalendarEvents = calendarTask.value
            let (serverEvents, calendarEvents) = await (resolvedServerEvents, resolvedCalendarEvents)
            guard activeLoadID == loadID else { return }
            serverActivityByWeek[startKey] = serverEvents
            calendarEventsByWeek[startKey] = calendarEvents
            let enrichedSnapshot = makeSnapshot(
                serverEvents: serverEvents,
                calendarEvents: calendarEvents
            )
            weekCache[startKey] = enrichedSnapshot
            snapshot = enrichedSnapshot
            isLoadingSuggestions = false
        } catch {
            guard activeLoadID == loadID else { return }
            errorMessage = error.localizedDescription
            isLoading = false
            isLoadingSuggestions = false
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
        guard let current = snapshot, current.weekStart == currentWeekKey else {
            recomputeDisplayCaches()
            return
        }
        let weekKeys = Set(current.days.map(\.dateKey))
        let allWorklogs = current.days.flatMap(\.worklogs)
        let serverEvents = serverActivityByWeek[current.weekStart] ?? []
        let calendarEvents = calendarEventsByWeek[current.weekStart] ?? []
        let jiraSuggestions = TempoSuggestionBuilder.buildSuggestions(
            from: serverEvents + localActivityEvents,
            loggedWorklogs: allWorklogs,
            weekDateKeys: weekKeys
        )
        let calendarSuggestions = TempoSuggestionBuilder.buildCalendarSuggestions(
            from: calendarEvents,
            loggedWorklogs: allWorklogs,
            weekDateKeys: weekKeys,
            knownIssuesByKey: cachedIssuesByKey
        )
        let suggestionsByDate = TempoSuggestionBuilder.mergeSuggestions(
            jira: jiraSuggestions,
            calendar: calendarSuggestions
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
