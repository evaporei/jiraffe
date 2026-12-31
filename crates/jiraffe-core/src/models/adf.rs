use std::collections::HashMap;
use std::sync::LazyLock;

use chrono::{DateTime, Utc};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use url::Url;

use crate::state::quick_open::TicketKeyParser;

/// Non-recursive leaf block so `RichBlock::Panel` exports cleanly across UniFFI without recursive boxing.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum RichLeafBlock {
    Heading {
        id: String,
        level: i32,
        markdown: String,
    },
    Paragraph {
        id: String,
        markdown: String,
    },
    BulletList {
        id: String,
        items: Vec<String>,
    },
    OrderedList {
        id: String,
        items: Vec<String>,
    },
    CodeBlock {
        id: String,
        language: Option<String>,
        code: String,
    },
    Blockquote {
        id: String,
        markdown: String,
    },
    Rule {
        id: String,
    },
    Table {
        id: String,
        rows: Vec<Vec<String>>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum RichBlock {
    Heading {
        id: String,
        level: i32,
        markdown: String,
    },
    Paragraph {
        id: String,
        markdown: String,
    },
    BulletList {
        id: String,
        items: Vec<String>,
    },
    OrderedList {
        id: String,
        items: Vec<String>,
    },
    CodeBlock {
        id: String,
        language: Option<String>,
        code: String,
    },
    Blockquote {
        id: String,
        markdown: String,
    },
    Panel {
        id: String,
        panel_type: String,
        blocks: Vec<RichLeafBlock>,
    },
    Rule {
        id: String,
    },
    Table {
        id: String,
        rows: Vec<Vec<String>>,
    },
}

impl RichBlock {
    pub fn id(&self) -> &str {
        match self {
            Self::Heading { id, .. }
            | Self::Paragraph { id, .. }
            | Self::BulletList { id, .. }
            | Self::OrderedList { id, .. }
            | Self::CodeBlock { id, .. }
            | Self::Blockquote { id, .. }
            | Self::Panel { id, .. }
            | Self::Rule { id }
            | Self::Table { id, .. } => id,
        }
    }

    pub fn into_leaves(self) -> Vec<RichLeafBlock> {
        match self {
            Self::Heading { id, level, markdown } => vec![RichLeafBlock::Heading { id, level, markdown }],
            Self::Paragraph { id, markdown } => vec![RichLeafBlock::Paragraph { id, markdown }],
            Self::BulletList { id, items } => vec![RichLeafBlock::BulletList { id, items }],
            Self::OrderedList { id, items } => vec![RichLeafBlock::OrderedList { id, items }],
            Self::CodeBlock { id, language, code } => vec![RichLeafBlock::CodeBlock { id, language, code }],
            Self::Blockquote { id, markdown } => vec![RichLeafBlock::Blockquote { id, markdown }],
            Self::Rule { id } => vec![RichLeafBlock::Rule { id }],
            Self::Table { id, rows } => vec![RichLeafBlock::Table { id, rows }],
            Self::Panel { blocks, .. } => blocks,
        }
    }
}

static BARE_URL_REGEX: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(`[^`]+`|\[[^\]]*\]\([^)]+\)|<https?://[^>]+>|https?://[^\s<>\)\]]+)")
        .expect("valid bare URL regex")
});

static INLINE_TOKEN_REGEX: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(`[^`]+`|\*\*[^*]+\*\*|\[[^\]]+\]\(https?://[^\s)]+\)|https?://[^\s)]+)")
        .expect("valid inline token regex")
});

pub struct AdfParser;

impl AdfParser {
    pub fn parse_document_str(json_str: &str) -> Vec<RichBlock> {
        let Ok(val) = serde_json::from_str::<Value>(json_str) else {
            return Vec::new();
        };
        Self::parse_blocks(&val, "b")
    }

