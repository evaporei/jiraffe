import Foundation

public enum JiraClientError: Error, LocalizedError, Sendable, Equatable {
    case missingCredentials(String)
    case invalidConfiguration(String)
    case unauthorized
    case httpError(statusCode: Int, message: String)
    case decodingError(String)
    case networkError(String)
    case keychainError(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials(let detail):
            return detail
        case .invalidConfiguration(let detail):
            return detail
        case .unauthorized:
            return "Jira rejected the credentials (HTTP 401/403). Check your email and Atlassian API key in Settings."
        case .httpError(let code, let message):
            if message.isEmpty {
                return "Jira returned HTTP \(code)."
            }
            return "Jira returned HTTP \(code): \(message)"
        case .decodingError(let detail):
            return "Failed to parse Jira response: \(detail)"
        case .networkError(let detail):
            return "Network error contacting Jira: \(detail)"
        case .keychainError(let status):
            return "Keychain operation failed (status \(status))."
        }
    }
}

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionHTTPTransport: HTTPTransport {
    /// Shared ephemeral transport enabling TCP/TLS session reuse and HTTP/2 connection multiplexing.
    public static let shared = URLSessionHTTPTransport()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: configuration)
        }
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw JiraClientError.networkError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw JiraClientError.networkError("Received non-HTTP response.")
        }
        return (data, http)
    }
}

public struct JiraClient: Sendable {
    public static let fallbackEstimationFieldId = "customfield_10033"

    public let config: JiraConfig
    private let transport: any HTTPTransport

    public init(config: JiraConfig, transport: any HTTPTransport = URLSessionHTTPTransport.shared) {
        self.config = config
        self.transport = transport
    }

    public func fetchBoardSnapshot() async throws -> BoardSnapshot {
        async let boardTask = fetchBoard()
        async let estimationTask = fetchEstimationFieldId()
        async let sprintsTask = fetchActiveAndFutureSprints()

        let board = try await boardTask
        let estimationFieldId = await estimationTask
        let sprints = try await sprintsTask

        let orderedSprints = sortSprints(sprints)

        async let backlogTask = fetchBacklogIssues(estimationFieldId: estimationFieldId)

        let sprintTicketsById: [Int: [Ticket]] = try await withThrowingTaskGroup(
            of: (Int, [Ticket]).self
        ) { group in
            for sprint in orderedSprints {
                group.addTask {
                    let issues = try await fetchSprintIssues(
                        sprintId: sprint.id,
                        estimationFieldId: estimationFieldId
                    )
                    return (sprint.id, issues)
                }
            }

            var collected: [Int: [Ticket]] = [:]
            for try await (sprintId, tickets) in group {
                collected[sprintId] = tickets
            }
            return collected
        }

        let backlogTickets = try await backlogTask

        var sections: [BacklogSection] = orderedSprints.map { sprint in
            BacklogSection(
                kind: .sprint(sprint),
                tickets: sprintTicketsById[sprint.id] ?? [],
                boardId: config.boardId
            )
        }
        sections.append(
            BacklogSection(
                kind: .backlog,
                tickets: backlogTickets,
                boardId: config.boardId
            )
        )

        return BoardSnapshot(
            board: board,
            estimationFieldId: estimationFieldId,
            sections: sections,
            fetchedAt: Date()
        )
    }

    public func fetchTicketDetail(
        key: String,
        estimationFieldId: String? = nil
    ) async throws -> TicketDetail {
        let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        async let dataTask = getRawData(
            path: "/rest/api/3/issue/\(encodedKey)",
            queryItems: [URLQueryItem(name: "expand", value: "editmeta")]
        )
        // Jira's `/rest/api/3/issue/{key}` omits `parentId` on `fields.comment` and truncates
        // long comment lists; fetch the dedicated `/comment` endpoint in parallel for full threading.
        async let threadedCommentsTask: [TicketComment]? = try? await fetchComments(issueKey: key)

        let resolvedEstimationField: String
        if let estimationFieldId, !estimationFieldId.isEmpty {
            resolvedEstimationField = estimationFieldId
        } else {
            resolvedEstimationField = await fetchEstimationFieldId()
        }

        let data = try await dataTask
        let detail = try Self.decodeTicketDetail(data: data, estimationFieldId: resolvedEstimationField)

        // Run best-effort enrichment in parallel:
        // 1. Linked issue assignees (omitted by Jira's `/rest/api/3/issue/{key}` `issuelinks` payload).
        // 2. Development Pull Requests from Jira's `/rest/dev-status/latest` API.
        let keysNeedingAssignee = Array(
            Set(detail.linkedIssues.filter { $0.assignee == nil }.map(\.key))
        ).sorted()

        async let assigneesByKeyTask: [String: Assignee] = {
            guard !keysNeedingAssignee.isEmpty else { return [:] }
            return (try? await fetchAssigneesByKey(keys: keysNeedingAssignee)) ?? [:]
        }()
        async let pullRequestsTask: [DevelopmentPullRequest] = fetchPullRequests(issueId: detail.id)

        let assigneesByKey = await assigneesByKeyTask
        let pullRequests = await pullRequestsTask
        let fetchedComments = await threadedCommentsTask

        let enrichedLinkedIssues: [LinkedIssue]? = assigneesByKey.isEmpty
            ? nil
            : detail.linkedIssues.map { item in
                if item.assignee == nil, let found = assigneesByKey[item.key] {
                    return item.updating(assignee: found)
                }
                return item
            }

        let resolvedComments: [TicketComment]? = {
            guard let fetchedComments else { return nil }
            if !fetchedComments.isEmpty || detail.comments.isEmpty {
                return fetchedComments
            }
            return nil
        }()

        if enrichedLinkedIssues != nil || !pullRequests.isEmpty || resolvedComments != nil {
            return detail.updating(
                linkedIssues: enrichedLinkedIssues,
                pullRequests: pullRequests,
                comments: resolvedComments
            )
        }

        return detail
    }

    private func fetchComments(issueKey: String) async throws -> [TicketComment] {
        let encodedKey = Self.encodedPath(issueKey)
        let pageSize = 100
        let firstData = try await getRawData(
            path: "/rest/api/3/issue/\(encodedKey)/comment",
            queryItems: [
                URLQueryItem(name: "startAt", value: "0"),
                URLQueryItem(name: "maxResults", value: String(pageSize))
            ]
        )
        let firstPage = try Self.decodeCommentPage(data: firstData)
        var allComments = firstPage.comments
        guard firstPage.total > allComments.count, !firstPage.comments.isEmpty else {
            return allComments
        }

        let effectiveStep = max(1, firstPage.comments.count)
        let remainingOffsets = Array(stride(from: allComments.count, to: firstPage.total, by: effectiveStep))
        let maxConcurrentPages = 4

        let pageResults: [Int: [TicketComment]] = try await withThrowingTaskGroup(
            of: (Int, [TicketComment]).self
        ) { group in
            var nextIndex = 0
            for _ in 0..<min(maxConcurrentPages, remainingOffsets.count) {
                let startAt = remainingOffsets[nextIndex]
                nextIndex += 1
                group.addTask {
                    let data = try await getRawData(
                        path: "/rest/api/3/issue/\(encodedKey)/comment",
                        queryItems: [
                            URLQueryItem(name: "startAt", value: String(startAt)),
                            URLQueryItem(name: "maxResults", value: String(pageSize))
                        ]
                    )
                    let page = try Self.decodeCommentPage(data: data)
                    return (startAt, page.comments)
                }
            }

            var collected: [Int: [TicketComment]] = [:]
            while let (offset, comments) = try await group.next() {
                collected[offset] = comments
                if nextIndex < remainingOffsets.count {
                    let startAt = remainingOffsets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let data = try await getRawData(
                            path: "/rest/api/3/issue/\(encodedKey)/comment",
                            queryItems: [
                                URLQueryItem(name: "startAt", value: String(startAt)),
                                URLQueryItem(name: "maxResults", value: String(pageSize))
                            ]
                        )
                        let page = try Self.decodeCommentPage(data: data)
                        return (startAt, page.comments)
                    }
                }
            }
            return collected
        }

