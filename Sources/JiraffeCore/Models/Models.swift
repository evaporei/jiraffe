import Foundation

public struct BoardSummary: Sendable, Equatable, Identifiable, Codable {
    public let id: Int
    public let name: String
    public let projectKey: String?
    public let projectName: String?

    public init(id: Int, name: String, projectKey: String? = nil, projectName: String? = nil) {
        self.id = id
        self.name = name
        self.projectKey = projectKey
        self.projectName = projectName
    }
}

public enum SprintState: String, Sendable, Equatable, Codable {
    case active
    case future
    case closed
    case unknown

    public init(raw: String) {
        self = SprintState(rawValue: raw.lowercased()) ?? .unknown
    }
}

public struct Sprint: Sendable, Equatable, Identifiable, Codable {
    public let id: Int
    public let name: String
    public let state: SprintState
    public let startDate: Date?
    public let endDate: Date?
    public let originBoardId: Int?
    public let goal: String?

    public init(
        id: Int,
        name: String,
        state: SprintState,
        startDate: Date? = nil,
        endDate: Date? = nil,
        originBoardId: Int? = nil,
        goal: String? = nil
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.startDate = startDate
        self.endDate = endDate
        self.originBoardId = originBoardId
        self.goal = goal
    }
}

public enum StatusCategory: String, Sendable, Equatable, Codable {
    case todo
    case inProgress
    case done

    public init(jiraKey: String?) {
        switch jiraKey?.lowercased() {
        case "done":
            self = .done
        case "indeterminate":
            self = .inProgress
        default:
            self = .todo
        }
    }
}

public struct TicketStatus: Sendable, Equatable, Codable {
    public let name: String
    public let category: StatusCategory

    public init(name: String, category: StatusCategory) {
        self.name = name
        self.category = category
    }

    public var isBlocked: Bool {
        name.localizedCaseInsensitiveContains("blocked")
    }
}

public struct Assignee: Sendable, Equatable, Codable {
    public let accountId: String?
    public let displayName: String
    public let avatarURL: URL?

    public init(accountId: String? = nil, displayName: String, avatarURL: URL? = nil) {
        self.accountId = accountId
        self.displayName = displayName
        self.avatarURL = avatarURL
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

public struct Ticket: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let key: String
    public let summary: String
    public let issueTypeName: String
    public let isSubtask: Bool
    public let status: TicketStatus
    public let priorityName: String?
    public let storyPoints: Double?
    public let assignee: Assignee?
    public let parentKey: String?

    public init(
        id: String,
        key: String,
        summary: String,
        issueTypeName: String,
        isSubtask: Bool = false,
        status: TicketStatus,
        priorityName: String? = nil,
        storyPoints: Double? = nil,
        assignee: Assignee? = nil,
        parentKey: String? = nil
    ) {
        self.id = id
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.isSubtask = isSubtask
        self.status = status
        self.priorityName = priorityName
        self.storyPoints = storyPoints
        self.assignee = assignee
        self.parentKey = parentKey
    }

    public var formattedStoryPoints: String? {
        guard let storyPoints else { return nil }
        return StoryPointsFormatter.format(storyPoints)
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

public struct JiraTransitionField: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let isRequired: Bool
    public let isSprintField: Bool
    public let isRichTextField: Bool
    public let editKind: DynamicFieldEditKind
    public let allowedOptions: [DynamicFieldOption]
    public let defaultOptionIDs: [String]
    public let defaultChildOptionID: String?
    public let defaultText: String?

    public init(
        id: String,
        name: String,
        isRequired: Bool = false,
        isSprintField: Bool = false,
        isRichTextField: Bool = false,
        editKind: DynamicFieldEditKind = .readOnly,
        allowedOptions: [DynamicFieldOption] = [],
        defaultOptionIDs: [String] = [],
        defaultChildOptionID: String? = nil,
        defaultText: String? = nil
    ) {
        self.id = id
        self.name = name
        self.isRequired = isRequired
        self.isSprintField = isSprintField
        self.isRichTextField = isRichTextField
        self.editKind = editKind
        self.allowedOptions = allowedOptions
        self.defaultOptionIDs = defaultOptionIDs
        self.defaultChildOptionID = defaultChildOptionID
        self.defaultText = defaultText
    }
}

public struct JiraTransition: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let toStatus: TicketStatus
    public let hasScreen: Bool
    public let fields: [JiraTransitionField]

    public init(
        id: String,
        name: String,
        toStatus: TicketStatus,
        hasScreen: Bool = false,
        fields: [JiraTransitionField] = []
    ) {
        self.id = id
        self.name = name
        self.toStatus = toStatus
        self.hasScreen = hasScreen
        self.fields = fields
    }

    /// True when Jira expects a transition modal (either `hasScreen` with fields or any required field).
    public var requiresPrompt: Bool {
        (hasScreen && !fields.isEmpty) || fields.contains(where: \.isRequired)
    }
}

public struct JiraPriorityOption: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static let defaultFallbacks: [JiraPriorityOption] = [
        JiraPriorityOption(id: "2", name: "Critical"),
        JiraPriorityOption(id: "10100", name: "High"),
        JiraPriorityOption(id: "10001", name: "Medium"),
        JiraPriorityOption(id: "10101", name: "Low"),
        JiraPriorityOption(id: "10200", name: "None")
    ]
}