    pub fn parse_blocks(node: &Value, prefix: &str) -> Vec<RichBlock> {
        let Some(children) = node.get("content").and_then(Value::as_array) else {
            return Vec::new();
        };

        let mut blocks = Vec::with_capacity(children.len());
        for (index, child) in children.iter().enumerate() {
            let block_id = format!("{prefix}-{index}");
            let node_type = child.get("type").and_then(Value::as_str).unwrap_or("");
            match node_type {
                "heading" => {
                    let level = child
                        .pointer("/attrs/level")
                        .and_then(Value::as_i64)
                        .unwrap_or(3) as i32;
                    let text = render_inline_children(child).trim().to_string();
                    if !text.is_empty() {
                        blocks.push(RichBlock::Heading {
                            id: block_id,
                            level,
                            markdown: text,
                        });
                    }
                }
                "paragraph" => {
                    let text = render_inline_children(child).trim().to_string();
                    if !text.is_empty() {
                        blocks.push(RichBlock::Paragraph {
                            id: block_id,
                            markdown: text,
                        });
                    }
                }
                "bulletList" => {
                    let items = extract_list_items(child, 0);
                    if !items.is_empty() {
                        blocks.push(RichBlock::BulletList { id: block_id, items });
                    }
                }
                "orderedList" => {
                    let items = extract_list_items(child, 0);
                    if !items.is_empty() {
                        blocks.push(RichBlock::OrderedList { id: block_id, items });
                    }
                }
                "codeBlock" => {
                    let code = extract_plain_text_children(child);
                    let language = child
                        .pointer("/attrs/language")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned);
                    blocks.push(RichBlock::CodeBlock {
                        id: block_id,
                        language,
                        code,
                    });
                }
                "blockquote" => {
                    let inner = child
                        .get("content")
                        .and_then(Value::as_array)
                        .map(|arr| {
                            arr.iter()
                                .map(|n| render_inline_children(n).trim().to_string())
                                .filter(|s| !s.is_empty())
                                .collect::<Vec<_>>()
                                .join("\n\n")
                        })
                        .unwrap_or_default();
                    if !inner.is_empty() {
                        blocks.push(RichBlock::Blockquote {
                            id: block_id,
                            markdown: inner,
                        });
                    }
                }
                "panel" => {
                    let panel_type = child
                        .pointer("/attrs/panelType")
                        .and_then(Value::as_str)
                        .unwrap_or("info")
                        .to_string();
                    let nested: Vec<RichLeafBlock> = Self::parse_blocks(child, &block_id)
                        .into_iter()
                        .flat_map(RichBlock::into_leaves)
                        .collect();
                    if !nested.is_empty() {
                        blocks.push(RichBlock::Panel {
                            id: block_id,
                            panel_type,
                            blocks: nested,
                        });
                    }
                }
                "rule" => blocks.push(RichBlock::Rule { id: block_id }),
                "table" => {
                    let rows = extract_table_rows(child);
                    if !rows.is_empty() {
                        blocks.push(RichBlock::Table { id: block_id, rows });
                    }
                }
                "expand" | "nestedExpand" => {
                    blocks.extend(Self::parse_blocks(child, &block_id));
                }
                "mediaSingle" | "mediaGroup" => {
                    blocks.push(RichBlock::Paragraph {
                        id: block_id,
                        markdown: "_[Attachment / Media]_".to_string(),
                    });
                }
                "blockCard" | "embedCard" => {
                    if let Some(url) = child
                        .pointer("/attrs/url")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                    {
                        blocks.push(RichBlock::Paragraph {
                            id: block_id,
                            markdown: format!(
                                "[{}]({})",
                                short_link_label(url),
                                escape_link_destination(url)
                            ),
                        });
                    }
                }
                _ => {
                    let fallback = render_inline_children(child).trim().to_string();
                    if !fallback.is_empty() {
                        blocks.push(RichBlock::Paragraph {
                            id: block_id,
                            markdown: fallback,
                        });
                    }
                }
            }
        }
        blocks
    }

    /// Wraps bare `http(s)://...` URLs in Markdown links while leaving existing Markdown links,
    /// inline code spans, and angle-bracket autolinks untouched.
    pub fn linkify_bare_urls(markdown: &str) -> String {
        if !markdown.contains("http://") && !markdown.contains("https://") {
            return markdown.to_string();
        }
        let mut output = String::with_capacity(markdown.len() + 32);
        let mut last_end = 0;
        for m in BARE_URL_REGEX.find_iter(markdown) {
            output.push_str(&markdown[last_end..m.start()]);
            let token = m.as_str();
            if token.starts_with("http://") || token.starts_with("https://") {
                let mut clean = token;
                let mut trailing = String::new();
                while let Some(last) = clean.chars().next_back() {
                    if matches!(last, '.' | ',' | ';' | ':' | '!' | '?') {
                        trailing.insert(0, last);
                        clean = &clean[..clean.len() - last.len_utf8()];
                    } else {
                        break;
                    }
                }
                if !clean.is_empty() {
                    let label = if let Some(target) = TicketKeyParser::extract_link_target(clean, None) {
                        if target.comment_id.is_some() {
                            format!("{} (comment)", target.ticket_key)
                        } else {
                            target.ticket_key
                        }
                    } else {
                        escape_link_label(clean)
                    };
                    output.push_str(&format!(
                        "[{label}]({}){trailing}",
                        escape_link_destination(clean)
                    ));
                } else {
                    output.push_str(token);
                }
            } else {
                output.push_str(token);
            }
            last_end = m.end();
        }
        output.push_str(&markdown[last_end..]);
        output
    }
}

