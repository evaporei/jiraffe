import Foundation

public enum RichBlock: Sendable, Equatable, Hashable, Identifiable, Codable {
    case heading(id: String, level: Int, markdown: String)
    case paragraph(id: String, markdown: String)
    case bulletList(id: String, items: [String])
    case orderedList(id: String, items: [String])
    case codeBlock(id: String, language: String?, code: String)
    case blockquote(id: String, markdown: String)
    case panel(id: String, panelType: String, blocks: [RichBlock])
    case rule(id: String)
    case table(id: String, rows: [[String]])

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

public enum ADFParser {
    private static let sharedDecoder = JSONDecoder()
    private static let bareURLRegex = try! NSRegularExpression(
        pattern: #"(`[^`]+`|\[[^\]]*\]\([^)]+\)|<https?://[^>]+>|https?://[^\s<>\)\]]+)"#
    )

    public static func parseDocument(from jsonData: Data) -> [RichBlock] {
        guard let root = try? sharedDecoder.decode(ADFNode.self, from: jsonData) else {
            return []
        }
        return parseBlocks(from: root)
    }

    /// Parses an ADF document directly from an untyped JSON dictionary without re-serializing to `Data`.
    public static func parseBlocks(from dictionary: [String: Any]) -> [RichBlock] {
        guard let root = ADFNode(dictionary: dictionary) else {
            return []
        }
        return parseBlocks(from: root)
    }

    static func parseBlocks(from node: ADFNode, prefix: String = "b") -> [RichBlock] {
        let children = node.content ?? []
        var blocks: [RichBlock] = []
        blocks.reserveCapacity(children.count)

        for (index, child) in children.enumerated() {
            let blockID = "\(prefix)-\(index)"
            switch child.type {
            case "heading":
                let level = child.attrs?.level ?? 3
                let text = renderInline(child.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    blocks.append(.heading(id: blockID, level: level, markdown: text))
                }

            case "paragraph":
                let text = renderInline(child.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    blocks.append(.paragraph(id: blockID, markdown: text))
                }

            case "bulletList":
                let items = extractListItems(child)
                if !items.isEmpty {
                    blocks.append(.bulletList(id: blockID, items: items))
                }

            case "orderedList":
                let items = extractListItems(child)
                if !items.isEmpty {
                    blocks.append(.orderedList(id: blockID, items: items))
                }

            case "codeBlock":
                let code = extractPlainText(child.content ?? [])
                blocks.append(.codeBlock(id: blockID, language: child.attrs?.language, code: code))

            case "blockquote":
                let inner = (child.content ?? [])
                    .map { renderInline($0.content ?? []) }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
                if !inner.isEmpty {
                    blocks.append(.blockquote(id: blockID, markdown: inner))
                }

            case "panel":
                let panelType = child.attrs?.panelType ?? "info"
                let nested = parseBlocks(from: child, prefix: blockID)
                if !nested.isEmpty {
                    blocks.append(.panel(id: blockID, panelType: panelType, blocks: nested))
                }

            case "rule":
                blocks.append(.rule(id: blockID))

            case "table":
                let rows = extractTableRows(child)
                if !rows.isEmpty {
                    blocks.append(.table(id: blockID, rows: rows))
                }

            case "expand", "nestedExpand":
                let nested = parseBlocks(from: child, prefix: blockID)
                blocks.append(contentsOf: nested)

            case "mediaSingle", "mediaGroup":
                blocks.append(.paragraph(id: blockID, markdown: "_[Attachment / Media]_"))

            case "blockCard", "embedCard":
                if let url = child.attrs?.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                    blocks.append(
                        .paragraph(
                            id: blockID,
                            markdown: "[\(shortLinkLabel(url))](\(escapeLinkDestination(url)))"
                        )
                    )
                }

            default:
                let fallback = renderInline(child.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines)
                if !fallback.isEmpty {
                    blocks.append(.paragraph(id: blockID, markdown: fallback))
                }
            }
        }
        return blocks
    }

