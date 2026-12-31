use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use chrono::{DateTime, Local, Utc};
use futures::stream::{self, StreamExt, TryStreamExt};
use serde_json::{json, Map, Value};
use url::Url;

use crate::api::transport::{HttpRequest, HttpTransport};
use crate::config::JiraConfig;
use crate::error::JiraffeError;
use crate::models::{
    format_story_points, now_epoch_ms, parse_jira_timestamp_ms, AdfBuilder,
    AdfMarkdownSerializer, AdfParser, Assignee, BacklogSection, BacklogSectionKind, BoardSnapshot,
    BoardSummary, DevelopmentPullRequest, DynamicFieldChildOption, DynamicFieldEditKind,
    DynamicFieldOption, DynamicFieldUpdatePayload, DynamicFieldValue, DynamicIssueField,
    JiraPriorityOption, JiraTransition, JiraTransitionField, LinkedIssue, LinkedSubtask,
    ParentReference, PullRequestStatus, Sprint, SprintState, StatusCategory, TempoActivityEvent,
    TempoActivityEventKind, TempoIssueSummary, TempoWeekMath, Ticket, TicketComment, TicketDetail,
    TicketStatus,
};
use crate::state::quick_open::TicketKeyParser;

pub const FALLBACK_ESTIMATION_FIELD_ID: &str = "customfield_10033";

const BUILTIN_HANDLED_FIELD_KEYS: &[&str] = &[
    "summary",
    "description",
    "status",
    "issuetype",
    "priority",
    "assignee",
    "reporter",
    "labels",
    "created",
    "updated",
    "parent",
    "subtasks",
    "comment",
    "attachment",
    "issuelinks",
    "watches",
    "votes",
    "worklog",
    "project",
];

#[derive(Clone)]
pub struct JiraClient {
    pub config: JiraConfig,
    transport: Arc<dyn HttpTransport>,
}

impl JiraClient {
    pub fn new(config: JiraConfig, transport: Arc<dyn HttpTransport>) -> Self {
        Self { config, transport }
    }

    pub async fn fetch_board_snapshot(&self) -> Result<BoardSnapshot, JiraffeError> {
        let (board_res, estimation_field_id, sprints_res) = tokio::join!(
            self.fetch_board(),
            self.fetch_estimation_field_id(),
            self.fetch_active_and_future_sprints(),
        );
        let board = board_res?;
        let mut sprints = sprints_res?;
        // Active sprints first, preserving board order within each group
        let mut active = Vec::new();
        let mut rest = Vec::new();
        for s in sprints.drain(..) {
            if s.state == SprintState::Active {
                active.push(s);
            } else {
                rest.push(s);
            }
        }
        let ordered_sprints: Vec<Sprint> = active.into_iter().chain(rest).collect();

        let backlog_fut = self.fetch_backlog_issues(&estimation_field_id);
        let sprint_ids: Vec<i64> = ordered_sprints.iter().map(|s| s.id).collect();
        let sprint_futs = stream::iter(sprint_ids)
            .map(|sid| {
                let est = estimation_field_id.clone();
                async move {
                    let issues = self.fetch_sprint_issues(sid, &est).await?;
                    Ok::<(i64, Vec<Ticket>), JiraffeError>((sid, issues))
                }
            })
            .buffer_unordered(4)
            .try_collect::<Vec<_>>();

        let (backlog_res, sprint_pairs_res) = tokio::join!(backlog_fut, sprint_futs);
        let backlog_tickets = backlog_res?;
        let sprint_map: HashMap<i64, Vec<Ticket>> = sprint_pairs_res?.into_iter().collect();

        let mut sections: Vec<BacklogSection> = ordered_sprints
            .into_iter()
            .map(|sprint| {
                let tickets = sprint_map.get(&sprint.id).cloned().unwrap_or_default();
                BacklogSection::new(
                    BacklogSectionKind::Sprint { sprint },
                    tickets,
                    self.config.board_id,
                )
            })
            .collect();
        sections.push(BacklogSection::new(
            BacklogSectionKind::Backlog,
            backlog_tickets,
            self.config.board_id,
        ));

        Ok(BoardSnapshot {
            board,
            estimation_field_id,
            sections,
            fetched_at_ms: now_epoch_ms(),
        })
    }

    pub async fn fetch_ticket_detail(
        &self,
        key: &str,
        estimation_field_id: Option<&str>,
    ) -> Result<TicketDetail, JiraffeError> {
        let issue_path = format!("/rest/api/3/issue/{key}");
        let issue_fut = self.get_raw_data(&issue_path, &[("expand", "editmeta")]);
        let comments_fut = self.fetch_comments(key);
        let resolved_est = match estimation_field_id.filter(|s| !s.is_empty()) {
            Some(est) => est.to_string(),
            None => self.fetch_estimation_field_id().await,
        };

        let (issue_res, comments_res) = tokio::join!(issue_fut, comments_fut);
        let data = issue_res?;
        let mut detail = Self::decode_ticket_detail(&data, &resolved_est)?;

        let keys_needing_assignee: Vec<String> = detail
            .linked_issues
            .iter()
            .filter(|i| i.assignee.is_none())
            .map(|i| i.key.clone())
            .collect::<HashSet<_>>()
            .into_iter()
            .collect();

        let assignees_fut = async {
            if keys_needing_assignee.is_empty() {
                HashMap::new()
            } else {
                self.fetch_assignees_by_key(&keys_needing_assignee)
                    .await
                    .unwrap_or_default()
            }
        };
        let prs_fut = self.fetch_pull_requests(&detail.id);

        let (assignees_by_key, pull_requests) = tokio::join!(assignees_fut, prs_fut);

        if !assignees_by_key.is_empty() {
            for item in &mut detail.linked_issues {
                if item.assignee.is_none() {
                    if let Some(found) = assignees_by_key.get(&item.key) {
                        item.assignee = Some(found.clone());
                    }
                }
            }
        }
        if !pull_requests.is_empty() {
            detail.pull_requests = pull_requests;
        }
        if let Ok(fetched_comments) = comments_res {
            if !fetched_comments.is_empty() || detail.comments.is_empty() {
                detail.comments = fetched_comments;
            }
        }

        Ok(detail)
    }

    async fn fetch_comments(&self, issue_key: &str) -> Result<Vec<TicketComment>, JiraffeError> {
        let page_size = 100usize;
        let first_data = self
            .get_raw_data(
                &format!("/rest/api/3/issue/{issue_key}/comment"),
                &[("startAt", "0"), ("maxResults", "100")],
            )
            .await?;
        let (mut all, total) = Self::decode_comment_page(&first_data)?;
        if total <= all.len() || all.is_empty() {
            return Ok(all);
        }

        let step = all.len().max(1);
        let offsets: Vec<usize> = (all.len()..total).step_by(step).collect();
        let page_results: Vec<(usize, Vec<TicketComment>)> = stream::iter(offsets.iter().copied())
            .map(|start_at| async move {
                let start_s = start_at.to_string();
                let max_s = page_size.to_string();
                let data = self
                    .get_raw_data(
                        &format!("/rest/api/3/issue/{issue_key}/comment"),
                        &[("startAt", &start_s), ("maxResults", &max_s)],
                    )
                    .await?;
                let (comments, _) = Self::decode_comment_page(&data)?;
                Ok::<_, JiraffeError>((start_at, comments))
            })
            .buffer_unordered(4)
            .try_collect()
            .await?;

        let by_offset: HashMap<usize, Vec<TicketComment>> = page_results.into_iter().collect();
        let mut seen: HashSet<String> = all.iter().map(|c| c.id.clone()).collect();
        for off in offsets {
            if let Some(items) = by_offset.get(&off) {
                for c in items {
                    if seen.insert(c.id.clone()) {
                        all.push(c.clone());
                    }
                }
            }
        }
        Ok(all)
    }

    async fn fetch_pull_requests(&self, issue_id: &str) -> Vec<DevelopmentPullRequest> {
        if issue_id.is_empty() {
            return Vec::new();
        }
        let Ok(summary_data) = self
            .get_raw_data("/rest/dev-status/latest/issue/summary", &[("issueId", issue_id)])
            .await
        else {
            return Vec::new();
        };
        let app_types = Self::decode_dev_status_pr_application_types(&summary_data);
        if app_types.is_empty() {
            return Vec::new();
        }

        let per_app: Vec<Vec<DevelopmentPullRequest>> = stream::iter(app_types)
            .map(|app_type| async move {
                let Ok(data) = self
                    .get_raw_data(
                        "/rest/dev-status/latest/issue/detail",
                        &[
                            ("issueId", issue_id),
                            ("applicationType", &app_type),
                            ("dataType", "pullrequest"),
                        ],
                    )
                    .await
                else {
                    return Vec::new();
                };
                Self::decode_dev_status_pull_requests(&data)
            })
            .buffer_unordered(4)
            .collect()
            .await;

        let mut seen_urls = HashSet::new();
        let mut prs: Vec<DevelopmentPullRequest> = per_app
            .into_iter()
            .flatten()
            .filter(|pr| seen_urls.insert(pr.url.clone()))
            .collect();
        prs.sort_by(|lhs, rhs| {
            rhs.last_updated_ms
                .unwrap_or(i64::MIN)
                .cmp(&lhs.last_updated_ms.unwrap_or(i64::MIN))
                .then_with(|| lhs.id.cmp(&rhs.id))
        });
        prs
    }