fn extract_list_items(list_node: &Value, depth: usize) -> Vec<String> {
    let mut results = Vec::new();
    let Some(items) = list_node.get("content").and_then(Value::as_array) else {
        return results;
    };
    for item in items {
        if item.get("type").and_then(Value::as_str) != Some("listItem") {
            continue;
        }
        let mut parts = Vec::new();
        for child in item
            .get("content")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[])
        {
            match child.get("type").and_then(Value::as_str).unwrap_or("") {
                "paragraph" => {
                    let t = render_inline_children(child).trim().to_string();
                    if !t.is_empty() {
                        parts.push(t);
                    }
                }
                "bulletList" | "orderedList" => {
                    let nested = extract_list_items(child, depth + 1);
                    let indent = "  ".repeat(depth + 1);
                    for n in nested {
                        parts.push(format!("{indent}• {n}"));
                    }
                }
                "codeBlock" => {
                    let c = extract_plain_text_children(child).trim().to_string();
                    if !c.is_empty() {
                        parts.push(format!("`{c}`"));
                    }
                }
                _ => {
                    let t = render_inline_children(child).trim().to_string();
                    if !t.is_empty() {
                        parts.push(t);
                    }
                }
            }
        }
        let joined = parts.join("\n");
        if !joined.is_empty() {
            results.push(joined);
        }
    }
    results
}

fn extract_table_rows(table_node: &Value) -> Vec<Vec<String>> {
    let mut rows = Vec::new();
    let Some(row_nodes) = table_node.get("content").and_then(Value::as_array) else {
        return rows;
    };
    for row_node in row_nodes {
        if row_node.get("type").and_then(Value::as_str) != Some("tableRow") {
            continue;
        }
        let mut cells = Vec::new();
        for cell in row_node
            .get("content")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[])
        {
            let ct = cell.get("type").and_then(Value::as_str).unwrap_or("");
            if ct != "tableCell" && ct != "tableHeader" {
                continue;
            }
            let text = cell
                .get("content")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .map(|n| render_inline_children(n).trim().to_string())
                        .filter(|s| !s.is_empty())
                        .collect::<Vec<_>>()
                        .join(" ")
                })
                .unwrap_or_default();
            cells.push(text);
        }
        if !cells.is_empty() {
            rows.push(cells);
        }
    }
    rows
}

fn extract_plain_text_children(node: &Value) -> String {
    let Some(arr) = node.get("content").and_then(Value::as_array) else {
        return String::new();
    };
    extract_plain_text_nodes(arr)
}

fn extract_plain_text_nodes(nodes: &[Value]) -> String {
    let mut out = String::new();
    for node in nodes {
        match node.get("type").and_then(Value::as_str).unwrap_or("") {
            "text" => {
                if let Some(t) = node.get("text").and_then(Value::as_str) {
                    out.push_str(t);
                }
            }
            "hardBreak" => out.push('\n'),
            _ => {
                if let Some(children) = node.get("content").and_then(Value::as_array) {
                    out.push_str(&extract_plain_text_nodes(children));
                }
            }
        }
    }
    out
}