    private static func extractListItems(_ listNode: ADFNode, depth: Int = 0) -> [String] {
        var results: [String] = []
        for item in listNode.content ?? [] where item.type == "listItem" {
            var itemParts: [String] = []
            for child in item.content ?? [] {
                switch child.type {
                case "paragraph":
                    let text = renderInline(child.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { itemParts.append(text) }
                case "bulletList", "orderedList":
                    let nested = extractListItems(child, depth: depth + 1)
                    let indent = String(repeating: "  ", count: depth + 1)
                    itemParts.append(contentsOf: nested.map { "\(indent)• \($0)" })
                case "codeBlock":
                    let code = extractPlainText(child.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !code.isEmpty { itemParts.append("`\(code)`") }
                default:
                    let text = renderInline(child.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { itemParts.append(text) }
                }
            }
            let joined = itemParts.joined(separator: "\n")
            if !joined.isEmpty {
                results.append(joined)
            }
        }
        return results
    }

    private static func extractTableRows(_ tableNode: ADFNode) -> [[String]] {
        var rows: [[String]] = []
        for rowNode in tableNode.content ?? [] where rowNode.type == "tableRow" {
            var cells: [String] = []
            for cellNode in rowNode.content ?? []
                where cellNode.type == "tableCell" || cellNode.type == "tableHeader"
            {
                let cellText = (cellNode.content ?? [])
                    .map { renderInline($0.content ?? []).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                cells.append(cellText)
            }
            if !cells.isEmpty {
                rows.append(cells)
            }
        }
        return rows
    }

    private static func extractPlainText(_ nodes: [ADFNode]) -> String {
        nodes.map { node in
            switch node.type {
            case "text":
                return node.text ?? ""
            case "hardBreak":
                return "\n"
            default:
                return extractPlainText(node.content ?? [])
            }
        }.joined()
    }

    private static func renderInline(_ nodes: [ADFNode]) -> String {
        nodes.map { node in
            switch node.type {
            case "text":
                return applyMarks(node.text ?? "", marks: node.marks ?? [])
            case "hardBreak":
                return "\n"
            case "mention":
                let name = node.attrs?.text ?? "@user"
                return "**\(name)**"
            case "emoji":
                return node.attrs?.text ?? node.attrs?.shortName ?? ""
            case "inlineCard":
                if let url = node.attrs?.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                    return "[\(shortLinkLabel(url))](\(escapeLinkDestination(url)))"
                }
                return ""
            case "status":
                if let label = node.attrs?.text {
                    return "`\(label.uppercased())`"
                }
                return ""
            case "date":
                if let ts = node.attrs?.timestamp, let ms = Double(ts) {
                    let date = Date(timeIntervalSince1970: ms / 1000.0)
                    return date.formatted(date: .abbreviated, time: .omitted)
                }
                return ""
            default:
                if let children = node.content, !children.isEmpty {
                    return renderInline(children)
                }
                return node.text ?? ""
            }
        }.joined()
    }

    private static func applyMarks(_ rawText: String, marks: [ADFMark]) -> String {
        guard !marks.isEmpty, !rawText.isEmpty else { return rawText }
        var text = rawText

        // Preserve leading/trailing whitespace outside markdown markers so `**bold** ` renders cleanly.
        let leadingSpaces = String(text.prefix(while: { $0 == " " }))
        let trailingSpaces = String(text.reversed().prefix(while: { $0 == " " }).reversed())
        let core = String(text.dropFirst(leadingSpaces.count).dropLast(trailingSpaces.count))
        guard !core.isEmpty else { return rawText }

        var wrapped = core
        var linkHref: String?

        for mark in marks {
            switch mark.type {
            case "code":
                wrapped = "`\(wrapped)`"
            case "strong":
                wrapped = "**\(wrapped)**"
            case "em":
                wrapped = "*\(wrapped)*"
            case "strike":
                wrapped = "~~\(wrapped)~~"
            case "link":
                linkHref = mark.attrs?.href
            default:
                break
            }
        }

        if let linkHref, !linkHref.isEmpty {
            let trimmedHref = linkHref.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayLabel: String
            if wrapped == trimmedHref,
               let target = TicketKeyParser.extractLinkTarget(from: trimmedHref)
            {
                displayLabel = target.commentID != nil ? "\(target.ticketKey) (comment)" : target.ticketKey
            } else {
                displayLabel = escapeLinkLabel(wrapped)
            }
            wrapped = "[\(displayLabel)](\(escapeLinkDestination(trimmedHref)))"
        }

        text = "\(leadingSpaces)\(wrapped)\(trailingSpaces)"
        return text
    }

    private static func shortLinkLabel(_ urlString: String) -> String {
        if let target = TicketKeyParser.extractLinkTarget(from: urlString) {
            return target.commentID != nil ? "\(target.ticketKey) (comment)" : target.ticketKey
        }
        guard let url = URL(string: urlString) else { return urlString }
        let last = url.lastPathComponent
        if !last.isEmpty && last != "/" {
            return escapeLinkLabel(last)
        }
        return escapeLinkLabel(url.host ?? urlString)
    }

    private static func escapeLinkLabel(_ label: String) -> String {
        label
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }

    private static func escapeLinkDestination(_ urlString: String) -> String {
        urlString
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    /// Wraps bare `http(s)://...` URLs in Markdown links while leaving existing Markdown links,
    /// inline code spans, and angle-bracket autolinks untouched.
    public static func linkifyBareURLs(_ markdown: String) -> String {
        guard markdown.contains("http://") || markdown.contains("https://") else { return markdown }
        let nsText = markdown as NSString
        let matches = Self.bareURLRegex.matches(in: markdown, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return markdown }

        var output = ""
        output.reserveCapacity(markdown.count + 32)
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                output += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let token = nsText.substring(with: match.range)
            if token.hasPrefix("http://") || token.hasPrefix("https://") {
                var cleanURL = token
                var trailing = ""
                while let last = cleanURL.last, ".,;:!?".contains(last) {
                    trailing.insert(last, at: trailing.startIndex)
                    cleanURL.removeLast()
                }
                if !cleanURL.isEmpty {
                    let label: String
                    if let target = TicketKeyParser.extractLinkTarget(from: cleanURL) {
                        label = target.commentID != nil ? "\(target.ticketKey) (comment)" : target.ticketKey
                    } else {
                        label = escapeLinkLabel(cleanURL)
                    }
                    output += "[\(label)](\(escapeLinkDestination(cleanURL)))\(trailing)"
                } else {
                    output += token
                }
            } else {
                output += token
            }
            cursor = match.range.location + match.range.length
        }

        if cursor < nsText.length {
            output += nsText.substring(from: cursor)
        }
        return output
    }
}

struct ADFNode: Decodable, Sendable {
    struct Attrs: Decodable, Sendable {
        let level: Int?
        let language: String?
        let panelType: String?
        let text: String?
        let shortName: String?
        let url: String?
        let timestamp: String?

        init?(dictionary: [String: Any]?) {
            guard let dictionary else { return nil }
            let levelVal: Int?
            if let i = dictionary["level"] as? Int {
                levelVal = i
            } else if let n = dictionary["level"] as? NSNumber {
                levelVal = n.intValue
            } else {
                levelVal = nil
            }
            self.level = levelVal
            self.language = dictionary["language"] as? String
            self.panelType = dictionary["panelType"] as? String
            self.text = dictionary["text"] as? String
            self.shortName = dictionary["shortName"] as? String
            self.url = dictionary["url"] as? String
            if let ts = dictionary["timestamp"] as? String {
                self.timestamp = ts
            } else if let n = dictionary["timestamp"] as? NSNumber {
                self.timestamp = n.stringValue
            } else {
                self.timestamp = nil
            }
        }
    }

    let type: String
    let text: String?
    let attrs: Attrs?
    let marks: [ADFMark]?
    let content: [ADFNode]?

    init?(dictionary: [String: Any]) {
        guard let type = dictionary["type"] as? String else { return nil }
        self.type = type
        self.text = dictionary["text"] as? String
        self.attrs = Attrs(dictionary: dictionary["attrs"] as? [String: Any])
        if let rawMarks = dictionary["marks"] as? [[String: Any]] {
            self.marks = rawMarks.compactMap(ADFMark.init(dictionary:))
        } else {
            self.marks = nil
        }
        if let rawContent = dictionary["content"] as? [[String: Any]] {
            self.content = rawContent.compactMap(ADFNode.init(dictionary:))
        } else {
            self.content = nil
        }
    }
}

struct ADFMark: Decodable, Sendable {
    struct Attrs: Decodable, Sendable {
        let href: String?

        init?(dictionary: [String: Any]?) {
            guard let dictionary else { return nil }
            self.href = dictionary["href"] as? String
        }
    }

    let type: String
    let attrs: Attrs?

    init?(dictionary: [String: Any]) {
        guard let type = dictionary["type"] as? String else { return nil }
        self.type = type
        self.attrs = Attrs(dictionary: dictionary["attrs"] as? [String: Any])
    }
}

public enum ADFBuilder {
    /// Builds a valid Jira Cloud Atlassian Document Format (ADF v1) dictionary from plain text / lightweight Markdown.
    /// When `mentions` (`displayName -> accountId`) is provided, `@DisplayName` tokens outside code spans and links
    /// are emitted as real Jira Cloud ADF `mention` nodes so Jira renders mention pills and notifies the user.
    public static func documentObject(
        from rawText: String,
        mentions: [String: String] = [:]
    ) -> [String: Any] {
        let sortedMentions: [(displayName: String, accountId: String)] = mentions
            .compactMap { key, value in
                let name = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !id.isEmpty else { return nil }
                return (name, id)
            }
            .sorted { $0.displayName.count > $1.displayName.count }
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let lines = normalized.components(separatedBy: "\n")
        var contentNodes: [[String: Any]] = []
        var idx = 0

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Skip blank separator lines
            if trimmed.isEmpty {
                idx += 1
                continue
            }

            // Fenced code block ```lang
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                idx += 1
                var codeLines: [String] = []
                while idx < lines.count && !lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                if idx < lines.count {
                    idx += 1 // consume closing ```
                }
                var node: [String: Any] = [
                    "type": "codeBlock",
                    "content": [
                        ["type": "text", "text": codeLines.joined(separator: "\n")]
                    ]
                ]
                if !lang.isEmpty {
                    node["attrs"] = ["language": lang]
                }
                contentNodes.append(node)
                continue
            }

            // Heading (# .. ######)
            if let (level, headingText) = parseHeadingLine(trimmed) {
                contentNodes.append([
                    "type": "heading",
                    "attrs": ["level": level],
                    "content": parseInlineNodes(headingText, mentions: sortedMentions)
                ])
                idx += 1
                continue
            }

            // Horizontal rule (---)
            if trimmed == "---" || trimmed == "***" {
                contentNodes.append(["type": "rule"])
                idx += 1
                continue
            }

            // Blockquote (> ...)
            if trimmed.hasPrefix("> ") {
                var quoteLines: [String] = []
                while idx < lines.count {
                    let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix("> ") else { break }
                    quoteLines.append(String(candidate.dropFirst(2)))
                    idx += 1
                }
                var inline: [[String: Any]] = []
                for (qIdx, qLine) in quoteLines.enumerated() {
                    if qIdx > 0 { inline.append(["type": "hardBreak"]) }
                    inline.append(contentsOf: parseInlineNodes(qLine, mentions: sortedMentions))
                }
                contentNodes.append([
                    "type": "blockquote",
                    "content": [["type": "paragraph", "content": inline]]
                ])
                continue
            }

            // Ordered list (1. item)
            if let firstOrdered = parseOrderedListLine(trimmed) {
                var listItems: [[String: Any]] = []
                var currentItem: String? = firstOrdered
                while idx < lines.count, let itemText = currentItem {
                    listItems.append([
                        "type": "listItem",
                        "content": [[
                            "type": "paragraph",
                            "content": parseInlineNodes(itemText, mentions: sortedMentions)
                        ]]
                    ])
                    idx += 1
                    if idx < lines.count {
                        currentItem = parseOrderedListLine(lines[idx].trimmingCharacters(in: .whitespaces))
                    } else {
                        currentItem = nil
                    }
                }
                contentNodes.append([
                    "type": "orderedList",
                    "content": listItems
                ])
                continue
            }

            // Bullet list (- item or * item)
            if isBulletLine(trimmed) {
                var listItems: [[String: Any]] = []
                while idx < lines.count {
                    let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard isBulletLine(candidate) else { break }
                    let itemText = String(candidate.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    listItems.append([
                        "type": "listItem",
                        "content": [
                            [
                                "type": "paragraph",
                                "content": parseInlineNodes(itemText, mentions: sortedMentions)
                            ]
                        ]
                    ])
                    idx += 1
                }
                contentNodes.append([
                    "type": "bulletList",
                    "content": listItems
                ])
                continue
            }

            // Regular paragraph (group consecutive non-empty, non-block lines with hardBreak)
            var paragraphLines: [String] = []
            while idx < lines.count {
                let current = lines[idx]
                let currentTrimmed = current.trimmingCharacters(in: .whitespaces)
                if currentTrimmed.isEmpty
                    || currentTrimmed.hasPrefix("```")
                    || isBulletLine(currentTrimmed)
                    || parseHeadingLine(currentTrimmed) != nil
                    || parseOrderedListLine(currentTrimmed) != nil
                    || currentTrimmed.hasPrefix("> ")
                    || currentTrimmed == "---"
                    || currentTrimmed == "***"
                {
                    break
                }
                paragraphLines.append(current)
                idx += 1
            }

            var inlineContent: [[String: Any]] = []
            for (lineIndex, pLine) in paragraphLines.enumerated() {
                if lineIndex > 0 {
                    inlineContent.append(["type": "hardBreak"])
                }
                inlineContent.append(contentsOf: parseInlineNodes(pLine, mentions: sortedMentions))
            }
            if !inlineContent.isEmpty {
                contentNodes.append([
                    "type": "paragraph",
                    "content": inlineContent
                ])
            }
        }

        if contentNodes.isEmpty {
            contentNodes.append([
                "type": "paragraph",
                "content": [["type": "text", "text": normalized]]
            ])
        }

        return [
            "type": "doc",
            "version": 1,
            "content": contentNodes
        ]
    }

    private static func isBulletLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")
    }

    private static func parseHeadingLine(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard !hashes.isEmpty, hashes.count <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.hasPrefix(" ") else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes.count, text)
    }