    async fn fetch_assignees_by_key(
        &self,
        keys: &[String],
    ) -> Result<HashMap<String, Assignee>, JiraffeError> {
        let valid: Vec<&str> = keys
            .iter()
            .map(String::as_str)
            .filter(|k| TicketKeyParser::is_valid_ticket_key(k))
            .take(50)
            .collect();
        if valid.is_empty() {
            return Ok(HashMap::new());
        }
        let jql = format!("key in ({})", valid.join(","));
        let max_s = valid.len().to_string();
        let data = self
            .get_raw_data(
                "/rest/api/3/search/jql",
                &[("jql", &jql), ("maxResults", &max_s), ("fields", "assignee")],
            )
            .await?;
        let tickets = Self::decode_search_issues(&data, FALLBACK_ESTIMATION_FIELD_ID)?;
        let mut out = HashMap::new();
        for t in tickets {
            if let Some(a) = t.assignee {
                out.insert(t.key, a);
            }
        }
        Ok(out)
    }

    // MARK: - Edit Metadata & Mutations

    pub async fn fetch_priorities(&self) -> Result<Vec<JiraPriorityOption>, JiraffeError> {
        let data = self.get_raw_data("/rest/api/3/priority", &[]).await?;
        let arr: Vec<Value> = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        Ok(arr
            .into_iter()
            .filter_map(|v| {
                Some(JiraPriorityOption {
                    id: v.get("id")?.as_str()?.to_string(),
                    name: v.get("name")?.as_str()?.to_string(),
                })
            })
            .collect())
    }

    pub async fn fetch_transitions(&self, issue_key: &str) -> Result<Vec<JiraTransition>, JiraffeError> {
        let data = self
            .get_raw_data(
                &format!("/rest/api/3/issue/{issue_key}/transitions"),
                &[("expand", "transitions.fields")],
            )
            .await?;
        let parsed = Self::decode_transitions(&data)?;
        Ok(Self::deduplicate_transitions(parsed))
    }

    pub async fn transition_issue(
        &self,
        key: &str,
        transition_id: &str,
        fields: &HashMap<String, DynamicFieldUpdatePayload>,
        comment: Option<&str>,
    ) -> Result<(), JiraffeError> {
        let mut payload = Map::new();
        payload.insert("transition".into(), json!({ "id": transition_id }));
        if !fields.is_empty() {
            let mut enc = Map::new();
            for (fid, val) in fields {
                enc.insert(fid.clone(), Self::json_value_for_payload(val));
            }
            payload.insert("fields".into(), Value::Object(enc));
        }
        if let Some(trimmed) = comment.map(str::trim).filter(|s| !s.is_empty()) {
            let doc = AdfBuilder::document_value(trimmed, &HashMap::new());
            payload.insert(
                "update".into(),
                json!({ "comment": [{ "add": { "body": doc } }] }),
            );
        }
        self.send_json(
            "POST",
            &format!("/rest/api/3/issue/{key}/transitions"),
            &Value::Object(payload),
        )
        .await?;
        Ok(())
    }

    pub async fn fetch_issue_transition_prefill(
        &self,
        issue_key: &str,
        fields: &[JiraTransitionField],
        available_sprints: &[Sprint],
    ) -> Result<HashMap<String, DynamicFieldUpdatePayload>, JiraffeError> {
        if fields.is_empty() {
            return Ok(HashMap::new());
        }
        let field_ids: Vec<&str> = fields.iter().map(|f| f.id.as_str()).collect();
        let fields_param = field_ids.join(",");
        let data = self
            .get_raw_data(
                &format!("/rest/api/3/issue/{issue_key}"),
                &[("fields", &fields_param)],
            )
            .await?;
        let root: Value = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        let Some(raw_fields) = root.get("fields").and_then(Value::as_object) else {
            return Ok(HashMap::new());
        };
        let mut prefill = HashMap::new();
        for field in fields {
            let Some(raw_val) = raw_fields.get(&field.id).filter(|v| !v.is_null()) else {
                continue;
            };
            if let Some(mapped) = prefill_payload_for(field, raw_val, available_sprints) {
                prefill.insert(field.id.clone(), mapped);
            }
        }
        Ok(prefill)
    }

    pub async fn update_issue_summary(&self, key: &str, summary: &str) -> Result<(), JiraffeError> {
        self.update_issue_field(key, "summary", json!(summary)).await
    }

    pub async fn update_issue_description(&self, key: &str, text: &str) -> Result<(), JiraffeError> {
        self.update_issue_rich_text_field(key, "description", text).await
    }

    pub async fn update_issue_rich_text_field(
        &self,
        key: &str,
        field_id: &str,
        text: &str,
    ) -> Result<(), JiraffeError> {
        let trimmed = text.trim();
        let val = if trimmed.is_empty() {
            Value::Null
        } else {
            AdfBuilder::document_value(trimmed, &HashMap::new())
        };
        self.update_issue_field(key, field_id, val).await
    }

    pub async fn update_issue_priority(
        &self,
        key: &str,
        priority: &JiraPriorityOption,
    ) -> Result<(), JiraffeError> {
        self.update_issue_field(key, "priority", json!({ "id": priority.id }))
            .await
    }

    pub async fn update_issue_story_points(
        &self,
        key: &str,
        points: Option<f64>,
        estimation_field_id: &str,
    ) -> Result<(), JiraffeError> {
        let val = points.map(|p| json!(p)).unwrap_or(Value::Null);
        self.update_issue_field(key, estimation_field_id, val).await
    }

    pub async fn update_issue_assignee(
        &self,
        key: &str,
        account_id: Option<&str>,
    ) -> Result<(), JiraffeError> {
        self.send_json(
            "PUT",
            &format!("/rest/api/3/issue/{key}/assignee"),
            &json!({ "accountId": account_id }),
        )
        .await?;
        Ok(())
    }

    pub async fn move_issue_to_sprint(
        &self,
        key: &str,
        sprint_id: i64,
        rank_before_issue: Option<&str>,
    ) -> Result<(), JiraffeError> {
        let path = format!("/rest/agile/1.0/sprint/{sprint_id}/issue");
        let mut payload = Map::new();
        payload.insert("issues".into(), json!([key]));
        let has_rank = match rank_before_issue {
            Some(before) if !before.is_empty() && before != key => {
                payload.insert("rankBeforeIssue".into(), json!(before));
                true
            }
            _ => false,
        };
        match self.send_json("POST", &path, &Value::Object(payload)).await {
            Ok(_) => Ok(()),
            Err(JiraffeError::HttpError { status_code: 400, .. }) if has_rank => {
                self.send_json("POST", &path, &json!({ "issues": [key] }))
                    .await?;
                Ok(())
            }
            Err(e) => Err(e),
        }
    }

    pub async fn move_issue_to_backlog(&self, key: &str) -> Result<(), JiraffeError> {
        self.send_json(
            "POST",
            "/rest/agile/1.0/backlog/issue",
            &json!({ "issues": [key] }),
        )
        .await?;
        Ok(())
    }

    pub async fn rank_issue(&self, key: &str, before_issue_key: &str) -> Result<(), JiraffeError> {
        if key == before_issue_key {
            return Ok(());
        }
        self.send_json(
            "PUT",
            "/rest/agile/1.0/issue/rank",
            &json!({ "issues": [key], "rankBeforeIssue": before_issue_key }),
        )
        .await?;
        Ok(())
    }

    pub async fn update_issue_labels(&self, key: &str, labels: &[String]) -> Result<(), JiraffeError> {
        self.update_issue_field(key, "labels", json!(labels)).await
    }

    pub async fn update_issue_reporter(
        &self,
        key: &str,
        account_id: Option<&str>,
    ) -> Result<(), JiraffeError> {
        let val = account_id
            .map(|id| json!({ "accountId": id }))
            .unwrap_or(Value::Null);
        self.update_issue_field(key, "reporter", val).await
    }

    pub async fn update_issue_dynamic_field(
        &self,
        key: &str,
        field_id: &str,
        payload: &DynamicFieldUpdatePayload,
    ) -> Result<(), JiraffeError> {
        self.update_issue_field(key, field_id, Self::json_value_for_payload(payload))
            .await
    }

    pub async fn add_comment(
        &self,
        issue_key: &str,
        text: &str,
        parent_id: Option<&str>,
        mentions: &HashMap<String, String>,
    ) -> Result<TicketComment, JiraffeError> {
        let mut payload = Map::new();
        payload.insert("body".into(), AdfBuilder::document_value(text, mentions));
        let normalized_parent = parent_id.map(str::trim).filter(|s| !s.is_empty());
        if let Some(pid) = normalized_parent {
            if let Ok(num) = pid.parse::<i64>() {
                payload.insert("parentId".into(), json!(num));
            } else {
                payload.insert("parentId".into(), json!(pid));
            }
        }
        let resp = self
            .send_json(
                "POST",
                &format!("/rest/api/3/issue/{issue_key}/comment"),
                &Value::Object(payload),
            )
            .await?;
        let mut comment = Self::decode_comment(&resp)?;
        if comment.parent_id.is_none() {
            if let Some(pid) = normalized_parent {
                comment.parent_id = Some(pid.to_string());
            }
        }
        Ok(comment)
    }

    pub async fn update_comment(
        &self,
        issue_key: &str,
        comment_id: &str,
        text: &str,
        mentions: &HashMap<String, String>,
    ) -> Result<TicketComment, JiraffeError> {
        let payload = json!({ "body": AdfBuilder::document_value(text, mentions) });
        let resp = self
            .send_json(
                "PUT",
                &format!("/rest/api/3/issue/{issue_key}/comment/{comment_id}"),
                &payload,
            )
            .await?;
        Self::decode_comment(&resp)
    }