fn render_inline_children(node: &Value) -> String {
    let Some(children) = node.get("content").and_then(Value::as_array) else {
        return String::new();
    };
    render_inline_nodes(children)
}

fn render_inline_nodes(nodes: &[Value]) -> String {
    let mut out = String::new();
    for node in nodes {
        match node.get("type").and_then(Value::as_str).unwrap_or("") {
            "text" => {
                let raw = node.get("text").and_then(Value::as_str).unwrap_or("");
                let marks = node
                    .get("marks")
                    .and_then(Value::as_array)
                    .map(Vec::as_slice)
                    .unwrap_or(&[]);
                out.push_str(&apply_marks(raw, marks));
            }
            "hardBreak" => out.push('\n'),
            "mention" => {
                let name = node
                    .pointer("/attrs/text")
                    .and_then(Value::as_str)
                    .unwrap_or("@user");
                out.push_str(&format!("**{name}**"));
            }
            "emoji" => {
                let txt = node
                    .pointer("/attrs/text")
                    .and_then(Value::as_str)
                    .or_else(|| node.pointer("/attrs/shortName").and_then(Value::as_str))
                    .unwrap_or("");
                out.push_str(txt);
            }
            "inlineCard" => {
                if let Some(url) = node
                    .pointer("/attrs/url")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    out.push_str(&format!(
                        "[{}]({})",
                        short_link_label(url),
                        escape_link_destination(url)
                    ));
                }
            }
            "status" => {
                if let Some(label) = node.pointer("/attrs/text").and_then(Value::as_str) {
                    out.push_str(&format!("`{}`", label.to_uppercase()));
                }
            }
            "date" => {
                let ts_ms = node
                    .pointer("/attrs/timestamp")
                    .and_then(|v| v.as_str().and_then(|s| s.parse::<i64>().ok()).or_else(|| v.as_i64()));
                if let Some(ms) = ts_ms {
                    if let Some(dt) = DateTime::<Utc>::from_timestamp_millis(ms) {
                        out.push_str(&dt.format("%b %-d, %Y").to_string());
                    }
                }
            }
            _ => {
                if let Some(children) = node.get("content").and_then(Value::as_array) {
                    out.push_str(&render_inline_nodes(children));
                } else if let Some(t) = node.get("text").and_then(Value::as_str) {
                    out.push_str(t);
                }
            }
        }
    }
    out
}

fn apply_marks(raw_text: &str, marks: &[Value]) -> String {
    if marks.is_empty() || raw_text.is_empty() {
        return raw_text.to_string();
    }
    let leading_count = raw_text.bytes().take_while(|&b| b == b' ').count();
    let trailing_count = raw_text.bytes().rev().take_while(|&b| b == b' ').count();
    if leading_count + trailing_count >= raw_text.len() {
        return raw_text.to_string();
    }
    let leading = &raw_text[..leading_count];
    let trailing = &raw_text[raw_text.len() - trailing_count..];
    let mut wrapped = raw_text[leading_count..raw_text.len() - trailing_count].to_string();
    let mut link_href: Option<&str> = None;

    for mark in marks {
        match mark.get("type").and_then(Value::as_str).unwrap_or("") {
            "code" => wrapped = format!("`{wrapped}`"),
            "strong" => wrapped = format!("**{wrapped}**"),
            "em" => wrapped = format!("*{wrapped}*"),
            "strike" => wrapped = format!("~~{wrapped}~~"),
            "link" => link_href = mark.pointer("/attrs/href").and_then(Value::as_str),
            _ => {}
        }
    }

    if let Some(href) = link_href.map(str::trim).filter(|s| !s.is_empty()) {
        let display_label = if wrapped == href {
            if let Some(target) = TicketKeyParser::extract_link_target(href, None) {
                if target.comment_id.is_some() {
                    format!("{} (comment)", target.ticket_key)
                } else {
                    target.ticket_key
                }
            } else {
                escape_link_label(&wrapped)
            }
        } else {
            escape_link_label(&wrapped)
        };
        wrapped = format!("[{display_label}]({})", escape_link_destination(href));
    }

    format!("{leading}{wrapped}{trailing}")
}

