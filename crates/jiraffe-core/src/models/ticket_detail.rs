use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::models::{format_story_points, Assignee, RichBlock, Sprint, TicketStatus};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ParentReference {
    pub key: String,
    pub summary: Option<String>,
    pub issue_type_name: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct LinkedSubtask {
    pub id: String,
    pub key: String,
    pub summary: String,
    pub issue_type_name: String,
    pub status: TicketStatus,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct LinkedIssue {
    pub id: String,
    pub relationship: String,
    pub key: String,
    pub summary: String,
    pub issue_type_name: String,
    pub status: TicketStatus,
    pub priority_name: Option<String>,
    pub assignee: Option<Assignee>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(rename_all = "camelCase")]
pub enum PullRequestStatus {
    Open,
    Merged,
    Declined,
    Unknown,
}

impl PullRequestStatus {
    pub fn from_jira_status(raw: Option<&str>) -> Self {
        match raw.map(|s| s.to_ascii_uppercase()).as_deref() {
            Some("OPEN") => Self::Open,
            Some("MERGED") => Self::Merged,
            Some("DECLINED" | "SUPERSEDED" | "CLOSED") => Self::Declined,
            _ => Self::Unknown,
        }
    }

    pub fn display_label(self) -> &'static str {
        match self {
            Self::Open => "Open",
            Self::Merged => "Merged",
            Self::Declined => "Declined",
            Self::Unknown => "PR",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct DevelopmentPullRequest {
    pub id: String,
    pub title: String,
    pub status: PullRequestStatus,
    pub url: String,
    pub author_name: Option<String>,
    pub author_avatar_url: Option<String>,
    pub repository_name: Option<String>,
    pub source_branch: Option<String>,
    pub destination_branch: Option<String>,
    pub last_updated_ms: Option<i64>,
    pub approved_reviewer_count: i32,
    pub total_reviewer_count: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TicketComment {
    pub id: String,
    pub parent_id: Option<String>,
    pub author: Option<Assignee>,
    pub created_ms: Option<i64>,
    pub updated_ms: Option<i64>,
    pub blocks: Vec<RichBlock>,
}

/// Flattened DFS pre-order node representing a comment positioned inside its reply tree:
/// top-level roots are newest-first; replies under any parent are oldest-first (chronological).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct CommentThreadItem {
    pub comment: TicketComment,
    pub depth: u32,
    pub direct_reply_count: u32,
}

/// Non-recursive 2nd-level cascading option child for UniFFI compatibility.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct DynamicFieldChildOption {
    pub id: String,
    pub label: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct DynamicFieldOption {
    pub id: String,
    pub label: String,
    #[serde(default)]
    pub children: Vec<DynamicFieldChildOption>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DynamicFieldEditKind {
    SingleOption { is_numeric_id: bool },
    MultiOption,
    CascadingOption,
    Date,
    Sprint,
    User,
    Number,
    Text,
    RichText,
    ReadOnly,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DynamicFieldUpdatePayload {
    SingleOption {
        option: Option<DynamicFieldOption>,
        is_numeric_id: bool,
    },
    MultiOption {
        options: Vec<DynamicFieldOption>,
    },
    CascadingOption {
        parent: Option<DynamicFieldOption>,
        child: Option<DynamicFieldChildOption>,
    },
    Date {
        iso: Option<String>,
    },
    Sprint {
        sprint: Option<Sprint>,
    },
    User {
        assignee: Option<Assignee>,
    },
    Number {
        value: Option<f64>,
    },
    Text {
        value: Option<String>,
    },
    RichText {
        value: Option<String>,
    },
}

impl DynamicFieldUpdatePayload {
    pub fn display_value(&self) -> Option<DynamicFieldValue> {
        match self {
            Self::SingleOption { option, .. } => {
                option.as_ref().map(|o| DynamicFieldValue::Text { value: o.label.clone() })
            }
            Self::MultiOption { options } => {
                if options.is_empty() {
                    None
                } else {
                    Some(DynamicFieldValue::Tags {
                        values: options.iter().map(|o| o.label.clone()).collect(),
                    })
                }
            }
            Self::CascadingOption { parent, child } => {
                let p = parent.as_ref()?;
                if let Some(c) = child {
                    Some(DynamicFieldValue::Text {
                        value: format!("{} › {}", p.label, c.label),
                    })
                } else {
                    Some(DynamicFieldValue::Text { value: p.label.clone() })
                }
            }
            Self::Date { iso } => iso
                .as_deref()
                .filter(|s| !s.is_empty())
                .map(|s| DynamicFieldValue::Date { iso: s.to_string() }),
            Self::Sprint { sprint } => {
                sprint.as_ref().map(|s| DynamicFieldValue::Text { value: s.name.clone() })
            }
            Self::User { assignee } => {
                assignee.as_ref().map(|u| DynamicFieldValue::User { user: u.clone() })
            }
            Self::Number { value } => value.map(|n| DynamicFieldValue::Text {
                value: format_story_points(n),
            }),
            Self::Text { value } | Self::RichText { value } => value
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(|s| DynamicFieldValue::Text { value: s.to_string() }),
        }
    }

    pub fn is_empty_value(&self) -> bool {
        match self {
            Self::SingleOption { option, .. } => option.is_none(),
            Self::MultiOption { options } => options.is_empty(),
            Self::CascadingOption { parent, .. } => parent.is_none(),
            Self::Date { iso } => iso.as_deref().map(str::trim).unwrap_or("").is_empty(),
            Self::Sprint { sprint } => sprint.is_none(),
            Self::User { assignee } => assignee
                .as_ref()
                .and_then(|u| u.account_id.as_deref())
                .unwrap_or("")
                .is_empty(),
            Self::Number { value } => value.is_none(),
            Self::Text { value } | Self::RichText { value } => {
                value.as_deref().map(str::trim).unwrap_or("").is_empty()
            }
        }
    }

    pub fn updated_selected_option_ids(&self) -> Vec<String> {
        match self {
            Self::SingleOption { option, .. } => option.iter().map(|o| o.id.clone()).collect(),
            Self::MultiOption { options } => options.iter().map(|o| o.id.clone()).collect(),
            Self::CascadingOption { parent, .. } => parent.iter().map(|p| p.id.clone()).collect(),
            Self::Sprint { sprint } => sprint.iter().map(|s| s.id.to_string()).collect(),
            _ => Vec::new(),
        }
    }

    pub fn updated_selected_child_option_id(&self) -> Option<String> {
        if let Self::CascadingOption { child, .. } = self {
            return child.as_ref().map(|c| c.id.clone());
        }
        None
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum DynamicFieldValue {
    Text { value: String },
    Tags { values: Vec<String> },
    Date { iso: String },
    User { user: Assignee },
    RichText { blocks: Vec<RichBlock> },
}

impl DynamicFieldValue {
    pub fn is_rich_text(&self) -> bool {
        matches!(self, Self::RichText { .. })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct DynamicIssueField {
    pub id: String,
    pub name: String,
    pub value: Option<DynamicFieldValue>,
    #[serde(default)]
    pub is_rich_text_field: bool,
    #[serde(default)]
    pub is_sprint_field: bool,
    pub edit_kind: DynamicFieldEditKind,
    #[serde(default)]
    pub allowed_options: Vec<DynamicFieldOption>,
    #[serde(default)]
    pub selected_option_ids: Vec<String>,
    pub selected_child_option_id: Option<String>,
}

impl DynamicIssueField {
    pub fn has_value(&self) -> bool {
        self.value.is_some()
    }

    pub fn is_editable(&self) -> bool {
        !matches!(self.edit_kind, DynamicFieldEditKind::ReadOnly)
    }

    pub fn applying(&self, payload: &DynamicFieldUpdatePayload) -> Self {
        Self {
            id: self.id.clone(),
            name: self.name.clone(),
            value: payload.display_value(),
            is_rich_text_field: self.is_rich_text_field,
            is_sprint_field: self.is_sprint_field,
            edit_kind: self.edit_kind.clone(),
            allowed_options: self.allowed_options.clone(),
            selected_option_ids: payload.updated_selected_option_ids(),
            selected_child_option_id: payload.updated_selected_child_option_id(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TicketDetail {
    pub id: String,
    pub key: String,
    pub summary: String,
    pub issue_type_name: String,
    pub status: TicketStatus,
    pub priority_name: Option<String>,
    pub story_points: Option<f64>,
    pub assignee: Option<Assignee>,
    pub reporter: Option<Assignee>,
    #[serde(default)]
    pub labels: Vec<String>,
    pub created_ms: Option<i64>,
    pub updated_ms: Option<i64>,
    pub parent: Option<ParentReference>,
    #[serde(default)]
    pub subtasks: Vec<LinkedSubtask>,
    #[serde(default)]
    pub linked_issues: Vec<LinkedIssue>,
    #[serde(default)]
    pub pull_requests: Vec<DevelopmentPullRequest>,
    #[serde(default)]
    pub description_blocks: Vec<RichBlock>,
    #[serde(default)]
    pub comments: Vec<TicketComment>,
    #[serde(default)]
    pub dynamic_fields: Vec<DynamicIssueField>,
}

impl TicketDetail {
    pub fn comments_newest_first(&self) -> Vec<TicketComment> {
        sort_comments_newest_first(&self.comments)
    }

    pub fn comment_thread_items(&self) -> Vec<CommentThreadItem> {
        build_comment_thread_items(&self.comments)
    }

    pub fn populated_rich_text_fields(&self) -> Vec<&DynamicIssueField> {
        self.dynamic_fields
            .iter()
            .filter(|f| matches!(&f.value, Some(DynamicFieldValue::RichText { blocks }) if !blocks.is_empty()))
            .collect()
    }

    pub fn populated_inspector_fields(&self) -> Vec<&DynamicIssueField> {
        self.dynamic_fields
            .iter()
            .filter(|f| f.value.as_ref().map(|v| !v.is_rich_text()).unwrap_or(false))
            .collect()
    }

    pub fn empty_dynamic_fields(&self) -> Vec<&DynamicIssueField> {
        self.dynamic_fields.iter().filter(|f| !f.has_value()).collect()
    }
}

pub fn sort_comments_newest_first(comments: &[TicketComment]) -> Vec<TicketComment> {
    if comments.len() <= 1 {
        return comments.to_vec();
    }
    let mut indexed: Vec<(usize, &TicketComment)> = comments.iter().enumerate().collect();
    indexed.sort_by(|(l_idx, l), (r_idx, r)| match (l.created_ms, r.created_ms) {
        (Some(lc), Some(rc)) if lc != rc => rc.cmp(&lc),
        _ => r_idx.cmp(l_idx),
    });
    indexed.into_iter().map(|(_, c)| c.clone()).collect()
}

pub fn build_comment_thread_items(comments: &[TicketComment]) -> Vec<CommentThreadItem> {
    if comments.is_empty() {
        return Vec::new();
    }
    if comments.len() == 1 {
        return vec![CommentThreadItem {
            comment: comments[0].clone(),
            depth: 0,
            direct_reply_count: 0,
        }];
    }

    let id_set: HashSet<&str> = comments.iter().map(|c| c.id.as_str()).collect();
    let mut children_by_parent: HashMap<&str, Vec<(usize, &TicketComment)>> = HashMap::new();
    let mut roots: Vec<(usize, &TicketComment)> = Vec::new();

    for (idx, comment) in comments.iter().enumerate() {
        if let Some(pid) = comment.parent_id.as_deref() {
            if !pid.is_empty() && pid != comment.id && id_set.contains(pid) {
                children_by_parent.entry(pid).or_default().push((idx, comment));
                continue;
            }
        }
        roots.push((idx, comment));
    }

    // Roots: newest first
    roots.sort_by(|(l_idx, l), (r_idx, r)| match (l.created_ms, r.created_ms) {
        (Some(lc), Some(rc)) if lc != rc => rc.cmp(&lc),
        _ => r_idx.cmp(l_idx),
    });

    // Replies: chronological (oldest first)
    for replies in children_by_parent.values_mut() {
        replies.sort_by(|(l_idx, l), (r_idx, r)| match (l.created_ms, r.created_ms) {
            (Some(lc), Some(rc)) if lc != rc => lc.cmp(&rc),
            _ => l_idx.cmp(r_idx),
        });
    }

    let mut result = Vec::with_capacity(comments.len());
    let mut visited: HashSet<&str> = HashSet::with_capacity(comments.len());

    fn visit<'a>(
        comment: &'a TicketComment,
        depth: u32,
        children_by_parent: &HashMap<&'a str, Vec<(usize, &'a TicketComment)>>,
        visited: &mut HashSet<&'a str>,
        result: &mut Vec<CommentThreadItem>,
    ) {
        if !visited.insert(comment.id.as_str()) {
            return;
        }
        let replies = children_by_parent
            .get(comment.id.as_str())
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        result.push(CommentThreadItem {
            comment: comment.clone(),
            depth,
            direct_reply_count: replies.len() as u32,
        });
        for (_, reply) in replies {
            visit(reply, depth + 1, children_by_parent, visited, result);
        }
    }

    for (_, root) in &roots {
        visit(root, 0, &children_by_parent, &mut visited, &mut result);
    }

    // Cycle safety net: ensure malformed cyclic comments are never dropped
    if visited.len() < comments.len() {
        let mut unvisited: Vec<(usize, &TicketComment)> = comments
            .iter()
            .enumerate()
            .filter(|(_, c)| !visited.contains(c.id.as_str()))
            .collect();
        unvisited.sort_by(|(l_idx, l), (r_idx, r)| match (l.created_ms, r.created_ms) {
            (Some(lc), Some(rc)) if lc != rc => rc.cmp(&lc),
            _ => r_idx.cmp(l_idx),
        });
        for (_, item) in unvisited {
            visit(item, 0, &children_by_parent, &mut visited, &mut result);
        }
    }

    result
}
