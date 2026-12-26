import Foundation

public enum RichBlock: Sendable, Equatable, Identifiable, Codable {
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
    public static func parseDocument(from jsonData: Data) -> [RichBlock] {
        guard let root = try? JSONDecoder().decode(ADFNode.self, from: jsonData) else {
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
                if let url = node.attrs?.url {
                    return "[\(shortLinkLabel(url))](\(url))"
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
            wrapped = "[\(wrapped)](\(linkHref))"
        }

        text = "\(leadingSpaces)\(wrapped)\(trailingSpaces)"
        return text
    }

    private static func shortLinkLabel(_ urlString: String) -> String {
        guard let url = URL(string: urlString) else { return urlString }
        let last = url.lastPathComponent
        if !last.isEmpty && last != "/" {
            return last
        }
        return url.host ?? urlString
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
    }

    let type: String
    let text: String?
    let attrs: Attrs?
    let marks: [ADFMark]?
    let content: [ADFNode]?
}

struct ADFMark: Decodable, Sendable {
    struct Attrs: Decodable, Sendable {
        let href: String?
    }

    let type: String
    let attrs: Attrs?
}
