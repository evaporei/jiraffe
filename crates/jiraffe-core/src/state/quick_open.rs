use std::sync::LazyLock;

use regex::Regex;
use serde::{Deserialize, Serialize};
use url::Url;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct RecentTicket {
    pub key: String,
    pub summary: Option<String>,
    pub issue_type_name: String,
    pub last_opened_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct JiraLinkTarget {
    pub ticket_key: String,
    pub comment_id: Option<String>,
}

static KEY_REGEX: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^[A-Za-z][A-Za-z0-9_]*-[0-9]+$").expect("valid key regex"));

static COMMENT_FRAGMENT_REGEX: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^comment[-_]([A-Za-z0-9]+)$").expect("valid comment fragment regex")
});

pub struct TicketKeyParser;

impl TicketKeyParser {
    pub fn is_valid_ticket_key(candidate: &str) -> bool {
        KEY_REGEX.is_match(candidate)
    }

    pub fn extract_key(raw_input: &str) -> Option<String> {
        Self::extract_link_target(raw_input, None).map(|t| t.ticket_key)
    }

    pub fn extract_link_target(raw_input: &str, jira_host: Option<&str>) -> Option<JiraLinkTarget> {
        let trimmed = raw_input.trim();
        if trimmed.is_empty() {
            return None;
        }
        if Self::is_valid_ticket_key(trimmed) {
            return Some(JiraLinkTarget {
                ticket_key: trimmed.to_ascii_uppercase(),
                comment_id: None,
            });
        }
        let url = Url::parse(trimmed).ok()?;
        Self::parse_jira_url(&url, jira_host)
    }

    pub fn parse_jira_url(url: &Url, jira_host: Option<&str>) -> Option<JiraLinkTarget> {
        let scheme = url.scheme().to_ascii_lowercase();
        if scheme != "http" && scheme != "https" {
            return None;
        }
        let host = url.host_str()?.to_ascii_lowercase();
        if host.is_empty() {
            return None;
        }

        let lower_path = url.path().to_ascii_lowercase();
        if lower_path.starts_with("/wiki/") || lower_path == "/wiki" {
            return None;
        }

        if let Some(expected_host) = jira_host.map(|h| h.to_ascii_lowercase()).filter(|h| !h.is_empty()) {
            let matching = host == expected_host
                || host.ends_with(".jira.com")
                || host.ends_with(".atlassian.net");
            if !matching {
                return None;
            }
        }

        let query_pairs: Vec<(String, String)> = url
            .query_pairs()
            .map(|(k, v)| (k.into_owned(), v.into_owned()))
            .collect();

        let mut resolved_key: Option<String> = query_pairs
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("selectedIssue"))
            .map(|(_, v)| v.trim())
            .filter(|v| Self::is_valid_ticket_key(v))
            .map(|v| v.to_ascii_uppercase());

        if resolved_key.is_none() {
            let segments: Vec<&str> = url
                .path_segments()
                .map(|s| s.filter(|p| !p.is_empty()).collect())
                .unwrap_or_default();

            for i in 0..segments.len() {
                let seg = segments[i].to_ascii_lowercase();
                if matches!(seg.as_str(), "browse" | "issues" | "issue") && i + 1 < segments.len() {
                    let cand = segments[i + 1].trim();
                    if Self::is_valid_ticket_key(cand) {
                        resolved_key = Some(cand.to_ascii_uppercase());
                        break;
                    }
                }
            }

            if resolved_key.is_none() {
                let is_known_jira_host = jira_host
                    .map(|h| host == h.to_ascii_lowercase())
                    .unwrap_or(false)
                    || host.ends_with(".jira.com")
                    || host.ends_with(".atlassian.net");
                if is_known_jira_host {
                    for seg in segments.iter().rev() {
                        let clean = seg.trim();
                        if Self::is_valid_ticket_key(clean) {
                            resolved_key = Some(clean.to_ascii_uppercase());
                            break;
                        }
                    }
                }
            }
        }

        let ticket_key = resolved_key?;
        let comment_id = extract_comment_id(&query_pairs, url.fragment());
        Some(JiraLinkTarget {
            ticket_key,
            comment_id,
        })
    }
}

fn extract_comment_id(query_pairs: &[(String, String)], fragment: Option<&str>) -> Option<String> {
    for param in ["focusedCommentId", "focusedId"] {
        if let Some((_, val)) = query_pairs.iter().find(|(k, _)| k.eq_ignore_ascii_case(param)) {
            let trimmed = val.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    if let Some(frag) = fragment.map(str::trim).filter(|s| !s.is_empty()) {
        if let Some(caps) = COMMENT_FRAGMENT_REGEX.captures(frag) {
            if let Some(m) = caps.get(1) {
                if !m.as_str().is_empty() {
                    return Some(m.as_str().to_string());
                }
            }
        }
    }
    None
}