        var seenIDs = Set(allComments.map(\.id))
        for offset in remainingOffsets {
            for comment in pageResults[offset] ?? [] where seenIDs.insert(comment.id).inserted {
                allComments.append(comment)
            }
        }
        return allComments
    }

    private func fetchPullRequests(issueId: String) async -> [DevelopmentPullRequest] {
        guard !issueId.isEmpty else { return [] }
        guard let summaryData = try? await getRawData(
            path: "/rest/dev-status/latest/issue/summary",
            queryItems: [URLQueryItem(name: "issueId", value: issueId)]
        ) else {
            return []
        }

        let applicationTypes = Self.decodeDevStatusPRApplicationTypes(data: summaryData)
        guard !applicationTypes.isEmpty else { return [] }

        let allPRs: [DevelopmentPullRequest] = await withTaskGroup(of: [DevelopmentPullRequest].self) { group in
            for appType in applicationTypes {
                group.addTask {
                    guard let detailData = try? await getRawData(
                        path: "/rest/dev-status/latest/issue/detail",
                        queryItems: [
                            URLQueryItem(name: "issueId", value: issueId),
                            URLQueryItem(name: "applicationType", value: appType),
                            URLQueryItem(name: "dataType", value: "pullrequest")
                        ]
                    ) else {
                        return []
                    }
                    return Self.decodeDevStatusPullRequests(data: detailData)
                }
            }

            var collected: [DevelopmentPullRequest] = []
            for await prs in group {
                collected.append(contentsOf: prs)
            }
            return collected
        }

        var seenURLs = Set<String>()
        let deduplicated = allPRs.filter { seenURLs.insert($0.url.absoluteString).inserted }
        return deduplicated.sorted { lhs, rhs in
            let lDate = lhs.lastUpdated ?? .distantPast
            let rDate = rhs.lastUpdated ?? .distantPast
            if lDate != rDate {
                return lDate > rDate
            }
            return lhs.id < rhs.id
        }
    }

    private func fetchAssigneesByKey(keys: [String]) async throws -> [String: Assignee] {
        let validKeys = keys.filter { TicketKeyParser.isValidTicketKey($0) }
        guard !validKeys.isEmpty else { return [:] }
        let jql = "key in (\(validKeys.prefix(50).joined(separator: ",")))"
        let data = try await getRawData(
            path: "/rest/api/3/search/jql",
            queryItems: [
                URLQueryItem(name: "jql", value: jql),
                URLQueryItem(name: "maxResults", value: String(min(validKeys.count, 50))),
                URLQueryItem(name: "fields", value: "assignee")
            ]
        )
        let tickets = try Self.decodeSearchIssues(data: data, estimationFieldId: Self.fallbackEstimationFieldId)
        var result: [String: Assignee] = [:]
        for ticket in tickets {
            if let assignee = ticket.assignee {
                result[ticket.key] = assignee
            }
        }
        return result
    }

    // MARK: - Edit Metadata & Mutations

    public func fetchPriorities() async throws -> [JiraPriorityOption] {
        let dtos: [PriorityOptionDTO] = try await get(path: "/rest/api/3/priority")
        return dtos.map { JiraPriorityOption(id: $0.id, name: $0.name) }
    }

    public func fetchTransitions(issueKey: String) async throws -> [JiraTransition] {
        let data = try await getRawData(
            path: "/rest/api/3/issue/\(Self.encodedPath(issueKey))/transitions",
            queryItems: [URLQueryItem(name: "expand", value: "transitions.fields")]
        )
        let parsed = try Self.decodeTransitions(data: data)
        return Self.deduplicateTransitions(parsed)
    }

    public func transitionIssue(
        key: String,
        transitionId: String,
        fields: [String: DynamicFieldUpdatePayload] = [:],
        comment: String? = nil
    ) async throws {
        var payload: [String: Any] = ["transition": ["id": transitionId]]

        if !fields.isEmpty {
            var encodedFields: [String: Any] = [:]
            for (fieldId, value) in fields {
                encodedFields[fieldId] = Self.jsonValue(for: value)
            }
            payload["fields"] = encodedFields
        }

        if let trimmedComment = comment?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedComment.isEmpty
        {
            payload["update"] = [
                "comment": [
                    ["add": ["body": ADFBuilder.documentObject(from: trimmedComment)]]
                ]
            ]
        }

        _ = try await sendJSON(
            method: "POST",
            path: "/rest/api/3/issue/\(Self.encodedPath(key))/transitions",
            payload: payload
        )
    }

    /// Fetches the ticket's current values for a transition screen's fields so the modal can pre-populate them.
    public func fetchIssueTransitionPrefill(
        issueKey: String,
        fields: [JiraTransitionField],
        availableSprints: [Sprint] = []
    ) async throws -> [String: DynamicFieldUpdatePayload] {
        let fieldIds = fields.map(\.id)
        guard !fieldIds.isEmpty else { return [:] }

        let data = try await getRawData(
            path: "/rest/api/3/issue/\(Self.encodedPath(issueKey))",
            queryItems: [URLQueryItem(name: "fields", value: fieldIds.joined(separator: ","))]
        )
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawFields = root["fields"] as? [String: Any]
        else {
            return [:]
        }

        var prefill: [String: DynamicFieldUpdatePayload] = [:]
        for field in fields {
            guard let rawValue = rawFields[field.id], !(rawValue is NSNull) else { continue }
            if let mapped = Self.prefillPayload(
                for: field,
                rawValue: rawValue,
                availableSprints: availableSprints
            ) {
                prefill[field.id] = mapped
            }
        }
        return prefill
    }

    public func updateIssueSummary(key: String, summary: String) async throws {
        try await updateIssueField(key: key, fieldId: "summary", value: summary)
    }

    public func updateIssueDescription(key: String, text: String) async throws {
        try await updateIssueRichTextField(key: key, fieldId: "description", text: text)
    }

    public func updateIssueRichTextField(key: String, fieldId: String, text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fieldValue: Any = trimmed.isEmpty ? NSNull() : ADFBuilder.documentObject(from: trimmed)
        try await updateIssueField(key: key, fieldId: fieldId, value: fieldValue)
    }

    public func updateIssuePriority(key: String, priority: JiraPriorityOption) async throws {
        try await updateIssueField(key: key, fieldId: "priority", value: ["id": priority.id])
    }

    public func updateIssueStoryPoints(
        key: String,
        points: Double?,
        estimationFieldId: String
    ) async throws {
        try await updateIssueField(key: key, fieldId: estimationFieldId, value: points ?? NSNull())
    }

    public func updateIssueAssignee(key: String, accountId: String?) async throws {
        _ = try await sendJSON(
            method: "PUT",
            path: "/rest/api/3/issue/\(Self.encodedPath(key))/assignee",
            payload: ["accountId": accountId ?? NSNull()]
        )
    }

    public func moveIssueToSprint(
        key: String,
        sprintId: Int,
        rankBeforeIssue: String? = nil
    ) async throws {
        var payload: [String: Any] = ["issues": [key]]
        if let rankBeforeIssue, !rankBeforeIssue.isEmpty, rankBeforeIssue != key {
            payload["rankBeforeIssue"] = rankBeforeIssue
        }
        let path = "/rest/agile/1.0/sprint/\(sprintId)/issue"
        do {
            _ = try await sendJSON(method: "POST", path: path, payload: payload)
        } catch JiraClientError.httpError(let code, _) where code == 400 && rankBeforeIssue != nil {
            // Some boards/shared sprints disallow ranking during sprint move; retry move without rank.
            _ = try await sendJSON(method: "POST", path: path, payload: ["issues": [key]])
        }
    }

    public func moveIssueToBacklog(key: String) async throws {
        _ = try await sendJSON(method: "POST", path: "/rest/agile/1.0/backlog/issue", payload: ["issues": [key]])
    }

    public func rankIssue(key: String, beforeIssueKey: String) async throws {
        guard key != beforeIssueKey else { return }
        _ = try await sendJSON(
            method: "PUT",
            path: "/rest/agile/1.0/issue/rank",
            payload: ["issues": [key], "rankBeforeIssue": beforeIssueKey]
        )
    }

    public func updateIssueLabels(key: String, labels: [String]) async throws {
        try await updateIssueField(key: key, fieldId: "labels", value: labels)
    }

    public func updateIssueReporter(key: String, accountId: String?) async throws {
        let value: Any = accountId.map { ["accountId": $0] } ?? NSNull()
        try await updateIssueField(key: key, fieldId: "reporter", value: value)
    }

    public func updateIssueDynamicField(
        key: String,
        fieldId: String,
        payload: DynamicFieldUpdatePayload
    ) async throws {
        try await updateIssueField(key: key, fieldId: fieldId, value: Self.jsonValue(for: payload))
    }

    private static func encodedPath(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? segment
    }

    private func sendJSON(method: String, path: String, payload: [String: Any]) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendRawData(method: method, path: path, body: body)
    }

    private func updateIssueField(key: String, fieldId: String, value: Any) async throws {
        _ = try await sendJSON(
            method: "PUT",
            path: "/rest/api/3/issue/\(Self.encodedPath(key))",
            payload: ["fields": [fieldId: value]]
        )
    }

    static func jsonValue(for payload: DynamicFieldUpdatePayload) -> Any {
        switch payload {
        case .singleOption(let option, let isNumericID):
            guard let option else { return NSNull() }
            if isNumericID, let intID = Int(option.id) {
                return intID
            }
            return ["id": option.id]

        case .multiOption(let options):
            return options.map { ["id": $0.id] }

        case .cascadingOption(let parent, let child):
            guard let parent else { return NSNull() }
            if let child {
                return ["id": parent.id, "child": ["id": child.id]]
            }
            return ["id": parent.id]

        case .date(let iso):
            guard let iso, !iso.isEmpty else { return NSNull() }
            return iso

        case .sprint(let sprint):
            return sprint?.id ?? NSNull()

        case .user(let assignee):
            guard let accountId = assignee?.accountId, !accountId.isEmpty else { return NSNull() }
            return ["accountId": accountId]

        case .number(let num):
            return num ?? NSNull()

        case .text(let str):
            guard let trimmed = str?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return NSNull()
            }
            return trimmed

        case .richText(let str):
            guard let trimmed = str?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return NSNull()
            }
            return ADFBuilder.documentObject(from: trimmed)
        }
    }

    public func searchUsers(
        query: String,
        maxResults: Int = 15
    ) async throws -> [Assignee] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let dtos: [AssignableUserDTO] = try await get(
            path: "/rest/api/3/user/search",
            queryItems: [
                URLQueryItem(name: "query", value: trimmed),
                URLQueryItem(name: "maxResults", value: String(maxResults))
            ]
        )
        return dtos.compactMap { dto in
            guard dto.active != false else { return nil }
            if let accountType = dto.accountType, accountType != "atlassian" {
                return nil
            }
            let preferredAvatar = dto.avatarUrls?["48x48"]
                ?? dto.avatarUrls?["32x32"]
                ?? dto.avatarUrls?["24x24"]
                ?? dto.avatarUrls?.values.first
            return Assignee(
                accountId: dto.accountId,
                displayName: dto.displayName,
                avatarURL: preferredAvatar.flatMap(URL.init(string:))
            )
        }
    }

    public func searchAssignableUsers(
        projectKey: String,
        query: String = "",
        maxResults: Int = 25
    ) async throws -> [Assignee] {
        var items = [
            URLQueryItem(name: "project", value: projectKey),
            URLQueryItem(name: "maxResults", value: String(maxResults))
        ]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            items.append(URLQueryItem(name: "query", value: trimmed))
        }
        let dtos: [AssignableUserDTO] = try await get(
            path: "/rest/api/3/user/assignable/search",
            queryItems: items
        )
        return dtos.compactMap { dto in
            guard dto.active != false else { return nil }
            let preferredAvatar = dto.avatarUrls?["48x48"]
                ?? dto.avatarUrls?["32x32"]
                ?? dto.avatarUrls?["24x24"]
                ?? dto.avatarUrls?.values.first
            return Assignee(
                accountId: dto.accountId,
                displayName: dto.displayName,
                avatarURL: preferredAvatar.flatMap(URL.init(string:))
            )
        }
    }

    public func fetchCurrentUser() async throws -> Assignee {
        let dto: IssueFieldsDTO.AssigneeDTO = try await get(path: "/rest/api/3/myself")
        guard let user = IssueDetailFieldsDTO.mapUser(dto) else {
            throw JiraClientError.decodingError("Missing current user details.")
        }
        return user
    }

    /// Batch-fetches lightweight issue metadata (key, summary, issue type, status) by numeric Jira issue IDs.
    public func fetchIssueSummaries(byIDs issueIDs: [Int]) async throws -> [Int: TempoIssueSummary] {
        let uniqueIDs = Array(Set(issueIDs)).sorted()
        guard !uniqueIDs.isEmpty else { return [:] }

        struct SearchResponseDTO: Decodable {
            struct IssueItem: Decodable {
                struct Fields: Decodable {
                    struct Named: Decodable { let name: String? }
                    let summary: String?
                    let issuetype: Named?
                    let status: Named?
                }
                let id: String
                let key: String
                let fields: Fields
            }
            let issues: [IssueItem]
        }

        let chunkSize = 100
        let chunks: [[Int]] = stride(from: 0, to: uniqueIDs.count, by: chunkSize).map { offset in
            Array(uniqueIDs[offset..<min(offset + chunkSize, uniqueIDs.count)])
        }

        return try await withThrowingTaskGroup(of: [TempoIssueSummary].self) { group in
            for chunk in chunks {
                group.addTask {
                    let jql = "id in (\(chunk.map(String.init).joined(separator: ",")))"
                    let data = try await getRawData(
                        path: "/rest/api/3/search/jql",
                        queryItems: [
                            URLQueryItem(name: "jql", value: jql),
                            URLQueryItem(name: "maxResults", value: String(chunk.count)),
                            URLQueryItem(name: "fields", value: "summary,issuetype,status")
                        ]
                    )
                    let decoded = try JSONDecoder().decode(SearchResponseDTO.self, from: data)
                    return decoded.issues.compactMap { item in
                        guard let numericID = Int(item.id) else { return nil }
                        return TempoIssueSummary(
                            id: numericID,
                            key: item.key,
                            summary: item.fields.summary ?? item.key,
                            issueTypeName: item.fields.issuetype?.name ?? "Task",
                            statusName: item.fields.status?.name
                        )
                    }
                }
            }

            var result: [Int: TempoIssueSummary] = [:]
            result.reserveCapacity(uniqueIDs.count)
            for try await items in group {
                for item in items {
                    result[item.id] = item
                }
            }
            return result
        }
    }

    /// Fetches Jira activity events (created issues, changelog edits/transitions, and comments)
    /// authored by `accountId` during `[startDate, endDate]` (`YYYY-MM-DD`) to power Tempo suggestions.
    public func fetchUserActivityEvents(
        accountId: String,
        from startDate: String,
        to endDate: String,
        calendar: Calendar = TempoWeekMath.isoCalendar
    ) async throws -> [TempoActivityEvent] {
        let escapedAccount = accountId
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let jql = "updated >= \"\(startDate)\" AND (assignee = currentUser() OR reporter = currentUser() OR creator = currentUser() OR issuekey in issueHistory() OR issuekey in updatedBy(\"\(escapedAccount)\")) ORDER BY updated DESC"

        let data = try await getRawData(
            path: "/rest/api/3/search/jql",
            queryItems: [
                URLQueryItem(name: "jql", value: jql),
                URLQueryItem(name: "maxResults", value: "50"),
                URLQueryItem(name: "fields", value: "summary,issuetype,status,created,creator,comment"),
                URLQueryItem(name: "expand", value: "changelog")
            ]
        )

        struct ActivitySearchDTO: Decodable {
            struct IssueDTO: Decodable {
                struct UserRef: Decodable { let accountId: String? }
                struct Named: Decodable { let name: String? }
                struct CommentItem: Decodable {
                    let id: String?
                    let author: UserRef?
                    let created: String?
                    let updated: String?
                }
                struct CommentPage: Decodable { let comments: [CommentItem]? }
                struct Fields: Decodable {
                    let summary: String?
                    let issuetype: Named?
                    let created: String?
                    let creator: UserRef?
                    let comment: CommentPage?
                }
                struct ChangelogItem: Decodable {
                    let field: String?
                }
                struct ChangelogHistory: Decodable {
                    let id: String?
                    let author: UserRef?
                    let created: String?
                    let items: [ChangelogItem]?
                }
                struct Changelog: Decodable {
                    let histories: [ChangelogHistory]?
                }

                let id: String
                let key: String
                let fields: Fields
                let changelog: Changelog?
            }

            let issues: [IssueDTO]
        }

        let decoded = try JSONDecoder().decode(ActivitySearchDTO.self, from: data)
        var events: [TempoActivityEvent] = []

        func isWithinRange(_ date: Date) -> Bool {
            let key = TempoWeekMath.dateKey(for: date, calendar: calendar)
            return key >= startDate && key <= endDate
        }

        for issue in decoded.issues {
            let numericID = Int(issue.id)
            let summary = issue.fields.summary ?? issue.key
            let issueType = issue.fields.issuetype?.name ?? "Task"

            // 1. Issue creation by current user
            if issue.fields.creator?.accountId == accountId,
               let createdStr = issue.fields.created,
               let createdDate = JiraDateParser.parse(createdStr),
               isWithinRange(createdDate)
            {
                events.append(
                    TempoActivityEvent(
                        id: "jira-created-\(issue.key)-\(Int(createdDate.timeIntervalSince1970))",
                        issueKey: issue.key,
                        issueId: numericID,
                        summary: summary,
                        issueTypeName: issueType,
                        timestamp: createdDate,
                        kind: .created,
                        detail: "Created ticket"
                    )
                )
            }

            // 2. Changelog edits / status transitions by current user
            for history in issue.changelog?.histories ?? [] {
                guard history.author?.accountId == accountId,
                      let createdStr = history.created,
                      let ts = JiraDateParser.parse(createdStr),
                      isWithinRange(ts)
                else { continue }

                let fieldNames = Array(
                    Set((history.items ?? []).compactMap { $0.field?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
                ).sorted()
                let detail: String
                if fieldNames.isEmpty {
                    detail = "Updated ticket"
                } else {
                    let formatted = fieldNames.prefix(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: ", ")
                    detail = "Updated \(formatted)"
                }

                events.append(
                    TempoActivityEvent(
                        id: "jira-change-\(issue.key)-\(history.id ?? String(Int(ts.timeIntervalSince1970)))",
                        issueKey: issue.key,
                        issueId: numericID,
                        summary: summary,
                        issueTypeName: issueType,
                        timestamp: ts,
                        kind: .edited,
                        detail: detail
                    )
                )
            }

            // 3. Comments authored by current user
            for comment in issue.fields.comment?.comments ?? [] {
                guard comment.author?.accountId == accountId else { continue }
                if let createdStr = comment.created,
                   let createdDate = JiraDateParser.parse(createdStr),
                   isWithinRange(createdDate)
                {
                    events.append(
                        TempoActivityEvent(
                            id: "jira-comment-\(issue.key)-\(comment.id ?? String(Int(createdDate.timeIntervalSince1970)))",
                            issueKey: issue.key,
                            issueId: numericID,
                            summary: summary,
                            issueTypeName: issueType,
                            timestamp: createdDate,
                            kind: .commented,
                            detail: "Commented on ticket"
                        )
                    )
                }
            }
        }

        return events
    }

    public func addComment(
        issueKey: String,
        text: String,
        parentId: String? = nil,
        mentions: [String: String] = [:]
    ) async throws -> TicketComment {
        let encodedKey = issueKey.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? issueKey
        var payload: [String: Any] = [
            "body": ADFBuilder.documentObject(from: text, mentions: mentions)
        ]
        let normalizedParentId = parentId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalizedParentId, !normalizedParentId.isEmpty {
            if let numericParentId = Int64(normalizedParentId) {
                payload["parentId"] = numericParentId
            } else {
                payload["parentId"] = normalizedParentId
            }
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let responseData = try await sendRawData(
            method: "POST",
            path: "/rest/api/3/issue/\(encodedKey)/comment",
            body: body
        )
        let decoded = try Self.decodeComment(data: responseData)
        if decoded.parentId == nil, let normalizedParentId, !normalizedParentId.isEmpty {
            return decoded.updating(parentId: normalizedParentId)
        }
        return decoded
    }

    public func updateComment(
        issueKey: String,
        commentId: String,
        text: String,
        mentions: [String: String] = [:]
    ) async throws -> TicketComment {
        let encodedKey = issueKey.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? issueKey
        let encodedId = commentId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? commentId
        let payload: [String: Any] = [
            "body": ADFBuilder.documentObject(from: text, mentions: mentions)
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let responseData = try await sendRawData(
            method: "PUT",
            path: "/rest/api/3/issue/\(encodedKey)/comment/\(encodedId)",
            body: body
        )
        return try Self.decodeComment(data: responseData)
    }

    public func searchLabels(query: String) async throws -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope: AutocompleteSuggestionsDTO = try await get(
            path: "/rest/api/3/jql/autocompletedata/suggestions",
            queryItems: [
                URLQueryItem(name: "fieldName", value: "labels"),
                URLQueryItem(name: "fieldValue", value: trimmed)
            ]
        )
        var seen = Set<String>()
        var results: [String] = []
        for item in envelope.results {
            var cleaned = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasPrefix("\""), cleaned.hasSuffix("\""), cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            results.append(cleaned)
        }
        return results
    }

    public func searchIssues(
        query: String,
        maxResults: Int = 10,
        estimationFieldId: String? = nil
    ) async throws -> [Ticket] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let jql: String
        if let exactKey = TicketKeyParser.extractKey(from: trimmed) {
            jql = "key = \"\(exactKey)\""
        } else {
            let escaped = trimmed
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            jql = "summary ~ \"\(escaped)\" ORDER BY updated DESC"
        }

        let resolvedEst = estimationFieldId ?? Self.fallbackEstimationFieldId
        let fields = "summary,status,assignee,issuetype,priority,parent,\(resolvedEst)"
        let data = try await getRawData(
            path: "/rest/api/3/search/jql",
            queryItems: [
                URLQueryItem(name: "jql", value: jql),
                URLQueryItem(name: "maxResults", value: String(maxResults)),
                URLQueryItem(name: "fields", value: fields)
            ]
        )
        return try Self.decodeSearchIssues(data: data, estimationFieldId: resolvedEst)
    }

    static func deduplicateTransitions(_ transitions: [JiraTransition]) -> [JiraTransition] {
        var chosenByTarget: [String: JiraTransition] = [:]
        var targetOrder: [String] = []

        for transition in transitions {
            let key = transition.toStatus.name.lowercased()
            if let existing = chosenByTarget[key] {
                let existingExact = existing.name.caseInsensitiveCompare(existing.toStatus.name) == .orderedSame
                let candidateExact = transition.name.caseInsensitiveCompare(transition.toStatus.name) == .orderedSame
                if candidateExact && !existingExact {
                    chosenByTarget[key] = transition
                }
            } else {
                chosenByTarget[key] = transition
                targetOrder.append(key)
            }
        }

        return targetOrder.compactMap { chosenByTarget[$0] }
    }

    // MARK: - Endpoints

    private func fetchBoard() async throws -> BoardSummary {
        let dto: BoardDTO = try await get(path: "/rest/agile/1.0/board/\(config.boardId)")
        return BoardSummary(
            id: dto.id,
            name: dto.name,
            projectKey: dto.location?.projectKey,
            projectName: dto.location?.projectName
        )
    }

    private func fetchEstimationFieldId() async -> String {
        do {
            let dto: BoardConfigurationDTO = try await get(
                path: "/rest/agile/1.0/board/\(config.boardId)/configuration"
            )
            if let fieldId = dto.estimation?.field?.fieldId, !fieldId.isEmpty {
                return fieldId
            }
        } catch {
            // Fall back cleanly if the user doesn't have board configuration read permission.
        }
        return Self.fallbackEstimationFieldId
    }

    private func fetchActiveAndFutureSprints() async throws -> [Sprint] {
        var all: [Sprint] = []
        var startAt = 0
        let pageSize = 50

        while true {
            let page: SprintPageDTO = try await get(
                path: "/rest/agile/1.0/board/\(config.boardId)/sprint",
                queryItems: [
                    URLQueryItem(name: "state", value: "active,future"),
                    URLQueryItem(name: "startAt", value: String(startAt)),
                    URLQueryItem(name: "maxResults", value: String(pageSize))
                ]
            )
            all.append(contentsOf: page.values.map { $0.toDomain() })

            if page.isLast == true || page.values.isEmpty {
                break
            }
            if let total = page.total, startAt + page.values.count >= total {
                break
            }
            startAt += page.values.count
        }
        return all
    }

    private func fetchSprintIssues(sprintId: Int, estimationFieldId: String) async throws -> [Ticket] {
        try await fetchPaginatedIssues(
            path: "/rest/agile/1.0/board/\(config.boardId)/sprint/\(sprintId)/issue",
            estimationFieldId: estimationFieldId
        )
    }

    private func fetchBacklogIssues(estimationFieldId: String) async throws -> [Ticket] {
        try await fetchPaginatedIssues(
            path: "/rest/agile/1.0/board/\(config.boardId)/backlog",
            estimationFieldId: estimationFieldId
        )
    }

    private func fetchPaginatedIssues(path: String, estimationFieldId: String) async throws -> [Ticket] {
        let fields = "summary,status,assignee,issuetype,priority,parent,\(estimationFieldId)"
        let pageSize = 100

        let firstData = try await getRawData(
            path: path,
            queryItems: [
                URLQueryItem(name: "startAt", value: "0"),
                URLQueryItem(name: "maxResults", value: String(pageSize)),
                URLQueryItem(name: "fields", value: fields)
            ]
        )
        let firstPage = try Self.decodeIssuePage(data: firstData, estimationFieldId: estimationFieldId)
        var all = firstPage.tickets.filter { !$0.isSubtask }

        guard firstPage.rawCount > 0, firstPage.rawCount < firstPage.total else {
            return all
        }

        let step = firstPage.rawCount
        let remainingOffsets = Array(stride(from: step, to: firstPage.total, by: step))
        guard !remainingOffsets.isEmpty else { return all }

        // Fetch remaining pages concurrently (bounded to 4 in-flight) and preserve Jira page ordering.
        let maxConcurrentPages = 4
        let pageResults: [Int: [Ticket]] = try await withThrowingTaskGroup(of: (Int, [Ticket]).self) { group in
            var nextIndex = 0
            while nextIndex < min(maxConcurrentPages, remainingOffsets.count) {
                let startAt = remainingOffsets[nextIndex]
                nextIndex += 1
                group.addTask {
                    let data = try await getRawData(
                        path: path,
                        queryItems: [
                            URLQueryItem(name: "startAt", value: String(startAt)),
                            URLQueryItem(name: "maxResults", value: String(pageSize)),
                            URLQueryItem(name: "fields", value: fields)
                        ]
                    )
                    let page = try Self.decodeIssuePage(data: data, estimationFieldId: estimationFieldId)
                    return (startAt, page.tickets.filter { !$0.isSubtask })
                }
            }

            var collected: [Int: [Ticket]] = [:]
            for try await (offset, tickets) in group {
                collected[offset] = tickets
                if nextIndex < remainingOffsets.count {
                    let startAt = remainingOffsets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let data = try await getRawData(
                            path: path,
                            queryItems: [
                                URLQueryItem(name: "startAt", value: String(startAt)),
                                URLQueryItem(name: "maxResults", value: String(pageSize)),
                                URLQueryItem(name: "fields", value: fields)
                            ]
                        )
                        let page = try Self.decodeIssuePage(data: data, estimationFieldId: estimationFieldId)
                        return (startAt, page.tickets.filter { !$0.isSubtask })
                    }
                }
            }
            return collected
        }

        for offset in remainingOffsets {
            if let tickets = pageResults[offset] {
                all.append(contentsOf: tickets)
            }
        }
        return all
    }

    // MARK: - HTTP Helpers

    private func get<T: Decodable>(path: String, queryItems: [URLQueryItem] = []) async throws -> T {
        let data = try await getRawData(path: path, queryItems: queryItems)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw JiraClientError.decodingError(error.localizedDescription)
        }
    }

    private func getRawData(path: String, queryItems: [URLQueryItem] = []) async throws -> Data {
        try await sendRawData(method: "GET", path: path, queryItems: queryItems, body: nil)
    }

    private func sendRawData(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) async throws -> Data {
        guard var components = URLComponents(url: config.baseURL, resolvingAgainstBaseURL: false) else {
            throw JiraClientError.invalidConfiguration("Could not construct URL components.")
        }
        components.path = path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw JiraClientError.invalidConfiguration("Invalid endpoint URL for path \(path).")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue(config.basicAuthHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await transport.data(for: request)
        switch response.statusCode {
        case 200..<300:
            return data
        case 401, 403:
            throw JiraClientError.unauthorized
        default:
            let message = Self.extractErrorMessage(from: data)
            throw JiraClientError.httpError(statusCode: response.statusCode, message: message)
        }
    }

    private func sortSprints(_ sprints: [Sprint]) -> [Sprint] {
        // Keep Jira's board order within active vs future, ensuring active sprints always appear first.
        let active = sprints.filter { $0.state == .active }
        let rest = sprints.filter { $0.state != .active }
        return active + rest
    }

    private static func extractErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            let errorMessages: [String]?
            let errors: [String: String]?
            let message: String?
        }
        if let parsed = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            var parts: [String] = []
            if let messages = parsed.errorMessages {
                parts.append(contentsOf: messages.filter { !$0.isEmpty })
            }
            if let fieldErrors = parsed.errors {
                for (field, msg) in fieldErrors.sorted(by: { $0.key < $1.key }) where !msg.isEmpty {
                    parts.append("\(field): \(msg)")
                }
            }
            if !parts.isEmpty {
                return parts.joined(separator: "; ")
            }
            if let message = parsed.message, !message.isEmpty {
                return message
            }
        }
        return String(data: data.prefix(200), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Dynamic Issue Decoding (Internal for Testing)

    struct DecodedIssuePage: Sendable {
        let total: Int
        let rawCount: Int
        let tickets: [Ticket]
    }

    private static func decodeWithEstimation<T: Decodable>(
        _ type: T.Type,
        from data: Data,
        estimationFieldId: String
    ) throws -> T {
        let decoder = JSONDecoder()
        decoder.userInfo[estimationFieldCodingKey] = estimationFieldId
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw JiraClientError.decodingError(error.localizedDescription)
        }
    }

    static func decodeIssuePage(data: Data, estimationFieldId: String) throws -> DecodedIssuePage {
        let dto = try decodeWithEstimation(IssuePageDTO.self, from: data, estimationFieldId: estimationFieldId)
        return DecodedIssuePage(
            total: dto.total,
            rawCount: dto.issues.count,
            tickets: dto.issues.map { $0.toDomain() }
        )
    }

    static func decodeTicketDetail(data: Data, estimationFieldId: String) throws -> TicketDetail {
        let dto = try decodeWithEstimation(IssueDetailDTO.self, from: data, estimationFieldId: estimationFieldId)
        let dynamicFields = Self.extractDynamicFields(
            from: data,
            estimationFieldId: estimationFieldId,
            hasParent: dto.fields.parent != nil
        )
        return dto.toDomain(dynamicFields: dynamicFields)
    }

    static func decodeSearchIssues(data: Data, estimationFieldId: String) throws -> [Ticket] {
        let dto = try decodeWithEstimation(SearchJQLResponseDTO.self, from: data, estimationFieldId: estimationFieldId)
        return dto.issues.map { $0.toDomain() }
    }

    static func decodeDevStatusPRApplicationTypes(data: Data) -> [String] {
        guard let dto = try? JSONDecoder().decode(DevStatusSummaryDTO.self, from: data),
              let byInstance = dto.summary?.pullrequest?.byInstanceType
        else {
            return []
        }
        return byInstance
            .filter { ($0.value.count ?? 0) > 0 }
            .map(\.key)
            .sorted()
    }

    static func decodeDevStatusPullRequests(data: Data) -> [DevelopmentPullRequest] {
        guard let dto = try? JSONDecoder().decode(DevStatusDetailDTO.self, from: data) else {
            return []
        }
        var results: [DevelopmentPullRequest] = []
        for entry in dto.detail ?? [] {
            for pr in entry.pullRequests ?? [] {
                guard let urlString = pr.url,
                      let url = URL(string: urlString),
                      JiraConfig.isAllowedExternalURL(url)
                else {
                    continue
                }
                let reviewers = pr.reviewers ?? []
                let approvedCount = reviewers.filter { $0.approved == true }.count
                let authorAvatar = pr.author?.avatar.flatMap(URL.init(string:))
                results.append(
                    DevelopmentPullRequest(
                        id: pr.id ?? url.lastPathComponent,
                        title: pr.name ?? pr.id ?? "Pull Request",
                        status: PullRequestStatus(jiraStatus: pr.status),
                        url: url,
                        authorName: pr.author?.name,
                        authorAvatarURL: authorAvatar,
                        repositoryName: pr.repositoryName,
                        sourceBranch: pr.source?.branch,
                        destinationBranch: pr.destination?.branch,
                        lastUpdated: pr.lastUpdate.flatMap(JiraDateParser.parse),
                        approvedReviewerCount: approvedCount,
                        totalReviewerCount: reviewers.count
                    )
                )
            }
        }
        return results
    }

    static func decodeComment(data: Data) throws -> TicketComment {
        do {
            let dto = try JSONDecoder().decode(IssueDetailFieldsDTO.CommentDTO.self, from: data)
            return dto.toDomain()
        } catch {
            throw JiraClientError.decodingError(error.localizedDescription)
        }
    }

    static func decodeCommentPage(data: Data) throws -> (comments: [TicketComment], total: Int) {
        do {
            let envelope = try JSONDecoder().decode(IssueDetailFieldsDTO.CommentEnvelopeDTO.self, from: data)
            let items = (envelope.comments ?? []).map { $0.toDomain() }
            let total = envelope.total ?? items.count
            return (items, total)
        } catch {
            throw JiraClientError.decodingError(error.localizedDescription)
        }
    }

    private static let builtInHandledFieldKeys: Set<String> = [
        "summary",
        "description",
        "status",
        "issuetype",
        "priority",
        "assignee",
        "reporter",
        "labels",
        "created",
        "updated",
        "parent",
        "subtasks",
        "comment",
        "attachment",
        "issuelinks",
        "watches",
        "votes",
        "worklog",
        "project"
    ]

    private static func extractDynamicFields(
        from data: Data,
        estimationFieldId: String,
        hasParent: Bool
    ) -> [DynamicIssueField] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let editmeta = root["editmeta"] as? [String: Any],
              let metaFields = editmeta["fields"] as? [String: Any],
              let rawValues = root["fields"] as? [String: Any]
        else {
            return []
        }

        var excluded = builtInHandledFieldKeys
        excluded.insert(estimationFieldId)

        var collected: [DynamicIssueField] = []
        for (fieldId, metaAny) in metaFields {
            guard !excluded.contains(fieldId),
                  let meta = metaAny as? [String: Any],
                  let displayName = meta["name"] as? String,
                  !displayName.isEmpty
            else {
                continue
            }

            let schema = meta["schema"] as? [String: Any]
            let schemaType = schema?["type"] as? String ?? ""
            let schemaItems = schema?["items"] as? String ?? ""
            let schemaCustom = schema?["custom"] as? String ?? ""

            // Avoid duplicating Epic Link when Parent is already rendered in the header,
            // or showing raw devsummarycf JSON when Development has its own card.
            if (hasParent && schemaCustom.hasSuffix("gh-epic-link"))
                || schemaCustom.hasSuffix("devsummarycf")
            {
                continue
            }

            let isRichTextField = schemaCustom.hasSuffix("textarea")
            let isSprintField = schemaCustom.hasSuffix("gh-sprint")
            let rawValue = rawValues[fieldId]
            let parsedValue = parseDynamicFieldValue(
                rawValue: rawValue,
                fieldId: fieldId,
                schemaType: schemaType,
                schemaCustom: schemaCustom
            )

            let operations = (meta["operations"] as? [String]) ?? []
            let allowedRaw = (meta["allowedValues"] as? [Any]) ?? []
            let allowedOptions = parseAllowedOptions(from: allowedRaw)
            let editKind = resolveEditKind(
                schemaType: schemaType,
                schemaItems: schemaItems,
                schemaCustom: schemaCustom,
                isRichTextField: isRichTextField,
                operations: operations,
                allowedRaw: allowedRaw,
                allowedOptions: allowedOptions
            )
            let (selectedIDs, selectedChildID) = extractSelectedOptionIDs(
                rawValue: rawValue,
                isSprintField: isSprintField
            )

            collected.append(
                DynamicIssueField(
                    id: fieldId,
                    name: displayName,
                    value: parsedValue,
                    isRichTextField: isRichTextField || (parsedValue?.isRichText == true),
                    isSprintField: isSprintField,
                    editKind: editKind,
                    allowedOptions: allowedOptions,
                    selectedOptionIDs: selectedIDs,
                    selectedChildOptionID: selectedChildID
                )
            )
        }

        return collected.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func resolveEditKind(
        schemaType: String,
        schemaItems: String,
        schemaCustom: String,
        isRichTextField: Bool,
        operations: [String],
        allowedRaw: [Any],
        allowedOptions: [DynamicFieldOption],
        allowRichText: Bool = false
    ) -> DynamicFieldEditKind {
        guard operations.isEmpty || operations.contains("set") || operations.contains("add") else {
            return .readOnly
        }
        if schemaCustom.hasSuffix("gh-sprint") {
            return .sprint
        }
        if schemaType == "timetracking" {
            return .readOnly
        }
        if isRichTextField {
            return allowRichText ? .richText : .readOnly
        }
        switch schemaType {
        case "date":
            return .date
        case "user":
            return .user
        case "number":
            return .number
        case "option-with-child":
            return allowedOptions.isEmpty ? .readOnly : .cascadingOption
        case "option", "option2", "resolution", "priority", "securitylevel":
            guard !allowedOptions.isEmpty else { return .readOnly }
            let isNumeric = schemaType == "option2" || Self.firstOptionHasNumericID(allowedRaw)
            return .singleOption(isNumericID: isNumeric)
        case "array":
            if ["option", "component", "version"].contains(schemaItems), !allowedOptions.isEmpty {
                return .multiOption
            }
            return .readOnly
        case "string":
            return .text
        default:
            return .readOnly
        }
    }

    static func decodeTransitions(data: Data) throws -> [JiraTransition] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTransitions = root["transitions"] as? [[String: Any]]
        else {
            throw JiraClientError.decodingError("Expected transitions array.")
        }

        return rawTransitions.compactMap { item in
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String,
                  let toDict = item["to"] as? [String: Any],
                  let toName = toDict["name"] as? String
            else {
                return nil
            }

            let categoryKey = (toDict["statusCategory"] as? [String: Any])?["key"] as? String
            let toStatus = TicketStatus(
                name: toName,
                category: StatusCategory(jiraKey: categoryKey)
            )
            let hasScreen = (item["hasScreen"] as? Bool) ?? false

            var parsedFields: [JiraTransitionField] = []
            if let fieldsMap = item["fields"] as? [String: Any] {
                for (fieldId, rawMeta) in fieldsMap {
                    guard let meta = rawMeta as? [String: Any] else { continue }
                    let displayName = (meta["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? fieldId
                    let isRequired = (meta["required"] as? Bool) ?? false
                    let schema = (meta["schema"] as? [String: Any]) ?? [:]
                    let schemaType = (schema["type"] as? String) ?? ""
                    let schemaItems = (schema["items"] as? String) ?? ""
                    let schemaCustom = (schema["custom"] as? String) ?? ""
                    let operations = (meta["operations"] as? [String]) ?? []
                    let allowedRaw = (meta["allowedValues"] as? [Any]) ?? []
                    let allowedOptions = parseAllowedOptions(from: allowedRaw)
                    let isSprintField = schemaCustom.hasSuffix("gh-sprint")
                    let isRichTextField = schemaCustom.hasSuffix("textarea")
                    let editKind = resolveEditKind(
                        schemaType: schemaType,
                        schemaItems: schemaItems,
                        schemaCustom: schemaCustom,
                        isRichTextField: isRichTextField,
                        operations: operations,
                        allowedRaw: allowedRaw,
                        allowedOptions: allowedOptions,
                        allowRichText: true
                    )

                    let defaultVal = meta["defaultValue"]
                    let (defaultIDs, defaultChildID) = extractSelectedOptionIDs(
                        rawValue: defaultVal,
                        isSprintField: isSprintField
                    )
                    let defaultText: String? = (defaultVal as? String)
                        ?? (defaultVal as? NSNumber).map(\.stringValue)

                    parsedFields.append(
                        JiraTransitionField(
                            id: fieldId,
                            name: displayName,
                            isRequired: isRequired,
                            isSprintField: isSprintField,
                            isRichTextField: isRichTextField,
                            editKind: editKind,
                            allowedOptions: allowedOptions,
                            defaultOptionIDs: defaultIDs,
                            defaultChildOptionID: defaultChildID,
                            defaultText: defaultText
                        )
                    )
                }
            }

            parsedFields.sort { lhs, rhs in
                if lhs.isRequired != rhs.isRequired {
                    return lhs.isRequired && !rhs.isRequired
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            return JiraTransition(
                id: id,
                name: name,
                toStatus: toStatus,
                hasScreen: hasScreen,
                fields: parsedFields
            )
        }
    }

    private static func prefillPayload(
        for field: JiraTransitionField,
        rawValue: Any,
        availableSprints: [Sprint]
    ) -> DynamicFieldUpdatePayload? {
        switch field.editKind {
        case .singleOption(let isNumericID):
            let (ids, _) = extractSelectedOptionIDs(rawValue: rawValue, isSprintField: false)
            guard let firstID = ids.first else { return nil }
            let match = field.allowedOptions.first(where: { $0.id == firstID })
            return match.map { .singleOption(option: $0, isNumericID: isNumericID) }

        case .multiOption:
            let (ids, _) = extractSelectedOptionIDs(rawValue: rawValue, isSprintField: false)
            let idSet = Set(ids)
            let matches = field.allowedOptions.filter { idSet.contains($0.id) }
            return matches.isEmpty ? nil : .multiOption(options: matches)

        case .cascadingOption:
            let (ids, childID) = extractSelectedOptionIDs(rawValue: rawValue, isSprintField: false)
            guard let parentID = ids.first,
                  let parent = field.allowedOptions.first(where: { $0.id == parentID })
            else { return nil }
            let child = childID.flatMap { cid in parent.children.first(where: { $0.id == cid }) }
            return .cascadingOption(parent: parent, child: child)

        case .sprint:
            let (ids, _) = extractSelectedOptionIDs(rawValue: rawValue, isSprintField: true)
            guard let firstID = ids.first, let intID = Int(firstID) else { return nil }
            if let match = availableSprints.first(where: { $0.id == intID }) {
                return .sprint(match)
            }
            if let arr = rawValue as? [[String: Any]],
               let dict = arr.first(where: { ($0["id"] as? Int) == intID }),
               let name = dict["name"] as? String
            {
                let state = SprintState(rawValue: (dict["state"] as? String)?.lowercased() ?? "active") ?? .active
                return .sprint(Sprint(id: intID, name: name, state: state))
            }
            return nil

        case .date:
            if let str = rawValue as? String, !str.isEmpty {
                return .date(str)
            }
            return nil

        case .user:
            if let dict = rawValue as? [String: Any],
               let displayName = dict["displayName"] as? String
            {
                let accountId = dict["accountId"] as? String
                let avatarURL = ((dict["avatarUrls"] as? [String: String])?["48x48"]
                    ?? (dict["avatarUrls"] as? [String: String])?["32x32"]).flatMap(URL.init(string:))
                return .user(Assignee(accountId: accountId, displayName: displayName, avatarURL: avatarURL))
            }
            return nil

        case .number:
            if let num = rawValue as? Double {
                return .number(num)
            }
            if let num = rawValue as? Int {
                return .number(Double(num))
            }
            return nil

        case .text:
            if let str = rawValue as? String, !str.isEmpty {
                return .text(str)
            }
            return nil

        case .richText:
            if let str = rawValue as? String, !str.isEmpty {
                return .richText(str)
            }
            if let dict = rawValue as? [String: Any] {
                let blocks = ADFParser.parseBlocks(from: dict)
                let md = ADFMarkdownSerializer.markdown(from: blocks)
                return md.isEmpty ? nil : .richText(md)
            }
            return nil

        case .readOnly:
            return nil
        }
    }

    private static func firstOptionHasNumericID(_ allowedRaw: [Any]) -> Bool {
        guard let first = allowedRaw.first as? [String: Any],
              let idValue = first["id"]
        else {
            return false
        }
        return idValue is Int || (idValue is NSNumber && !(idValue is String))
    }

    private static func parseAllowedOptions(from rawArray: [Any]) -> [DynamicFieldOption] {
        var options: [DynamicFieldOption] = []
        for element in rawArray {
            guard let dict = element as? [String: Any] else { continue }
            if (dict["archived"] as? Bool) == true { continue }
            let idString: String?
            if let s = dict["id"] as? String, !s.isEmpty {
                idString = s
            } else if let n = dict["id"] as? NSNumber {
                idString = n.stringValue
            } else {
                idString = nil
            }
            let label = (dict["value"] as? String) ?? (dict["name"] as? String)
            guard let idString, let label, !label.isEmpty else { continue }
            let children = (dict["children"] as? [Any]).map(parseAllowedOptions(from:)) ?? []
            options.append(DynamicFieldOption(id: idString, label: label, children: children))
        }
        return options
    }

    private static func extractSelectedOptionIDs(
        rawValue: Any?,
        isSprintField: Bool
    ) -> ([String], String?) {
        guard let rawValue, !(rawValue is NSNull) else { return ([], nil) }

        func idString(from dict: [String: Any]) -> String? {
            if let s = dict["id"] as? String, !s.isEmpty { return s }
            if let n = dict["id"] as? NSNumber { return n.stringValue }
            return nil
        }

        if let dict = rawValue as? [String: Any] {
            let parentID = idString(from: dict)
            let childID = (dict["child"] as? [String: Any]).flatMap(idString(from:))
            return (parentID.map { [$0] } ?? [], childID)
        }

        if let arr = rawValue as? [Any] {
            if isSprintField {
                let dicts = arr.compactMap { $0 as? [String: Any] }
                let preferred = dicts.first(where: { ($0["state"] as? String)?.lowercased() == "active" })
                    ?? dicts.first(where: { ($0["state"] as? String)?.lowercased() == "future" })
                    ?? dicts.last
                if let preferred, let sid = idString(from: preferred) {
                    return ([sid], nil)
                }
                return ([], nil)
            }
            let ids = arr.compactMap { ($0 as? [String: Any]).flatMap(idString(from:)) }
            return (ids, nil)
        }

        return ([], nil)
    }

    private static func parseDynamicFieldValue(
        rawValue: Any?,
        fieldId: String,
        schemaType: String,
        schemaCustom: String
    ) -> DynamicFieldValue? {
        guard let rawValue, !(rawValue is NSNull) else { return nil }

        // 1. Strings (plain text, dates, URLs)
        if let str = rawValue as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if schemaType == "date" {
                return .date(trimmed)
            }
            return .text(trimmed)
        }

        // 2. Numbers (NSNumber — exclude booleans first)
        if let num = rawValue as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .text(num.boolValue ? "Yes" : "No")
            }
            return .text(StoryPointsFormatter.format(num.doubleValue))
        }

        // 3. Dictionaries (ADF doc, User, Option / Cascading Select, TimeTracking, etc.)
        if let dict = rawValue as? [String: Any] {
            // Atlassian Document Format (ADF)
            if (dict["type"] as? String) == "doc" {
                let blocks = ADFParser.parseBlocks(from: dict)
                return blocks.isEmpty ? nil : .richText(blocks)
            }

            // User picker
            if schemaType == "user" || dict["accountId"] != nil,
               let displayName = dict["displayName"] as? String, !displayName.isEmpty
            {
                let avatars = dict["avatarUrls"] as? [String: String]
                let avatarURL = (avatars?["48x48"] ?? avatars?["32x32"] ?? avatars?["24x24"] ?? avatars?.values.first)
                    .flatMap(URL.init(string:))
                return .user(
                    Assignee(
                        accountId: dict["accountId"] as? String,
                        displayName: displayName,
                        avatarURL: avatarURL
                    )
                )
            }

            // Time tracking
            if schemaType == "timetracking" {
                var parts: [String] = []
                if let spent = dict["timeSpent"] as? String, !spent.isEmpty {
                    parts.append("Logged \(spent)")
                }
                if let remaining = dict["remainingEstimate"] as? String, !remaining.isEmpty {
                    parts.append("Remaining \(remaining)")
                }
                if parts.isEmpty, let original = dict["originalEstimate"] as? String, !original.isEmpty {
                    parts.append("Est. \(original)")
                }
                return parts.isEmpty ? nil : .text(parts.joined(separator: " · "))
            }

            // Cascading select (`option-with-child`) or standard option / object
            if let valueStr = dict["value"] as? String, !valueStr.isEmpty {
                if let child = dict["child"] as? [String: Any],
                   let childVal = child["value"] as? String, !childVal.isEmpty
                {
                    return .text("\(valueStr) › \(childVal)")
                }
                return .text(valueStr)
            }

            if let nameStr = dict["name"] as? String, !nameStr.isEmpty {
                return .text(nameStr)
            }

            if let keyStr = dict["key"] as? String, !keyStr.isEmpty {
                return .text(keyStr)
            }

            return nil
        }

        // 4. Arrays (Sprints, Components, Fix versions, Multiselect options, Checkboxes, Strings)
        if let arr = rawValue as? [Any] {
            guard !arr.isEmpty else { return nil }

            // Special handling for Jira Sprints (`gh-sprint`): show active/future sprint first cleanly
            if schemaCustom.hasSuffix("gh-sprint") {
                let sprintDicts = arr.compactMap { $0 as? [String: Any] }
                let sorted = sprintDicts.sorted { lhs, rhs in
                    let lState = (lhs["state"] as? String)?.lowercased() ?? ""
                    let rState = (rhs["state"] as? String)?.lowercased() ?? ""
                    let rank: (String) -> Int = { s in
                        switch s {
                        case "active": return 0
                        case "future": return 1
                        default: return 2
                        }
                    }
                    if rank(lState) != rank(rState) {
                        return rank(lState) < rank(rState)
                    }
                    return (lhs["id"] as? Int ?? 0) > (rhs["id"] as? Int ?? 0)
                }
                let names = sorted.compactMap { dict -> String? in
                    guard let name = dict["name"] as? String, !name.isEmpty else { return nil }
                    return name
                }
                if names.isEmpty { return nil }
                return names.count == 1 ? .text(names[0]) : .tags(names)
            }

            var items: [String] = []
            for element in arr {
                if let s = element as? String, !s.isEmpty {
                    items.append(s)
                } else if let d = element as? [String: Any] {
                    if let v = d["value"] as? String, !v.isEmpty {
                        items.append(v)
                    } else if let n = d["name"] as? String, !n.isEmpty {
                        items.append(n)
                    } else if let dn = d["displayName"] as? String, !dn.isEmpty {
                        items.append(dn)
                    } else if let k = d["key"] as? String, !k.isEmpty {
                        items.append(k)
                    }
                }
            }
            guard !items.isEmpty else { return nil }
            return .tags(items)
        }

        return nil
    }
}

