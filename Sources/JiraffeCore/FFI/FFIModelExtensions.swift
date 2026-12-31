import Foundation
@_exported import JiraffeFFI

// MARK: - Identifiable Conformances

extension BoardSummary: Identifiable {}
extension Sprint: Identifiable {}
extension Ticket: Identifiable {}
extension JiraTransitionField: Identifiable {}
extension JiraTransition: Identifiable {}
extension JiraPriorityOption: Identifiable {}
extension BacklogSection: Identifiable {}
extension LinkedSubtask: Identifiable {}
extension LinkedIssue: Identifiable {}
extension DevelopmentPullRequest: Identifiable {}
extension TicketComment: Identifiable {}
extension DynamicFieldOption: Identifiable {}
extension DynamicFieldChildOption: Identifiable {}
extension DynamicIssueField: Identifiable {}
extension TicketDetail: Identifiable {}
extension TempoWorklog: Identifiable {}
extension TempoActivityEvent: Identifiable {}
extension TempoSuggestion: Identifiable {}
extension SidebarTab: Identifiable {}
extension TicketFindMatch: Identifiable {}
extension InspectorFieldDescriptor: Identifiable {
    public init(id: String, name: String, hasValue: Bool) {
        self.init(id: id, name: name, hasValue: hasValue, isSprintField: false)
    }
}
extension TempoCalendarSourceEvent: Identifiable {}

extension CommentThreadItem: Identifiable {
    public var id: String { comment.id }
    public var isRoot: Bool { depth == 0 }
}

extension TempoDayColumn: Identifiable {
    public var id: String { dateKey }
}

extension TempoPositionedEntry: Identifiable {
    public var id: String { entry.id }
}

extension RecentTicket: Identifiable {
    public var id: String { key }
}

extension RichBlock: Identifiable {
    public var id: String {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .bulletList(let id, _),
             .orderedList(let id, _),
             .codeBlock(let id, _, _),
             .blockquote(let id, _),
             .panel(let id, _, _),
             .rule(let id),
             .table(let id, _):
            return id
        }
    }
}

extension RichLeafBlock: Identifiable {
    public var id: String {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .bulletList(let id, _),
             .orderedList(let id, _),
             .codeBlock(let id, _, _),
             .blockquote(let id, _),
             .rule(let id),
             .table(let id, _):
            return id
        }
    }

    public var asRichBlock: RichBlock {
        switch self {
        case .heading(let id, let level, let markdown):
            return .heading(id: id, level: level, markdown: markdown)
        case .paragraph(let id, let markdown):
            return .paragraph(id: id, markdown: markdown)
        case .bulletList(let id, let items):
            return .bulletList(id: id, items: items)
        case .orderedList(let id, let items):
            return .orderedList(id: id, items: items)
        case .codeBlock(let id, let language, let code):
            return .codeBlock(id: id, language: language, code: code)
        case .blockquote(let id, let markdown):
            return .blockquote(id: id, markdown: markdown)
        case .rule(let id):
            return .rule(id: id)
        case .table(let id, let rows):
            return .table(id: id, rows: rows)
        }
    }
}

extension TempoCalendarEntry: Identifiable {
    public var id: String {
        switch self {
        case .worklog(let w): return "w-\(w.id)"
        case .suggestion(let s): return "s-\(s.id)"
        }
    }

    public var startTimeSeconds: Int {
        switch self {
        case .worklog(let w): return Int(w.startTimeSeconds)
        case .suggestion(let s): return Int(s.startTimeSeconds)
        }
    }

    public var durationSeconds: Int {
        switch self {
        case .worklog(let w): return Int(w.timeSpentSeconds)
        case .suggestion(let s): return Int(s.durationSeconds)
        }
    }
}

// MARK: - Date <-> Epoch Milliseconds Helpers

@inline(__always)
public func dateFromEpochMs(_ ms: Int64) -> Date {
    Date(timeIntervalSince1970: Double(ms) / 1000.0)
}

@inline(__always)
public func epochMsFromDate(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000.0).rounded())
}

// MARK: - Config & Credentials Extensions