    pub async fn search_users(
        &self,
        query: &str,
        max_results: usize,
    ) -> Result<Vec<Assignee>, JiraffeError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let max_s = max_results.to_string();
        let data = self
            .get_raw_data(
                "/rest/api/3/user/search",
                &[("query", trimmed), ("maxResults", &max_s)],
            )
            .await?;
        let arr: Vec<Value> = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        Ok(arr
            .into_iter()
            .filter_map(|v| {
                if v.get("active").and_then(Value::as_bool) == Some(false) {
                    return None;
                }
                if let Some(at) = v.get("accountType").and_then(Value::as_str) {
                    if at != "atlassian" {
                        return None;
                    }
                }
                parse_user(&v)
            })
            .collect())
    }

    pub async fn search_assignable_users(
        &self,
        project_key: &str,
        query: &str,
        max_results: usize,
    ) -> Result<Vec<Assignee>, JiraffeError> {
        let max_s = max_results.to_string();
        let trimmed = query.trim();
        let mut params = vec![("project", project_key), ("maxResults", max_s.as_str())];
        if !trimmed.is_empty() {
            params.push(("query", trimmed));
        }
        let data = self
            .get_raw_data("/rest/api/3/user/assignable/search", &params)
            .await?;
        let arr: Vec<Value> = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        Ok(arr
            .into_iter()
            .filter_map(|v| {
                if v.get("active").and_then(Value::as_bool) == Some(false) {
                    return None;
                }
                parse_user(&v)
            })
            .collect())
    }

    pub async fn fetch_current_user(&self) -> Result<Assignee, JiraffeError> {
        let data = self.get_raw_data("/rest/api/3/myself", &[]).await?;
        let val: Value = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        parse_user(&val).ok_or_else(|| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: "Missing current user details.".to_string(),
        })
    }

    pub async fn search_labels(&self, query: &str) -> Result<Vec<String>, JiraffeError> {
        let trimmed = query.trim();
        let data = self
            .get_raw_data(
                "/rest/api/3/jql/autocompletedata/suggestions",
                &[("fieldName", "labels"), ("fieldValue", trimmed)],
            )
            .await?;
        let root: Value = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        let mut seen = HashSet::new();
        let mut results = Vec::new();
        for item in root
            .get("results")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[])
        {
            let Some(raw) = item.get("value").and_then(Value::as_str) else {
                continue;
            };
            let mut cleaned = raw.trim();
            if cleaned.starts_with('"') && cleaned.ends_with('"') && cleaned.len() >= 2 {
                cleaned = &cleaned[1..cleaned.len() - 1];
            }
            if !cleaned.is_empty() && seen.insert(cleaned.to_string()) {
                results.push(cleaned.to_string());
            }
        }
        Ok(results)
    }

    pub async fn search_issues(
        &self,
        query: &str,
        max_results: usize,
        estimation_field_id: Option<&str>,
    ) -> Result<Vec<Ticket>, JiraffeError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let jql = if let Some(exact_key) = TicketKeyParser::extract_key(trimmed) {
            format!("key = \"{exact_key}\"")
        } else {
            let escaped = trimmed.replace('\\', "\\\\").replace('"', "\\\"");
            format!("summary ~ \"{escaped}\" ORDER BY updated DESC")
        };
        let est = estimation_field_id.unwrap_or(FALLBACK_ESTIMATION_FIELD_ID);
        let fields = format!("summary,status,assignee,issuetype,priority,parent,{est}");
        let max_s = max_results.to_string();
        let data = self
            .get_raw_data(
                "/rest/api/3/search/jql",
                &[("jql", &jql), ("maxResults", &max_s), ("fields", &fields)],
            )
            .await?;
        Self::decode_search_issues(&data, est)
    }

    pub async fn fetch_issue_summaries(
        &self,
        issue_ids: &[i64],
    ) -> Result<HashMap<i64, TempoIssueSummary>, JiraffeError> {
        let mut unique: Vec<i64> = issue_ids.iter().copied().collect::<HashSet<_>>().into_iter().collect();
        unique.sort_unstable();
        if unique.is_empty() {
            return Ok(HashMap::new());
        }

        let chunks: Vec<Vec<i64>> = unique.chunks(100).map(|c| c.to_vec()).collect();
        let batches: Vec<Vec<TempoIssueSummary>> = stream::iter(chunks)
            .map(|chunk| async move {
                let ids_str = chunk
                    .iter()
                    .map(ToString::to_string)
                    .collect::<Vec<_>>()
                    .join(",");
                let jql = format!("id in ({ids_str})");
                let max_s = chunk.len().to_string();
                let data = self
                    .get_raw_data(
                        "/rest/api/3/search/jql",
                        &[
                            ("jql", &jql),
                            ("maxResults", &max_s),
                            ("fields", "summary,issuetype,status"),
                        ],
                    )
                    .await?;
                let root: Value =
                    serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
                        service: "Jira".to_string(),
                        detail: e.to_string(),
                    })?;
                let items = root
                    .get("issues")
                    .and_then(Value::as_array)
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|it| {
                                let num_id = it.get("id")?.as_str()?.parse::<i64>().ok()?;
                                let key = it.get("key")?.as_str()?.to_string();
                                let fields = it.get("fields")?;
                                let summary = fields
                                    .get("summary")
                                    .and_then(Value::as_str)
                                    .unwrap_or(&key)
                                    .to_string();
                                let issue_type = fields
                                    .pointer("/issuetype/name")
                                    .and_then(Value::as_str)
                                    .unwrap_or("Task")
                                    .to_string();
                                let status_name = fields
                                    .pointer("/status/name")
                                    .and_then(Value::as_str)
                                    .map(ToOwned::to_owned);
                                Some(TempoIssueSummary {
                                    id: num_id,
                                    key,
                                    summary,
                                    issue_type_name: issue_type,
                                    status_name,
                                })
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                Ok::<_, JiraffeError>(items)
            })
            .buffer_unordered(4)
            .try_collect()
            .await?;

        let mut map = HashMap::with_capacity(unique.len());
        for item in batches.into_iter().flatten() {
            map.insert(item.id, item);
        }
        Ok(map)
    }

    pub async fn fetch_user_activity_events(
        &self,
        account_id: &str,
        start_date: &str,
        end_date: &str,
    ) -> Result<Vec<TempoActivityEvent>, JiraffeError> {
        let escaped = account_id.replace('\\', "\\\\").replace('"', "\\\"");
        let jql = format!(
            "updated >= \"{start_date}\" AND (assignee = currentUser() OR reporter = currentUser() OR creator = currentUser() OR issuekey in issueHistory() OR issuekey in updatedBy(\"{escaped}\")) ORDER BY updated DESC"
        );
        let data = self
            .get_raw_data(
                "/rest/api/3/search/jql",
                &[
                    ("jql", &jql),
                    ("maxResults", "50"),
                    ("fields", "summary,issuetype,status,created,creator,comment"),
                    ("expand", "changelog"),
                ],
            )
            .await?;
        let root: Value = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;

        let in_range = |ts_ms: i64| -> bool {
            let Some(utc) = DateTime::<Utc>::from_timestamp_millis(ts_ms) else {
                return false;
            };
            let key = TempoWeekMath::date_key(utc.with_timezone(&Local).date_naive());
            key.as_str() >= start_date && key.as_str() <= end_date
        };

        let mut events = Vec::new();
        for issue in root
            .get("issues")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[])
        {
            let numeric_id = issue.get("id").and_then(Value::as_str).and_then(|s| s.parse::<i64>().ok());
            let Some(key) = issue.get("key").and_then(Value::as_str) else {
                continue;
            };
            let fields = issue.get("fields").unwrap_or(&Value::Null);
            let summary = fields
                .get("summary")
                .and_then(Value::as_str)
                .unwrap_or(key)
                .to_string();
            let issue_type = fields
                .pointer("/issuetype/name")
                .and_then(Value::as_str)
                .unwrap_or("Task")
                .to_string();

            // 1. Created
            if fields.pointer("/creator/accountId").and_then(Value::as_str) == Some(account_id) {
                if let Some(ts) = fields
                    .get("created")
                    .and_then(Value::as_str)
                    .and_then(parse_jira_timestamp_ms)
                {
                    if in_range(ts) {
                        events.push(TempoActivityEvent {
                            id: format!("jira-created-{key}-{}", ts / 1000),
                            issue_key: key.to_string(),
                            issue_id: numeric_id,
                            summary: summary.clone(),
                            issue_type_name: issue_type.clone(),
                            timestamp_ms: ts,
                            kind: TempoActivityEventKind::Created,
                            detail: Some("Created ticket".to_string()),
                        });
                    }
                }
            }

            // 2. Changelog histories
            for history in issue
                .pointer("/changelog/histories")
                .and_then(Value::as_array)
                .map(Vec::as_slice)
                .unwrap_or(&[])
            {
                if history.pointer("/author/accountId").and_then(Value::as_str) != Some(account_id) {
                    continue;
                }
                let Some(ts) = history
                    .get("created")
                    .and_then(Value::as_str)
                    .and_then(parse_jira_timestamp_ms)
                else {
                    continue;
                };
                if !in_range(ts) {
                    continue;
                }
                let mut field_names: Vec<String> = history
                    .get("items")
                    .and_then(Value::as_array)
                    .map(|items| {
                        items
                            .iter()
                            .filter_map(|it| it.get("field").and_then(Value::as_str))
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(ToOwned::to_owned)
                            .collect::<HashSet<_>>()
                            .into_iter()
                            .collect()
                    })
                    .unwrap_or_default();
                field_names.sort();
                let detail = if field_names.is_empty() {
                    "Updated ticket".to_string()
                } else {
                    let formatted: Vec<String> = field_names
                        .into_iter()
                        .take(2)
                        .map(|f| {
                            let mut c = f.chars();
                            match c.next() {
                                Some(first) => format!("{}{}", first.to_uppercase(), c.as_str()),
                                None => f,
                            }
                        })
                        .collect();
                    format!("Updated {}", formatted.join(", "))
                };
                let hid = history
                    .get("id")
                    .and_then(Value::as_str)
                    .map(ToOwned::to_owned)
                    .unwrap_or_else(|| (ts / 1000).to_string());
                events.push(TempoActivityEvent {
                    id: format!("jira-change-{key}-{hid}"),
                    issue_key: key.to_string(),
                    issue_id: numeric_id,
                    summary: summary.clone(),
                    issue_type_name: issue_type.clone(),
                    timestamp_ms: ts,
                    kind: TempoActivityEventKind::Edited,
                    detail: Some(detail),
                });
            }

            // 3. Comments
            for comment in fields
                .pointer("/comment/comments")
                .and_then(Value::as_array)
                .map(Vec::as_slice)
                .unwrap_or(&[])
            {
                if comment.pointer("/author/accountId").and_then(Value::as_str) != Some(account_id) {
                    continue;
                }
                let Some(ts) = comment
                    .get("created")
                    .and_then(Value::as_str)
                    .and_then(parse_jira_timestamp_ms)
                else {
                    continue;
                };
                if !in_range(ts) {
                    continue;
                }
                let cid = comment
                    .get("id")
                    .and_then(Value::as_str)
                    .map(ToOwned::to_owned)
                    .unwrap_or_else(|| (ts / 1000).to_string());
                events.push(TempoActivityEvent {
                    id: format!("jira-comment-{key}-{cid}"),
                    issue_key: key.to_string(),
                    issue_id: numeric_id,
                    summary: summary.clone(),
                    issue_type_name: issue_type.clone(),
                    timestamp_ms: ts,
                    kind: TempoActivityEventKind::Commented,
                    detail: Some("Commented on ticket".to_string()),
                });
            }
        }
        Ok(events)
    }

    // MARK: - Board & Agile Endpoints

    async fn fetch_board(&self) -> Result<BoardSummary, JiraffeError> {
        let data = self
            .get_raw_data(&format!("/rest/agile/1.0/board/{}", self.config.board_id), &[])
            .await?;
        let val: Value = serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        Ok(BoardSummary {
            id: val.get("id").and_then(Value::as_i64).unwrap_or(self.config.board_id),
            name: val
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("Board")
                .to_string(),
            project_key: val
                .pointer("/location/projectKey")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned),
            project_name: val
                .pointer("/location/projectName")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned),
        })
    }

    async fn fetch_estimation_field_id(&self) -> String {
        let Ok(data) = self
            .get_raw_data(
                &format!("/rest/agile/1.0/board/{}/configuration", self.config.board_id),
                &[],
            )
            .await
        else {
            return FALLBACK_ESTIMATION_FIELD_ID.to_string();
        };
        let Ok(val) = serde_json::from_slice::<Value>(&data) else {
            return FALLBACK_ESTIMATION_FIELD_ID.to_string();
        };
        val.pointer("/estimation/field/fieldId")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or(FALLBACK_ESTIMATION_FIELD_ID)
            .to_string()
    }

    async fn fetch_active_and_future_sprints(&self) -> Result<Vec<Sprint>, JiraffeError> {
        let mut all = Vec::new();
        let mut start_at = 0usize;
        let path = format!("/rest/agile/1.0/board/{}/sprint", self.config.board_id);

        loop {
            let start_s = start_at.to_string();
            let data = self
                .get_raw_data(
                    &path,
                    &[
                        ("state", "active,future"),
                        ("startAt", &start_s),
                        ("maxResults", "50"),
                    ],
                )
                .await?;
            let val: Value =
                serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
                    service: "Jira".to_string(),
                    detail: e.to_string(),
                })?;
            let values = val
                .get("values")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            let count = values.len();
            for s in &values {
                if let Some(sp) = parse_sprint(s) {
                    all.push(sp);
                }
            }
            let is_last = val.get("isLast").and_then(Value::as_bool).unwrap_or(false);
            let total = val.get("total").and_then(Value::as_u64).map(|t| t as usize);
            if is_last || count == 0 || total.map(|t| start_at + count >= t).unwrap_or(false) {
                break;
            }
            start_at += count;
        }
        Ok(all)
    }

    async fn fetch_sprint_issues(
        &self,
        sprint_id: i64,
        estimation_field_id: &str,
    ) -> Result<Vec<Ticket>, JiraffeError> {
        self.fetch_paginated_issues(
            &format!(
                "/rest/agile/1.0/board/{}/sprint/{sprint_id}/issue",
                self.config.board_id
            ),
            estimation_field_id,
        )
        .await
    }

    async fn fetch_backlog_issues(&self, estimation_field_id: &str) -> Result<Vec<Ticket>, JiraffeError> {
        self.fetch_paginated_issues(
            &format!("/rest/agile/1.0/board/{}/backlog", self.config.board_id),
            estimation_field_id,
        )
        .await
    }

    async fn fetch_paginated_issues(
        &self,
        path: &str,
        estimation_field_id: &str,
    ) -> Result<Vec<Ticket>, JiraffeError> {
        let fields = format!("summary,status,assignee,issuetype,priority,parent,{estimation_field_id}");
        let first_data = self
            .get_raw_data(
                path,
                &[("startAt", "0"), ("maxResults", "100"), ("fields", &fields)],
            )
            .await?;
        let (total, raw_count, first_tickets) =
            Self::decode_issue_page(&first_data, estimation_field_id)?;
        let mut all: Vec<Ticket> = first_tickets.into_iter().filter(|t| !t.is_subtask).collect();
        if raw_count == 0 || raw_count >= total {
            return Ok(all);
        }

        let offsets: Vec<usize> = (raw_count..total).step_by(raw_count).collect();
        let results: Vec<(usize, Vec<Ticket>)> = stream::iter(offsets.iter().copied())
            .map(|start_at| {
                let fields_ref = fields.clone();
                async move {
                    let start_s = start_at.to_string();
                    let data = self
                        .get_raw_data(
                            path,
                            &[
                                ("startAt", &start_s),
                                ("maxResults", "100"),
                                ("fields", &fields_ref),
                            ],
                        )
                        .await?;
                    let (_, _, tickets) = Self::decode_issue_page(&data, estimation_field_id)?;
                    Ok::<_, JiraffeError>((
                        start_at,
                        tickets.into_iter().filter(|t| !t.is_subtask).collect(),
                    ))
                }
            })
            .buffer_unordered(4)
            .try_collect()
            .await?;

        let by_offset: HashMap<usize, Vec<Ticket>> = results.into_iter().collect();
        for off in offsets {
            if let Some(tickets) = by_offset.get(&off) {
                all.extend(tickets.iter().cloned());
            }
        }
        Ok(all)
    }

    // MARK: - HTTP Plumbing

    async fn update_issue_field(
        &self,
        key: &str,
        field_id: &str,
        value: Value,
    ) -> Result<(), JiraffeError> {
        let mut fields = Map::new();
        fields.insert(field_id.to_string(), value);
        self.send_json(
            "PUT",
            &format!("/rest/api/3/issue/{key}"),
            &json!({ "fields": Value::Object(fields) }),
        )
        .await?;
        Ok(())
    }

    async fn send_json(
        &self,
        method: &str,
        path: &str,
        payload: &Value,
    ) -> Result<Vec<u8>, JiraffeError> {
        let body = serde_json::to_vec(payload).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        self.send_raw_data(method, path, &[], Some(body)).await
    }

    async fn get_raw_data(&self, path: &str, query: &[(&str, &str)]) -> Result<Vec<u8>, JiraffeError> {
        self.send_raw_data("GET", path, query, None).await
    }

    async fn send_raw_data(
        &self,
        method: &str,
        path: &str,
        query: &[(&str, &str)],
        body: Option<Vec<u8>>,
    ) -> Result<Vec<u8>, JiraffeError> {
        let mut url = Url::parse(&self.config.base_url).map_err(|e| {
            JiraffeError::InvalidConfiguration {
                message: format!("Invalid Jira base URL: {e}"),
            }
        })?;
        url.set_path(path);
        if !query.is_empty() {
            let mut pairs = url.query_pairs_mut();
            for (k, v) in query {
                pairs.append_pair(k, v);
            }
        }
        let mut headers = HashMap::new();
        headers.insert("Authorization".into(), self.config.basic_auth_header());
        headers.insert("Accept".into(), "application/json".into());
        if body.is_some() {
            headers.insert("Content-Type".into(), "application/json".into());
        }

        let resp = self
            .transport
            .send(HttpRequest {
                method: method.to_string(),
                url: url.to_string(),
                headers,
                body,
            })
            .await?;

        match resp.status {
            200..=299 => Ok(resp.body),
            401 | 403 => Err(JiraffeError::Unauthorized {
                service: "Jira".to_string(),
            }),
            code => Err(JiraffeError::jira_http(code, extract_jira_error(&resp.body))),
        }
    }

    // MARK: - Public Decoders & Helpers (Testable Directly)

    pub fn json_value_for_payload(payload: &DynamicFieldUpdatePayload) -> Value {
        match payload {
            DynamicFieldUpdatePayload::SingleOption {
                option,
                is_numeric_id,
            } => match option {
                None => Value::Null,
                Some(opt) => {
                    if *is_numeric_id {
                        if let Ok(num) = opt.id.parse::<i64>() {
                            return json!(num);
                        }
                    }
                    json!({ "id": opt.id })
                }
            },
            DynamicFieldUpdatePayload::MultiOption { options } => {
                Value::Array(options.iter().map(|o| json!({ "id": o.id })).collect())
            }
            DynamicFieldUpdatePayload::CascadingOption { parent, child } => match parent {
                None => Value::Null,
                Some(p) => match child {
                    Some(c) => json!({ "id": p.id, "child": { "id": c.id } }),
                    None => json!({ "id": p.id }),
                },
            },
            DynamicFieldUpdatePayload::Date { iso } => iso
                .as_deref()
                .filter(|s| !s.is_empty())
                .map(|s| json!(s))
                .unwrap_or(Value::Null),
            DynamicFieldUpdatePayload::Sprint { sprint } => {
                sprint.as_ref().map(|s| json!(s.id)).unwrap_or(Value::Null)
            }
            DynamicFieldUpdatePayload::User { assignee } => assignee
                .as_ref()
                .and_then(|u| u.account_id.as_deref())
                .filter(|s| !s.is_empty())
                .map(|id| json!({ "accountId": id }))
                .unwrap_or(Value::Null),
            DynamicFieldUpdatePayload::Number { value } => {
                value.map(|n| json!(n)).unwrap_or(Value::Null)
            }
            DynamicFieldUpdatePayload::Text { value } => value
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(|s| json!(s))
                .unwrap_or(Value::Null),
            DynamicFieldUpdatePayload::RichText { value } => value
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(|s| AdfBuilder::document_value(s, &HashMap::new()))
                .unwrap_or(Value::Null),
        }
    }

    pub fn deduplicate_transitions(transitions: Vec<JiraTransition>) -> Vec<JiraTransition> {
        let mut chosen: HashMap<String, JiraTransition> = HashMap::new();
        let mut order: Vec<String> = Vec::new();
        for t in transitions {
            let key = t.to_status.name.to_lowercase();
            if let Some(existing) = chosen.get(&key) {
                let existing_exact = existing.name.eq_ignore_ascii_case(&existing.to_status.name);
                let cand_exact = t.name.eq_ignore_ascii_case(&t.to_status.name);
                if cand_exact && !existing_exact {
                    chosen.insert(key, t);
                }
            } else {
                order.push(key.clone());
                chosen.insert(key, t);
            }
        }
        order.into_iter().filter_map(|k| chosen.remove(&k)).collect()
    }

    pub fn decode_issue_page(
        data: &[u8],
        estimation_field_id: &str,
    ) -> Result<(usize, usize, Vec<Ticket>), JiraffeError> {
        let root: Value = serde_json::from_slice(data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        let total = root.get("total").and_then(Value::as_u64).unwrap_or(0) as usize;
        let arr = root
            .get("issues")
            .and_then(Value::as_array)
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Jira".to_string(),
                detail: "Expected issues array.".to_string(),
            })?;
        let raw_count = arr.len();
        let tickets = arr
            .iter()
            .filter_map(|item| parse_ticket(item, estimation_field_id))
            .collect();
        Ok((total, raw_count, tickets))
    }

    pub fn decode_search_issues(
        data: &[u8],
        estimation_field_id: &str,
    ) -> Result<Vec<Ticket>, JiraffeError> {
        let (_, _, tickets) = Self::decode_issue_page(data, estimation_field_id)?;
        Ok(tickets)
    }

    pub fn decode_ticket_detail(
        data: &[u8],
        estimation_field_id: &str,
    ) -> Result<TicketDetail, JiraffeError> {
        let root: Value = serde_json::from_slice(data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        let id = root
            .get("id")
            .and_then(Value::as_str)
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Jira".to_string(),
                detail: "Missing ticket id.".to_string(),
            })?
            .to_string();
        let key = root
            .get("key")
            .and_then(Value::as_str)
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Jira".to_string(),
                detail: "Missing ticket key.".to_string(),
            })?
            .to_string();
        let fields = root
            .get("fields")
            .and_then(Value::as_object)
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Jira".to_string(),
                detail: "Missing ticket fields.".to_string(),
            })?;

        let summary = fields
            .get("summary")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let issue_type_name = fields
            .get("issuetype")
            .and_then(|v| v.get("name"))
            .and_then(Value::as_str)
            .unwrap_or("Task")
            .to_string();
        let status = fields
            .get("status")
            .and_then(parse_status)
            .unwrap_or_else(|| TicketStatus::new("Unknown", StatusCategory::Todo));
        let priority_name = fields
            .get("priority")
            .and_then(|v| v.get("name"))
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        let story_points = fields.get(estimation_field_id).and_then(parse_f64_flexible);
        let assignee = fields.get("assignee").and_then(parse_user);
        let reporter = fields.get("reporter").and_then(parse_user);
        let labels = fields
            .get("labels")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(Value::as_str)
                    .map(ToOwned::to_owned)
                    .collect()
            })
            .unwrap_or_default();
        let created_ms = fields
            .get("created")
            .and_then(Value::as_str)
            .and_then(parse_jira_timestamp_ms);
        let updated_ms = fields
            .get("updated")
            .and_then(Value::as_str)
            .and_then(parse_jira_timestamp_ms);

        let parent = fields.get("parent").and_then(|p| {
            let pkey = p.get("key")?.as_str()?.to_string();
            Some(ParentReference {
                key: pkey,
                summary: p.pointer("/fields/summary").and_then(Value::as_str).map(ToOwned::to_owned),
                issue_type_name: p
                    .pointer("/fields/issuetype/name")
                    .and_then(Value::as_str)
                    .map(ToOwned::to_owned),
            })
        });

        let subtasks = fields
            .get("subtasks")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|s| {
                        Some(LinkedSubtask {
                            id: s.get("id")?.as_str()?.to_string(),
                            key: s.get("key")?.as_str()?.to_string(),
                            summary: s
                                .pointer("/fields/summary")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string(),
                            issue_type_name: s
                                .pointer("/fields/issuetype/name")
                                .and_then(Value::as_str)
                                .unwrap_or("Sub-task")
                                .to_string(),
                            status: s
                                .pointer("/fields/status")
                                .and_then(parse_status)
                                .unwrap_or_else(|| TicketStatus::new("Unknown", StatusCategory::Todo)),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();

        let linked_issues = fields
            .get("issuelinks")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|l| {
                        let lid = l.get("id")?.as_str()?.to_string();
                        let (target, relationship) = if let Some(out) = l.get("outwardIssue") {
                            let rel = l
                                .pointer("/type/outward")
                                .or_else(|| l.pointer("/type/name"))
                                .and_then(Value::as_str)
                                .unwrap_or("relates to");
                            (out, rel)
                        } else if let Some(inw) = l.get("inwardIssue") {
                            let rel = l
                                .pointer("/type/inward")
                                .or_else(|| l.pointer("/type/name"))
                                .and_then(Value::as_str)
                                .unwrap_or("relates to");
                            (inw, rel)
                        } else {
                            return None;
                        };
                        Some(LinkedIssue {
                            id: lid,
                            relationship: relationship.to_string(),
                            key: target.get("key")?.as_str()?.to_string(),
                            summary: target
                                .pointer("/fields/summary")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string(),
                            issue_type_name: target
                                .pointer("/fields/issuetype/name")
                                .and_then(Value::as_str)
                                .unwrap_or("Task")
                                .to_string(),
                            status: target
                                .pointer("/fields/status")
                                .and_then(parse_status)
                                .unwrap_or_else(|| TicketStatus::new("Unknown", StatusCategory::Todo)),
                            priority_name: target
                                .pointer("/fields/priority/name")
                                .and_then(Value::as_str)
                                .map(ToOwned::to_owned),
                            assignee: target.pointer("/fields/assignee").and_then(parse_user),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();

        let description_blocks = match fields.get("description") {
            Some(v) if v.is_object() => AdfParser::parse_blocks(v, "desc"),
            Some(Value::String(s)) if !s.trim().is_empty() => vec![crate::models::RichBlock::Paragraph {
                id: "desc-plain".to_string(),
                markdown: s.clone(),
            }],
            _ => Vec::new(),
        };

        let comments = fields
            .get("comment")
            .and_then(|c| c.get("comments"))
            .and_then(Value::as_array)
            .map(|arr| arr.iter().filter_map(parse_comment_value).collect())
            .unwrap_or_default();

        let dynamic_fields = extract_dynamic_fields(&root, estimation_field_id, parent.is_some());

        Ok(TicketDetail {
            id,
            key,
            summary,
            issue_type_name,
            status,
            priority_name,
            story_points,
            assignee,
            reporter,
            labels,
            created_ms,
            updated_ms,
            parent,
            subtasks,
            linked_issues,
            pull_requests: Vec::new(),
            description_blocks,
            comments,
            dynamic_fields,
        })
    }

    pub fn decode_comment(data: &[u8]) -> Result<TicketComment, JiraffeError> {
        let val: Value = serde_json::from_slice(data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        parse_comment_value(&val).ok_or_else(|| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: "Invalid comment payload.".to_string(),
        })
    }

    pub fn decode_comment_page(data: &[u8]) -> Result<(Vec<TicketComment>, usize), JiraffeError> {
        let root: Value = serde_json::from_slice(data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        let items: Vec<TicketComment> = root
            .get("comments")
            .and_then(Value::as_array)
            .map(|arr| arr.iter().filter_map(parse_comment_value).collect())
            .unwrap_or_default();
        let total = root
            .get("total")
            .and_then(Value::as_u64)
            .map(|t| t as usize)
            .unwrap_or(items.len());
        Ok((items, total))
    }

    pub fn decode_dev_status_pr_application_types(data: &[u8]) -> Vec<String> {
        let Ok(root) = serde_json::from_slice::<Value>(data) else {
            return Vec::new();
        };
        let Some(by_type) = root
            .pointer("/summary/pullrequest/byInstanceType")
            .and_then(Value::as_object)
        else {
            return Vec::new();
        };
        let mut types: Vec<String> = by_type
            .iter()
            .filter(|(_, v)| v.get("count").and_then(Value::as_u64).unwrap_or(0) > 0)
            .map(|(k, _)| k.clone())
            .collect();
        types.sort();
        types
    }

    pub fn decode_dev_status_pull_requests(data: &[u8]) -> Vec<DevelopmentPullRequest> {
        let Ok(root) = serde_json::from_slice::<Value>(data) else {
            return Vec::new();
        };
        let mut results = Vec::new();
        for entry in root
            .get("detail")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[])
        {
            for pr in entry
                .get("pullRequests")
                .and_then(Value::as_array)
                .map(Vec::as_slice)
                .unwrap_or(&[])
            {
                let Some(url_str) = pr.get("url").and_then(Value::as_str) else {
                    continue;
                };
                if !JiraConfig::is_allowed_external_url(url_str, false) {
                    continue;
                }
                let reviewers = pr
                    .get("reviewers")
                    .and_then(Value::as_array)
                    .map(Vec::as_slice)
                    .unwrap_or(&[]);
                let approved = reviewers
                    .iter()
                    .filter(|r| r.get("approved").and_then(Value::as_bool) == Some(true))
                    .count() as i32;
                let id = pr
                    .get("id")
                    .and_then(Value::as_str)
                    .map(ToOwned::to_owned)
                    .unwrap_or_else(|| {
                        Url::parse(url_str)
                            .ok()
                            .and_then(|u| u.path_segments()?.next_back().map(ToOwned::to_owned))
                            .unwrap_or_else(|| url_str.to_string())
                    });
                let title = pr
                    .get("name")
                    .and_then(Value::as_str)
                    .or_else(|| pr.get("id").and_then(Value::as_str))
                    .unwrap_or("Pull Request")
                    .to_string();
                results.push(DevelopmentPullRequest {
                    id,
                    title,
                    status: PullRequestStatus::from_jira_status(
                        pr.get("status").and_then(Value::as_str),
                    ),
                    url: url_str.to_string(),
                    author_name: pr.pointer("/author/name").and_then(Value::as_str).map(ToOwned::to_owned),
                    author_avatar_url: pr
                        .pointer("/author/avatar")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned),
                    repository_name: pr
                        .get("repositoryName")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned),
                    source_branch: pr
                        .pointer("/source/branch")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned),
                    destination_branch: pr
                        .pointer("/destination/branch")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned),
                    last_updated_ms: pr
                        .get("lastUpdate")
                        .and_then(Value::as_str)
                        .and_then(parse_jira_timestamp_ms),
                    approved_reviewer_count: approved,
                    total_reviewer_count: reviewers.len() as i32,
                });
            }
        }
        results
    }

    pub fn decode_transitions(data: &[u8]) -> Result<Vec<JiraTransition>, JiraffeError> {
        let root: Value = serde_json::from_slice(data).map_err(|e| JiraffeError::DecodingError {
            service: "Jira".to_string(),
            detail: e.to_string(),
        })?;
        let arr = root
            .get("transitions")
            .and_then(Value::as_array)
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Jira".to_string(),
                detail: "Expected transitions array.".to_string(),
            })?;

        let mut out = Vec::new();
        for item in arr {
            let (Some(id), Some(name), Some(to_status)) = (
                item.get("id").and_then(Value::as_str),
                item.get("name").and_then(Value::as_str),
                item.get("to").and_then(parse_status),
            ) else {
                continue;
            };
            let has_screen = item.get("hasScreen").and_then(Value::as_bool).unwrap_or(false);
            let mut fields = Vec::new();

            if let Some(fmap) = item.get("fields").and_then(Value::as_object) {
                for (field_id, meta) in fmap {
                    let Some(meta_obj) = meta.as_object() else {
                        continue;
                    };
                    let display_name = meta_obj
                        .get("name")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .unwrap_or(field_id)
                        .to_string();
                    let is_required = meta_obj
                        .get("required")
                        .and_then(Value::as_bool)
                        .unwrap_or(false);
                    let schema = meta_obj.get("schema").and_then(Value::as_object);
                    let schema_type = schema
                        .and_then(|s| s.get("type"))
                        .and_then(Value::as_str)
                        .unwrap_or("");
                    let schema_items = schema
                        .and_then(|s| s.get("items"))
                        .and_then(Value::as_str)
                        .unwrap_or("");
                    let schema_custom = schema
                        .and_then(|s| s.get("custom"))
                        .and_then(Value::as_str)
                        .unwrap_or("");
                    let ops: Vec<&str> = meta_obj
                        .get("operations")
                        .and_then(Value::as_array)
                        .map(|a| a.iter().filter_map(Value::as_str).collect())
                        .unwrap_or_default();
                    let allowed_raw = meta_obj
                        .get("allowedValues")
                        .and_then(Value::as_array)
                        .map(Vec::as_slice)
                        .unwrap_or(&[]);
                    let allowed_options = parse_allowed_options(allowed_raw);
                    let is_sprint_field = schema_custom.ends_with("gh-sprint");
                    let is_rich_text_field = schema_custom.ends_with("textarea");
                    let edit_kind = resolve_edit_kind(
                        schema_type,
                        schema_items,
                        schema_custom,
                        is_rich_text_field,
                        &ops,
                        allowed_raw,
                        &allowed_options,
                        true,
                    );
                    let default_val = meta_obj.get("defaultValue");
                    let (default_ids, default_child) =
                        extract_selected_option_ids(default_val, is_sprint_field);
                    let default_text = default_val.and_then(|v| {
                        v.as_str()
                            .map(ToOwned::to_owned)
                            .or_else(|| v.as_i64().map(|n| n.to_string()))
                            .or_else(|| v.as_f64().map(|n| n.to_string()))
                    });
                    fields.push(JiraTransitionField {
                        id: field_id.clone(),
                        name: display_name,
                        is_required,
                        is_sprint_field,
                        is_rich_text_field,
                        edit_kind,
                        allowed_options,
                        default_option_ids: default_ids,
                        default_child_option_id: default_child,
                        default_text,
                    });
                }
            }
            fields.sort_by(|a, b| {
                b.is_required
                    .cmp(&a.is_required)
                    .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
            });
            out.push(JiraTransition {
                id: id.to_string(),
                name: name.to_string(),
                to_status,
                has_screen,
                fields,
            });
        }
        Ok(out)
    }
}

