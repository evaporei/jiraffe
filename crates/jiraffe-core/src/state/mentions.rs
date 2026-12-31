use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};
use unicode_normalization::UnicodeNormalization;

use crate::models::{Assignee, TicketDetail};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ActiveMentionQuery {
    /// UTF-16 start offset of `@` (matches AppKit/NSString) and byte/char equivalents via helper.
    pub start_utf16: u32,
    pub length_utf16: u32,
    pub query: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct MentionReplacementResult {
    pub text: String,
    pub new_cursor_utf16: u32,
}

pub struct MentionHelper;

impl MentionHelper {
    const MAX_QUERY_LEN: usize = 40;

    /// Detects an active `@mention` token immediately preceding `cursor_utf16_offset`.
    /// Ignores emails (`user@company.com`), newlines, and punctuation.
    pub fn active_mention_query(text: &str, cursor_utf16_offset: u32) -> Option<ActiveMentionQuery> {
        let units: Vec<u16> = text.encode_utf16().collect();
        let clamped = (cursor_utf16_offset as usize).min(units.len());
        if clamped == 0 {
            return None;
        }

        let scan_limit = clamped.saturating_sub(Self::MAX_QUERY_LEN + 1);
        let mut space_count = 0usize;
        let mut at_index: Option<usize> = None;

        let mut idx = clamped - 1;
        loop {
            let cu = units[idx];
            if cu == 0x40 {
                if idx == 0 || is_valid_preceding_boundary(units[idx - 1]) {
                    at_index = Some(idx);
                }
                break;
            }
            if is_disallowed_in_query(cu) {
                break;
            }
            if cu == 0x20 {
                space_count += 1;
                if space_count > 1 {
                    break;
                }
            }
            if idx == scan_limit || idx == 0 {
                break;
            }
            idx -= 1;
        }

        let start = at_index?;
        let query = String::from_utf16_lossy(&units[start + 1..clamped]);
        if query.starts_with(' ') {
            return None;
        }
        Some(ActiveMentionQuery {
            start_utf16: start as u32,
            length_utf16: (clamped - start) as u32,
            query,
        })
    }

    pub fn apply_mention(
        user: &Assignee,
        start_utf16: u32,
        length_utf16: u32,
        text: &str,
    ) -> MentionReplacementResult {
        let units: Vec<u16> = text.encode_utf16().collect();
        let safe_start = (start_utf16 as usize).min(units.len());
        let safe_end = (safe_start + length_utf16 as usize).min(units.len());
        let has_trailing_space = safe_end < units.len() && units[safe_end] == 0x20;
        let replacement = if has_trailing_space {
            format!("@{}", user.display_name)
        } else {
            format!("@{} ", user.display_name)
        };
        let rep_units: Vec<u16> = replacement.encode_utf16().collect();
        let mut next_units = Vec::with_capacity(units.len() - (safe_end - safe_start) + rep_units.len());
        next_units.extend_from_slice(&units[..safe_start]);
        next_units.extend_from_slice(&rep_units);
        next_units.extend_from_slice(&units[safe_end..]);

        let new_cursor = safe_start + rep_units.len() + usize::from(has_trailing_space);
        MentionReplacementResult {
            text: String::from_utf16_lossy(&next_units),
            new_cursor_utf16: new_cursor as u32,
        }
    }

    pub fn collect_local_candidates(
        detail: Option<&TicketDetail>,
        board_assignees: &[Assignee],
    ) -> Vec<Assignee> {
        let mut result = Vec::new();
        let mut seen = HashSet::new();

        let mut push_user = |u: Option<&Assignee>| {
            let Some(user) = u else { return };
            let name = user.display_name.trim();
            if name.is_empty() {
                return;
            }
            let dedup = user
                .account_id
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .unwrap_or_else(|| name.to_lowercase());
            if seen.insert(dedup) {
                result.push(user.clone());
            }
        };

        if let Some(d) = detail {
            push_user(d.assignee.as_ref());
            push_user(d.reporter.as_ref());
            for c in d.comments_newest_first() {
                push_user(c.author.as_ref());
            }
            for linked in &d.linked_issues {
                push_user(linked.assignee.as_ref());
            }
        }
        for a in board_assignees {
            push_user(Some(a));
        }
        result
    }

    pub fn mention_map(users: &[Assignee]) -> HashMap<String, String> {
        let mut map = HashMap::new();
        for user in users {
            let Some(id) = user.account_id.as_deref().map(str::trim).filter(|s| !s.is_empty()) else {
                continue;
            };
            let name = user.display_name.trim();
            if !name.is_empty() {
                map.insert(name.to_string(), id.to_string());
            }
        }
        map
    }

    pub fn rank_candidates(
        local: &[Assignee],
        remote: &[Assignee],
        query: &str,
        limit: usize,
    ) -> Vec<Assignee> {
        let mut merged = Vec::new();
        let mut seen = HashSet::new();

        for user in local.iter().chain(remote.iter()) {
            let name = user.display_name.trim();
            if name.is_empty() {
                continue;
            }
            let key = user
                .account_id
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .unwrap_or_else(|| name.to_lowercase());
            if seen.insert(key) {
                merged.push(user.clone());
            }
        }

        let needle = fold_diacritics_lower(query.trim());
        if needle.is_empty() {
            return merged.into_iter().take(limit).collect();
        }

        let mut scored: Vec<(u8, usize, Assignee)> = merged
            .into_iter()
            .enumerate()
            .filter_map(|(idx, user)| {
                let name = fold_diacritics_lower(&user.display_name);
                let score = match_score(&name, &needle)?;
                Some((score, idx, user))
            })
            .collect();

        scored.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
        scored.into_iter().take(limit).map(|(_, _, u)| u).collect()
    }
}

pub fn fold_diacritics_lower(input: &str) -> String {
    input
        .nfd()
        .filter(|c| !unicode_normalization::char::is_combining_mark(*c))
        .flat_map(char::to_lowercase)
        .collect()
}

fn match_score(name: &str, needle: &str) -> Option<u8> {
    if name == needle {
        return Some(0);
    }
    if name.starts_with(needle) {
        return Some(1);
    }
    let words: Vec<&str> = name.split_whitespace().collect();
    if words.iter().any(|w| w.starts_with(needle)) {
        return Some(2);
    }
    if name.contains(needle) {
        return Some(3);
    }
    let initials: String = words.iter().filter_map(|w| w.chars().next()).collect();
    if !initials.is_empty() && initials.starts_with(needle) {
        return Some(4);
    }
    None
}

fn is_valid_preceding_boundary(cu: u16) -> bool {
    matches!(cu, 0x20 | 0x09 | 0x0A | 0x0D | 0x28 | 0x5B | 0x3E | 0x2A | 0x5F)
}

fn is_disallowed_in_query(cu: u16) -> bool {
    matches!(
        cu,
        0x0A | 0x0D | 0x09 | 0x2C | 0x3B | 0x3A | 0x28 | 0x29 | 0x5B | 0x5D | 0x7B | 0x7D | 0x3C | 0x3E | 0x60
    )
}