extension CredentialSource {
    public var rawValue: String {
        switch self {
        case .environment: return "Environment Variables"
        case .keychain: return "Keychain / Settings"
        case .localDotEnv: return "Local .env"
        case .missing: return "Not Configured"
        }
    }
}

extension StoredSettings {
    public var baseURLString: String {
        get { baseUrl }
        set { baseUrl = newValue }
    }

    public init(baseURLString: String, email: String, boardId: Int) {
        self.init(baseUrl: baseURLString, email: email, boardId: Int64(boardId))
    }
}

extension JiraConfig {
    public static let defaultBaseURL = URL(string: "https://your-domain.atlassian.net")!
    public static let defaultEmail = "you@example.com"
    public static let defaultBoardId: Int = 42
    public static let fallbackEstimationFieldId = "customfield_10033"

    public var baseURL: URL {
        URL(string: baseUrl) ?? Self.defaultBaseURL
    }

    public init(
        baseURL: URL = JiraConfig.defaultBaseURL,
        email: String = JiraConfig.defaultEmail,
        boardId: Int = JiraConfig.defaultBoardId,
        apiToken: String,
        tempoApiToken: String? = nil,
        source: CredentialSource = .environment
    ) {
        self.init(
            baseUrl: baseURL.absoluteString,
            email: email,
            boardId: Int64(boardId),
            apiToken: apiToken,
            tempoApiToken: tempoApiToken,
            source: source
        )
    }

    public var basicAuthHeader: String {
        let raw = "\(email):\(apiToken)"
        let encoded = Data(raw.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    public func browseURL(forIssueKey key: String) -> URL? {
        baseURL.appendingPathComponent("browse").appendingPathComponent(key)
    }

    public var backlogWebURL: URL? {
        backlogWebURL(projectKey: nil)
    }

    public func backlogWebURL(projectKey: String?) -> URL? {
        let base = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let projectKey, !projectKey.isEmpty {
            return URL(string: "\(base)/jira/software/c/projects/\(projectKey)/boards/\(boardId)/backlog")
        }
        return URL(string: "\(base)/jira/software/boards/\(boardId)/backlog")
    }

    public var tempoWebURL: URL? {
        let base = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/plugins/servlet/ac/io.tempo.jira/tempo-app#!/my-work/week")
    }

    public static func isSecureBaseURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return false
        }
        return true
    }

    public static func isAllowedExternalURL(_ url: URL, allowMailto: Bool = false) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "https", "http":
            return !(url.host?.isEmpty ?? true)
        case "mailto":
            return allowMailto
        default:
            return false
        }
    }
}

// MARK: - Board & Ticket Model Extensions

extension SprintState {
    public init(raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "active": self = .active
        case "future": self = .future
        case "closed": self = .closed
        default: self = .unknown
        }
    }
}

extension Sprint {
    public var startDate: Date? {
        startDateMs.map(dateFromEpochMs)
    }

    public var endDate: Date? {
        endDateMs.map(dateFromEpochMs)
    }

    public init(
        id: Int,
        name: String,
        state: SprintState,
        startDate: Date? = nil,
        endDate: Date? = nil,
        originBoardId: Int? = nil,
        goal: String? = nil
    ) {
        self.init(
            id: Int64(id),
            name: name,
            state: state,
            startDateMs: startDate.map(epochMsFromDate),
            endDateMs: endDate.map(epochMsFromDate),
            originBoardId: originBoardId.map(Int64.init),
            goal: goal
        )
    }
}

extension BoardSummary {
    public init(id: Int, name: String, projectKey: String? = nil, projectName: String? = nil) {
        self.init(id: Int64(id), name: name, projectKey: projectKey, projectName: projectName)
    }
}

extension StatusCategory {
    public init(jiraKey: String?) {
        switch jiraKey?.lowercased() {
        case "done": self = .done
        case "indeterminate": self = .inProgress
        default: self = .todo
        }
    }
}

extension TicketStatus {
    public var isBlocked: Bool {
        name.localizedCaseInsensitiveContains("blocked")
    }
}