fn short_link_label(url_str: &str) -> String {
    if let Some(target) = TicketKeyParser::extract_link_target(url_str, None) {
        return if target.comment_id.is_some() {
            format!("{} (comment)", target.ticket_key)
        } else {
            target.ticket_key
        };
    }
    let Ok(url) = Url::parse(url_str) else {
        return url_str.to_string();
    };
    if let Some(last) = url.path_segments().and_then(|s| s.filter(|p| !p.is_empty()).next_back()) {
        return escape_link_label(last);
    }
    escape_link_label(url.host_str().unwrap_or(url_str))
}

fn escape_link_label(label: &str) -> String {
    label.replace('[', "\\[").replace(']', "\\]")
}

fn escape_link_destination(url: &str) -> String {
    url.replace(' ', "%20")
        .replace('(', "%28")
        .replace(')', "%29")
}

pub struct AdfBuilder;

impl AdfBuilder {
    /// Builds a valid Jira Cloud Atlassian Document Format (ADF v1) JSON object from plain text / Markdown.
    /// Resolves `@DisplayName` tokens (outside inline code and links) into Jira ADF `mention` nodes.
    pub fn document_value(raw_text: &str, mentions: &HashMap<String, String>) -> Value {
        let mut sorted_mentions: Vec<(String, String)> = mentions
            .iter()
            .filter_map(|(k, v)| {
                let name = k.trim();
                let id = v.trim();
                if name.is_empty() || id.is_empty() {
                    None
                } else {
                    Some((name.to_string(), id.to_string()))
                }
            })
            .collect();
        sorted_mentions.sort_by(|a, b| b.0.chars().count().cmp(&a.0.chars().count()));

        let normalized = raw_text.replace("\r\n", "\n").replace('\r', "\n");
        let normalized = normalized.trim();
        let lines: Vec<&str> = normalized.split('\n').collect();
        let mut content_nodes: Vec<Value> = Vec::new();
        let mut idx = 0;

        while idx < lines.len() {
            let trimmed = lines[idx].trim();
            if trimmed.is_empty() {
                idx += 1;
                continue;
            }

            // Fenced code block
            if let Some(rest) = trimmed.strip_prefix("```") {
                let lang = rest.trim();
                idx += 1;
                let mut code_lines = Vec::new();
                while idx < lines.len() && !lines[idx].trim().starts_with("```") {
                    code_lines.push(lines[idx]);
                    idx += 1;
                }
                if idx < lines.len() {
                    idx += 1;
                }
                let mut obj = Map::new();
                obj.insert("type".into(), json!("codeBlock"));
                obj.insert(
                    "content".into(),
                    json!([{ "type": "text", "text": code_lines.join("\n") }]),
                );
                if !lang.is_empty() {
                    obj.insert("attrs".into(), json!({ "language": lang }));
                }
                content_nodes.push(Value::Object(obj));
                continue;
            }

            // Heading
            if let Some((level, heading_text)) = parse_heading_line(trimmed) {
                content_nodes.push(json!({
                    "type": "heading",
                    "attrs": { "level": level },
                    "content": parse_inline_nodes(heading_text, &sorted_mentions),
                }));
                idx += 1;
                continue;
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" {
                content_nodes.push(json!({ "type": "rule" }));
                idx += 1;
                continue;
            }

            // Blockquote
            if trimmed.starts_with("> ") {
                let mut quote_lines = Vec::new();
                while idx < lines.len() {
                    let cand = lines[idx].trim();
                    let Some(stripped) = cand.strip_prefix("> ") else {
                        break;
                    };
                    quote_lines.push(stripped);
                    idx += 1;
                }
                let mut inline = Vec::new();
                for (q_idx, q_line) in quote_lines.iter().enumerate() {
                    if q_idx > 0 {
                        inline.push(json!({ "type": "hardBreak" }));
                    }
                    inline.extend(parse_inline_nodes(q_line, &sorted_mentions));
                }
                content_nodes.push(json!({
                    "type": "blockquote",
                    "content": [{ "type": "paragraph", "content": inline }],
                }));
                continue;
            }

            // Ordered list
            if let Some(first_ordered) = parse_ordered_list_line(trimmed) {
                let mut list_items = Vec::new();
                let mut current = Some(first_ordered);
                while idx < lines.len() {
                    let Some(item_text) = current else { break };
                    list_items.push(json!({
                        "type": "listItem",
                        "content": [{
                            "type": "paragraph",
                            "content": parse_inline_nodes(item_text, &sorted_mentions),
                        }],
                    }));
                    idx += 1;
                    current = if idx < lines.len() {
                        parse_ordered_list_line(lines[idx].trim())
                    } else {
                        None
                    };
                }
                content_nodes.push(json!({
                    "type": "orderedList",
                    "content": list_items,
                }));
                continue;
            }

            // Bullet list
            if is_bullet_line(trimmed) {
                let mut list_items = Vec::new();
                while idx < lines.len() {
                    let cand = lines[idx].trim();
                    if !is_bullet_line(cand) {
                        break;
                    }
                    let item_text = cand[2..].trim();
                    list_items.push(json!({
                        "type": "listItem",
                        "content": [{
                            "type": "paragraph",
                            "content": parse_inline_nodes(item_text, &sorted_mentions),
                        }],
                    }));
                    idx += 1;
                }
                content_nodes.push(json!({
                    "type": "bulletList",
                    "content": list_items,
                }));
                continue;
            }

            // Regular paragraph
            let mut para_lines = Vec::new();
            while idx < lines.len() {
                let cur = lines[idx];
                let cur_trim = cur.trim();
                if cur_trim.is_empty()
                    || cur_trim.starts_with("```")
                    || is_bullet_line(cur_trim)
                    || parse_heading_line(cur_trim).is_some()
                    || parse_ordered_list_line(cur_trim).is_some()
                    || cur_trim.starts_with("> ")
                    || cur_trim == "---"
                    || cur_trim == "***"
                {
                    break;
                }
                para_lines.push(cur);
                idx += 1;
            }
            let mut inline = Vec::new();
            for (l_idx, p_line) in para_lines.iter().enumerate() {
                if l_idx > 0 {
                    inline.push(json!({ "type": "hardBreak" }));
                }
                inline.extend(parse_inline_nodes(p_line, &sorted_mentions));
            }
            if !inline.is_empty() {
                content_nodes.push(json!({
                    "type": "paragraph",
                    "content": inline,
                }));
            }
        }

        if content_nodes.is_empty() {
            content_nodes.push(json!({
                "type": "paragraph",
                "content": [{ "type": "text", "text": normalized }],
            }));
        }

        json!({
            "type": "doc",
            "version": 1,
            "content": content_nodes,
        })
    }
}