// MARK: - Private JSON Parsing Helpers

fn extract_jira_error(data: &[u8]) -> String {
    if let Ok(val) = serde_json::from_slice::<Value>(data) {
        let mut parts = Vec::new();
        if let Some(arr) = val.get("errorMessages").and_then(Value::as_array) {
            for m in arr.iter().filter_map(Value::as_str).filter(|s| !s.is_empty()) {
                parts.push(m.to_string());
            }
        }
        if let Some(map) = val.get("errors").and_then(Value::as_object) {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            for k in keys {
                if let Some(msg) = map.get(k).and_then(Value::as_str).filter(|s| !s.is_empty()) {
                    parts.push(format!("{k}: {msg}"));
                }
            }
        }
        if !parts.is_empty() {
            return parts.join("; ");
        }
        if let Some(msg) = val.get("message").and_then(Value::as_str).filter(|s| !s.is_empty()) {
            return msg.to_string();
        }
    }
    String::from_utf8_lossy(&data[..data.len().min(200)])
        .trim()
        .to_string()
}

fn parse_status(val: &Value) -> Option<TicketStatus> {
    let name = val.get("name")?.as_str()?.to_string();
    let cat_key = val.pointer("/statusCategory/key").and_then(Value::as_str);
    Some(TicketStatus::new(name, StatusCategory::from_jira_key(cat_key)))
}