extension Assignee {
    public var avatarURL: URL? {
        avatarUrl.flatMap(URL.init(string:))
    }

    public init(accountId: String? = nil, displayName: String, avatarURL: URL? = nil) {
        self.init(accountId: accountId, displayName: displayName, avatarUrl: avatarURL?.absoluteString)
    }

    public var filterID: String {
        if let accountId, !accountId.isEmpty {
            return accountId
        }
        return displayName
    }

    public var initials: String {
        let parts = displayName
            .split(whereSeparator: { $0.isWhitespace })
            .filter { !$0.isEmpty }
        guard let first = parts.first else { return "?" }
        if parts.count == 1 {
            return String(first.prefix(2)).uppercased()
        }
        let firstChar = first.prefix(1)
        let lastChar = parts.last?.prefix(1) ?? ""
        return "\(firstChar)\(lastChar)".uppercased()
    }
}

extension Ticket {
    public var formattedStoryPoints: String? {
        storyPoints.map(StoryPointsFormatter.format)
    }

    public func updating(
        summary: String? = nil,
        status: TicketStatus? = nil,
        priorityName: String?? = nil,
        storyPoints: Double?? = nil,
        assignee: Assignee?? = nil
    ) -> Ticket {
        Ticket(
            id: id,
            key: key,
            summary: summary ?? self.summary,
            issueTypeName: issueTypeName,
            isSubtask: isSubtask,
            status: status ?? self.status,
            priorityName: priorityName ?? self.priorityName,
            storyPoints: storyPoints ?? self.storyPoints,
            assignee: assignee ?? self.assignee,
            parentKey: parentKey
        )
    }
}

extension JiraTransitionField {
    public var defaultOptionIDs: [String] { defaultOptionIds }
    public var defaultChildOptionID: String? { defaultChildOptionId }
}

extension JiraTransition {
    public var requiresPrompt: Bool {
        (hasScreen && !fields.isEmpty) || fields.contains(where: \.isRequired)
    }
}

extension JiraPriorityOption {
    public static let defaultFallbacks: [JiraPriorityOption] = [
        JiraPriorityOption(id: "2", name: "Critical"),
        JiraPriorityOption(id: "10100", name: "High"),
        JiraPriorityOption(id: "10001", name: "Medium"),
        JiraPriorityOption(id: "10101", name: "Low"),
        JiraPriorityOption(id: "10200", name: "None")
    ]
}

extension PointsSummary {
    public var total: Double {
        todo + inProgress + done
    }

    public static func compute(for tickets: [Ticket]) -> PointsSummary {
        var todo = 0.0
        var inProgress = 0.0
        var done = 0.0
        for ticket in tickets {
            guard let pts = ticket.storyPoints else { continue }
            switch ticket.status.category {
            case .todo: todo += pts
            case .inProgress: inProgress += pts
            case .done: done += pts
            }
        }
        return PointsSummary(todo: todo, inProgress: inProgress, done: done)
    }
}

extension BacklogSection {
    public init(kind: BacklogSectionKind, tickets: [Ticket], boardId: Int64) {
        let points = PointsSummary.compute(for: tickets)
        let id: String
        let isExternal: Bool
        switch kind {
        case .sprint(let sprint):
            id = "sprint-\(sprint.id)"
            isExternal = sprint.originBoardId.map { $0 != boardId } ?? false
        case .backlog:
            id = "backlog"
            isExternal = false
        }
        self.init(
            id: id,
            kind: kind,
            tickets: tickets,
            isExternalSprint: isExternal,
            pointsSummary: points
        )
    }

    public init(kind: BacklogSectionKind, tickets: [Ticket], boardId: Int) {
        self.init(kind: kind, tickets: tickets, boardId: Int64(boardId))
    }

    public var title: String {
        switch kind {
        case .sprint(let sprint): return sprint.name
        case .backlog: return "Backlog"
        }
    }

    public var sprint: Sprint? {
        if case .sprint(let sprint) = kind { return sprint }
        return nil
    }

    public var isActiveSprint: Bool {
        sprint?.state == .active
    }