fn is_bullet_line(trimmed: &str) -> bool {
    trimmed.starts_with("- ") || trimmed.starts_with("* ")
}

fn parse_heading_line(trimmed: &str) -> Option<(usize, &str)> {
    let hashes = trimmed.bytes().take_while(|&b| b == b'#').count();
    if hashes == 0 || hashes > 6 {
        return None;
    }
    let rest = &trimmed[hashes..];
    let text = rest.strip_prefix(' ')?.trim();
    if text.is_empty() {
        None
    } else {
        Some((hashes, text))
    }
}

fn parse_ordered_list_line(trimmed: &str) -> Option<&str> {
    let digits = trimmed.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digits == 0 {
        return None;
    }
    let rest = &trimmed[digits..];
    Some(rest.strip_prefix(". ")?.trim())
}

fn parse_inline_nodes(text: &str, mentions: &[(String, String)]) -> Vec<Value> {
    let mut nodes = Vec::new();
    let mut cursor = 0;

    for m in INLINE_TOKEN_REGEX.find_iter(text) {
        if m.start() > cursor {
            let plain = &text[cursor..m.start()];
            if !plain.is_empty() {
                nodes.extend(parse_plain_text_with_mentions(plain, mentions));
            }
        }
        let token = m.as_str();
        if token.starts_with('`') && token.ends_with('`') && token.len() >= 2 {
            let inner = &token[1..token.len() - 1];
            nodes.push(json!({
                "type": "text",
                "text": inner,
                "marks": [{ "type": "code" }],
            }));
        } else if token.starts_with("**") && token.ends_with("**") && token.len() >= 4 {
            let inner = &token[2..token.len() - 2];
            if !mentions.is_empty() && inner.starts_with('@') {
                if let Some((display_name, account_id)) = mentions.iter().find(|(dn, _)| {
                    let target = format!("@{dn}");
                    target.eq_ignore_ascii_case(inner) || target.to_lowercase() == inner.to_lowercase()
                }) {
                    nodes.push(json!({
                        "type": "mention",
                        "attrs": {
                            "id": account_id,
                            "text": format!("@{display_name}"),
                            "accessLevel": "",
                        }
                    }));
                    cursor = m.end();
                    continue;
                }
            }
            nodes.push(json!({
                "type": "text",
                "text": inner,
                "marks": [{ "type": "strong" }],
            }));
        } else if let Some(rest) = token.strip_prefix('[') {
            if let Some((label, url_part)) = rest.split_once("](") {
                if let Some(url) = url_part.strip_suffix(')') {
                    nodes.push(json!({
                        "type": "text",
                        "text": if label.is_empty() { url } else { label },
                        "marks": [{ "type": "link", "attrs": { "href": url } }],
                    }));
                    cursor = m.end();
                    continue;
                }
            }
            nodes.extend(parse_plain_text_with_mentions(token, mentions));
        } else if token.starts_with("http://") || token.starts_with("https://") {
            nodes.push(json!({
                "type": "text",
                "text": token,
                "marks": [{ "type": "link", "attrs": { "href": token } }],
            }));
        } else {
            nodes.extend(parse_plain_text_with_mentions(token, mentions));
        }
        cursor = m.end();
    }

    if cursor < text.len() {
        let tail = &text[cursor..];
        if !tail.is_empty() {
            nodes.extend(parse_plain_text_with_mentions(tail, mentions));
        }
    }

    if nodes.is_empty() {
        vec![json!({ "type": "text", "text": text })]
    } else {
        nodes
    }
}