// MARK: - DTOs

private let estimationFieldCodingKey = CodingUserInfoKey(rawValue: "jiraffe.estimationFieldId")!

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        return nil
    }

    init(_ name: String) {
        self.stringValue = name
    }
}

private struct BoardDTO: Decodable {
    struct LocationDTO: Decodable {
        let projectKey: String?
        let projectName: String?
    }

    let id: Int
    let name: String
    let location: LocationDTO?
}

private struct BoardConfigurationDTO: Decodable {
    struct EstimationDTO: Decodable {
        struct FieldDTO: Decodable {
            let fieldId: String?
        }
        let field: FieldDTO?
    }
    let estimation: EstimationDTO?
}

private struct SprintPageDTO: Decodable {
    let total: Int?
    let isLast: Bool?
    let values: [SprintDTO]
}

private struct SprintDTO: Decodable {
    let id: Int
    let name: String
    let state: String
    let startDate: String?
    let endDate: String?
    let originBoardId: Int?
    let goal: String?

    func toDomain() -> Sprint {
        Sprint(
            id: id,
            name: name,
            state: SprintState(raw: state),
            startDate: startDate.flatMap(JiraDateParser.parse),
            endDate: endDate.flatMap(JiraDateParser.parse),
            originBoardId: originBoardId,
            goal: (goal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? goal : nil
        )
    }
}

private struct IssuePageDTO: Decodable {
    let total: Int
    let issues: [IssueDTO]
}

private struct SearchJQLResponseDTO: Decodable {
    let issues: [IssueDTO]
}

private struct IssueDTO: Decodable {
    let id: String
    let key: String
    let fields: IssueFieldsDTO