    public var isBacklog: Bool {
        if case .backlog = kind { return true }
        return false
    }
}

extension BoardSnapshot {
    public var fetchedAt: Date {
        dateFromEpochMs(fetchedAtMs)
    }

    public var totalIssueCount: Int {
        sections.reduce(0) { $0 + $1.tickets.count }
    }

    public init(
        board: BoardSummary,
        estimationFieldId: String,
        sections: [BacklogSection],
        fetchedAt: Date = Date()
    ) {
        self.init(
            board: board,
            estimationFieldId: estimationFieldId,
            sections: sections,
            fetchedAtMs: epochMsFromDate(fetchedAt)
        )
    }
}

// MARK: - Ticket Detail & Dynamic Field Extensions

extension LinkedIssue {
    public func updating(assignee: Assignee?) -> LinkedIssue {
        LinkedIssue(
            id: id,
            relationship: relationship,
            key: key,
            summary: summary,
            issueTypeName: issueTypeName,
            status: status,
            priorityName: priorityName,
            assignee: assignee
        )
    }
}

extension PullRequestStatus {
    public var displayLabel: String {
        switch self {
        case .open: return "Open"
        case .merged: return "Merged"
        case .declined: return "Declined"
        case .unknown: return "PR"
        }
    }
}

extension DevelopmentPullRequest {
    public var prURL: URL? {
        URL(string: url)
    }

    public var authorAvatarURL: URL? {
        authorAvatarUrl.flatMap(URL.init(string:))
    }

    public var lastUpdated: Date? {
        lastUpdatedMs.map(dateFromEpochMs)
    }
}

extension TicketComment {
    public var created: Date? {
        createdMs.map(dateFromEpochMs)
    }

    public var updated: Date? {
        updatedMs.map(dateFromEpochMs)
    }

    public init(
        id: String,
        parentId: String? = nil,
        author: Assignee? = nil,
        created: Date? = nil,
        updated: Date? = nil,
        blocks: [RichBlock]
    ) {
        self.init(
            id: id,
            parentId: parentId,
            author: author,
            createdMs: created.map(epochMsFromDate),
            updatedMs: updated.map(epochMsFromDate),
            blocks: blocks
        )
    }

    public func updating(parentId: String?) -> TicketComment {
        TicketComment(
            id: id,
            parentId: parentId,
            author: author,
            createdMs: createdMs,
            updatedMs: updatedMs,
            blocks: blocks
        )
    }
}

extension DynamicFieldUpdatePayload {
    public static func singleOption(option: DynamicFieldOption?, isNumericID: Bool) -> DynamicFieldUpdatePayload {
        .singleOption(option: option, isNumericId: isNumericID)
    }

    public static func date(_ iso: String?) -> DynamicFieldUpdatePayload {
        .date(iso: iso)
    }

    public static func sprint(_ sprint: Sprint?) -> DynamicFieldUpdatePayload {
        .sprint(sprint: sprint)
    }

    public static func user(_ assignee: Assignee?) -> DynamicFieldUpdatePayload {
        .user(assignee: assignee)
    }

    public static func number(_ value: Double?) -> DynamicFieldUpdatePayload {
        .number(value: value)
    }

    public static func text(_ value: String?) -> DynamicFieldUpdatePayload {
        .text(value: value)
    }

    public static func richText(_ value: String?) -> DynamicFieldUpdatePayload {
        .richText(value: value)
    }

    public var displayValue: DynamicFieldValue? {
        switch self {
        case .singleOption(let option, _):
            return option.map { .text(value: $0.label) }
        case .multiOption(let options):
            return options.isEmpty ? nil : .tags(values: options.map(\.label))
        case .cascadingOption(let parent, let child):
            guard let parent else { return nil }
            if let child {
                return .text(value: "\(parent.label) › \(child.label)")
            }
            return .text(value: parent.label)
        case .date(let iso):
            guard let iso, !iso.isEmpty else { return nil }
            return .date(iso: iso)
        case .sprint(let sprint):
            return sprint.map { .text(value: $0.name) }
        case .user(let assignee):
            return assignee.map { .user(user: $0) }
        case .number(let num):
            return num.map { .text(value: StoryPointsFormatter.format($0)) }
        case .text(let str), .richText(let str):
            guard let trimmed = str?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return .text(value: trimmed)
        }
    }

