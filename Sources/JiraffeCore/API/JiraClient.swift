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
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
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

    public init(config: JiraConfig, transport: any HTTPTransport = URLSessionHTTPTransport()) {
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

        let backlogTickets = try await fetchBacklogIssues(estimationFieldId: estimationFieldId)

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
        let fields = "summary,status,assignee,issuetype,parent,\(estimationFieldId)"
        var all: [Ticket] = []
        var startAt = 0
        let pageSize = 100

        while true {
            let data = try await getRawData(
                path: path,
                queryItems: [
                    URLQueryItem(name: "startAt", value: String(startAt)),
                    URLQueryItem(name: "maxResults", value: String(pageSize)),
                    URLQueryItem(name: "fields", value: fields)
                ]
            )
            let page = try Self.decodeIssuePage(data: data, estimationFieldId: estimationFieldId)
            all.append(contentsOf: page.tickets.filter { !$0.isSubtask })

            if page.rawCount == 0 || startAt + page.rawCount >= page.total {
                break
            }
            startAt += page.rawCount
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
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue(config.basicAuthHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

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
            let message: String?
        }
        if let parsed = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            if let messages = parsed.errorMessages, !messages.isEmpty {
                return messages.joined(separator: "; ")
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

    static func decodeIssuePage(data: Data, estimationFieldId: String) throws -> DecodedIssuePage {
        let decoder = JSONDecoder()
        decoder.userInfo[estimationFieldCodingKey] = estimationFieldId
        do {
            let dto = try decoder.decode(IssuePageDTO.self, from: data)
            return DecodedIssuePage(
                total: dto.total,
                rawCount: dto.issues.count,
                tickets: dto.issues.map { $0.toDomain() }
            )
        } catch {
            throw JiraClientError.decodingError(error.localizedDescription)
        }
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

    let summary: String
    let issueTypeName: String
    let isSubtask: Bool
    let status: TicketStatus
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

        if let statusDTO = try container.decodeIfPresent(StatusDTO.self, forKey: DynamicCodingKey("status")) {
            self.status = TicketStatus(
                name: statusDTO.name,
                category: StatusCategory(jiraKey: statusDTO.statusCategory?.key)
            )
        } else {
            self.status = TicketStatus(name: "Unknown", category: .todo)
        }

        if let assigneeDTO = try container.decodeIfPresent(AssigneeDTO.self, forKey: DynamicCodingKey("assignee")) {
            let preferredAvatar = assigneeDTO.avatarUrls?["48x48"]
                ?? assigneeDTO.avatarUrls?["32x32"]
                ?? assigneeDTO.avatarUrls?["24x24"]
                ?? assigneeDTO.avatarUrls?.values.first
            self.assignee = Assignee(
                accountId: assigneeDTO.accountId,
                displayName: assigneeDTO.displayName,
                avatarURL: preferredAvatar.flatMap(URL.init(string:))
            )
        } else {
            self.assignee = nil
        }

        let parent = try container.decodeIfPresent(ParentDTO.self, forKey: DynamicCodingKey("parent"))
        self.parentKey = parent?.key

        let fieldId = (decoder.userInfo[estimationFieldCodingKey] as? String)
            ?? JiraClient.fallbackEstimationFieldId
        let pointsKey = DynamicCodingKey(fieldId)
        if let doubleVal = try? container.decodeIfPresent(Double.self, forKey: pointsKey) {
            self.storyPoints = doubleVal
        } else if let intVal = try? container.decodeIfPresent(Int.self, forKey: pointsKey) {
            self.storyPoints = Double(intVal)
        } else if let stringVal = try? container.decodeIfPresent(String.self, forKey: pointsKey),
                  let parsed = Double(stringVal)
        {
            self.storyPoints = parsed
        } else {
            self.storyPoints = nil
        }
    }
}

public enum JiraDateParser {
    public static func parse(_ string: String) -> Date? {
        let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? fractionalStyle.parse(string) {
            return date
        }
        let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        return try? standardStyle.parse(string)
    }
}