    func toDomain() -> Ticket {
        Ticket(
            id: id,
            key: key,
            summary: fields.summary,
            issueTypeName: fields.issueTypeName,
            isSubtask: fields.isSubtask,
            status: fields.status,
            priorityName: fields.priorityName,
            storyPoints: fields.storyPoints,
            assignee: fields.assignee,
            parentKey: fields.parentKey
        )
    }
}

private struct IssueFieldsDTO: Decodable {
    struct StatusDTO: Decodable {
        struct CategoryDTO: Decodable {
            let key: String?
        }
        let name: String
        let statusCategory: CategoryDTO?

        func toDomain() -> TicketStatus {
            TicketStatus(name: name, category: StatusCategory(jiraKey: statusCategory?.key))
        }
    }

    struct AssigneeDTO: Decodable {
        let accountId: String?
        let displayName: String
        let avatarUrls: [String: String]?
    }

    struct IssueTypeDTO: Decodable {
        let name: String
        let subtask: Bool?
    }

    struct ParentDTO: Decodable {
        let key: String?
    }

    struct PriorityDTO: Decodable {
        let name: String?
    }

    let summary: String
    let issueTypeName: String
    let isSubtask: Bool
    let status: TicketStatus
    let priorityName: String?
    let storyPoints: Double?
    let assignee: Assignee?
    let parentKey: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        self.summary = try container.decodeIfPresent(String.self, forKey: DynamicCodingKey("summary")) ?? ""