    public var isEmptyValue: Bool {
        switch self {
        case .singleOption(let option, _):
            return option == nil
        case .multiOption(let options):
            return options.isEmpty
        case .cascadingOption(let parent, _):
            return parent == nil
        case .date(let iso):
            return iso?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        case .sprint(let sprint):
            return sprint == nil
        case .user(let assignee):
            return assignee?.accountId?.isEmpty ?? true
        case .number(let num):
            return num == nil
        case .text(let str), .richText(let str):
            return str?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        }
    }

    public var updatedSelectedOptionIDs: [String] {
        switch self {
        case .singleOption(let option, _):
            return option.map { [$0.id] } ?? []
        case .multiOption(let options):
            return options.map(\.id)
        case .cascadingOption(let parent, _):
            return parent.map { [$0.id] } ?? []
        case .sprint(let sprint):
            return sprint.map { [String($0.id)] } ?? []
        case .date, .user, .number, .text, .richText:
            return []
        }
    }

    public var updatedSelectedChildOptionID: String? {
        if case .cascadingOption(_, let child) = self {
            return child?.id
        }
        return nil
    }
}

extension DynamicFieldValue {
    public var isRichText: Bool {
        if case .richText = self { return true }
        return false
    }
}

extension DynamicIssueField {
    public var selectedOptionIDs: [String] { selectedOptionIds }
    public var selectedChildOptionID: String? { selectedChildOptionId }

    public var hasValue: Bool {
        value != nil
    }

    public var isEditable: Bool {
        editKind != .readOnly
    }

    public func applying(_ payload: DynamicFieldUpdatePayload) -> DynamicIssueField {
        DynamicIssueField(
            id: id,
            name: name,
            value: payload.displayValue,
            isRichTextField: isRichTextField,
            isSprintField: isSprintField,
            editKind: editKind,
            allowedOptions: allowedOptions,
            selectedOptionIds: payload.updatedSelectedOptionIDs,
            selectedChildOptionId: payload.updatedSelectedChildOptionID
        )
    }
}

extension TicketDetail {
    public var created: Date? {
        createdMs.map(dateFromEpochMs)
    }

    public var updated: Date? {
        updatedMs.map(dateFromEpochMs)
    }

    public var formattedStoryPoints: String? {
        storyPoints.map(StoryPointsFormatter.format)
    }

    public var commentsNewestFirst: [TicketComment] {
        sortCommentsNewest(comments: comments)
    }

    public var commentThreadItems: [CommentThreadItem] {
        buildCommentThreads(comments: comments)
    }

    public var populatedRichTextFields: [DynamicIssueField] {
        dynamicFields.filter { field in
            if case .richText(let blocks) = field.value {
                return !blocks.isEmpty
            }
            return false
        }
    }

    public var populatedInspectorFields: [DynamicIssueField] {
        dynamicFields.filter { field in
            guard let val = field.value else { return false }
            return !val.isRichText
        }
    }

    public var emptyDynamicFields: [DynamicIssueField] {
        dynamicFields.filter { !$0.hasValue }
    }

