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

public struct LinkedIssue: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let relationship: String
    public let key: String
    public let summary: String
    public let issueTypeName: String
    public let status: TicketStatus
    public let priorityName: String?
    public let assignee: Assignee?

    public init(
        id: String,
        relationship: String,
        key: String,
        summary: String,
        issueTypeName: String,
        status: TicketStatus,
        priorityName: String? = nil,
        assignee: Assignee? = nil
    ) {
        self.id = id
        self.relationship = relationship
        self.key = key
        self.summary = summary
        self.issueTypeName = issueTypeName
        self.status = status
        self.priorityName = priorityName
        self.assignee = assignee
    }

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

public enum PullRequestStatus: String, Sendable, Equatable, Codable {
    case open
    case merged
    case declined
    case unknown

    public init(jiraStatus: String?) {
        switch jiraStatus?.uppercased() {
        case "OPEN":
            self = .open
        case "MERGED":
            self = .merged
        case "DECLINED", "SUPERSEDED", "CLOSED":
            self = .declined
        default:
            self = .unknown
        }
    }

    public var displayLabel: String {
        switch self {
        case .open: return "Open"
        case .merged: return "Merged"
        case .declined: return "Declined"
        case .unknown: return "PR"
        }
    }
}

public struct DevelopmentPullRequest: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let title: String
    public let status: PullRequestStatus
    public let url: URL
    public let authorName: String?
    public let authorAvatarURL: URL?
    public let repositoryName: String?
    public let sourceBranch: String?
    public let destinationBranch: String?
    public let lastUpdated: Date?
    public let approvedReviewerCount: Int
    public let totalReviewerCount: Int

    public init(
        id: String,
        title: String,
        status: PullRequestStatus,
        url: URL,
        authorName: String? = nil,
        authorAvatarURL: URL? = nil,
        repositoryName: String? = nil,
        sourceBranch: String? = nil,
        destinationBranch: String? = nil,
        lastUpdated: Date? = nil,
        approvedReviewerCount: Int = 0,
        totalReviewerCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.url = url
        self.authorName = authorName
        self.authorAvatarURL = authorAvatarURL
        self.repositoryName = repositoryName
        self.sourceBranch = sourceBranch
        self.destinationBranch = destinationBranch
        self.lastUpdated = lastUpdated
        self.approvedReviewerCount = approvedReviewerCount
        self.totalReviewerCount = totalReviewerCount
    }
}

public struct TicketComment: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let parentId: String?
    public let author: Assignee?
    public let created: Date?
    public let updated: Date?
    public let blocks: [RichBlock]

    public init(
        id: String,
        parentId: String? = nil,
        author: Assignee? = nil,
        created: Date? = nil,
        updated: Date? = nil,
        blocks: [RichBlock]
    ) {
        self.id = id
        self.parentId = parentId
        self.author = author
        self.created = created
        self.updated = updated
        self.blocks = blocks
    }

    public func updating(parentId: String?) -> TicketComment {
        TicketComment(
            id: id,
            parentId: parentId,
            author: author,
            created: created,
            updated: updated,
            blocks: blocks
        )
    }
}

/// Flattened DFS pre-order node representing a comment positioned inside its reply tree:
/// top-level roots are ordered newest-first; replies under any parent are ordered oldest-first
/// (chronologically), matching Jira Cloud's threaded comments layout.
public struct CommentThreadItem: Sendable, Equatable, Identifiable {
    public let comment: TicketComment
    public let depth: Int
    public let directReplyCount: Int

    public var id: String { comment.id }
    public var isRoot: Bool { depth == 0 }

    public init(comment: TicketComment, depth: Int, directReplyCount: Int = 0) {
        self.comment = comment
        self.depth = depth
        self.directReplyCount = directReplyCount
    }
}

public struct DynamicFieldOption: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let label: String
    public let children: [DynamicFieldOption]

    public init(id: String, label: String, children: [DynamicFieldOption] = []) {
        self.id = id
        self.label = label
        self.children = children
    }
}

public enum DynamicFieldEditKind: Sendable, Equatable, Codable {
    case singleOption(isNumericID: Bool)
    case multiOption
    case cascadingOption
    case date
    case sprint
    case user
    case number
    case text
    case richText
    case readOnly
}

public enum DynamicFieldUpdatePayload: Sendable, Equatable {
    case singleOption(option: DynamicFieldOption?, isNumericID: Bool)
    case multiOption(options: [DynamicFieldOption])
    case cascadingOption(parent: DynamicFieldOption?, child: DynamicFieldOption?)
    case date(String?)
    case sprint(Sprint?)
    case user(Assignee?)
    case number(Double?)
    case text(String?)
    case richText(String?)