        if let issueType = try container.decodeIfPresent(IssueTypeDTO.self, forKey: DynamicCodingKey("issuetype")) {
            self.issueTypeName = issueType.name
            self.isSubtask = issueType.subtask ?? false
        } else {
            self.issueTypeName = "Task"
            self.isSubtask = false
        }

        self.status = (try container.decodeIfPresent(StatusDTO.self, forKey: DynamicCodingKey("status")))?.toDomain()
            ?? TicketStatus(name: "Unknown", category: .todo)
        self.assignee = IssueDetailFieldsDTO.mapUser(
            try container.decodeIfPresent(AssigneeDTO.self, forKey: DynamicCodingKey("assignee"))
        )
        self.parentKey = (try container.decodeIfPresent(ParentDTO.self, forKey: DynamicCodingKey("parent")))?.key
        self.priorityName = (try? container.decodeIfPresent(PriorityDTO.self, forKey: DynamicCodingKey("priority")))?.name
        self.storyPoints = Self.decodeStoryPoints(from: container, decoder: decoder)
    }

    static func decodeStoryPoints(
        from container: KeyedDecodingContainer<DynamicCodingKey>,
        decoder: Decoder
    ) -> Double? {
        let fieldId = (decoder.userInfo[estimationFieldCodingKey] as? String)
            ?? JiraClient.fallbackEstimationFieldId
        let pointsKey = DynamicCodingKey(fieldId)
        if let doubleVal = try? container.decodeIfPresent(Double.self, forKey: pointsKey) {
            return doubleVal
        } else if let intVal = try? container.decodeIfPresent(Int.self, forKey: pointsKey) {
            return Double(intVal)
        } else if let stringVal = try? container.decodeIfPresent(String.self, forKey: pointsKey),
                  let parsed = Double(stringVal)
        {
            return parsed
        }
        return nil
    }
}

