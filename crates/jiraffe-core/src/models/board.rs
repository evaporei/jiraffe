use chrono::{DateTime, NaiveDate, Utc};
use serde::{Deserialize, Serialize};

use crate::models::{DynamicFieldEditKind, DynamicFieldOption};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct BoardSummary {
    pub id: i64,
    pub name: String,
    pub project_key: Option<String>,
    pub project_name: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(rename_all = "camelCase")]
pub enum SprintState {
    Active,
    Future,
    Closed,
    Unknown,
}

impl SprintState {
    pub fn from_raw(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "active" => Self::Active,
            "future" => Self::Future,
            "closed" => Self::Closed,
            _ => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Sprint {
    pub id: i64,
    pub name: String,
    pub state: SprintState,
    pub start_date_ms: Option<i64>,
    pub end_date_ms: Option<i64>,
    pub origin_board_id: Option<i64>,
    pub goal: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(rename_all = "camelCase")]
pub enum StatusCategory {
    Todo,
    InProgress,
    Done,
}

impl StatusCategory {
    pub fn from_jira_key(key: Option<&str>) -> Self {
        match key.map(|k| k.to_ascii_lowercase()).as_deref() {
            Some("done") => Self::Done,
            Some("indeterminate") => Self::InProgress,
            _ => Self::Todo,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TicketStatus {
    pub name: String,
    pub category: StatusCategory,
}

impl TicketStatus {
    pub fn new(name: impl Into<String>, category: StatusCategory) -> Self {
        Self {
            name: name.into(),
            category,
        }
    }

    pub fn is_blocked(&self) -> bool {
        self.name.to_ascii_lowercase().contains("blocked")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Assignee {
    pub account_id: Option<String>,
    pub display_name: String,
    pub avatar_url: Option<String>,
}

impl Assignee {
    pub fn new(
        account_id: Option<String>,
        display_name: impl Into<String>,
        avatar_url: Option<String>,
    ) -> Self {
        Self {
            account_id,
            display_name: display_name.into(),
            avatar_url,
        }
    }

    pub fn filter_id(&self) -> &str {
        if let Some(id) = self.account_id.as_deref() {
            if !id.is_empty() {
                return id;
            }
        }
        &self.display_name
    }

    pub fn initials(&self) -> String {
        let parts: Vec<&str> = self.display_name.split_whitespace().collect();
        match parts.as_slice() {
            [] => "?".to_string(),
            [single] => single.chars().take(2).collect::<String>().to_uppercase(),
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
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct Ticket {
    pub id: String,
    pub key: String,
    pub summary: String,
    pub issue_type_name: String,
    pub is_subtask: bool,
    pub status: TicketStatus,
    pub priority_name: Option<String>,
    pub story_points: Option<f64>,
    pub assignee: Option<Assignee>,
    pub parent_key: Option<String>,
}

impl Ticket {
    pub fn formatted_story_points(&self) -> Option<String> {
        self.story_points.map(format_story_points)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct JiraTransitionField {
    pub id: String,
    pub name: String,
    pub is_required: bool,
    pub is_sprint_field: bool,
    pub is_rich_text_field: bool,
    pub edit_kind: DynamicFieldEditKind,
    pub allowed_options: Vec<DynamicFieldOption>,
    pub default_option_ids: Vec<String>,
    pub default_child_option_id: Option<String>,
    pub default_text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct JiraTransition {
    pub id: String,
    pub name: String,
    pub to_status: TicketStatus,
    pub has_screen: bool,
    pub fields: Vec<JiraTransitionField>,
}

impl JiraTransition {
    pub fn requires_prompt(&self) -> bool {
        (self.has_screen && !self.fields.is_empty()) || self.fields.iter().any(|f| f.is_required)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct JiraPriorityOption {
    pub id: String,
    pub name: String,
}

impl JiraPriorityOption {
    pub fn default_fallbacks() -> Vec<Self> {
        vec![
            Self { id: "2".into(), name: "Critical".into() },
            Self { id: "10100".into(), name: "High".into() },
            Self { id: "10001".into(), name: "Medium".into() },
            Self { id: "10101".into(), name: "Low".into() },
            Self { id: "10200".into(), name: "None".into() },
        ]
    }
}

pub fn format_story_points(points: f64) -> String {
    if points.fract() == 0.0 {
        return format!("{}", points as i64);
    }
    let mut formatted = format!("{points:.2}");
    while formatted.ends_with('0') {
        formatted.pop();
    }
    if formatted.ends_with('.') {
        formatted.pop();
    }
    formatted
}

pub fn format_iso_date_display(iso_date: &str) -> String {
    if let Ok(d) = NaiveDate::parse_from_str(iso_date.trim(), "%Y-%m-%d") {
        return d.format("%b %-d, %Y").to_string();
    }
    iso_date.to_string()
}

pub fn now_epoch_ms() -> i64 {
    Utc::now().timestamp_millis()
}

/// Parses Jira Cloud ISO-8601 timestamps with/without fractional seconds and `+0000` / `-0600` offsets.
pub fn parse_jira_timestamp_ms(raw: &str) -> Option<i64> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Ok(dt) = DateTime::parse_from_rfc3339(trimmed) {
        return Some(dt.timestamp_millis());
    }
    for fmt in [
        "%Y-%m-%dT%H:%M:%S%.f%z",
        "%Y-%m-%dT%H:%M:%S%z",
        "%Y-%m-%dT%H:%M:%S%.fZ",
        "%Y-%m-%dT%H:%M:%SZ",
    ] {
        if let Ok(dt) = DateTime::parse_from_str(trimmed, fmt) {
            return Some(dt.timestamp_millis());
        }
    }
    None
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PointsSummary {
    pub todo: f64,
    pub in_progress: f64,
    pub done: f64,
}

impl PointsSummary {
    pub fn total(&self) -> f64 {
        self.todo + self.in_progress + self.done
    }

    pub fn compute(tickets: &[Ticket]) -> Self {
        let mut todo = 0.0;
        let mut in_progress = 0.0;
        let mut done = 0.0;
        for t in tickets {
            let Some(pts) = t.story_points else { continue };
            match t.status.category {
                StatusCategory::Todo => todo += pts,
                StatusCategory::InProgress => in_progress += pts,
                StatusCategory::Done => done += pts,
            }
        }
        Self {
            todo,
            in_progress,
            done,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum BacklogSectionKind {
    Sprint { sprint: Sprint },
    Backlog,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct BacklogSection {
    pub id: String,
    pub kind: BacklogSectionKind,
    pub tickets: Vec<Ticket>,
    pub is_external_sprint: bool,
    pub points_summary: PointsSummary,
}

impl BacklogSection {
    pub fn new(kind: BacklogSectionKind, tickets: Vec<Ticket>, board_id: i64) -> Self {
        let points_summary = PointsSummary::compute(&tickets);
        let (id, is_external_sprint) = match &kind {
            BacklogSectionKind::Sprint { sprint } => (
                format!("sprint-{}", sprint.id),
                sprint.origin_board_id.map(|o| o != board_id).unwrap_or(false),
            ),
            BacklogSectionKind::Backlog => ("backlog".to_string(), false),
        };
        Self {
            id,
            kind,
            tickets,
            is_external_sprint,
            points_summary,
        }
    }

    pub fn title(&self) -> &str {
        match &self.kind {
            BacklogSectionKind::Sprint { sprint } => &sprint.name,
            BacklogSectionKind::Backlog => "Backlog",
        }
    }

    pub fn sprint(&self) -> Option<&Sprint> {
        match &self.kind {
            BacklogSectionKind::Sprint { sprint } => Some(sprint),
            BacklogSectionKind::Backlog => None,
        }
    }

    pub fn is_active_sprint(&self) -> bool {
        self.sprint().map(|s| s.state == SprintState::Active).unwrap_or(false)
    }

    pub fn is_backlog(&self) -> bool {
        matches!(self.kind, BacklogSectionKind::Backlog)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct BoardSnapshot {
    pub board: BoardSummary,
    pub estimation_field_id: String,
    pub sections: Vec<BacklogSection>,
    pub fetched_at_ms: i64,
}

impl BoardSnapshot {
    pub fn total_issue_count(&self) -> usize {
        self.sections.iter().map(|s| s.tickets.len()).sum()
    }
}