fn parse_user(val: &Value) -> Option<Assignee> {
    let display_name = val.get("displayName")?.as_str()?.to_string();
    let account_id = val.get("accountId").and_then(Value::as_str).map(ToOwned::to_owned);
    let avatar_url = val
        .get("avatarUrls")
        .and_then(Value::as_object)
        .and_then(|urls| {
            urls.get("48x48")
                .or_else(|| urls.get("32x32"))
                .or_else(|| urls.get("24x24"))
                .or_else(|| urls.values().next())
                .and_then(Value::as_str)
                .map(ToOwned::to_owned)
        });
    Some(Assignee {
        account_id,
        display_name,
        avatar_url,
    })
}

fn parse_sprint(val: &Value) -> Option<Sprint> {
    let id = val.get("id")?.as_i64()?;
    let name = val.get("name")?.as_str()?.to_string();
    let state = SprintState::from_raw(val.get("state").and_then(Value::as_str).unwrap_or(""));
    let start_date_ms = val
        .get("startDate")
        .and_then(Value::as_str)
        .and_then(parse_jira_timestamp_ms);
    let end_date_ms = val
        .get("endDate")
        .and_then(Value::as_str)
        .and_then(parse_jira_timestamp_ms);
    let origin_board_id = val.get("originBoardId").and_then(Value::as_i64);
    let goal = val
        .get("goal")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    Some(Sprint {
        id,
        name,
        state,
        start_date_ms,
        end_date_ms,
        origin_board_id,
        goal,
    })
}