private struct IssueDetailDTO: Decodable {
    let id: String
    let key: String
    let fields: IssueDetailFieldsDTO

    func toDomain(dynamicFields: [DynamicIssueField] = []) -> TicketDetail {
        TicketDetail(
            id: id,
            key: key,
            summary: fields.summary,
            issueTypeName: fields.issueTypeName,
            status: fields.status,
            priorityName: fields.priorityName,
            storyPoints: fields.storyPoints,
            assignee: fields.assignee,
            reporter: fields.reporter,
            labels: fields.labels,
            created: fields.created,
            updated: fields.updated,
            parent: fields.parent,
            subtasks: fields.subtasks,
            linkedIssues: fields.linkedIssues,
            descriptionBlocks: fields.descriptionBlocks,
            comments: fields.comments,
            dynamicFields: dynamicFields
        )
    }
}

private struct IssueDetailFieldsDTO: Decodable {
    struct PriorityDTO: Decodable {
        let name: String
    }

    struct ParentDetailDTO: Decodable {
        struct FieldsDTO: Decodable {
            let summary: String?
            let issuetype: IssueFieldsDTO.IssueTypeDTO?
        }
        let key: String
        let fields: FieldsDTO?
    }

    struct SubtaskDTO: Decodable {
        struct FieldsDTO: Decodable {
            let summary: String?
            let issuetype: IssueFieldsDTO.IssueTypeDTO?
            let status: IssueFieldsDTO.StatusDTO?
        }
        let id: String
        let key: String
        let fields: FieldsDTO?
    }

