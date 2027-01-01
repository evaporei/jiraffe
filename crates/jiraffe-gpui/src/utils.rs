use chrono::{DateTime, Local, TimeZone, Utc};
use jiraffe_core::models::{RichBlock, RichLeafBlock};

/// Converts a UTF-8 byte offset inside `text` into a UTF-16 code-unit offset
/// (matching `jiraffe_core::state::MentionHelper`).
pub fn byte_offset_to_utf16(text: &str, byte_offset: usize) -> usize {
    let clamped = byte_offset.min(text.len());
    let safe_end = text.floor_char_boundary(clamped);
    text[..safe_end].encode_utf16().count()
}

/// Converts a UTF-16 code-unit offset inside `text` back into a UTF-8 byte offset.
#[allow(dead_code)]
pub fn utf16_offset_to_byte(text: &str, utf16_offset: usize) -> usize {
    let mut u16_seen = 0usize;
    for (byte_idx, ch) in text.char_indices() {
        if u16_seen >= utf16_offset {
            return byte_idx;
        }
        u16_seen += ch.len_utf16();
    }
    text.len()
}

/// Formats seconds as compact human duration like `1h 30m`, `45m`, `0h`.
pub fn format_duration_compact(seconds: i32) -> String {
    let secs = seconds.max(0);
    let total_mins = secs / 60;
    let h = total_mins / 60;
    let m = total_mins % 60;
    match (h, m) {
        (0, 0) => "0h".into(),
        (0, m) => format!("{m}m"),
        (h, 0) => format!("{h}h"),
        (h, m) => format!("{h}h {m}m"),
    }
}

/// Formats seconds-since-midnight as `HH:MM`.
pub fn format_time_hhmm(seconds: i32) -> String {
    let clamped = seconds.clamp(0, 24 * 3600);
    let total_mins = clamped / 60;
    let h = total_mins / 60;
    let m = total_mins % 60;
    format!("{h:02}:{m:02}")
}

/// Parses `HH:MM` (or `H:MM`) into seconds since midnight.
pub fn parse_hhmm_to_seconds(raw: &str) -> Option<i32> {
    let trimmed = raw.trim();
    let (h_str, m_str) = trimmed.split_once(':')?;
    let h: i32 = h_str.trim().parse().ok()?;
    let m: i32 = m_str.trim().parse().ok()?;
    if !(0..=24).contains(&h) || !(0..60).contains(&m) || (h == 24 && m > 0) {
        return None;
    }
    Some(h * 3600 + m * 60)
}

/// Snaps seconds-since-midnight to the nearest 15-minute (900s) increment within `[0, 86400]`.
pub fn snap_to_15m(seconds: i32) -> i32 {
    let step = 900;
    let rounded = ((seconds as f64 / step as f64).round() as i32) * step;
    rounded.clamp(0, 24 * 3600)
}

/// Extracts up to 2 uppercase initials from a display name.
pub fn initials(name: &str) -> String {
    let parts: Vec<&str> = name.split_whitespace().collect();
    match parts.as_slice() {
        [] => "?".into(),
        [only] => only.chars().take(2).collect::<String>().to_uppercase(),
        [first, .., last] => {
            let mut out = String::new();
            if let Some(c) = first.chars().next() {
                out.push(c);
            }
            if let Some(c) = last.chars().next() {
                out.push(c);
            }
            out.to_uppercase()
        }
    }
}

/// Formats an epoch timestamp in milliseconds as a concise local date/time string.
pub fn format_epoch_ms(ms: i64) -> String {
    let Some(utc_dt) = Utc.timestamp_millis_opt(ms).single() else {
        return String::new();
    };
    let local: DateTime<Local> = utc_dt.with_timezone(&Local);
    let now = Local::now();
    let delta = now.signed_duration_since(local);
    if delta.num_seconds() >= 0 && delta.num_minutes() < 1 {
        return "just now".into();
    }
    if delta.num_seconds() >= 0 && delta.num_hours() < 1 {
        return format!("{}m ago", delta.num_minutes());
    }
    if delta.num_seconds() >= 0 && delta.num_hours() < 24 && local.date_naive() == now.date_naive()
    {
        return format!("{}h ago", delta.num_hours());
    }
    local.format("%d %b %Y, %H:%M").to_string()
}

/// Opens a URL in the OS default browser without blocking the UI thread.
pub fn open_external_url(url: &str) {
    let _ = open::that_detached(url);
}

fn leaf_block_to_markdown(block: &RichLeafBlock) -> Option<String> {
    match block {
        RichLeafBlock::Paragraph { markdown, .. } => {
            if markdown.trim().is_empty() {
                None
            } else {
                Some(markdown.clone())
            }
        }
        RichLeafBlock::Heading {
            level, markdown, ..
        } => {
            let hashes = "#".repeat((*level).clamp(1, 6) as usize);
            Some(format!("{hashes} {markdown}"))
        }
        RichLeafBlock::CodeBlock { language, code, .. } => {
            let lang = language.as_deref().unwrap_or("");
            Some(format!("```{lang}\n{code}\n```"))
        }
        RichLeafBlock::BulletList { items, .. } => {
            if items.is_empty() {
                None
            } else {
                Some(
                    items
                        .iter()
                        .map(|item| format!("- {item}"))
                        .collect::<Vec<_>>()
                        .join("\n"),
                )
            }
        }
        RichLeafBlock::OrderedList { items, .. } => {
            if items.is_empty() {
                None
            } else {
                Some(
                    items
                        .iter()
                        .enumerate()
                        .map(|(idx, item)| format!("{}. {item}", idx + 1))
                        .collect::<Vec<_>>()
                        .join("\n"),
                )
            }
        }
        RichLeafBlock::Blockquote { markdown, .. } => Some(
            markdown
                .lines()
                .map(|l| format!("> {l}"))
                .collect::<Vec<_>>()
                .join("\n"),
        ),
        RichLeafBlock::Table { rows, .. } => {
            let header = rows.first()?;
            if header.is_empty() {
                return None;
            }
            let mut lines = Vec::new();
            lines.push(format!("| {} |", header.join(" | ")));
            let sep = vec!["---"; header.len()].join(" | ");
            lines.push(format!("| {sep} |"));
            for row in rows.iter().skip(1) {
                lines.push(format!("| {} |", row.join(" | ")));
            }
            Some(lines.join("\n"))
        }
        RichLeafBlock::Rule { .. } => Some("---".into()),
    }
}