fn parse_f64_flexible(val: &Value) -> Option<f64> {
    if let Some(f) = val.as_f64() {
        return Some(f);
    }
    if let Some(i) = val.as_i64() {
        return Some(i as f64);
    }
    val.as_str().and_then(|s| s.trim().parse::<f64>().ok())
}

fn parse_ticket(item: &Value, estimation_field_id: &str) -> Option<Ticket> {
    let id = item.get("id")?.as_str()?.to_string();
    let key = item.get("key")?.as_str()?.to_string();
    let fields = item.get("fields")?;
    let summary = fields
        .get("summary")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    let issue_type_name = fields
        .pointer("/issuetype/name")
        .and_then(Value::as_str)
        .unwrap_or("Task")
        .to_string();
    let is_subtask = fields
        .pointer("/issuetype/subtask")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let status = fields
        .get("status")
        .and_then(parse_status)
        .unwrap_or_else(|| TicketStatus::new("Unknown", StatusCategory::Todo));
    let priority_name = fields
        .pointer("/priority/name")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    let story_points = fields.get(estimation_field_id).and_then(parse_f64_flexible);
    let assignee = fields.get("assignee").and_then(parse_user);
    let parent_key = fields
        .pointer("/parent/key")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);

    Some(Ticket {
        id,
        key,
        summary,
        issue_type_name,
        is_subtask,
        status,
        priority_name,
        story_points,
        assignee,
        parent_key,
    })
}