    public func updating(
        summary: String? = nil,
        status: TicketStatus? = nil,
        priorityName: String?? = nil,
        storyPoints: Double?? = nil,
        assignee: Assignee?? = nil,
        reporter: Assignee?? = nil,
        labels: [String]? = nil,
        linkedIssues: [LinkedIssue]? = nil,
        pullRequests: [DevelopmentPullRequest]? = nil,
        descriptionBlocks: [RichBlock]? = nil,
        comments: [TicketComment]? = nil,
        dynamicFields: [DynamicIssueField]? = nil,
        updated: Date? = nil
    ) -> TicketDetail {
        TicketDetail(
            id: id,
            key: key,
            summary: summary ?? self.summary,
            issueTypeName: issueTypeName,
            status: status ?? self.status,
            priorityName: priorityName ?? self.priorityName,
            storyPoints: storyPoints ?? self.storyPoints,
            assignee: assignee ?? self.assignee,
            reporter: reporter ?? self.reporter,
            labels: labels ?? self.labels,
            createdMs: createdMs,
            updatedMs: updated.map(epochMsFromDate) ?? self.updatedMs,
            parent: parent,
            subtasks: subtasks,
            linkedIssues: linkedIssues ?? self.linkedIssues,
            pullRequests: pullRequests ?? self.pullRequests,
            descriptionBlocks: descriptionBlocks ?? self.descriptionBlocks,
            comments: comments ?? self.comments,
            dynamicFields: dynamicFields ?? self.dynamicFields
        )
    }
}

// MARK: - Tempo Model Extensions

extension TempoIssueSummary {
    public init(
        id: Int,
        key: String,
        summary: String,
        issueTypeName: String = "Task",
        statusName: String? = nil
    ) {
        self.init(
            id: Int64(id),
            key: key,
            summary: summary,
            issueTypeName: issueTypeName,
            statusName: statusName
        )
    }
}

extension TempoWorklog {
    public init(
        id: Int,
        issueId: Int,
        issue: TempoIssueSummary? = nil,
        startDate: String,
        startTimeSeconds: Int,
        timeSpentSeconds: Int,
        billableSeconds: Int? = nil,
        description: String? = nil
    ) {
        self.init(
            id: Int64(id),
            issueId: Int64(issueId),
            issue: issue,
            startDate: startDate,
            startTimeSeconds: Int32(max(0, min(86_399, startTimeSeconds))),
            timeSpentSeconds: Int32(max(0, timeSpentSeconds)),
            billableSeconds: billableSeconds.map(Int32.init),
            description: description
        )
    }

    public var endTimeSeconds: Int {
        min(86_400, Int(startTimeSeconds) + Int(timeSpentSeconds))
    }

    public var displayKey: String {
        issue?.key ?? "#\(issueId)"
    }

    public var displayTitle: String {
        if let summary = issue?.summary, !summary.isEmpty {
            return summary
        }
        if let description, !description.isEmpty {
            return description
        }
        return displayKey
    }

    public var issueTypeName: String {
        issue?.issueTypeName ?? "Task"
    }

    public var formattedDuration: String {
        TempoDurationFormatter.format(seconds: Int(timeSpentSeconds))
    }

    public var formattedTimeRange: String {
        "\(TempoDurationFormatter.formatClock(secondsFromMidnight: Int(startTimeSeconds))) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: endTimeSeconds))"
    }

    public func withIssue(_ issue: TempoIssueSummary?) -> TempoWorklog {
        TempoWorklog(
            id: id,
            issueId: issueId,
            issue: issue,
            startDate: startDate,
            startTimeSeconds: startTimeSeconds,
            timeSpentSeconds: timeSpentSeconds,
            billableSeconds: billableSeconds,
            description: description
        )
    }
}

extension TempoDaySchedule {
    public var isHoliday: Bool {
        dayType.uppercased().contains("HOLIDAY")
    }
}

extension TempoActivityEventKind {
    public var displayVerb: String {
        switch self {
        case .viewed: return "Viewed in Jiraffe"
        case .edited: return "Edited in Jira"
        case .commented: return "Commented"
        case .created: return "Created"
        }
    }
}

extension TempoActivityEvent {
    public var timestamp: Date {
        dateFromEpochMs(timestampMs)
    }

    public init(
        id: String = UUID().uuidString,
        issueKey: String,
        issueId: Int? = nil,
        summary: String,
        issueTypeName: String = "Task",
        timestamp: Date,
        kind: TempoActivityEventKind,
        detail: String? = nil
    ) {
        self.init(
            id: id,
            issueKey: issueKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            issueId: issueId.map(Int64.init),
            summary: summary,
            issueTypeName: issueTypeName,
            timestampMs: epochMsFromDate(timestamp),
            kind: kind,
            detail: detail
        )
    }
}

