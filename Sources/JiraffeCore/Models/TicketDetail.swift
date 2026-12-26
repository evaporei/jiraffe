import Foundation

public struct ParentReference: Sendable, Equatable, Codable {
    public let key: String
    public let summary: String?
    public let issueTypeName: String?

    public init(key: String, summary: String? = nil, issueTypeName: String? = nil) {
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
    }
}

public struct LinkedSubtask: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let key: String
    public let summary: String
    public let issueTypeName: String
    public let status: TicketStatus

    public init(
        id: String,
        key: String,
        summary: String,
        issueTypeName: String,
        status: TicketStatus
    ) {
        self.id = id
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.status = status
    }
}

public struct TicketComment: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let author: Assignee?
    public let created: Date?
    public let updated: Date?
    public let blocks: [RichBlock]

    public init(
        id: String,
        author: Assignee? = nil,
        created: Date? = nil,
        updated: Date? = nil,
        blocks: [RichBlock]
    ) {
        self.id = id
        self.author = author
        self.created = created
        self.updated = updated
        self.blocks = blocks
    }
}

public struct TicketDetail: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let key: String
    public let summary: String
    public let issueTypeName: String
    public let status: TicketStatus
    public let priorityName: String?
    public let storyPoints: Double?
    public let assignee: Assignee?
    public let reporter: Assignee?
    public let labels: [String]
    public let created: Date?
    public let updated: Date?
    public let parent: ParentReference?
    public let subtasks: [LinkedSubtask]
    public let descriptionBlocks: [RichBlock]
    public let comments: [TicketComment]

    public init(
        id: String,
        key: String,
        summary: String,
        issueTypeName: String,
        status: TicketStatus,
        priorityName: String? = nil,
        storyPoints: Double? = nil,
        assignee: Assignee? = nil,
        reporter: Assignee? = nil,
        labels: [String] = [],
        created: Date? = nil,
        updated: Date? = nil,
        parent: ParentReference? = nil,
        subtasks: [LinkedSubtask] = [],
        descriptionBlocks: [RichBlock] = [],
        comments: [TicketComment] = []
    ) {
        self.id = id
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.status = status
        self.priorityName = priorityName
        self.storyPoints = storyPoints
        self.assignee = assignee
        self.reporter = reporter
        self.labels = labels
        self.created = created
        self.updated = updated
        self.parent = parent
        self.subtasks = subtasks
        self.descriptionBlocks = descriptionBlocks
        self.comments = comments
    }

    public var formattedStoryPoints: String? {
        guard let storyPoints else { return nil }
        return StoryPointsFormatter.format(storyPoints)
    }
}