fn parse_comment_value(val: &Value) -> Option<TicketComment> {
    let id = val
        .get("id")
        .and_then(|v| v.as_str().map(ToOwned::to_owned).or_else(|| v.as_i64().map(|n| n.to_string())))?;
    let parent_id = val.get("parentId").and_then(|v| {
        v.as_str()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| v.as_i64().map(|n| n.to_string()))
    });
    let author = val.get("author").and_then(parse_user);
    let created_ms = val
        .get("created")
        .and_then(Value::as_str)
        .and_then(parse_jira_timestamp_ms);
    let updated_ms = val
        .get("updated")
        .and_then(Value::as_str)
        .and_then(parse_jira_timestamp_ms);
    let blocks = val
        .get("body")
        .filter(|b| b.is_object())
        .map(|b| AdfParser::parse_blocks(b, &format!("c-{id}")))
        .unwrap_or_default();
    Some(TicketComment {
        id,
        parent_id,
        author,
        created_ms,
        updated_ms,
        blocks,
    })
}

fn extract_dynamic_fields(
    root: &Value,
    estimation_field_id: &str,
    has_parent: bool,
) -> Vec<DynamicIssueField> {
    let (Some(meta_fields), Some(raw_values)) = (
        root.pointer("/editmeta/fields").and_then(Value::as_object),
        root.get("fields").and_then(Value::as_object),
    ) else {
        return Vec::new();
    };

    let mut excluded: HashSet<&str> = BUILTIN_HANDLED_FIELD_KEYS.iter().copied().collect();
    excluded.insert(estimation_field_id);

    let mut collected = Vec::new();
    for (field_id, meta) in meta_fields {
        if excluded.contains(field_id.as_str()) {
            continue;
        }
        let Some(meta_obj) = meta.as_object() else {
            continue;
        };
        let Some(display_name) = meta_obj
            .get("name")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        else {
            continue;
        };
        let schema = meta_obj.get("schema").and_then(Value::as_object);
        let schema_type = schema.and_then(|s| s.get("type")).and_then(Value::as_str).unwrap_or("");
        let schema_items = schema.and_then(|s| s.get("items")).and_then(Value::as_str).unwrap_or("");
        let schema_custom = schema
            .and_then(|s| s.get("custom"))
            .and_then(Value::as_str)
            .unwrap_or("");

        if (has_parent && schema_custom.ends_with("gh-epic-link"))
            || schema_custom.ends_with("devsummarycf")
        {
            continue;
        }

        let is_rich_text = schema_custom.ends_with("textarea");
        let is_sprint = schema_custom.ends_with("gh-sprint");
        let raw_value = raw_values.get(field_id);
        let parsed_value = parse_dynamic_field_value(raw_value, schema_type, schema_custom);
        let ops: Vec<&str> = meta_obj
            .get("operations")
            .and_then(Value::as_array)
            .map(|a| a.iter().filter_map(Value::as_str).collect())
            .unwrap_or_default();
        let allowed_raw = meta_obj
            .get("allowedValues")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        let allowed_options = parse_allowed_options(allowed_raw);
        let edit_kind = resolve_edit_kind(
            schema_type,
            schema_items,
            schema_custom,
            is_rich_text,
            &ops,
            allowed_raw,
            &allowed_options,
            false,
        );
        let (selected_ids, selected_child_id) = extract_selected_option_ids(raw_value, is_sprint);

        let effective_rich =
            is_rich_text || parsed_value.as_ref().map(|v| v.is_rich_text()).unwrap_or(false);
        collected.push(DynamicIssueField {
            id: field_id.clone(),
            name: display_name.to_string(),
            value: parsed_value,
            is_rich_text_field: effective_rich,
            is_sprint_field: is_sprint,
            edit_kind,
            allowed_options,
            selected_option_ids: selected_ids,
            selected_child_option_id: selected_child_id,
        });
    }

    collected.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    collected
}

#[allow(clippy::too_many_arguments)]
fn resolve_edit_kind(
    schema_type: &str,
    schema_items: &str,
    schema_custom: &str,
    is_rich_text: bool,
    operations: &[&str],
    allowed_raw: &[Value],
    allowed_options: &[DynamicFieldOption],
    allow_rich_text: bool,
) -> DynamicFieldEditKind {
    if !operations.is_empty() && !operations.contains(&"set") && !operations.contains(&"add") {
        return DynamicFieldEditKind::ReadOnly;
    }
    if schema_custom.ends_with("gh-sprint") {
        return DynamicFieldEditKind::Sprint;
    }
    if schema_type == "timetracking" {
        return DynamicFieldEditKind::ReadOnly;
    }
    if is_rich_text {
        return if allow_rich_text {
            DynamicFieldEditKind::RichText
        } else {
            DynamicFieldEditKind::ReadOnly
        };
    }
    match schema_type {
        "date" => DynamicFieldEditKind::Date,
        "user" => DynamicFieldEditKind::User,
        "number" => DynamicFieldEditKind::Number,
        "option-with-child" => {
            if allowed_options.is_empty() {
                DynamicFieldEditKind::ReadOnly
            } else {
                DynamicFieldEditKind::CascadingOption
            }
        }
        "option" | "option2" | "resolution" | "priority" | "securitylevel" => {
            if allowed_options.is_empty() {
                return DynamicFieldEditKind::ReadOnly;
            }
            let first_numeric = allowed_raw
                .first()
                .and_then(|v| v.get("id"))
                .map(|id| id.is_number())
                .unwrap_or(false);
            DynamicFieldEditKind::SingleOption {
                is_numeric_id: schema_type == "option2" || first_numeric,
            }
        }
        "array" => {
            if matches!(schema_items, "option" | "component" | "version") && !allowed_options.is_empty() {
                DynamicFieldEditKind::MultiOption
            } else {
                DynamicFieldEditKind::ReadOnly
            }
        }
        "string" => DynamicFieldEditKind::Text,
        _ => DynamicFieldEditKind::ReadOnly,
    }
}