/// Converts `RichBlock`s into a single Markdown string suitable for selectable
/// `TextView::markdown` rendering or inline editing.
pub fn rich_blocks_to_markdown(blocks: &[RichBlock]) -> String {
    let mut parts = Vec::with_capacity(blocks.len());
    for block in blocks {
        match block {
            RichBlock::Panel {
                panel_type,
                blocks: inner,
                ..
            } => {
                let inner_md = inner
                    .iter()
                    .filter_map(leaf_block_to_markdown)
                    .collect::<Vec<_>>()
                    .join("\n\n");
                let label = panel_type.to_ascii_uppercase();
                let quoted = inner_md
                    .lines()
                    .map(|l| format!("> {l}"))
                    .collect::<Vec<_>>()
                    .join("\n");
                parts.push(format!("> **{label}**\n{quoted}"));
            }
            other => {
                for leaf in other.clone().into_leaves() {
                    if let Some(md) = leaf_block_to_markdown(&leaf) {
                        parts.push(md);
                    }
                }
            }
        }
    }
    parts.join("\n\n")
}

/// Side-by-side column assignment for overlapping time intervals in a Tempo day column.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct OverlapSlot {
    pub col: usize,
    pub total_cols: usize,
}

/// Computes greedy interval-graph columns for `(start_secs, end_secs)` blocks.
pub fn compute_overlap_layout(intervals: &[(i32, i32)]) -> Vec<OverlapSlot> {
    if intervals.is_empty() {
        return Vec::new();
    }
    let mut order: Vec<usize> = (0..intervals.len()).collect();
    order.sort_by_key(|&i| (intervals[i].0, -(intervals[i].1 - intervals[i].0)));

    let mut result = vec![OverlapSlot { col: 0, total_cols: 1 }; intervals.len()];
    let mut cluster: Vec<usize> = Vec::new();
    let mut cluster_end = i32::MIN;

    let flush_cluster = |cluster: &[usize], result: &mut [OverlapSlot]| {
        if cluster.is_empty() {
            return;
        }
        let mut col_ends: Vec<i32> = Vec::new();
        for &idx in cluster {
            let (start, end) = intervals[idx];
            let effective_end = end.max(start + 900);
            if let Some(col) = col_ends.iter().position(|&e| e <= start) {
                col_ends[col] = effective_end;
                result[idx].col = col;
            } else {
                let col = col_ends.len();
                col_ends.push(effective_end);
                result[idx].col = col;
            }
        }
        let total = col_ends.len().max(1);
        for &idx in cluster {
            result[idx].total_cols = total;
        }
    };

    for idx in order {
        let (start, end) = intervals[idx];
        let effective_end = end.max(start + 900);
        if !cluster.is_empty() && start >= cluster_end {
            flush_cluster(&cluster, &mut result);
            cluster.clear();
            cluster_end = i32::MIN;
        }
        cluster.push(idx);
        cluster_end = cluster_end.max(effective_end);
    }
    flush_cluster(&cluster, &mut result);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utf8_utf16_roundtrip_handles_multibyte_and_emoji() {
        let sample = "Hello 👋 @Ada";
        let at_byte = sample.find('@').unwrap();
        let u16_off = byte_offset_to_utf16(sample, at_byte);
        assert_eq!(utf16_offset_to_byte(sample, u16_off), at_byte);
        assert_eq!(u16_off, 9); // "Hello " (6) + 👋 (2 UTF-16 units) + " " (1)
    }

    #[test]
    fn time_parsing_formatting_and_snapping() {
        assert_eq!(parse_hhmm_to_seconds("9:15"), Some(9 * 3600 + 900));
        assert_eq!(parse_hhmm_to_seconds("24:00"), Some(86400));
        assert_eq!(parse_hhmm_to_seconds("24:01"), None);
        assert_eq!(format_time_hhmm(9 * 3600 + 900), "09:15");
        assert_eq!(format_duration_compact(5400), "1h 30m");
        assert_eq!(snap_to_15m(9 * 3600 + 440), 9 * 3600);
        assert_eq!(snap_to_15m(9 * 3600 + 460), 9 * 3600 + 900);
    }

    #[test]
    fn overlap_layout_assigns_distinct_columns() {
        let slots = compute_overlap_layout(&[
            (9 * 3600, 10 * 3600),
            (9 * 3600 + 1800, 10 * 3600 + 1800),
            (11 * 3600, 12 * 3600),
        ]);
        assert_eq!(slots.len(), 3);
        assert_eq!(slots[0].total_cols, 2);
        assert_eq!(slots[1].total_cols, 2);
        assert_ne!(slots[0].col, slots[1].col);
        assert_eq!(slots[2], OverlapSlot { col: 0, total_cols: 1 });
    }
}