    struct IssueLinkDTO: Decodable {
        struct LinkTypeDTO: Decodable {
            let name: String?
            let inward: String?
            let outward: String?
        }

        struct LinkedIssueRefDTO: Decodable {
            struct FieldsDTO: Decodable {
                let summary: String?
                let issuetype: IssueFieldsDTO.IssueTypeDTO?
                let status: IssueFieldsDTO.StatusDTO?
                let priority: PriorityDTO?
                let assignee: IssueFieldsDTO.AssigneeDTO?
            }

            let id: String?
            let key: String
            let fields: FieldsDTO?
        }

        let id: String
        let type: LinkTypeDTO?
        let inwardIssue: LinkedIssueRefDTO?
        let outwardIssue: LinkedIssueRefDTO?
    }

    struct CommentEnvelopeDTO: Decodable {
        let startAt: Int?
        let maxResults: Int?
        let total: Int?
        let comments: [CommentDTO]?
    }

    struct CommentDTO: Decodable {
        let id: String
        let parentId: String?
        let author: IssueFieldsDTO.AssigneeDTO?
        let created: String?
        let updated: String?
        let body: ADFNode?

        private enum CodingKeys: String, CodingKey {
            case id, parentId, author, created, updated, body
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let strID = try? container.decode(String.self, forKey: .id) {
                self.id = strID
            } else {
                self.id = String(try container.decode(Int64.self, forKey: .id))
            }
            if let parentStr = try? container.decodeIfPresent(String.self, forKey: .parentId) {
                let trimmed = parentStr.trimmingCharacters(in: .whitespacesAndNewlines)
                self.parentId = trimmed.isEmpty ? nil : trimmed
            } else if let parentInt = try? container.decodeIfPresent(Int64.self, forKey: .parentId) {
                self.parentId = String(parentInt)
            } else {
                self.parentId = nil
            }
            self.author = try container.decodeIfPresent(IssueFieldsDTO.AssigneeDTO.self, forKey: .author)
            self.created = try container.decodeIfPresent(String.self, forKey: .created)
            self.updated = try container.decodeIfPresent(String.self, forKey: .updated)
            self.body = try container.decodeIfPresent(ADFNode.self, forKey: .body)
        }

