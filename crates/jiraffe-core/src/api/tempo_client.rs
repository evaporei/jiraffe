use std::collections::HashMap;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use url::Url;

use crate::api::transport::{HttpRequest, HttpTransport};
use crate::config::JiraConfig;
use crate::error::JiraffeError;
use crate::models::{TempoDaySchedule, TempoDurationFormatter, TempoWorklog};

pub const DEFAULT_TEMPO_BASE_URL: &str = "https://api.tempo.io";

#[derive(Clone)]
pub struct TempoClient {
    pub api_token: String,
    pub base_url: String,
    transport: Arc<dyn HttpTransport>,
}

impl TempoClient {
    pub fn new(api_token: impl Into<String>, transport: Arc<dyn HttpTransport>) -> Self {
        Self {
            api_token: api_token.into(),
            base_url: DEFAULT_TEMPO_BASE_URL.to_string(),
            transport,
        }
    }

    pub fn with_base_url(
        api_token: impl Into<String>,
        base_url: impl Into<String>,
        transport: Arc<dyn HttpTransport>,
    ) -> Self {
        Self {
            api_token: api_token.into(),
            base_url: base_url.into(),
            transport,
        }
    }

    pub async fn fetch_worklogs(
        &self,
        account_id: &str,
        from: &str,
        to: &str,
    ) -> Result<Vec<TempoWorklog>, JiraffeError> {
        let base_host = Url::parse(&self.base_url)
            .ok()
            .and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase()));

        let mut next_url = Some(self.make_url(
            &format!("/4/worklogs/user/{account_id}"),
            &[("from", from), ("to", to), ("limit", "1000")],
        )?);
        let mut all = Vec::new();
        let mut pages = 0usize;

        while let Some(url) = next_url {
            if pages >= 20 {
                break;
            }
            pages += 1;
            let data = self.send_raw("GET", &url, None).await?;
            let page: TempoWorklogsPageDto =
                serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
                    service: "Tempo".to_string(),
                    detail: e.to_string(),
                })?;
            all.extend(page.results.into_iter().map(WorklogDto::to_domain));

            next_url = page
                .metadata
                .and_then(|m| m.next)
                .filter(|cand| {
                    JiraConfig::is_secure_base_url(cand)
                        && Url::parse(cand)
                            .ok()
                            .and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase()))
                            == base_host
                });
        }
        Ok(all)
    }

    pub async fn fetch_user_schedule(
        &self,
        account_id: &str,
        from: &str,
        to: &str,
    ) -> Result<HashMap<String, TempoDaySchedule>, JiraffeError> {
        let url = self.make_url(
            &format!("/4/user-schedule/{account_id}"),
            &[("from", from), ("to", to)],
        )?;
        let data = self.send_raw("GET", &url, None).await?;
        let resp: TempoScheduleResponseDto =
            serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
                service: "Tempo".to_string(),
                detail: e.to_string(),
            })?;
        let mut by_date = HashMap::with_capacity(resp.results.len());
        for item in resp.results {
            by_date.insert(
                item.date.clone(),
                TempoDaySchedule {
                    date: item.date,
                    required_seconds: item.required_seconds.max(0),
                    day_type: item.day_type.unwrap_or_else(|| "WORKING_DAY".to_string()),
                },
            );
        }
        Ok(by_date)
    }

    pub async fn create_worklog(
        &self,
        author_account_id: &str,
        issue_id: i64,
        start_date: &str,
        start_time_seconds: i32,
        time_spent_seconds: i32,
        description: Option<&str>,
    ) -> Result<TempoWorklog, JiraffeError> {
        self.save_worklog(
            "POST",
            "/4/worklogs",
            author_account_id,
            issue_id,
            start_date,
            start_time_seconds,
            time_spent_seconds,
            description,
        )
        .await
    }

    pub async fn update_worklog(
        &self,
        id: i64,
        author_account_id: &str,
        issue_id: i64,
        start_date: &str,
        start_time_seconds: i32,
        time_spent_seconds: i32,
        description: Option<&str>,
    ) -> Result<TempoWorklog, JiraffeError> {
        self.save_worklog(
            "PUT",
            &format!("/4/worklogs/{id}"),
            author_account_id,
            issue_id,
            start_date,
            start_time_seconds,
            time_spent_seconds,
            description,
        )
        .await
    }

    /// Tempo REST API v4 `PUT /4/worklogs/{id}` silently ignores `issueId` changes.
    /// When reassigning a worklog to a different Jira ticket, create the new worklog first
    /// (so logged time is never lost on error) and then delete the old worklog (rolling back
    /// the newly created worklog if delete fails).
    pub async fn update_or_reassign_worklog(
        &self,
        existing_id: i64,
        existing_issue_id: i64,
        author_account_id: &str,
        target_issue_id: i64,
        start_date: &str,
        start_time_seconds: i32,
        time_spent_seconds: i32,
        description: Option<&str>,
    ) -> Result<TempoWorklog, JiraffeError> {
        if target_issue_id != existing_issue_id {
            let created = self
                .create_worklog(
                    author_account_id,
                    target_issue_id,
                    start_date,
                    start_time_seconds,
                    time_spent_seconds,
                    description,
                )
                .await?;
            if let Err(delete_err) = self.delete_worklog(existing_id).await {
                let _ = self.delete_worklog(created.id).await;
                return Err(delete_err);
            }
            Ok(created)
        } else {
            self.update_worklog(
                existing_id,
                author_account_id,
                existing_issue_id,
                start_date,
                start_time_seconds,
                time_spent_seconds,
                description,
            )
            .await
        }
    }

    pub async fn delete_worklog(&self, id: i64) -> Result<(), JiraffeError> {
        let url = self.make_url(&format!("/4/worklogs/{id}"), &[])?;
        let _ = self.send_raw("DELETE", &url, None).await?;
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    async fn save_worklog(
        &self,
        method: &str,
        path: &str,
        author_account_id: &str,
        issue_id: i64,
        start_date: &str,
        start_time_seconds: i32,
        time_spent_seconds: i32,
        description: Option<&str>,
    ) -> Result<TempoWorklog, JiraffeError> {
        let url = self.make_url(path, &[])?;
        let clamped_dur = time_spent_seconds.max(60);
        let cleaned_desc = description
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);

        let payload = WorklogMutationPayload {
            author_account_id: author_account_id.to_string(),
            issue_id,
            start_date: start_date.to_string(),
            start_time: TempoDurationFormatter::format_clock_for_api(start_time_seconds),
            time_spent_seconds: clamped_dur,
            billable_seconds: clamped_dur,
            description: cleaned_desc,
        };
        let body = serde_json::to_vec(&payload).map_err(|e| JiraffeError::DecodingError {
            service: "Tempo".to_string(),
            detail: e.to_string(),
        })?;
        let data = self.send_raw(method, &url, Some(body)).await?;
        let saved: WorklogDto =
            serde_json::from_slice(&data).map_err(|e| JiraffeError::DecodingError {
                service: "Tempo".to_string(),
                detail: e.to_string(),
            })?;
        Ok(saved.to_domain())
    }

    fn make_url(&self, path: &str, query: &[(&str, &str)]) -> Result<String, JiraffeError> {
        if self.api_token.trim().is_empty() {
            return Err(JiraffeError::MissingTempoToken);
        }
        let mut url = Url::parse(&self.base_url).map_err(|e| JiraffeError::NetworkError {
            service: "Tempo".to_string(),
            detail: e.to_string(),
        })?;
        url.set_path(path);
        if !query.is_empty() {
            let mut pairs = url.query_pairs_mut();
            for (k, v) in query {
                pairs.append_pair(k, v);
            }
        }
        Ok(url.to_string())
    }

    async fn send_raw(
        &self,
        method: &str,
        url: &str,
        body: Option<Vec<u8>>,
    ) -> Result<Vec<u8>, JiraffeError> {
        if self.api_token.trim().is_empty() {
            return Err(JiraffeError::MissingTempoToken);
        }
        let mut headers = HashMap::new();
        headers.insert("Authorization".into(), format!("Bearer {}", self.api_token));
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
                service: "Tempo".to_string(),
            }),
            code => {
                let snippet = String::from_utf8_lossy(&resp.body[..resp.body.len().min(300)])
                    .trim()
                    .to_string();
                Err(JiraffeError::tempo_http(code, snippet))
            }
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct WorklogMutationPayload {
    author_account_id: String,
    issue_id: i64,
    start_date: String,
    start_time: String,
    time_spent_seconds: i32,
    billable_seconds: i32,
    #[serde(skip_serializing_if = "Option::is_none")]
    description: Option<String>,
}