fn parse_allowed_options(raw_array: &[Value]) -> Vec<DynamicFieldOption> {
    let mut options = Vec::new();
    for el in raw_array {
        let Some(obj) = el.as_object() else { continue };
        if obj.get("archived").and_then(Value::as_bool) == Some(true) {
            continue;
        }
        let id = obj.get("id").and_then(|v| {
            v.as_str()
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .or_else(|| v.as_i64().map(|n| n.to_string()))
        });
        let label = obj
            .get("value")
            .and_then(Value::as_str)
            .or_else(|| obj.get("name").and_then(Value::as_str))
            .filter(|s| !s.is_empty());
        let (Some(id), Some(label)) = (id, label) else {
            continue;
        };
        let children = obj
            .get("children")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|c| {
                        let co = c.as_object()?;
                        if co.get("archived").and_then(Value::as_bool) == Some(true) {
                            return None;
                        }
                        let cid = co.get("id").and_then(|v| {
                            v.as_str()
                                .filter(|s| !s.is_empty())
                                .map(ToOwned::to_owned)
                                .or_else(|| v.as_i64().map(|n| n.to_string()))
                        })?;
                        let clabel = co
                            .get("value")
                            .and_then(Value::as_str)
                            .or_else(|| co.get("name").and_then(Value::as_str))
                            .filter(|s| !s.is_empty())?;
                        Some(DynamicFieldChildOption {
                            id: cid,
                            label: clabel.to_string(),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();
        options.push(DynamicFieldOption {
            id,
            label: label.to_string(),
            children,
        });
    }
    options
}

fn extract_selected_option_ids(
    raw_value: Option<&Value>,
    is_sprint_field: bool,
) -> (Vec<String>, Option<String>) {
    let Some(val) = raw_value.filter(|v| !v.is_null()) else {
        return (Vec::new(), None);
    };
    let id_of = |v: &Value| -> Option<String> {
        v.get("id").and_then(|id| {
            id.as_str()
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .or_else(|| id.as_i64().map(|n| n.to_string()))
        })
    };
    if val.is_object() {
        let parent_id = id_of(val);
        let child_id = val.get("child").and_then(id_of);
        return (parent_id.into_iter().collect(), child_id);
    }
    if let Some(arr) = val.as_array() {
        if is_sprint_field {
            let preferred = arr
                .iter()
                .find(|v| {
                    v.get("state")
                        .and_then(Value::as_str)
                        .map(|s| s.eq_ignore_ascii_case("active"))
                        .unwrap_or(false)
                })
                .or_else(|| {
                    arr.iter().find(|v| {
                        v.get("state")
                            .and_then(Value::as_str)
                            .map(|s| s.eq_ignore_ascii_case("future"))
                            .unwrap_or(false)
                    })
                })
                .or_else(|| arr.last());
            return (preferred.and_then(id_of).into_iter().collect(), None);
        }
        let ids: Vec<String> = arr.iter().filter_map(id_of).collect();
        return (ids, None);
    }
    (Vec::new(), None)
}

fn parse_dynamic_field_value(
    raw_value: Option<&Value>,
    schema_type: &str,
    schema_custom: &str,
) -> Option<DynamicFieldValue> {
    let val = raw_value.filter(|v| !v.is_null())?;
    match val {
        Value::String(s) => {
            let t = s.trim();
            if t.is_empty() {
                return None;
            }
            if schema_type == "date" {
                Some(DynamicFieldValue::Date { iso: t.to_string() })
            } else {
                Some(DynamicFieldValue::Text { value: t.to_string() })
            }
        }
        Value::Bool(b) => Some(DynamicFieldValue::Text {
            value: if *b { "Yes" } else { "No" }.to_string(),
        }),
        Value::Number(n) => n.as_f64().map(|f| DynamicFieldValue::Text {
            value: format_story_points(f),
        }),
        Value::Object(obj) => {
            if obj.get("type").and_then(Value::as_str) == Some("doc") {
                let blocks = AdfParser::parse_blocks(val, "b");
                return if blocks.is_empty() {
                    None
                } else {
                    Some(DynamicFieldValue::RichText { blocks })
                };
            }
            if (schema_type == "user" || obj.contains_key("accountId"))
                && obj.get("displayName").and_then(Value::as_str).is_some()
            {
                return parse_user(val).map(|user| DynamicFieldValue::User { user });
            }
            if schema_type == "timetracking" {
                let mut parts = Vec::new();
                if let Some(spent) = obj.get("timeSpent").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                    parts.push(format!("Logged {spent}"));
                }
                if let Some(rem) = obj
                    .get("remainingEstimate")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                {
                    parts.push(format!("Remaining {rem}"));
                }
                if parts.is_empty() {
                    if let Some(orig) = obj
                        .get("originalEstimate")
                        .and_then(Value::as_str)
                        .filter(|s| !s.is_empty())
                    {
                        parts.push(format!("Est. {orig}"));
                    }
                }
                return (!parts.is_empty()).then(|| DynamicFieldValue::Text {
                    value: parts.join(" · "),
                });
            }
            if let Some(v) = obj.get("value").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                if let Some(cv) = obj
                    .get("child")
                    .and_then(|c| c.get("value"))
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                {
                    return Some(DynamicFieldValue::Text {
                        value: format!("{v} › {cv}"),
                    });
                }
                return Some(DynamicFieldValue::Text {
                    value: v.to_string(),
                });
            }
            if let Some(n) = obj.get("name").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                return Some(DynamicFieldValue::Text {
                    value: n.to_string(),
                });
            }
            obj.get("key")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(|k| DynamicFieldValue::Text {
                    value: k.to_string(),
                })
        }
        Value::Array(arr) => {
            if arr.is_empty() {
                return None;
            }
            if schema_custom.ends_with("gh-sprint") {
                let mut sprints: Vec<&Value> = arr.iter().filter(|v| v.is_object()).collect();
                let rank = |s: &str| match s {
                    "active" => 0,
                    "future" => 1,
                    _ => 2,
                };
                sprints.sort_by(|l, r| {
                    let ls = l.get("state").and_then(Value::as_str).unwrap_or("").to_ascii_lowercase();
                    let rs = r.get("state").and_then(Value::as_str).unwrap_or("").to_ascii_lowercase();
                    rank(&ls).cmp(&rank(&rs)).then_with(|| {
                        r.get("id")
                            .and_then(Value::as_i64)
                            .unwrap_or(0)
                            .cmp(&l.get("id").and_then(Value::as_i64).unwrap_or(0))
                    })
                });
                let names: Vec<String> = sprints
                    .into_iter()
                    .filter_map(|v| v.get("name").and_then(Value::as_str).filter(|s| !s.is_empty()))
                    .map(ToOwned::to_owned)
                    .collect();
                if names.is_empty() {
                    return None;
                }
                return if names.len() == 1 {
                    Some(DynamicFieldValue::Text {
                        value: names[0].clone(),
                    })
                } else {
                    Some(DynamicFieldValue::Tags { values: names })
                };
            }

            let items: Vec<String> = arr
                .iter()
                .filter_map(|el| {
                    if let Some(s) = el.as_str().filter(|s| !s.is_empty()) {
                        return Some(s.to_string());
                    }
                    el.get("value")
                        .or_else(|| el.get("name"))
                        .or_else(|| el.get("displayName"))
                        .or_else(|| el.get("key"))
                        .and_then(Value::as_str)
                        .filter(|s| !s.is_empty())
                        .map(ToOwned::to_owned)
                })
                .collect();
            (!items.is_empty()).then_some(DynamicFieldValue::Tags { values: items })
        }
        Value::Null => None,
    }
}

fn prefill_payload_for(
    field: &JiraTransitionField,
    raw_value: &Value,
    available_sprints: &[Sprint],
) -> Option<DynamicFieldUpdatePayload> {
    match field.edit_kind {
        DynamicFieldEditKind::SingleOption { is_numeric_id } => {
            let (ids, _) = extract_selected_option_ids(Some(raw_value), false);
            let first = ids.first()?;
            let matched = field.allowed_options.iter().find(|o| &o.id == first)?.clone();
            Some(DynamicFieldUpdatePayload::SingleOption {
                option: Some(matched),
                is_numeric_id,
            })
        }
        DynamicFieldEditKind::MultiOption => {
            let (ids, _) = extract_selected_option_ids(Some(raw_value), false);
            let set: HashSet<&str> = ids.iter().map(String::as_str).collect();
            let matches: Vec<DynamicFieldOption> = field
                .allowed_options
                .iter()
                .filter(|o| set.contains(o.id.as_str()))
                .cloned()
                .collect();
            (!matches.is_empty()).then_some(DynamicFieldUpdatePayload::MultiOption { options: matches })
        }
        DynamicFieldEditKind::CascadingOption => {
            let (ids, child_id) = extract_selected_option_ids(Some(raw_value), false);
            let pid = ids.first()?;
            let parent = field.allowed_options.iter().find(|o| &o.id == pid)?.clone();
            let child = child_id
                .as_deref()
                .and_then(|cid| parent.children.iter().find(|c| c.id == cid).cloned());
            Some(DynamicFieldUpdatePayload::CascadingOption {
                parent: Some(parent),
                child,
            })
        }
        DynamicFieldEditKind::Sprint => {
            let (ids, _) = extract_selected_option_ids(Some(raw_value), true);
            let int_id = ids.first()?.parse::<i64>().ok()?;
            if let Some(s) = available_sprints.iter().find(|s| s.id == int_id) {
                return Some(DynamicFieldUpdatePayload::Sprint {
                    sprint: Some(s.clone()),
                });
            }
            if let Some(arr) = raw_value.as_array() {
                if let Some(s) = arr.iter().filter_map(parse_sprint).find(|s| s.id == int_id) {
                    return Some(DynamicFieldUpdatePayload::Sprint { sprint: Some(s) });
                }
            }
            None
        }
        DynamicFieldEditKind::Date => raw_value
            .as_str()
            .filter(|s| !s.is_empty())
            .map(|s| DynamicFieldUpdatePayload::Date {
                iso: Some(s.to_string()),
            }),
        DynamicFieldEditKind::User => parse_user(raw_value).map(|u| DynamicFieldUpdatePayload::User {
            assignee: Some(u),
        }),
        DynamicFieldEditKind::Number => parse_f64_flexible(raw_value).map(|v| {
            DynamicFieldUpdatePayload::Number { value: Some(v) }
        }),
        DynamicFieldEditKind::Text => raw_value
            .as_str()
            .filter(|s| !s.is_empty())
            .map(|s| DynamicFieldUpdatePayload::Text {
                value: Some(s.to_string()),
            }),
        DynamicFieldEditKind::RichText => {
            if let Some(s) = raw_value.as_str().filter(|s| !s.is_empty()) {
                return Some(DynamicFieldUpdatePayload::RichText {
                    value: Some(s.to_string()),
                });
            }
            if raw_value.is_object() {
                let blocks = AdfParser::parse_blocks(raw_value, "prefill");
                let md = AdfMarkdownSerializer::markdown(&blocks);
                if !md.is_empty() {
                    return Some(DynamicFieldUpdatePayload::RichText { value: Some(md) });
                }
            }
            None
        }
        DynamicFieldEditKind::ReadOnly => None,
    }
}