fn parse_plain_text_with_mentions(plain: &str, mentions: &[(String, String)]) -> Vec<Value> {
    if mentions.is_empty() || !plain.contains('@') {
        return vec![json!({ "type": "text", "text": plain })];
    }

    let chars: Vec<(usize, char)> = plain.char_indices().collect();
    let mut nodes = Vec::new();
    let mut buffer = String::new();
    let mut i = 0;

    while i < chars.len() {
        let (byte_idx, ch) = chars[i];
        if ch == '@' {
            let valid_before = if i == 0 {
                true
            } else {
                let prev = chars[i - 1].1;
                !prev.is_alphanumeric() && prev != '_'
            };
            if valid_before {
                let after_byte = byte_idx + 1;
                let rest = &plain[after_byte..];
                let mut matched: Option<(&str, &str, usize)> = None;
                for (display_name, account_id) in mentions {
                    let name_chars = display_name.chars().count();
                    let Some(end_char_idx) = i.checked_add(1 + name_chars) else {
                        continue;
                    };
                    if end_char_idx > chars.len() {
                        continue;
                    }
                    let slice_end_byte = if end_char_idx == chars.len() {
                        plain.len()
                    } else {
                        chars[end_char_idx].0
                    };
                    let slice = &rest[..(slice_end_byte - after_byte)];
                    if slice.to_lowercase() != display_name.to_lowercase() {
                        continue;
                    }
                    let valid_after = if end_char_idx == chars.len() {
                        true
                    } else {
                        let next = chars[end_char_idx].1;
                        !next.is_alphanumeric() && next != '_'
                    };
                    if valid_after {
                        matched = Some((display_name.as_str(), account_id.as_str(), end_char_idx));
                        break;
                    }
                }
                if let Some((display_name, account_id, next_i)) = matched {
                    if !buffer.is_empty() {
                        nodes.push(json!({ "type": "text", "text": std::mem::take(&mut buffer) }));
                    }
                    nodes.push(json!({
                        "type": "mention",
                        "attrs": {
                            "id": account_id,
                            "text": format!("@{display_name}"),
                            "accessLevel": "",
                        }
                    }));
                    i = next_i;
                    continue;
                }
            }
        }
        buffer.push(ch);
        i += 1;
    }

    if !buffer.is_empty() {
        nodes.push(json!({ "type": "text", "text": buffer }));
    }
    if nodes.is_empty() {
        vec![json!({ "type": "text", "text": plain })]
    } else {
        nodes
    }
}