public enum StoryPointsFormatter {
    public static func format(_ points: Double) -> String {
        if points.rounded() == points {
            return String(Int(points))
        }
        var formatted = String(format: "%.2f", points)
        while formatted.last == "0" {
            formatted.removeLast()
        }
        if formatted.last == "." {
            formatted.removeLast()
        }
        return formatted
    }
}

/// Thread-safe, zero-allocation cached `yyyy-MM-dd` ISO date parser/formatter shared across views & models.
public enum ISO8601DateOnlyFormatter {
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func date(from isoDate: String) -> Date? {
        lock.withLock { formatter.date(from: isoDate) }
    }

    public static func string(from date: Date) -> String {
        lock.withLock { formatter.string(from: date) }
    }

    public static func displayString(from isoDate: String) -> String {
        if let parsed = date(from: isoDate) {
            return parsed.formatted(date: .abbreviated, time: .omitted)
        }
        return isoDate
    }
}

public struct PointsSummary: Sendable, Equatable {
    public let todo: Double
    public let inProgress: Double
    public let done: Double

    public var total: Double {
        todo + inProgress + done
    }

    public init(todo: Double = 0, inProgress: Double = 0, done: Double = 0) {
        self.todo = todo
        self.inProgress = inProgress
        self.done = done
    }
}

public enum BacklogSectionKind: Sendable, Equatable, Codable {
    case sprint(Sprint)
    case backlog
}

public struct BacklogSection: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let kind: BacklogSectionKind
    public let tickets: [Ticket]
    public let isExternalSprint: Bool
    public let pointsSummary: PointsSummary

    private enum CodingKeys: String, CodingKey {
        case id, kind, tickets, isExternalSprint
    }

    public init(kind: BacklogSectionKind, tickets: [Ticket], boardId: Int) {
        self.kind = kind
        self.tickets = tickets
        self.pointsSummary = Self.computePointsSummary(for: tickets)
        switch kind {
        case .sprint(let sprint):
            self.id = "sprint-\(sprint.id)"
            if let origin = sprint.originBoardId {
                self.isExternalSprint = origin != boardId
            } else {
                self.isExternalSprint = false
            }
        case .backlog:
            self.id = "backlog"
            self.isExternalSprint = false
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.kind = try c.decode(BacklogSectionKind.self, forKey: .kind)
        self.tickets = try c.decode([Ticket].self, forKey: .tickets)
        self.isExternalSprint = try c.decode(Bool.self, forKey: .isExternalSprint)
        self.pointsSummary = Self.computePointsSummary(for: self.tickets)
    }

    public var title: String {
        switch kind {
        case .sprint(let sprint):
            return sprint.name
        case .backlog:
            return "Backlog"
        }
    }

    public var sprint: Sprint? {
        if case .sprint(let sprint) = kind {
            return sprint
        }
        return nil
    }

    public var isActiveSprint: Bool {
        sprint?.state == .active
    }

    public var isBacklog: Bool {
        if case .backlog = kind { return true }
        return false
    }

    private static func computePointsSummary(for tickets: [Ticket]) -> PointsSummary {
        var todo = 0.0
        var inProgress = 0.0
        var done = 0.0
        for ticket in tickets {
            guard let pts = ticket.storyPoints else { continue }
            switch ticket.status.category {
            case .todo:
                todo += pts
            case .inProgress:
                inProgress += pts
            case .done:
                done += pts
            }
        }
        return PointsSummary(todo: todo, inProgress: inProgress, done: done)
    }
}

public struct BoardSnapshot: Sendable, Equatable, Codable {
    public let board: BoardSummary
    public let estimationFieldId: String
    public let sections: [BacklogSection]
    public let fetchedAt: Date

    public init(
        board: BoardSummary,
        estimationFieldId: String,
        sections: [BacklogSection],
        fetchedAt: Date = Date()
    ) {
        self.board = board
        self.estimationFieldId = estimationFieldId
        self.sections = sections
        self.fetchedAt = fetchedAt
    }

    public var totalIssueCount: Int {
        sections.reduce(0) { $0 + $1.tickets.count }
    }
}
