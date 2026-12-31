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

    private let engine: JiraffeEngine
    private let calendarProvider: any CalendarEventsProviding
    private let demoMode: Bool
    private var cachedIssuesByID: [Int64: TempoIssueSummary] = [:]
    private var cachedIssuesByKey: [String: TempoIssueSummary] = [:]
    private var weekCache: [String: TempoWeekSnapshot] = [:]
    private var serverActivityByWeek: [String: [TempoActivityEvent]] = [:]
    private var calendarEventsByWeek: [String: [TempoCalendarSourceEvent]] = [:]
    private var localActivityEvents: [TempoActivityEvent]
    private var activeLoadID = UUID()

    public init(
        initialDate: Date = Date(),
        engine: JiraffeEngine = JiraffeEngineProvider.shared,
        calendarProvider: any CalendarEventsProviding = SystemCalendarEventProvider(),
        demoSnapshot: TempoWeekSnapshot? = nil
    ) {
        self.weekStartDate = TempoWeekMath.monday(containing: initialDate)
        self.engine = engine
        self.calendarProvider = calendarProvider
        self.demoMode = demoSnapshot != nil
        if demoSnapshot == nil {
            let loaded = engine.loadTicketActivitySync()
            let filtered = loaded.filter { $0.kind != .viewed }
            self.localActivityEvents = filtered
            if filtered.count != loaded.count {
                engine.saveTicketActivitySync(events: filtered)
            }
        } else {
            self.localActivityEvents = []
        }
        self.favoriteIssues = demoSnapshot == nil ? engine.loadTempoFavoritesSync() : []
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
                    requiredSeconds: Int32(req),
                    dayType: req == 0 ? "NON_WORKING_DAY" : "WORKING_DAY",
                    worklogs: [],
                    suggestions: localSuggestions[key] ?? []
                )
            }
            totalLoggedSeconds = 0
            totalRequiredSeconds = days.reduce(0) { $0 + Int($1.requiredSeconds) }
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
            var entries: [TempoCalendarEntry] = day.worklogs.map { .worklog(worklog: $0) }
            if showSuggestions {
                entries.append(contentsOf: day.suggestions.map { .suggestion(suggestion: $0) })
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
            engine.saveTempoFavoritesSync(favorites: favoriteIssues)
        }
    }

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

        if let recent = localActivityEvents.last(where: {
            $0.issueKey == normalizedKey && $0.kind == kind
        }), abs(timestamp.timeIntervalSince(recent.timestamp)) < Self.viewThrottleSeconds {
            if let summary, !summary.isEmpty, recent.summary == recent.issueKey,
               let idx = localActivityEvents.lastIndex(where: { $0.id == recent.id })
            {
                localActivityEvents[idx] = TempoActivityEvent(
                    id: recent.id,
                    issueKey: recent.issueKey,
                    issueId: issueId.map(Int64.init) ?? recent.issueId,
                    summary: summary,
                    issueTypeName: issueTypeName,
                    timestampMs: recent.timestampMs,
                    kind: recent.kind,
                    detail: recent.detail
                )
                engine.saveTicketActivitySync(events: localActivityEvents)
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

        let cutoff = timestamp.addingTimeInterval(-Double(Self.maxLocalActivityAgeDays) * 86_400)
        localActivityEvents.removeAll { $0.timestamp < cutoff }

        engine.saveTicketActivitySync(events: localActivityEvents)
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
        weekCache.removeAll()
        serverActivityByWeek.removeAll()
        calendarEventsByWeek.removeAll()
        await engine.invalidateConfigCache()
        await refresh(knownTickets: knownTickets)
    }

    public func candidateIssues(knownTickets: [Ticket] = []) -> [TempoIssueSummary] {
        var seenKeys = Set<String>()
        var result: [TempoIssueSummary] = []

        func appendIfNew(_ item: TempoIssueSummary) {
            let key = item.key.uppercased()
            guard !key.isEmpty, seenKeys.insert(key).inserted else { return }
            result.append(item)
        }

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

        for issue in cachedIssuesByID.values.sorted(by: { $0.key < $1.key }) {
            appendIfNew(issue)
        }

        for ticket in knownTickets {
            let numericID = Int64(ticket.id) ?? 0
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

    public func searchIssues(query: String) async throws -> [TempoIssueSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if demoMode {
            let q = trimmed.lowercased()
            return candidateIssues().filter {
                $0.key.lowercased().contains(q) || $0.summary.lowercased().contains(q)
            }
        }

        let tickets = try await engine.searchIssues(
            query: trimmed,
            maxResults: 12,
            estimationFieldId: nil
        )
        return tickets.compactMap { ticket in
            guard let numericID = Int64(ticket.id) else { return nil }
            let summary = TempoIssueSummary(
                id: numericID,
                key: ticket.key,
                summary: ticket.summary,
                issueTypeName: ticket.issueTypeName,
                statusName: ticket.status.name
            )
            cachedIssuesByID[numericID] = summary
            cachedIssuesByKey[summary.key.uppercased()] = summary
            return summary
        }
    }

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
                issueId: Int(issue.id),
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

        do {
            let created = try await engine.logWorklog(
                issue: issue,
                startDate: startDateKey,
                startTimeSeconds: Int32(clampedStart),
                timeSpentSeconds: Int32(clampedDuration),
                description: normalizedDesc
            )
            cacheResolvedIssue(created.issue)
            insertWorklogIntoCache(created)
            return created
        } catch let err as JiraffeError {
            if case .MissingTempoToken = err { isMissingTempoToken = true }
            throw err
        }
    }

    @discardableResult
    public func duplicateWorklog(_ existing: TempoWorklog) async throws -> TempoWorklog {
        let clampedDuration = max(60, Int(existing.timeSpentSeconds))
        let clampedStart = max(0, min(86_340, Int(existing.startTimeSeconds)))
        let trimmedDesc = existing.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDesc = (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil

        if demoMode {
            var nextID = Int64.random(in: 100_000...999_999)
            while nextID == existing.id {
                nextID = Int64.random(in: 100_000...999_999)
            }
            let created = TempoWorklog(
                id: nextID,
                issueId: existing.issueId,
                issue: existing.issue,
                startDate: existing.startDate,
                startTimeSeconds: Int32(clampedStart),
                timeSpentSeconds: Int32(clampedDuration),
                billableSeconds: Int32(clampedDuration),
                description: normalizedDesc
            )
            insertWorklogIntoCache(created)
            return created
        }

        do {
            let created = try await engine.duplicateWorklog(existing: existing)
            let resolvedIssue = created.issue ?? cachedIssuesByID[created.issueId]
            let enriched = created.withIssue(resolvedIssue)
            insertWorklogIntoCache(enriched)
            return enriched
        } catch let err as JiraffeError {
            if case .MissingTempoToken = err { isMissingTempoToken = true }
            throw err
        }
    }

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
            startTimeSeconds: Int32(clampedStart),
            timeSpentSeconds: Int32(clampedDuration),
            billableSeconds: Int32(clampedDuration),
            description: normalizedDesc
        )

        if demoMode {
            cacheResolvedIssue(optimisticIssue)
            if newDateKey != existing.startDate {
                removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
            }
            insertWorklogIntoCache(optimistic)
            return optimistic
        }

        let previousSnapshot = snapshot
        let previousCache = weekCache

        if newDateKey != existing.startDate {
            removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
        }
        insertWorklogIntoCache(optimistic)

        do {
            let saved = try await engine.updateWorklog(
                existing: existing,
                newIssue: issue,
                startDate: newDateKey,
                startTimeSeconds: Int32(clampedStart),
                timeSpentSeconds: Int32(clampedDuration),
                description: normalizedDesc
            )
            cacheResolvedIssue(saved.issue)
            if saved.id != existing.id || saved.startDate != existing.startDate {
                removeWorklogFromCache(id: existing.id, startDate: existing.startDate)
                if newDateKey != existing.startDate {
                    removeWorklogFromCache(id: existing.id, startDate: newDateKey)
                }
            }
            insertWorklogIntoCache(saved)
            return saved
        } catch {
            weekCache = previousCache
            snapshot = previousSnapshot
            if let err = error as? JiraffeError, case .MissingTempoToken = err {
                isMissingTempoToken = true
            }
            throw error
        }
    }

    public func deleteWorklog(_ worklog: TempoWorklog) async throws {
        if !demoMode {
            do {
                try await engine.deleteWorklog(worklogId: worklog.id)
            } catch let err as JiraffeError {
                if case .MissingTempoToken = err { isMissingTempoToken = true }
                throw err
            }
        }
        removeWorklogFromCache(id: worklog.id, startDate: worklog.startDate)
    }

    private func cacheResolvedIssue(_ issue: TempoIssueSummary?) {
        guard let issue, issue.id > 0 else { return }
        cachedIssuesByID[issue.id] = issue
        cachedIssuesByKey[issue.key.uppercased()] = issue
        if let favIdx = favoriteIssues.firstIndex(where: {
            $0.key.caseInsensitiveCompare(issue.key) == .orderedSame
        }), favoriteIssues[favIdx] != issue {
            favoriteIssues[favIdx] = issue
            if !demoMode {
                engine.saveTempoFavoritesSync(favorites: favoriteIssues)
            }
        }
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
                fetchedAtMs: epochMsFromDate(Date())
            ))
            weekCache[weekKey] = rebuilt
            if snapshot?.weekStart == weekKey {
                snapshot = rebuilt
            }
        }
    }

    private func removeWorklogFromCache(id: Int64, startDate: String) {
        for weekKey in weekCache.keys {
            guard let existing = weekCache[weekKey],
                  existing.days.contains(where: { $0.dateKey == startDate })
            else { continue }
            let updatedDays = existing.days.map { day -> TempoDayColumn in
                guard day.dateKey == startDate else { return day }
                return TempoDayColumn(
                    dateKey: day.dateKey,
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
                fetchedAtMs: epochMsFromDate(Date())
            ))
            weekCache[weekKey] = rebuilt
            if snapshot?.weekStart == weekKey {
                snapshot = rebuilt
            }
        }
    }

    private func rebuildSuggestions(for target: TempoWeekSnapshot) -> TempoWeekSnapshot {
        if demoMode {
            let updatedDays = target.days.map { day -> TempoDayColumn in
                let remaining = day.suggestions.filter { s in
                    !day.worklogs.contains { wl in
                        let same = (wl.issue?.key.caseInsensitiveCompare(s.displayKey) == .orderedSame)
                            || (s.issue.id > 0 && wl.issueId == s.issue.id)
                        guard same else { return false }
                        return Int(s.startTimeSeconds) < (wl.endTimeSeconds + 1800)
                            && s.endTimeSeconds > (Int(wl.startTimeSeconds) - 1800)
                    }
                }
                return TempoDayColumn(
                    dateKey: day.dateKey,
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
                fetchedAtMs: target.fetchedAtMs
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
            fetchedAtMs: target.fetchedAtMs
        )
    }

    public func refresh(knownTickets: [Ticket] = []) async {
        guard !demoMode else { return }

        let targetMonday = weekStartDate
        let dates = TempoWeekMath.weekDates(startingMonday: targetMonday)
        guard let firstDate = dates.first, let lastDate = dates.last else { return }
        let startKey = TempoWeekMath.dateKey(for: firstDate)

        let loadID = UUID()
        activeLoadID = loadID
        isLoading = true
        isLoadingSuggestions = true
        errorMessage = nil
        isMissingTempoToken = false

        for ticket in knownTickets {
            if let numericID = Int64(ticket.id) {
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
            await JiraffeEngineProvider.migrateLegacyUserDefaultsIfNeeded(using: engine)
            let config = try await engine.resolveConfig()
            guard let tempoToken = config.tempoApiToken, !tempoToken.isEmpty else {
                guard activeLoadID == loadID else { return }
                isMissingTempoToken = true
                errorMessage = JiraffeError.MissingTempoToken.localizedErrorMessage
                isLoading = false
                isLoadingSuggestions = false
                return
            }

            let engineRef = self.engine
            let activityTask = Task { () -> [TempoActivityEvent] in
                (try? await engineRef.fetchTempoJiraActivity(mondayDateKey: startKey)) ?? []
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

            // Phase 1: fast worklogs + schedule render
            let coreSnapshot = try await engine.fetchTempoWeekCore(
                mondayDateKey: startKey,
                knownTickets: knownTickets
            )
            for day in coreSnapshot.days {
                for wl in day.worklogs {
                    cacheResolvedIssue(wl.issue)
                }
            }

            guard activeLoadID == loadID else {
                activityTask.cancel()
                calendarTask.cancel()
                return
            }
            let initialSnapshot = rebuildSuggestions(for: coreSnapshot)
            weekCache[startKey] = initialSnapshot
            snapshot = initialSnapshot
            isLoading = false

            // Phase 2: await Jira activity + macOS EventKit @company Calendar events and merge
            async let resolvedServerEvents = activityTask.value
            async let resolvedCalendarEvents = calendarTask.value
            let (serverEvents, calendarEvents) = await (resolvedServerEvents, resolvedCalendarEvents)
            guard activeLoadID == loadID else { return }
            serverActivityByWeek[startKey] = serverEvents
            calendarEventsByWeek[startKey] = calendarEvents

            let currentBase = weekCache[startKey] ?? coreSnapshot
            let enrichedSnapshot = rebuildSuggestions(for: currentBase)
            weekCache[startKey] = enrichedSnapshot
            snapshot = enrichedSnapshot
            isLoadingSuggestions = false
        } catch {
            guard activeLoadID == loadID else { return }
            if let err = error as? JiraffeError, case .MissingTempoToken = err {
                isMissingTempoToken = true
            }
            errorMessage = Self.errorText(error)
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
        let updated = rebuildSuggestions(for: current)
        weekCache[current.weekStart] = updated
        snapshot = updated
    }

    private static func errorText(_ error: Error) -> String {
        (error as? JiraffeError)?.localizedErrorMessage ?? error.localizedDescription
    }
}
