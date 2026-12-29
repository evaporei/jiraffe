import Foundation

public enum TempoClientError: Error, LocalizedError, Sendable, Equatable {
    case missingToken
    case unauthorized
    case httpError(statusCode: Int, message: String)
    case decodingError(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            return "No Tempo API token configured. Add TEMPO_API_TOKEN to your local .env or enter it in Settings."
        case .unauthorized:
            return "Tempo rejected the API token (HTTP 401/403). Check TEMPO_API_TOKEN in Settings or .env."
        case .httpError(let code, let message):
            if message.isEmpty {
                return "Tempo returned HTTP \(code)."
            }
            return "Tempo returned HTTP \(code): \(message)"
        case .decodingError(let detail):
            return "Failed to parse Tempo response: \(detail)"
        case .networkError(let detail):
            return "Network error contacting Tempo: \(detail)"
        }
    }
}

public struct TempoClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.tempo.io")!

    public let apiToken: String
    public let baseURL: URL
    private let transport: any HTTPTransport

    public init(
        apiToken: String,
        baseURL: URL = TempoClient.defaultBaseURL,
        transport: any HTTPTransport = URLSessionHTTPTransport.shared
    ) {
        self.apiToken = apiToken
        self.baseURL = baseURL
        self.transport = transport
    }

    public func fetchWorklogs(
        accountId: String,
        from startDate: String,
        to endDate: String
    ) async throws -> [TempoWorklog] {
        guard !apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TempoClientError.missingToken
        }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/4/worklogs/user/\(accountId)"
        components?.queryItems = [
            URLQueryItem(name: "from", value: startDate),
            URLQueryItem(name: "to", value: endDate),
            URLQueryItem(name: "limit", value: "1000")
        ]

        var nextURL = components?.url
        var allWorklogs: [TempoWorklog] = []
        var visitedPages = 0

        while let url = nextURL, visitedPages < 20 {
            visitedPages += 1
            let page: TempoWorklogsPageDTO = try await get(url: url)
            for item in page.results {
                allWorklogs.append(
                    TempoWorklog(
                        id: item.tempoWorklogId,
                        issueId: item.issue.id,
                        issue: nil,
                        startDate: item.startDate,
                        startTimeSeconds: TempoDurationFormatter.parseStartTimeSeconds(item.startTime),
                        timeSpentSeconds: item.timeSpentSeconds,
                        billableSeconds: item.billableSeconds,
                        description: item.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    )
                )
            }

            if let nextString = page.metadata?.next,
               let candidate = URL(string: nextString),
               JiraConfig.isSecureBaseURL(candidate),
               candidate.host?.lowercased() == baseURL.host?.lowercased()
            {
                nextURL = candidate
            } else {
                nextURL = nil
            }
        }

        return allWorklogs
    }

    public func fetchUserSchedule(
        accountId: String,
        from startDate: String,
        to endDate: String
    ) async throws -> [String: TempoDaySchedule] {
        guard !apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TempoClientError.missingToken
        }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/4/user-schedule/\(accountId)"
        components?.queryItems = [
            URLQueryItem(name: "from", value: startDate),
            URLQueryItem(name: "to", value: endDate)
        ]

        guard let url = components?.url else {
            return [:]
        }

        let response: TempoScheduleResponseDTO = try await get(url: url)
        var byDate: [String: TempoDaySchedule] = [:]
        for item in response.results {
            byDate[item.date] = TempoDaySchedule(
                date: item.date,
                requiredSeconds: item.requiredSeconds,
                dayType: item.type ?? "WORKING_DAY"
            )
        }
        return byDate
    }

    public func createWorklog(
        authorAccountId: String,
        issueId: Int,
        startDate: String,
        startTimeSeconds: Int,
        timeSpentSeconds: Int,
        description: String? = nil
    ) async throws -> TempoWorklog {
        guard !apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TempoClientError.missingToken
        }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/4/worklogs"
        guard let url = components?.url else {
            throw TempoClientError.networkError("Failed to construct Tempo worklog URL.")
        }

        struct CreateWorklogPayload: Encodable {
            let authorAccountId: String
            let issueId: Int
            let startDate: String
            let startTime: String
            let timeSpentSeconds: Int
            let billableSeconds: Int
            let description: String?
        }

        let trimmedDesc = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = CreateWorklogPayload(
            authorAccountId: authorAccountId,
            issueId: issueId,
            startDate: startDate,
            startTime: TempoDurationFormatter.formatClockForAPI(secondsFromMidnight: startTimeSeconds),
            timeSpentSeconds: max(60, timeSpentSeconds),
            billableSeconds: max(60, timeSpentSeconds),
            description: (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil
        )

        let body = try JSONEncoder().encode(payload)
        let created: TempoWorklogsPageDTO.WorklogDTO = try await send(
            method: "POST",
            url: url,
            body: body
        )

        return TempoWorklog(
            id: created.tempoWorklogId,
            issueId: created.issue.id,
            issue: nil,
            startDate: created.startDate,
            startTimeSeconds: TempoDurationFormatter.parseStartTimeSeconds(created.startTime),
            timeSpentSeconds: created.timeSpentSeconds,
            billableSeconds: created.billableSeconds,
            description: created.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        )
    }

    public func updateWorklog(
        id: Int,
        authorAccountId: String,
        issueId: Int,
        startDate: String,
        startTimeSeconds: Int,
        timeSpentSeconds: Int,
        description: String? = nil
    ) async throws -> TempoWorklog {
        guard !apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TempoClientError.missingToken
        }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/4/worklogs/\(id)"
        guard let url = components?.url else {
            throw TempoClientError.networkError("Failed to construct Tempo worklog URL.")
        }

        struct UpdateWorklogPayload: Encodable {
            let authorAccountId: String
            let issueId: Int
            let startDate: String
            let startTime: String
            let timeSpentSeconds: Int
            let billableSeconds: Int
            let description: String?
        }

        let trimmedDesc = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = UpdateWorklogPayload(
            authorAccountId: authorAccountId,
            issueId: issueId,
            startDate: startDate,
            startTime: TempoDurationFormatter.formatClockForAPI(secondsFromMidnight: startTimeSeconds),
            timeSpentSeconds: max(60, timeSpentSeconds),
            billableSeconds: max(60, timeSpentSeconds),
            description: (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil
        )

        let body = try JSONEncoder().encode(payload)
        let updated: TempoWorklogsPageDTO.WorklogDTO = try await send(
            method: "PUT",
            url: url,
            body: body
        )

        return TempoWorklog(
            id: updated.tempoWorklogId,
            issueId: updated.issue.id,
            issue: nil,
            startDate: updated.startDate,
            startTimeSeconds: TempoDurationFormatter.parseStartTimeSeconds(updated.startTime),
            timeSpentSeconds: updated.timeSpentSeconds,
            billableSeconds: updated.billableSeconds,
            description: updated.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        )
    }

    public func deleteWorklog(id: Int) async throws {
        guard !apiToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TempoClientError.missingToken
        }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/4/worklogs/\(id)"
        guard let url = components?.url else {
            throw TempoClientError.networkError("Failed to construct Tempo worklog URL.")
        }

        try await sendEmpty(method: "DELETE", url: url)
    }

    // MARK: - HTTP Helpers

    private func get<T: Decodable>(url: URL) async throws -> T {
        try await send(method: "GET", url: url, body: nil)
    }

    private func send<T: Decodable>(method: String, url: URL, body: Data?) async throws -> T {
        let data = try await sendRaw(method: method, url: url, body: body)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TempoClientError.decodingError(error.localizedDescription)
        }
    }

    private func sendEmpty(method: String, url: URL) async throws {
        _ = try await sendRaw(method: method, url: url, body: nil)
    }

    private func sendRaw(method: String, url: URL, body: Data?) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, http): (Data, HTTPURLResponse)
        do {
            (data, http) = try await transport.data(for: request)
        } catch let error as JiraClientError {
            throw TempoClientError.networkError(error.localizedDescription)
        } catch {
            throw TempoClientError.networkError(error.localizedDescription)
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            throw TempoClientError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            let bodySnippet = String(data: data.prefix(300), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw TempoClientError.httpError(statusCode: http.statusCode, message: bodySnippet)
        }

        return data
    }
}

// MARK: - Tempo API v4 DTOs

private struct TempoWorklogsPageDTO: Decodable {
    struct Metadata: Decodable {
        let next: String?
    }

    struct WorklogDTO: Decodable {
        struct IssueRef: Decodable {
            let id: Int
        }

        let tempoWorklogId: Int
        let issue: IssueRef
        let timeSpentSeconds: Int
        let billableSeconds: Int?
        let startDate: String
        let startTime: String?
        let description: String?
    }

    let metadata: Metadata?
    let results: [WorklogDTO]
}

private struct TempoScheduleResponseDTO: Decodable {
    struct DayDTO: Decodable {
        let date: String
        let requiredSeconds: Int
        let type: String?
    }

    let results: [DayDTO]
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