    private static func parseOrderedListLine(_ trimmed: String) -> String? {
        let digits = trimmed.prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return nil }
        let rest = trimmed.dropFirst(digits.count)
        guard rest.hasPrefix(". ") else { return nil }
        return String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }

    private static let inlineTokenRegex = try! NSRegularExpression(
        pattern: #"(`[^`]+`|\*\*[^*]+\*\*|\[[^\]]+\]\(https?://[^\s)]+\)|https?://[^\s)]+)"#
    )

    private static func parseInlineNodes(
        _ text: String,
        mentions: [(displayName: String, accountId: String)] = []
    ) -> [[String: Any]] {
        // Tokenize inline code `...`, bold **...**, markdown links [label](url), and bare https:// URLs.
        let nsText = text as NSString
        let matches = Self.inlineTokenRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return parsePlainTextWithMentions(text, mentions: mentions)
        }

        var nodes: [[String: Any]] = []
        var cursor = 0

        for match in matches {
            if match.range.location > cursor {
                let plain = nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                if !plain.isEmpty {
                    nodes.append(contentsOf: parsePlainTextWithMentions(plain, mentions: mentions))
                }
            }

            let token = nsText.substring(with: match.range)
            if token.hasPrefix("`"), token.hasSuffix("`"), token.count >= 2 {
                let inner = String(token.dropFirst().dropLast())
                nodes.append([
                    "type": "text",
                    "text": inner,
                    "marks": [["type": "code"]]
                ])
            } else if token.hasPrefix("**"), token.hasSuffix("**"), token.count >= 4 {
                let inner = String(token.dropFirst(2).dropLast(2))
                // Support editing existing comments where ADFParser rendered mentions as **@Name**
                if !mentions.isEmpty,
                   inner.hasPrefix("@"),
                   let matched = mentions.first(where: {
                       "@\($0.displayName)".caseInsensitiveCompare(inner) == .orderedSame
                   })
                {
                    nodes.append([
                        "type": "mention",
                        "attrs": [
                            "id": matched.accountId,
                            "text": "@\(matched.displayName)",
                            "accessLevel": ""
                        ]
                    ])
                } else {
                    nodes.append([
                        "type": "text",
                        "text": inner,
                        "marks": [["type": "strong"]]
                    ])
                }
            } else if token.hasPrefix("["), let mid = token.range(of: "]("), token.hasSuffix(")") {
                let label = String(token[token.index(after: token.startIndex)..<mid.lowerBound])
                let url = String(token[mid.upperBound..<token.index(before: token.endIndex)])
                nodes.append([
                    "type": "text",
                    "text": label.isEmpty ? url : label,
                    "marks": [["type": "link", "attrs": ["href": url]]]
                ])
            } else if token.hasPrefix("http://") || token.hasPrefix("https://") {
                nodes.append([
                    "type": "text",
                    "text": token,
                    "marks": [["type": "link", "attrs": ["href": token]]]
                ])
            } else {
                nodes.append(contentsOf: parsePlainTextWithMentions(token, mentions: mentions))
            }

            cursor = match.range.location + match.range.length
        }

        if cursor < nsText.length {
            let tail = nsText.substring(from: cursor)
            if !tail.isEmpty {
                nodes.append(contentsOf: parsePlainTextWithMentions(tail, mentions: mentions))
            }
        }

        return nodes.isEmpty ? [["type": "text", "text": text]] : nodes
    }

    private static func parsePlainTextWithMentions(
        _ plain: String,
        mentions: [(displayName: String, accountId: String)]
    ) -> [[String: Any]] {
        guard !mentions.isEmpty, plain.contains("@") else {
            return [["type": "text", "text": plain]]
        }

        var nodes: [[String: Any]] = []
        var buffer = ""
        var index = plain.startIndex

        while index < plain.endIndex {
            if plain[index] == "@" {
                let validBefore: Bool
                if index == plain.startIndex {
                    validBefore = true
                } else {
                    let prev = plain[plain.index(before: index)]
                    validBefore = !prev.isLetter && !prev.isNumber && prev != "_"
                }

                if validBefore {
                    let afterAt = plain.index(after: index)
                    var matchedMention: (displayName: String, accountId: String, endIndex: String.Index)?
                    for candidate in mentions {
                        let nameLen = candidate.displayName.count
                        guard let endIdx = plain.index(afterAt, offsetBy: nameLen, limitedBy: plain.endIndex) else {
                            continue
                        }
                        let slice = plain[afterAt..<endIdx]
                        guard slice.caseInsensitiveCompare(candidate.displayName) == .orderedSame else {
                            continue
                        }
                        let validAfter: Bool
                        if endIdx == plain.endIndex {
                            validAfter = true
                        } else {
                            let next = plain[endIdx]
                            validAfter = !next.isLetter && !next.isNumber && next != "_"
                        }
                        if validAfter {
                            matchedMention = (candidate.displayName, candidate.accountId, endIdx)
                            break
                        }
                    }

                    if let match = matchedMention {
                        if !buffer.isEmpty {
                            nodes.append(["type": "text", "text": buffer])
                            buffer = ""
                        }
                        nodes.append([
                            "type": "mention",
                            "attrs": [
                                "id": match.accountId,
                                "text": "@\(match.displayName)",
                                "accessLevel": ""
                            ]
                        ])
                        index = match.endIndex
                        continue
                    }
                }
            }

            buffer.append(plain[index])
            index = plain.index(after: index)
        }

        if !buffer.isEmpty {
            nodes.append(["type": "text", "text": buffer])
        }

        return nodes.isEmpty ? [["type": "text", "text": plain]] : nodes
    }
}

public enum ADFMarkdownSerializer {
    /// Serializes parsed `RichBlock`s back into clean editable Markdown text.
    public static func markdown(from blocks: [RichBlock]) -> String {
        blocks.compactMap(renderBlock).joined(separator: "\n\n")
    }

    private static func renderBlock(_ block: RichBlock) -> String? {
        switch block {
        case .heading(_, let level, let md):
            let prefix = String(repeating: "#", count: min(max(level, 1), 6))
            return "\(prefix) \(md)"
        case .paragraph(_, let md):
            return md
        case .bulletList(_, let items):
            return items.map { "- \($0)" }.joined(separator: "\n")
        case .orderedList(_, let items):
            return items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        case .codeBlock(_, let lang, let code):
            let header = lang.map { "```\($0)" } ?? "```"
            return "\(header)\n\(code)\n```"
        case .blockquote(_, let md):
            return md.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
        case .panel(_, _, let nested):
            return markdown(from: nested)
        case .rule:
            return "---"
        case .table(_, let rows):
            return rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
        }
    }
}