#[derive(Deserialize)]
struct TempoWorklogsPageDto {
    metadata: Option<MetadataDto>,
    results: Vec<WorklogDto>,
}

#[derive(Deserialize)]
struct MetadataDto {
    next: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WorklogDto {
    tempo_worklog_id: i64,
    issue: IssueRefDto,
    time_spent_seconds: i32,
    billable_seconds: Option<i32>,
    start_date: String,
    start_time: Option<String>,
    description: Option<String>,
}

#[derive(Deserialize)]
struct IssueRefDto {
    id: i64,
}

impl WorklogDto {
    fn to_domain(self) -> TempoWorklog {
        let desc = self
            .description
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        TempoWorklog {
            id: self.tempo_worklog_id,
            issue_id: self.issue.id,
            issue: None,
            start_date: self.start_date,
            start_time_seconds: TempoDurationFormatter::parse_start_time_seconds(
                self.start_time.as_deref(),
            ),
            time_spent_seconds: self.time_spent_seconds.max(0),
            billable_seconds: self.billable_seconds,
            description: desc,
        }
    }
}

#[derive(Deserialize)]
struct TempoScheduleResponseDto {
    results: Vec<DayScheduleDto>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DayScheduleDto {
    date: String,
    required_seconds: i32,
    #[serde(rename = "type")]
    day_type: Option<String>,
}