pub struct AdfMarkdownSerializer;

impl AdfMarkdownSerializer {
    pub fn markdown(blocks: &[RichBlock]) -> String {
        blocks
            .iter()
            .filter_map(render_block)
            .collect::<Vec<_>>()
            .join("\n\n")
    }
}

fn render_leaf(block: &RichLeafBlock) -> Option<String> {
    match block {
        RichLeafBlock::Heading { level, markdown, .. } => {
            let prefix = "#".repeat((*level).clamp(1, 6) as usize);
            Some(format!("{prefix} {markdown}"))
        }
        RichLeafBlock::Paragraph { markdown, .. } => Some(markdown.clone()),
        RichLeafBlock::BulletList { items, .. } => {
            Some(items.iter().map(|i| format!("- {i}")).collect::<Vec<_>>().join("\n"))
        }
        RichLeafBlock::OrderedList { items, .. } => Some(
            items
                .iter()
                .enumerate()
                .map(|(idx, i)| format!("{}. {i}", idx + 1))
                .collect::<Vec<_>>()
                .join("\n"),
        ),
        RichLeafBlock::CodeBlock { language, code, .. } => {
            let fence = language.as_deref().unwrap_or("");
            Some(format!("```{fence}\n{code}\n```"))
        }
        RichLeafBlock::Blockquote { markdown, .. } => Some(
            markdown
                .lines()
                .map(|l| format!("> {l}"))
                .collect::<Vec<_>>()
                .join("\n"),
        ),
        RichLeafBlock::Rule { .. } => Some("---".to_string()),
        RichLeafBlock::Table { rows, .. } => {
            if rows.is_empty() {
                return None;
            }
            let lines: Vec<String> = rows
                .iter()
                .map(|r| format!("| {} |", r.join(" | ")))
                .collect();
            Some(lines.join("\n"))
        }
    }
}

fn render_block(block: &RichBlock) -> Option<String> {
    match block {
        RichBlock::Heading { id, level, markdown } => render_leaf(&RichLeafBlock::Heading {
            id: id.clone(),
            level: *level,
            markdown: markdown.clone(),
        }),
        RichBlock::Paragraph { id, markdown } => render_leaf(&RichLeafBlock::Paragraph {
            id: id.clone(),
            markdown: markdown.clone(),
        }),
        RichBlock::BulletList { id, items } => render_leaf(&RichLeafBlock::BulletList {
            id: id.clone(),
            items: items.clone(),
        }),
        RichBlock::OrderedList { id, items } => render_leaf(&RichLeafBlock::OrderedList {
            id: id.clone(),
            items: items.clone(),
        }),
        RichBlock::CodeBlock { id, language, code } => render_leaf(&RichLeafBlock::CodeBlock {
            id: id.clone(),
            language: language.clone(),
            code: code.clone(),
        }),
        RichBlock::Blockquote { id, markdown } => render_leaf(&RichLeafBlock::Blockquote {
            id: id.clone(),
            markdown: markdown.clone(),
        }),
        RichBlock::Rule { id } => render_leaf(&RichLeafBlock::Rule { id: id.clone() }),
        RichBlock::Table { id, rows } => render_leaf(&RichLeafBlock::Table {
            id: id.clone(),
            rows: rows.clone(),
        }),
        RichBlock::Panel { blocks, .. } => {
            let inner = blocks
                .iter()
                .filter_map(render_leaf)
                .collect::<Vec<_>>()
                .join("\n\n");
            if inner.is_empty() {
                None
            } else {
                Some(inner)
            }
        }
    }
}