    public var displayValue: DynamicFieldValue? {
        switch self {
        case .singleOption(let option, _):
            return option.map { .text($0.label) }
        case .multiOption(let options):
            return options.isEmpty ? nil : .tags(options.map(\.label))
        case .cascadingOption(let parent, let child):
            guard let parent else { return nil }
            if let child {
                return .text("\(parent.label) › \(child.label)")
            }
            return .text(parent.label)
        case .date(let iso):
            guard let iso, !iso.isEmpty else { return nil }
            return .date(iso)
        case .sprint(let sprint):
            return sprint.map { .text($0.name) }
        case .user(let assignee):
            return assignee.map { .user($0) }
        case .number(let num):
            return num.map { .text(StoryPointsFormatter.format($0)) }
        case .text(let str), .richText(let str):
            guard let trimmed = str?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return .text(trimmed)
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

public enum DynamicFieldValue: Sendable, Equatable, Codable {
    case text(String)
    case tags([String])
    case date(String)
    case user(Assignee)
    case richText([RichBlock])

    public var isRichText: Bool {
        if case .richText = self { return true }
        return false
    }
}

public struct DynamicIssueField: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let value: DynamicFieldValue?
    public let isRichTextField: Bool
    public let isSprintField: Bool
    public let editKind: DynamicFieldEditKind
    public let allowedOptions: [DynamicFieldOption]
    public let selectedOptionIDs: [String]
    public let selectedChildOptionID: String?

    public init(
        id: String,
        name: String,
        value: DynamicFieldValue?,
        isRichTextField: Bool = false,
        isSprintField: Bool = false,
        editKind: DynamicFieldEditKind = .readOnly,
        allowedOptions: [DynamicFieldOption] = [],
        selectedOptionIDs: [String] = [],
        selectedChildOptionID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.value = value
        self.isRichTextField = isRichTextField
        self.isSprintField = isSprintField
        self.editKind = editKind
        self.allowedOptions = allowedOptions
        self.selectedOptionIDs = selectedOptionIDs
        self.selectedChildOptionID = selectedChildOptionID
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, value, isRichTextField, isSprintField
        case editKind, allowedOptions, selectedOptionIDs, selectedChildOptionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.value = try c.decodeIfPresent(DynamicFieldValue.self, forKey: .value)
        self.isRichTextField = try c.decodeIfPresent(Bool.self, forKey: .isRichTextField) ?? false
        self.isSprintField = try c.decodeIfPresent(Bool.self, forKey: .isSprintField) ?? false
        self.editKind = try c.decodeIfPresent(DynamicFieldEditKind.self, forKey: .editKind) ?? .readOnly
        self.allowedOptions = try c.decodeIfPresent([DynamicFieldOption].self, forKey: .allowedOptions) ?? []
        self.selectedOptionIDs = try c.decodeIfPresent([String].self, forKey: .selectedOptionIDs) ?? []
        self.selectedChildOptionID = try c.decodeIfPresent(String.self, forKey: .selectedChildOptionID)
    }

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
            selectedOptionIDs: payload.updatedSelectedOptionIDs,
            selectedChildOptionID: payload.updatedSelectedChildOptionID
        )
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
    public let linkedIssues: [LinkedIssue]
    public let pullRequests: [DevelopmentPullRequest]
    public let descriptionBlocks: [RichBlock]
    public let comments: [TicketComment]
    public let commentsNewestFirst: [TicketComment]
    public let commentThreadItems: [CommentThreadItem]
    public let dynamicFields: [DynamicIssueField]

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
        linkedIssues: [LinkedIssue] = [],
        pullRequests: [DevelopmentPullRequest] = [],
        descriptionBlocks: [RichBlock] = [],
        comments: [TicketComment] = [],
        dynamicFields: [DynamicIssueField] = []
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
        self.linkedIssues = linkedIssues
        self.pullRequests = pullRequests
        self.descriptionBlocks = descriptionBlocks
        self.comments = comments
        self.commentsNewestFirst = Self.sortCommentsNewestFirst(comments)
        self.commentThreadItems = Self.buildCommentThreadItems(comments)
        self.dynamicFields = dynamicFields
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, summary, issueTypeName, status, priorityName, storyPoints
        case assignee, reporter, labels, created, updated, parent, subtasks, linkedIssues, pullRequests
        case descriptionBlocks, comments, dynamicFields
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.key = try c.decode(String.self, forKey: .key)
        self.summary = try c.decode(String.self, forKey: .summary)
        self.issueTypeName = try c.decode(String.self, forKey: .issueTypeName)
        self.status = try c.decode(TicketStatus.self, forKey: .status)
        self.priorityName = try c.decodeIfPresent(String.self, forKey: .priorityName)
        self.storyPoints = try c.decodeIfPresent(Double.self, forKey: .storyPoints)
        self.assignee = try c.decodeIfPresent(Assignee.self, forKey: .assignee)
        self.reporter = try c.decodeIfPresent(Assignee.self, forKey: .reporter)
        self.labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        self.created = try c.decodeIfPresent(Date.self, forKey: .created)
        self.updated = try c.decodeIfPresent(Date.self, forKey: .updated)
        self.parent = try c.decodeIfPresent(ParentReference.self, forKey: .parent)
        self.subtasks = try c.decodeIfPresent([LinkedSubtask].self, forKey: .subtasks) ?? []
        self.linkedIssues = try c.decodeIfPresent([LinkedIssue].self, forKey: .linkedIssues) ?? []
        self.pullRequests = try c.decodeIfPresent([DevelopmentPullRequest].self, forKey: .pullRequests) ?? []
        self.descriptionBlocks = try c.decodeIfPresent([RichBlock].self, forKey: .descriptionBlocks) ?? []
        let decodedComments = try c.decodeIfPresent([TicketComment].self, forKey: .comments) ?? []
        self.comments = decodedComments
        self.commentsNewestFirst = Self.sortCommentsNewestFirst(decodedComments)
        self.commentThreadItems = Self.buildCommentThreadItems(decodedComments)
        self.dynamicFields = try c.decodeIfPresent([DynamicIssueField].self, forKey: .dynamicFields) ?? []
    }