extension TempoSuggestion {
    public var isCalendarEvent: Bool {
        source == .calendar
    }

    public var hasLinkedIssue: Bool {
        !issue.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var endTimeSeconds: Int {
        min(86_400, Int(startTimeSeconds) + Int(durationSeconds))
    }

    public var displayKey: String {
        issue.key
    }

    public var displayTitle: String {
        if let eventTitle, !eventTitle.isEmpty {
            return eventTitle
        }
        return issue.summary.isEmpty ? issue.key : issue.summary
    }

    public var issueTypeName: String {
        issue.issueTypeName
    }

    public var formattedDuration: String {
        TempoDurationFormatter.format(seconds: Int(durationSeconds))
    }

    public var formattedTimeRange: String {
        "\(TempoDurationFormatter.formatClock(secondsFromMidnight: Int(startTimeSeconds))) – \(TempoDurationFormatter.formatClock(secondsFromMidnight: endTimeSeconds))"
    }

    public var reasonSummary: String {
        if source == .calendar {
            if let calendarTitle, !calendarTitle.isEmpty {
                return calendarTitle
            }
            return "Calendar event"
        }
        var seen: [String] = []
        for event in events {
            let label = (event.detail?.isEmpty == false) ? event.detail! : event.kind.displayVerb
            if !seen.contains(label) {
                seen.append(label)
            }
        }
        return seen.isEmpty ? "Jira activity" : seen.prefix(3).joined(separator: " · ")
    }
}

extension TempoDayColumn {
    public var date: Date {
        ISO8601DateOnlyFormatter.date(from: dateKey) ?? Date()
    }

    public var loggedSeconds: Int {
        worklogs.reduce(0) { $0 + Int($1.timeSpentSeconds) }
    }

    public var suggestedSeconds: Int {
        suggestions.reduce(0) { $0 + Int($1.durationSeconds) }
    }

    public var isNonWorkingDay: Bool {
        requiredSeconds == 0
    }
}

extension TempoWeekSnapshot {
    public var fetchedAt: Date {
        dateFromEpochMs(fetchedAtMs)
    }

    public var totalLoggedSeconds: Int {
        days.reduce(0) { $0 + $1.loggedSeconds }
    }

    public var totalRequiredSeconds: Int {
        days.reduce(0) { $0 + Int($1.requiredSeconds) }
    }

    public var sidebarBadgeText: String {
        let logged = TempoDurationFormatter.format(seconds: totalLoggedSeconds)
        let required = TempoDurationFormatter.format(seconds: totalRequiredSeconds)
        return "\(logged)/\(required)"
    }
}

extension TempoCalendarSourceEvent {
    public var startDate: Date { dateFromEpochMs(startDateMs) }
    public var endDate: Date { dateFromEpochMs(endDateMs) }

    public init(
        id: String,
        title: String,
        notes: String? = nil,
        location: String? = nil,
        startDate: Date,
        endDate: Date,
        calendarTitle: String = "",
        sourceTitle: String = "",
        organizerEmail: String? = nil,
        attendeeEmails: [String] = [],
        isAllDay: Bool = false,
        isDeclined: Bool = false,
        isCanceled: Bool = false,
        isFree: Bool = false
    ) {
        self.init(
            id: id,
            title: title,
            notes: notes,
            location: location,
            startDateMs: epochMsFromDate(startDate),
            endDateMs: epochMsFromDate(endDate),
            calendarTitle: calendarTitle,
            sourceTitle: sourceTitle,
            organizerEmail: organizerEmail,
            attendeeEmails: attendeeEmails,
            isAllDay: isAllDay,
            isDeclined: isDeclined,
            isCanceled: isCanceled,
            isFree: isFree
        )
    }
}

// MARK: - Navigation, Quick Open, Mentions & Find Extensions

extension CommentFocusRequest {
    public var commentID: String { commentId }

    public init(ticketKey: String, commentID: String, nonce: UUID = UUID()) {
        self.init(ticketKey: ticketKey, commentId: commentID, nonce: nonce.uuidString)
    }
}

extension JiraLinkTarget {
    public var commentID: String? { commentId }