        func toDomain() -> TicketComment {
            let blocks = body.map { ADFParser.parseBlocks(from: $0, prefix: "c-\(id)") } ?? []
            return TicketComment(
                id: id,
                parentId: parentId,
                author: IssueDetailFieldsDTO.mapUser(author),
                created: created.flatMap(JiraDateParser.parse),
                updated: updated.flatMap(JiraDateParser.parse),
                blocks: blocks
            )
        }
    }

    let summary: String
    let issueTypeName: String
    let status: TicketStatus
    let priorityName: String?
    let storyPoints: Double?
    let assignee: Assignee?
    let reporter: Assignee?
    let labels: [String]
    let created: Date?
    let updated: Date?
    let parent: ParentReference?
    let subtasks: [LinkedSubtask]
    let linkedIssues: [LinkedIssue]
    let descriptionBlocks: [RichBlock]
    let comments: [TicketComment]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        self.summary = try container.decodeIfPresent(String.self, forKey: DynamicCodingKey("summary")) ?? ""

        if let issueType = try container.decodeIfPresent(IssueFieldsDTO.IssueTypeDTO.self, forKey: DynamicCodingKey("issuetype")) {
            self.issueTypeName = issueType.name
        } else {
            self.issueTypeName = "Task"
        }

        self.status = (try container.decodeIfPresent(IssueFieldsDTO.StatusDTO.self, forKey: DynamicCodingKey("status")))?.toDomain()
            ?? TicketStatus(name: "Unknown", category: .todo)

        self.priorityName = (try? container.decodeIfPresent(PriorityDTO.self, forKey: DynamicCodingKey("priority")))?.name
        self.assignee = Self.mapUser(try? container.decodeIfPresent(IssueFieldsDTO.AssigneeDTO.self, forKey: DynamicCodingKey("assignee")))
        self.reporter = Self.mapUser(try? container.decodeIfPresent(IssueFieldsDTO.AssigneeDTO.self, forKey: DynamicCodingKey("reporter")))
        self.labels = (try? container.decodeIfPresent([String].self, forKey: DynamicCodingKey("labels"))) ?? []

        let createdRaw = try? container.decodeIfPresent(String.self, forKey: DynamicCodingKey("created"))
        let updatedRaw = try? container.decodeIfPresent(String.self, forKey: DynamicCodingKey("updated"))
        self.created = createdRaw.flatMap(JiraDateParser.parse)
        self.updated = updatedRaw.flatMap(JiraDateParser.parse)

        if let parentDTO = try? container.decodeIfPresent(ParentDetailDTO.self, forKey: DynamicCodingKey("parent")) {
            self.parent = ParentReference(
                key: parentDTO.key,
                summary: parentDTO.fields?.summary,
                issueTypeName: parentDTO.fields?.issuetype?.name
            )
        } else {
            self.parent = nil
        }

        let subtaskDTOs = (try? container.decodeIfPresent([SubtaskDTO].self, forKey: DynamicCodingKey("subtasks"))) ?? []
        self.subtasks = subtaskDTOs.map { dto in
            LinkedSubtask(
                id: dto.id,
                key: dto.key,
                summary: dto.fields?.summary ?? "",
                issueTypeName: dto.fields?.issuetype?.name ?? "Sub-task",
                status: dto.fields?.status?.toDomain() ?? TicketStatus(name: "Unknown", category: .todo)
            )
        }

        let issueLinkDTOs = (try? container.decodeIfPresent([IssueLinkDTO].self, forKey: DynamicCodingKey("issuelinks"))) ?? []
        self.linkedIssues = issueLinkDTOs.compactMap { dto in
            let target: IssueLinkDTO.LinkedIssueRefDTO
            let relationship: String
            if let outward = dto.outwardIssue {
                target = outward
                relationship = dto.type?.outward ?? dto.type?.name ?? "relates to"
            } else if let inward = dto.inwardIssue {
                target = inward
                relationship = dto.type?.inward ?? dto.type?.name ?? "relates to"
            } else {
                return nil
            }

            return LinkedIssue(
                id: dto.id,
                relationship: relationship,
                key: target.key,
                summary: target.fields?.summary ?? "",
                issueTypeName: target.fields?.issuetype?.name ?? "Task",
                status: target.fields?.status?.toDomain() ?? TicketStatus(name: "Unknown", category: .todo),
                priorityName: target.fields?.priority?.name,
                assignee: Self.mapUser(target.fields?.assignee)
            )
        }

        if let descNode = try? container.decodeIfPresent(ADFNode.self, forKey: DynamicCodingKey("description")) {
            self.descriptionBlocks = ADFParser.parseBlocks(from: descNode, prefix: "desc")
        } else if let plainDesc = try? container.decodeIfPresent(String.self, forKey: DynamicCodingKey("description")),
                  !plainDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            self.descriptionBlocks = [.paragraph(id: "desc-plain", markdown: plainDesc)]
        } else {
            self.descriptionBlocks = []
        }

        if let envelope = try? container.decodeIfPresent(CommentEnvelopeDTO.self, forKey: DynamicCodingKey("comment")) {
            self.comments = (envelope.comments ?? []).map { $0.toDomain() }
        } else {
            self.comments = []
        }

        self.storyPoints = IssueFieldsDTO.decodeStoryPoints(from: container, decoder: decoder)
    }

    static func mapUser(_ dto: IssueFieldsDTO.AssigneeDTO?) -> Assignee? {
        guard let dto else { return nil }
        let preferredAvatar = dto.avatarUrls?["48x48"]
            ?? dto.avatarUrls?["32x32"]
            ?? dto.avatarUrls?["24x24"]
            ?? dto.avatarUrls?.values.first
        return Assignee(
            accountId: dto.accountId,
            displayName: dto.displayName,
            avatarURL: preferredAvatar.flatMap(URL.init(string:))
        )
    }
}

private struct PriorityOptionDTO: Decodable {
    let id: String
    let name: String
}

private struct AssignableUserDTO: Decodable {
    let accountId: String
    let displayName: String
    let active: Bool?
    let accountType: String?
    let avatarUrls: [String: String]?
}

private struct AutocompleteSuggestionsDTO: Decodable {
    struct Item: Decodable {
        let value: String
    }

    let results: [Item]
}

private struct DevStatusSummaryDTO: Decodable {
    struct SummaryDTO: Decodable {
        struct PullRequestSummaryDTO: Decodable {
            struct InstanceCountDTO: Decodable {
                let count: Int?
                let name: String?
            }

            let byInstanceType: [String: InstanceCountDTO]?
        }

        let pullrequest: PullRequestSummaryDTO?
    }

    let summary: SummaryDTO?
}

private struct DevStatusDetailDTO: Decodable {
    struct DetailEntryDTO: Decodable {
        struct PullRequestDTO: Decodable {
            struct AuthorDTO: Decodable {
                let name: String?
                let avatar: String?
            }

            struct BranchRefDTO: Decodable {
                let branch: String?
                let url: String?
            }

            struct ReviewerDTO: Decodable {
                let name: String?
                let approved: Bool?
            }

            let id: String?
            let name: String?
            let status: String?
            let url: String?
            let author: AuthorDTO?
            let source: BranchRefDTO?
            let destination: BranchRefDTO?
            let reviewers: [ReviewerDTO]?
            let repositoryName: String?
            let lastUpdate: String?
        }

        let pullRequests: [PullRequestDTO]?
    }

    let detail: [DetailEntryDTO]?
}

public enum JiraDateParser {
    private static let fractionalISOStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let standardISOStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private static let compactLock = NSLock()
    private static let compactFractionalFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        return f
    }()
    private static let compactStandardFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return f
    }()

    public static func parse(_ string: String) -> Date? {
        if let date = try? fractionalISOStyle.parse(string) {
            return date
        }
        if let date = try? standardISOStyle.parse(string) {
            return date
        }

        return compactLock.withLock {
            compactFractionalFormatter.date(from: string)
                ?? compactStandardFormatter.date(from: string)
        }
    }
}