    public var formattedStoryPoints: String? {
        guard let storyPoints else { return nil }
        return StoryPointsFormatter.format(storyPoints)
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

    private static func sortCommentsNewestFirst(_ comments: [TicketComment]) -> [TicketComment] {
        guard comments.count > 1 else { return comments }
        return comments.enumerated().sorted { lhs, rhs in
            switch (lhs.element.created, rhs.element.created) {
            case let (l?, r?) where l != r:
                return l > r
            default:
                return lhs.offset > rhs.offset
            }
        }.map(\.element)
    }

    private static func buildCommentThreadItems(_ comments: [TicketComment]) -> [CommentThreadItem] {
        guard !comments.isEmpty else { return [] }
        if comments.count == 1 {
            return [CommentThreadItem(comment: comments[0], depth: 0, directReplyCount: 0)]
        }

        var indexByID: [String: Int] = Dictionary(minimumCapacity: comments.count)
        for (idx, comment) in comments.enumerated() {
            indexByID[comment.id] = idx
        }

        var childrenByParent: [String: [(offset: Int, comment: TicketComment)]] = [:]
        var roots: [(offset: Int, comment: TicketComment)] = []

        for (idx, comment) in comments.enumerated() {
            if let parentId = comment.parentId,
               !parentId.isEmpty,
               parentId != comment.id,
               indexByID[parentId] != nil
            {
                childrenByParent[parentId, default: []].append((idx, comment))
            } else {
                roots.append((idx, comment))
            }
        }

        // Top-level threads: newest first
        roots.sort { lhs, rhs in
            switch (lhs.comment.created, rhs.comment.created) {
            case let (l?, r?) where l != r:
                return l > r
            default:
                return lhs.offset > rhs.offset
            }
        }

        // Replies within a thread: oldest first (chronological conversation order)
        for parentId in childrenByParent.keys {
            childrenByParent[parentId]?.sort { lhs, rhs in
                switch (lhs.comment.created, rhs.comment.created) {
                case let (l?, r?) where l != r:
                    return l < r
                default:
                    return lhs.offset < rhs.offset
                }
            }
        }

        var result: [CommentThreadItem] = []
        result.reserveCapacity(comments.count)
        var visited: Set<String> = []
        visited.reserveCapacity(comments.count)

        func visit(_ comment: TicketComment, depth: Int) {
            guard visited.insert(comment.id).inserted else { return }
            let replies = childrenByParent[comment.id] ?? []
            result.append(
                CommentThreadItem(
                    comment: comment,
                    depth: depth,
                    directReplyCount: replies.count
                )
            )
            for reply in replies {
                visit(reply.comment, depth: depth + 1)
            }
        }

        for root in roots {
            visit(root.comment, depth: 0)
        }

        // Safety net for malformed cyclic parent references so no comment is ever dropped.
        if visited.count < comments.count {
            let unvisited = comments.enumerated()
                .filter { !visited.contains($0.element.id) }
                .sorted { lhs, rhs in
                    switch (lhs.element.created, rhs.element.created) {
                    case let (l?, r?) where l != r:
                        return l > r
                    default:
                        return lhs.offset > rhs.offset
                    }
                }
            for item in unvisited {
                visit(item.element, depth: 0)
            }
        }

        return result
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
            created: created,
            updated: updated ?? self.updated,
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