    public init(ticketKey: String, commentID: String? = nil) {
        self.init(ticketKey: ticketKey, commentId: commentID)
    }
}

extension RecentTicket {
    public var lastOpenedAt: Date {
        dateFromEpochMs(lastOpenedAtMs)
    }

    public init(
        key: String,
        summary: String? = nil,
        issueTypeName: String = "Task",
        lastOpenedAt: Date = Date()
    ) {
        self.init(
            key: key,
            summary: summary,
            issueTypeName: issueTypeName,
            lastOpenedAtMs: epochMsFromDate(lastOpenedAt)
        )
    }
}

extension ActiveMentionQuery {
    public var range: NSRange {
        NSRange(location: Int(startUtf16), length: Int(lengthUtf16))
    }

    public init(range: NSRange, query: String) {
        self.init(
            startUtf16: UInt32(max(0, range.location)),
            lengthUtf16: UInt32(max(0, range.length)),
            query: query
        )
    }
}

extension TicketFindMatch {
    public var scrollTargetID: String { scrollTargetId }
}

extension SidebarTab {
    public static func tempoTab(
        title: String = "My Work",
        subtitle: String? = "Week View"
    ) -> SidebarTab {
        SidebarTab(
            id: "tempo-my-work",
            kind: .tempo,
            title: title,
            subtitle: subtitle,
            systemImage: "calendar.badge.clock",
            issueTypeName: nil,
            isPinned: true
        )
    }

    public static func boardTab(
        boardId: Int = JiraConfig.defaultBoardId,
        title: String = "Scrum Board",
        subtitle: String? = "DEMO"
    ) -> SidebarTab {
        SidebarTab(
            id: "board-\(boardId)",
            kind: .board(boardId: Int64(boardId)),
            title: title,
            subtitle: subtitle,
            systemImage: "rectangle.3.group",
            issueTypeName: nil,
            isPinned: true
        )
    }

    public static func ticketTab(
        key: String,
        summary: String? = nil,
        issueTypeName: String = "Task"
    ) -> SidebarTab {
        SidebarTab(
            id: "ticket-\(key)",
            kind: .ticket(key: key),
            title: key,
            subtitle: summary,
            systemImage: Self.symbolName(forIssueType: issueTypeName),
            issueTypeName: issueTypeName,
            isPinned: false
        )
    }

    public static func ticketTab(from ticket: Ticket) -> SidebarTab {
        ticketTab(key: ticket.key, summary: ticket.summary, issueTypeName: ticket.issueTypeName)
    }

    public static func symbolName(forIssueType issueTypeName: String) -> String {
        let lower = issueTypeName.lowercased()
        if lower.contains("bug") || lower.contains("defect") {
            return "ladybug.fill"
        } else if lower.contains("story") {
            return "bookmark.fill"
        } else if lower.contains("spike") || lower.contains("research") {
            return "bolt.fill"
        } else if lower.contains("epic") {
            return "sparkles"
        } else if lower.contains("task") {
            return "checkmark.square.fill"
        }
        return "doc.text.fill"
    }
}

// MARK: - LocalizedError Description for Rust JiraffeError

extension JiraffeError {
    public var localizedErrorMessage: String {
        switch self {
        case .MissingCredentials(let message):
            return message
        case .MissingTempoToken:
            return "No Tempo API token configured. Add TEMPO_API_TOKEN to your local .env or enter it in Settings."
        case .InvalidConfiguration(let message):
            return message
        case .Unauthorized(let service):
            return "\(service) rejected the credentials (HTTP 401/403). Check your settings or .env."
        case .HttpError(let service, let statusCode, let message):
            return "\(service) returned HTTP \(statusCode): \(message)"
        case .DecodingError(let service, let detail):
            return "Failed to parse \(service) response: \(detail)"
        case .NetworkError(let service, let detail):
            return "Network error contacting \(service): \(detail)"
        case .KeyringError(let detail):
            return "Keychain operation failed: \(detail)"
        case .StorageError(let detail):
            return "Storage error: \(detail)"
        }
    }
}
