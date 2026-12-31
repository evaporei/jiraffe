use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

use chrono::{Local, Utc};
use tokio::sync::RwLock;

use jiraffe_core::api::{HttpTransport, JiraClient, ReqwestTransport, TempoClient};
use jiraffe_core::config::{
    default_settings_dir, CredentialProvider, JiraConfig, SettingsSnapshot, StoredSettings,
};
use jiraffe_core::demo::{make_demo_bundle, DemoBundle};
use jiraffe_core::error::JiraffeError;
use jiraffe_core::models::{
    build_comment_thread_items, format_story_points, now_epoch_ms, sort_comments_newest_first,
    AdfBuilder, AdfMarkdownSerializer, AdfParser, Assignee, BacklogSection, BoardSnapshot,
    CommentThreadItem, DynamicFieldUpdatePayload, JiraPriorityOption, JiraTransition,
    JiraTransitionField, RichBlock, SnappedWorklogDrop, Sprint, TempoActivityEvent,
    TempoCalendarEntry, TempoDayColumn, TempoDurationFormatter, TempoIssueSummary,
    TempoPositionedEntry, TempoSuggestion, TempoSuggestionBuilder, TempoWeekMath,
    TempoWeekSnapshot, TempoWorklog, Ticket, TicketComment, TicketDetail,
};
use jiraffe_core::services::{CompanyCalendarFilter, TempoCalendarSourceEvent};
use jiraffe_core::state::{
    default_expanded_section_ids, filter_board_sections, move_ticket_in_snapshot,
    ActiveMentionQuery, BoardFilterCriteria, JiraLinkTarget, MentionHelper,
    MentionReplacementResult, RecentTicket, TicketFindHelper, TicketFindMatch, TicketKeyParser,
};
use jiraffe_core::storage::{
    PersistedBacklogState, PersistedInspectorLayout, PersistedTabsState,
    PersistedTicketCacheEntry, PersistenceStore,
};

uniffi::setup_scaffolding!();

/// Coalesced background write queue so UI interactions never stall on disk I/O
/// while `flush()` guarantees all pending atomic writes have landed before quit or read.
struct WriteQueueState {
    order: VecDeque<String>,
    pending: HashMap<String, Box<dyn FnOnce() + Send>>,
    in_flight: usize,
    closed: bool,
}

struct PersistenceWriteQueue {
    inner: Arc<(Mutex<WriteQueueState>, Condvar)>,
}

impl PersistenceWriteQueue {
    fn new() -> Self {
        let inner = Arc::new((
            Mutex::new(WriteQueueState {
                order: VecDeque::new(),
                pending: HashMap::new(),
                in_flight: 0,
                closed: false,
            }),
            Condvar::new(),
        ));
        let worker_inner = Arc::clone(&inner);
        let _ = thread::Builder::new()
            .name("jiraffe-persistence".to_string())
            .spawn(move || {
                let (lock, cvar) = &*worker_inner;
                loop {
                    let job = {
                        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
                        while state.order.is_empty() && !state.closed {
                            state = cvar.wait(state).unwrap_or_else(|e| e.into_inner());
                        }
                        if let Some(key) = state.order.pop_front() {
                            if let Some(f) = state.pending.remove(&key) {
                                state.in_flight += 1;
                                Some(f)
                            } else {
                                continue;
                            }
                        } else if state.closed {
                            break;
                        } else {
                            continue;
                        }
                    };
                    if let Some(f) = job {
                        f();
                        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
                        state.in_flight = state.in_flight.saturating_sub(1);
                        if state.order.is_empty() && state.in_flight == 0 {
                            cvar.notify_all();
                        }
                    }
                }
            });
        Self { inner }
    }

    fn enqueue(&self, key: impl Into<String>, job: impl FnOnce() + Send + 'static) {
        let (lock, cvar) = &*self.inner;
        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
        let key = key.into();
        let is_new = !state.pending.contains_key(&key);
        state.pending.insert(key.clone(), Box::new(job));
        if is_new {
            state.order.push_back(key);
        }
        cvar.notify_all();
    }

    fn flush(&self) {
        let (lock, cvar) = &*self.inner;
        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
        while !state.pending.is_empty() || state.in_flight > 0 {
            state = cvar.wait(state).unwrap_or_else(|e| e.into_inner());
        }
    }
}

impl Drop for PersistenceWriteQueue {
    fn drop(&mut self) {
        let (lock, cvar) = &*self.inner;
        let mut state = lock.lock().unwrap_or_else(|e| e.into_inner());
        state.closed = true;
        cvar.notify_all();
    }
}

#[derive(uniffi::Object)]
pub struct JiraffeEngine {
    credentials: CredentialProvider,
    persistence: PersistenceStore,
    write_queue: PersistenceWriteQueue,
    transport: Arc<dyn HttpTransport>,
    cached_config: RwLock<Option<JiraConfig>>,
    cached_user: RwLock<Option<Assignee>>,
}

#[uniffi::export(async_runtime = "tokio")]
impl JiraffeEngine {
    #[uniffi::constructor]
    pub fn new() -> Result<Arc<Self>, JiraffeError> {
        let transport: Arc<dyn HttpTransport> = Arc::new(ReqwestTransport::new()?);
        Ok(Arc::new(Self {
            credentials: CredentialProvider::system_default(),
            persistence: PersistenceStore::system_default(),
            write_queue: PersistenceWriteQueue::new(),
            transport,
            cached_config: RwLock::new(None),
            cached_user: RwLock::new(None),
        }))
    }

    #[uniffi::constructor]
    pub fn with_storage_directory(storage_dir: String) -> Result<Arc<Self>, JiraffeError> {
        let transport: Arc<dyn HttpTransport> = Arc::new(ReqwestTransport::new()?);
        Ok(Arc::new(Self {
            credentials: CredentialProvider::system_default(),
            persistence: PersistenceStore::at_directory(storage_dir),
            write_queue: PersistenceWriteQueue::new(),
            transport,
            cached_config: RwLock::new(None),
            cached_user: RwLock::new(None),
        }))
    }

    #[uniffi::constructor]
    pub fn with_disabled_persistence() -> Result<Arc<Self>, JiraffeError> {
        let transport: Arc<dyn HttpTransport> = Arc::new(ReqwestTransport::new()?);
        Ok(Arc::new(Self {
            credentials: CredentialProvider::system_default(),
            persistence: PersistenceStore::disabled(),
            write_queue: PersistenceWriteQueue::new(),
            transport,
            cached_config: RwLock::new(None),
            cached_user: RwLock::new(None),
        }))
    }

    // MARK: - Credentials & Settings

    pub async fn resolve_config(&self) -> Result<JiraConfig, JiraffeError> {
        if let Some(cfg) = self.cached_config.read().await.clone() {
            return Ok(cfg);
        }
        let creds = self.credentials.clone();
        let resolved = tokio::task::spawn_blocking(move || creds.resolve_process_env())
            .await
            .map_err(|e| JiraffeError::NetworkError {
                service: "Config".to_string(),
                detail: e.to_string(),
            })??;
        *self.cached_config.write().await = Some(resolved.clone());
        Ok(resolved)
    }

    pub async fn invalidate_config_cache(&self) {
        *self.cached_config.write().await = None;
        *self.cached_user.write().await = None;
    }

    pub async fn load_settings_snapshot(&self) -> SettingsSnapshot {
        let creds = self.credentials.clone();
        tokio::task::spawn_blocking(move || creds.settings_snapshot())
            .await
            .unwrap_or_else(|_| SettingsSnapshot {
                settings: StoredSettings::default(),
                has_keychain_token: false,
                has_tempo_keychain_token: false,
                dot_env_path_display: ".env".to_string(),
            })
    }

    pub async fn save_settings(
        &self,
        settings: StoredSettings,
        api_token_override: Option<String>,
        tempo_token_override: Option<String>,
    ) -> Result<(), JiraffeError> {
        let creds = self.credentials.clone();
        tokio::task::spawn_blocking(move || {
            creds.save_settings(
                &settings,
                api_token_override.as_deref(),
                tempo_token_override.as_deref(),
            )
        })
        .await
        .map_err(|e| JiraffeError::StorageError {
            detail: e.to_string(),
        })??;
        self.invalidate_config_cache().await;
        Ok(())
    }

    pub async fn clear_settings_overrides(&self) -> Result<(), JiraffeError> {
        let creds = self.credentials.clone();
        tokio::task::spawn_blocking(move || creds.clear_overrides())
            .await
            .map_err(|e| JiraffeError::StorageError {
                detail: e.to_string(),
            })??;
        self.invalidate_config_cache().await;
        Ok(())
    }

    // MARK: - Jira Board & Ticket Operations

    pub async fn fetch_board_snapshot(&self) -> Result<BoardSnapshot, JiraffeError> {
        let client = self.jira_client().await?;
        let snapshot = client.fetch_board_snapshot().await?;
        let persistence = self.persistence.clone();
        let snap_clone = snapshot.clone();
        tokio::task::spawn_blocking(move || {
            let _ = persistence.save_board_snapshot(&snap_clone);
        });
        Ok(snapshot)
    }

    pub async fn fetch_ticket_detail(
        &self,
        key: String,
        estimation_field_id: Option<String>,
    ) -> Result<TicketDetail, JiraffeError> {
        let client = self.jira_client().await?;
        client
            .fetch_ticket_detail(&key, estimation_field_id.as_deref())
            .await
    }

    pub async fn fetch_priorities(&self) -> Result<Vec<JiraPriorityOption>, JiraffeError> {
        let client = self.jira_client().await?;
        client.fetch_priorities().await
    }

    pub async fn fetch_transitions(&self, issue_key: String) -> Result<Vec<JiraTransition>, JiraffeError> {
        let client = self.jira_client().await?;
        client.fetch_transitions(&issue_key).await
    }

    pub async fn fetch_transition_prefill(
        &self,
        issue_key: String,
        fields: Vec<JiraTransitionField>,
        available_sprints: Vec<Sprint>,
    ) -> Result<HashMap<String, DynamicFieldUpdatePayload>, JiraffeError> {
        let client = self.jira_client().await?;
        client
            .fetch_issue_transition_prefill(&issue_key, &fields, &available_sprints)
            .await
    }

    pub async fn transition_issue(
        &self,
        key: String,
        transition_id: String,
        fields: HashMap<String, DynamicFieldUpdatePayload>,
        comment: Option<String>,
    ) -> Result<(), JiraffeError> {
        let client = self.jira_client().await?;
        client
            .transition_issue(&key, &transition_id, &fields, comment.as_deref())
            .await
    }

    pub async fn update_issue_summary(&self, key: String, summary: String) -> Result<(), JiraffeError> {
        self.jira_client().await?.update_issue_summary(&key, &summary).await
    }

    pub async fn update_issue_description(&self, key: String, text: String) -> Result<(), JiraffeError> {
        self.jira_client().await?.update_issue_description(&key, &text).await
    }

    pub async fn update_issue_rich_text_field(
        &self,
        key: String,
        field_id: String,
        text: String,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_rich_text_field(&key, &field_id, &text)
            .await
    }

    pub async fn update_issue_priority(
        &self,
        key: String,
        priority: JiraPriorityOption,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_priority(&key, &priority)
            .await
    }

    pub async fn update_issue_story_points(
        &self,
        key: String,
        points: Option<f64>,
        estimation_field_id: String,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_story_points(&key, points, &estimation_field_id)
            .await
    }

    pub async fn update_issue_assignee(
        &self,
        key: String,
        account_id: Option<String>,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_assignee(&key, account_id.as_deref())
            .await
    }

    pub async fn update_issue_reporter(
        &self,
        key: String,
        account_id: Option<String>,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_reporter(&key, account_id.as_deref())
            .await
    }

    pub async fn update_issue_labels(
        &self,
        key: String,
        labels: Vec<String>,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_labels(&key, &labels)
            .await
    }

    pub async fn update_issue_dynamic_field(
        &self,
        key: String,
        field_id: String,
        payload: DynamicFieldUpdatePayload,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .update_issue_dynamic_field(&key, &field_id, &payload)
            .await
    }

    pub async fn move_issue_to_sprint(
        &self,
        key: String,
        sprint_id: i64,
        rank_before_issue: Option<String>,
    ) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .move_issue_to_sprint(&key, sprint_id, rank_before_issue.as_deref())
            .await
    }

    pub async fn move_issue_to_backlog(&self, key: String) -> Result<(), JiraffeError> {
        self.jira_client().await?.move_issue_to_backlog(&key).await
    }

    pub async fn rank_issue(&self, key: String, before_issue_key: String) -> Result<(), JiraffeError> {
        self.jira_client()
            .await?
            .rank_issue(&key, &before_issue_key)
            .await
    }

    pub async fn add_comment(
        &self,
        issue_key: String,
        text: String,
        parent_id: Option<String>,
        mentions: HashMap<String, String>,
    ) -> Result<TicketComment, JiraffeError> {
        self.jira_client()
            .await?
            .add_comment(&issue_key, &text, parent_id.as_deref(), &mentions)
            .await
    }

    pub async fn update_comment(
        &self,
        issue_key: String,
        comment_id: String,
        text: String,
        mentions: HashMap<String, String>,
    ) -> Result<TicketComment, JiraffeError> {
        self.jira_client()
            .await?
            .update_comment(&issue_key, &comment_id, &text, &mentions)
            .await
    }

    pub async fn search_users(&self, query: String, max_results: u32) -> Result<Vec<Assignee>, JiraffeError> {
        self.jira_client()
            .await?
            .search_users(&query, max_results as usize)
            .await
    }

    pub async fn search_assignable_users(
        &self,
        project_key: String,
        query: String,
        max_results: u32,
    ) -> Result<Vec<Assignee>, JiraffeError> {
        self.jira_client()
            .await?
            .search_assignable_users(&project_key, &query, max_results as usize)
            .await
    }

    pub async fn search_labels(&self, query: String) -> Result<Vec<String>, JiraffeError> {
        self.jira_client().await?.search_labels(&query).await
    }

    pub async fn search_issues(
        &self,
        query: String,
        max_results: u32,
        estimation_field_id: Option<String>,
    ) -> Result<Vec<Ticket>, JiraffeError> {
        self.jira_client()
            .await?
            .search_issues(&query, max_results as usize, estimation_field_id.as_deref())
            .await
    }

    pub async fn fetch_current_user(&self) -> Result<Assignee, JiraffeError> {
        if let Some(u) = self.cached_user.read().await.clone() {
            return Ok(u);
        }
        let user = self.jira_client().await?.fetch_current_user().await?;
        *self.cached_user.write().await = Some(user.clone());
        Ok(user)
    }

    // MARK: - Tempo REST v4 Operations

    /// Phase 1 fast Tempo week fetch: fetches Tempo worklogs, user schedule, and missing Jira issue
    /// summaries without waiting on slower Jira changelog scans or calendar queries.
    pub async fn fetch_tempo_week_core(
        &self,
        monday_date_key: String,
        known_tickets: Vec<Ticket>,
    ) -> Result<TempoWeekSnapshot, JiraffeError> {
        let monday = TempoWeekMath::parse_date_key(&monday_date_key)
            .map(TempoWeekMath::monday_of)
            .unwrap_or_else(|| TempoWeekMath::monday_of(Local::now().date_naive()));
        let dates = TempoWeekMath::week_dates(monday);
        let week_start = TempoWeekMath::date_key(dates[0]);
        let week_end = TempoWeekMath::date_key(dates[6]);

        let (jira_client, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user
            .account_id
            .clone()
            .filter(|s| !s.is_empty())
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Tempo".to_string(),
                detail: "Current Jira user does not have an accountId.".to_string(),
            })?;

        let (worklogs_res, schedule_res) = tokio::join!(
            tempo_client.fetch_worklogs(&account_id, &week_start, &week_end),
            tempo_client.fetch_user_schedule(&account_id, &week_start, &week_end),
        );

        let raw_worklogs = worklogs_res?;
        let schedule = schedule_res.unwrap_or_default();

        let mut issues_by_id: HashMap<i64, TempoIssueSummary> = HashMap::new();
        for t in &known_tickets {
            if let Ok(num_id) = t.id.parse::<i64>() {
                issues_by_id.insert(
                    num_id,
                    TempoIssueSummary {
                        id: num_id,
                        key: t.key.clone(),
                        summary: t.summary.clone(),
                        issue_type_name: t.issue_type_name.clone(),
                        status_name: Some(t.status.name.clone()),
                    },
                );
            }
        }

        let missing_ids: Vec<i64> = raw_worklogs
            .iter()
            .map(|w| w.issue_id)
            .filter(|id| !issues_by_id.contains_key(id))
            .collect();
        if !missing_ids.is_empty() {
            if let Ok(fetched) = jira_client.fetch_issue_summaries(&missing_ids).await {
                for (id, item) in fetched {
                    issues_by_id.insert(id, item);
                }
            }
        }

        let mut worklogs_by_date: HashMap<String, Vec<TempoWorklog>> = HashMap::new();
        for wl in raw_worklogs {
            let enriched = wl.with_issue(issues_by_id.get(&wl.issue_id).cloned());
            worklogs_by_date
                .entry(enriched.start_date.clone())
                .or_default()
                .push(enriched);
        }
        for list in worklogs_by_date.values_mut() {
            list.sort_by(|a, b| {
                a.start_time_seconds
                    .cmp(&b.start_time_seconds)
                    .then_with(|| a.id.cmp(&b.id))
            });
        }

        let days: Vec<TempoDayColumn> = dates
            .into_iter()
            .map(|d| {
                let dk = TempoWeekMath::date_key(d);
                let sched = schedule.get(&dk);
                let required = sched
                    .map(|s| s.required_seconds)
                    .unwrap_or_else(|| TempoWeekMath::default_required_seconds(d));
                let day_type = sched.map(|s| s.day_type.clone()).unwrap_or_else(|| {
                    if required == 0 {
                        "NON_WORKING_DAY".to_string()
                    } else {
                        "WORKING_DAY".to_string()
                    }
                });
                TempoDayColumn {
                    worklogs: worklogs_by_date.remove(&dk).unwrap_or_default(),
                    suggestions: Vec::new(),
                    date_key: dk,
                    required_seconds: required,
                    day_type,
                }
            })
            .collect();

        Ok(TempoWeekSnapshot {
            week_start,
            week_end,
            user,
            days,
            fetched_at_ms: now_epoch_ms(),
        })
    }

    /// Phase 2 Tempo fetch: fetches Jira changelog & comment activity events for the target week.
    pub async fn fetch_tempo_jira_activity(
        &self,
        monday_date_key: String,
    ) -> Result<Vec<TempoActivityEvent>, JiraffeError> {
        let monday = TempoWeekMath::parse_date_key(&monday_date_key)
            .map(TempoWeekMath::monday_of)
            .unwrap_or_else(|| TempoWeekMath::monday_of(Local::now().date_naive()));
        let dates = TempoWeekMath::week_dates(monday);
        let week_start = TempoWeekMath::date_key(dates[0]);
        let week_end = TempoWeekMath::date_key(dates[6]);

        let jira_client = self.jira_client().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user
            .account_id
            .clone()
            .filter(|s| !s.is_empty())
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Tempo".to_string(),
                detail: "Current Jira user does not have an accountId.".to_string(),
            })?;
        jira_client
            .fetch_user_activity_events(&account_id, &week_start, &week_end)
            .await
    }

    pub async fn fetch_tempo_week(
        &self,
        monday_date_key: String,
        known_tickets: Vec<Ticket>,
        local_activity: Vec<TempoActivityEvent>,
        company_calendar_events: Vec<TempoCalendarSourceEvent>,
    ) -> Result<TempoWeekSnapshot, JiraffeError> {
        let monday = TempoWeekMath::parse_date_key(&monday_date_key)
            .map(TempoWeekMath::monday_of)
            .unwrap_or_else(|| TempoWeekMath::monday_of(Local::now().date_naive()));
        let dates = TempoWeekMath::week_dates(monday);
        let week_start = TempoWeekMath::date_key(dates[0]);
        let week_end = TempoWeekMath::date_key(dates[6]);
        let week_keys: HashSet<String> = dates.iter().map(|&d| TempoWeekMath::date_key(d)).collect();

        let (jira_client, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user
            .account_id
            .clone()
            .filter(|s| !s.is_empty())
            .ok_or_else(|| JiraffeError::DecodingError {
                service: "Tempo".to_string(),
                detail: "Current Jira user does not have an accountId.".to_string(),
            })?;

        let (worklogs_res, schedule_res, jira_events_res) = tokio::join!(
            tempo_client.fetch_worklogs(&account_id, &week_start, &week_end),
            tempo_client.fetch_user_schedule(&account_id, &week_start, &week_end),
            jira_client.fetch_user_activity_events(&account_id, &week_start, &week_end),
        );

        let raw_worklogs = worklogs_res?;
        let schedule = schedule_res.unwrap_or_default();
        let jira_events = jira_events_res.unwrap_or_default();

        let mut issues_by_id: HashMap<i64, TempoIssueSummary> = HashMap::new();
        let mut issues_by_key: HashMap<String, TempoIssueSummary> = HashMap::new();
        for t in &known_tickets {
            if let Ok(num_id) = t.id.parse::<i64>() {
                let summary = TempoIssueSummary {
                    id: num_id,
                    key: t.key.clone(),
                    summary: t.summary.clone(),
                    issue_type_name: t.issue_type_name.clone(),
                    status_name: Some(t.status.name.clone()),
                };
                issues_by_id.insert(num_id, summary.clone());
                issues_by_key.insert(t.key.to_ascii_uppercase(), summary);
            }
        }

        let missing_ids: Vec<i64> = raw_worklogs
            .iter()
            .map(|w| w.issue_id)
            .filter(|id| !issues_by_id.contains_key(id))
            .collect();
        if !missing_ids.is_empty() {
            if let Ok(fetched) = jira_client.fetch_issue_summaries(&missing_ids).await {
                for (id, item) in fetched {
                    issues_by_key.insert(item.key.to_ascii_uppercase(), item.clone());
                    issues_by_id.insert(id, item);
                }
            }
        }

        let enriched_worklogs: Vec<TempoWorklog> = raw_worklogs
            .into_iter()
            .map(|wl| {
                let issue = issues_by_id.get(&wl.issue_id).cloned();
                wl.with_issue(issue)
            })
            .collect();

        let mut combined_events = jira_events;
        combined_events.extend(local_activity);
        let jira_suggestions =
            TempoSuggestionBuilder::build_suggestions_local(&combined_events, &enriched_worklogs, &week_keys);
        let cal_suggestions = TempoSuggestionBuilder::build_calendar_suggestions_in_tz(
            &company_calendar_events,
            &enriched_worklogs,
            &week_keys,
            &issues_by_key,
            &Local,
        );
        let merged_suggestions = TempoSuggestionBuilder::merge_suggestions(jira_suggestions, cal_suggestions);

        let mut worklogs_by_date: HashMap<String, Vec<TempoWorklog>> = HashMap::new();
        for wl in enriched_worklogs {
            worklogs_by_date
                .entry(wl.start_date.clone())
                .or_default()
                .push(wl);
        }
        for list in worklogs_by_date.values_mut() {
            list.sort_by(|a, b| {
                a.start_time_seconds
                    .cmp(&b.start_time_seconds)
                    .then_with(|| a.id.cmp(&b.id))
            });
        }

        let days: Vec<TempoDayColumn> = dates
            .into_iter()
            .map(|d| {
                let dk = TempoWeekMath::date_key(d);
                let sched = schedule.get(&dk);
                let required = sched
                    .map(|s| s.required_seconds)
                    .unwrap_or_else(|| TempoWeekMath::default_required_seconds(d));
                let day_type = sched
                    .map(|s| s.day_type.clone())
                    .unwrap_or_else(|| {
                        if required == 0 {
                            "NON_WORKING_DAY".to_string()
                        } else {
                            "WORKING_DAY".to_string()
                        }
                    });
                TempoDayColumn {
                    worklogs: worklogs_by_date.remove(&dk).unwrap_or_default(),
                    suggestions: merged_suggestions.get(&dk).cloned().unwrap_or_default(),
                    date_key: dk,
                    required_seconds: required,
                    day_type,
                }
            })
            .collect();

        Ok(TempoWeekSnapshot {
            week_start,
            week_end,
            user,
            days,
            fetched_at_ms: now_epoch_ms(),
        })
    }

    pub async fn log_worklog(
        &self,
        issue: TempoIssueSummary,
        start_date: String,
        start_time_seconds: i32,
        time_spent_seconds: i32,
        description: Option<String>,
    ) -> Result<TempoWorklog, JiraffeError> {
        let (jira_client, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user.account_id.ok_or_else(|| JiraffeError::DecodingError {
            service: "Tempo".to_string(),
            detail: "Current Jira user does not have an accountId.".to_string(),
        })?;
        let resolved = resolve_numeric_issue(&jira_client, issue).await?;
        let created = tempo_client
            .create_worklog(
                &account_id,
                resolved.id,
                &start_date,
                start_time_seconds,
                time_spent_seconds,
                description.as_deref(),
            )
            .await?;
        Ok(created.with_issue(Some(resolved)))
    }

    pub async fn update_worklog(
        &self,
        existing: TempoWorklog,
        new_issue: Option<TempoIssueSummary>,
        start_date: String,
        start_time_seconds: i32,
        time_spent_seconds: i32,
        description: Option<String>,
    ) -> Result<TempoWorklog, JiraffeError> {
        let (jira_client, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user.account_id.ok_or_else(|| JiraffeError::DecodingError {
            service: "Tempo".to_string(),
            detail: "Current Jira user does not have an accountId.".to_string(),
        })?;

        let (target_issue, target_issue_id) = match new_issue {
            Some(req) => {
                let resolved = resolve_numeric_issue(&jira_client, req).await?;
                let id = resolved.id;
                (Some(resolved), id)
            }
            None => (existing.issue.clone(), existing.issue_id),
        };

        let saved = tempo_client
            .update_or_reassign_worklog(
                existing.id,
                existing.issue_id,
                &account_id,
                target_issue_id,
                &start_date,
                start_time_seconds,
                time_spent_seconds,
                description.as_deref(),
            )
            .await?;
        let attached = target_issue.filter(|i| i.id == saved.issue_id).or(existing.issue);
        Ok(saved.with_issue(attached))
    }

    pub async fn duplicate_worklog(&self, existing: TempoWorklog) -> Result<TempoWorklog, JiraffeError> {
        let (_, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user.account_id.ok_or_else(|| JiraffeError::DecodingError {
            service: "Tempo".to_string(),
            detail: "Current Jira user does not have an accountId.".to_string(),
        })?;
        let created = tempo_client
            .create_worklog(
                &account_id,
                existing.issue_id,
                &existing.start_date,
                existing.start_time_seconds,
                existing.time_spent_seconds,
                existing.description.as_deref(),
            )
            .await?;
        Ok(created.with_issue(existing.issue))
    }

    pub async fn delete_worklog(&self, worklog_id: i64) -> Result<(), JiraffeError> {
        let (_, tempo_client) = self.jira_and_tempo_clients().await?;
        tempo_client.delete_worklog(worklog_id).await
    }

    // MARK: - Persistence Wrappers (Async + Sync Hydration + Coalesced Write Queue)

    pub fn has_saved_settings_file_sync(&self) -> bool {
        default_settings_dir().join("settings.json").exists()
    }

    pub fn flush_persistence_sync(&self) {
        self.write_queue.flush();
    }

    pub fn load_tabs_state_sync(&self) -> Option<PersistedTabsState> {
        self.write_queue.flush();
        self.persistence.load_tabs_state()
    }

    pub fn save_tabs_state_sync(&self, state: PersistedTabsState) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("tabs", move || {
            let _ = p.save_tabs_state(&state);
        });
    }

    pub fn load_backlog_state_sync(&self) -> Option<PersistedBacklogState> {
        self.write_queue.flush();
        self.persistence.load_backlog_state()
    }

    pub fn save_backlog_state_sync(&self, state: PersistedBacklogState) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("backlog", move || {
            let _ = p.save_backlog_state(&state);
        });
    }

    pub fn load_board_snapshot_sync(&self) -> Option<BoardSnapshot> {
        self.write_queue.flush();
        self.persistence.load_board_snapshot()
    }

    pub fn save_board_snapshot_sync(&self, snapshot: BoardSnapshot) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("board", move || {
            let _ = p.save_board_snapshot(&snapshot);
        });
    }

    pub fn load_ticket_cache_sync(&self) -> HashMap<String, PersistedTicketCacheEntry> {
        self.write_queue.flush();
        self.persistence.load_ticket_cache()
    }

    pub fn save_ticket_entry_sync(&self, entry: PersistedTicketCacheEntry) {
        let p = self.persistence.clone();
        let queue_key = format!("ticket:{}", entry.key.to_ascii_uppercase());
        self.write_queue.enqueue(queue_key, move || {
            let _ = p.save_ticket_entry(&entry);
        });
    }

    pub fn delete_ticket_entry_sync(&self, key: String) {
        let p = self.persistence.clone();
        let queue_key = format!("ticket:{}", key.to_ascii_uppercase());
        self.write_queue.enqueue(queue_key, move || {
            p.delete_ticket_entry(&key);
        });
    }

    pub fn load_inspector_layout_sync(&self) -> Option<PersistedInspectorLayout> {
        self.write_queue.flush();
        self.persistence.load_inspector_layout()
    }

    pub fn save_inspector_layout_sync(&self, layout: PersistedInspectorLayout) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("inspector", move || {
            let _ = p.save_inspector_layout(&layout);
        });
    }

    pub fn clear_inspector_layout_sync(&self) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("inspector", move || {
            p.clear_inspector_layout();
        });
    }

    pub fn load_recent_tickets_sync(&self) -> Vec<RecentTicket> {
        self.write_queue.flush();
        self.persistence.load_recent_tickets()
    }

    pub fn save_recent_tickets_sync(&self, recents: Vec<RecentTicket>) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("recents", move || {
            let _ = p.save_recent_tickets(&recents);
        });
    }

    pub fn load_ticket_activity_sync(&self) -> Vec<TempoActivityEvent> {
        self.write_queue.flush();
        self.persistence.load_ticket_activity()
    }

    pub fn save_ticket_activity_sync(&self, events: Vec<TempoActivityEvent>) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("activity", move || {
            let _ = p.save_ticket_activity(&events);
        });
    }

    pub fn load_tempo_favorites_sync(&self) -> Vec<TempoIssueSummary> {
        self.write_queue.flush();
        self.persistence.load_tempo_favorites()
    }

    pub fn save_tempo_favorites_sync(&self, favorites: Vec<TempoIssueSummary>) {
        let p = self.persistence.clone();
        self.write_queue.enqueue("favorites", move || {
            let _ = p.save_tempo_favorites(&favorites);
        });
    }

    pub async fn save_board_snapshot(&self, snapshot: BoardSnapshot) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_board_snapshot(&snapshot))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn load_tabs_state(&self) -> Option<PersistedTabsState> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_tabs_state()).await.ok().flatten()
    }

    pub async fn save_tabs_state(&self, state: PersistedTabsState) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_tabs_state(&state))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn load_backlog_state(&self) -> Option<PersistedBacklogState> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_backlog_state()).await.ok().flatten()
    }

    pub async fn save_backlog_state(&self, state: PersistedBacklogState) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_backlog_state(&state))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn load_board_snapshot(&self) -> Option<BoardSnapshot> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_board_snapshot()).await.ok().flatten()
    }

    pub async fn load_ticket_cache(&self) -> HashMap<String, PersistedTicketCacheEntry> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_ticket_cache())
            .await
            .unwrap_or_default()
    }

    pub async fn save_ticket_entry(&self, entry: PersistedTicketCacheEntry) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_ticket_entry(&entry))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn delete_ticket_entry(&self, key: String) {
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.delete_ticket_entry(&key)).await;
    }

    pub async fn load_inspector_layout(&self) -> Option<PersistedInspectorLayout> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_inspector_layout()).await.ok().flatten()
    }

    pub async fn save_inspector_layout(&self, layout: PersistedInspectorLayout) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_inspector_layout(&layout))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn clear_inspector_layout(&self) {
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.clear_inspector_layout()).await;
    }

    pub async fn load_recent_tickets(&self) -> Vec<RecentTicket> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_recent_tickets())
            .await
            .unwrap_or_default()
    }

    pub async fn save_recent_tickets(&self, recents: Vec<RecentTicket>) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_recent_tickets(&recents))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn load_ticket_activity(&self) -> Vec<TempoActivityEvent> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_ticket_activity())
            .await
            .unwrap_or_default()
    }

    pub async fn save_ticket_activity(&self, events: Vec<TempoActivityEvent>) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_ticket_activity(&events))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }

    pub async fn load_tempo_favorites(&self) -> Vec<TempoIssueSummary> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.load_tempo_favorites())
            .await
            .unwrap_or_default()
    }

    pub async fn save_tempo_favorites(&self, favorites: Vec<TempoIssueSummary>) -> Result<(), JiraffeError> {
        let p = self.persistence.clone();
        tokio::task::spawn_blocking(move || p.save_tempo_favorites(&favorites))
            .await
            .map_err(|e| JiraffeError::StorageError { detail: e.to_string() })?
    }
}

impl JiraffeEngine {
    async fn jira_client(&self) -> Result<JiraClient, JiraffeError> {
        let cfg = self.resolve_config().await?;
        Ok(JiraClient::new(cfg, Arc::clone(&self.transport)))
    }

    async fn jira_and_tempo_clients(&self) -> Result<(JiraClient, TempoClient), JiraffeError> {
        let cfg = self.resolve_config().await?;
        let tempo_token = cfg
            .tempo_api_token
            .clone()
            .filter(|t| !t.trim().is_empty())
            .ok_or(JiraffeError::MissingTempoToken)?;
        let jira = JiraClient::new(cfg, Arc::clone(&self.transport));
        let tempo = TempoClient::new(tempo_token, Arc::clone(&self.transport));
        Ok((jira, tempo))
    }
}

async fn resolve_numeric_issue(
    jira_client: &JiraClient,
    issue: TempoIssueSummary,
) -> Result<TempoIssueSummary, JiraffeError> {
    if issue.id > 0 {
        return Ok(issue);
    }
    let matches = jira_client.search_issues(&issue.key, 1, None).await?;
    if let Some(m) = matches.first() {
        if let Ok(num_id) = m.id.parse::<i64>() {
            return Ok(TempoIssueSummary {
                id: num_id,
                key: m.key.clone(),
                summary: m.summary.clone(),
                issue_type_name: m.issue_type_name.clone(),
                status_name: Some(m.status.name.clone()),
            });
        }
    }
    Err(JiraffeError::tempo_http(
        400,
        format!("Could not resolve numeric Jira issue ID for {}.", issue.key),
    ))
}

// MARK: - Synchronous Pure Helpers Exported to Swift

#[uniffi::export]
pub fn parse_ticket_link(raw_input: String, jira_host: Option<String>) -> Option<JiraLinkTarget> {
    TicketKeyParser::extract_link_target(&raw_input, jira_host.as_deref())
}

#[uniffi::export]
pub fn extract_ticket_key(raw_input: String) -> Option<String> {
    TicketKeyParser::extract_key(&raw_input)
}

#[uniffi::export]
pub fn is_valid_ticket_key(candidate: String) -> bool {
    TicketKeyParser::is_valid_ticket_key(&candidate)
}

#[uniffi::export]
pub fn active_mention_query(text: String, cursor_utf16_offset: u32) -> Option<ActiveMentionQuery> {
    MentionHelper::active_mention_query(&text, cursor_utf16_offset)
}

#[uniffi::export]
pub fn apply_mention(
    user: Assignee,
    start_utf16: u32,
    length_utf16: u32,
    text: String,
) -> MentionReplacementResult {
    MentionHelper::apply_mention(&user, start_utf16, length_utf16, &text)
}

#[uniffi::export]
pub fn rank_mention_candidates(
    local: Vec<Assignee>,
    remote: Vec<Assignee>,
    query: String,
    limit: u32,
) -> Vec<Assignee> {
    MentionHelper::rank_candidates(&local, &remote, &query, limit as usize)
}

#[uniffi::export]
pub fn mention_map_from_users(users: Vec<Assignee>) -> HashMap<String, String> {
    MentionHelper::mention_map(&users)
}

#[uniffi::export]
pub fn collect_local_mention_candidates(
    detail: Option<TicketDetail>,
    board_assignees: Vec<Assignee>,
) -> Vec<Assignee> {
    MentionHelper::collect_local_candidates(detail.as_ref(), &board_assignees)
}

#[uniffi::export]
pub fn build_comment_threads(comments: Vec<TicketComment>) -> Vec<CommentThreadItem> {
    build_comment_thread_items(&comments)
}

#[uniffi::export]
pub fn sort_comments_newest(comments: Vec<TicketComment>) -> Vec<TicketComment> {
    sort_comments_newest_first(&comments)
}

#[uniffi::export]
pub fn find_ticket_matches(detail: TicketDetail, query: String) -> Vec<TicketFindMatch> {
    TicketFindHelper::find_matches(&detail, &query)
}

#[uniffi::export]
pub fn adf_markdown_from_blocks(blocks: Vec<RichBlock>) -> String {
    AdfMarkdownSerializer::markdown(&blocks)
}

#[uniffi::export]
pub fn parse_markdown_to_blocks(text: String) -> Vec<RichBlock> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let doc = AdfBuilder::document_value(trimmed, &HashMap::new());
    AdfParser::parse_blocks(&doc, "b")
}

#[uniffi::export]
pub fn parse_adf_document_json(json_str: String) -> Vec<RichBlock> {
    AdfParser::parse_document_str(&json_str)
}

#[uniffi::export]
pub fn linkify_bare_urls(markdown: String) -> String {
    AdfParser::linkify_bare_urls(&markdown)
}

#[uniffi::export]
pub fn format_story_points_ffi(points: f64) -> String {
    format_story_points(points)
}

#[uniffi::export]
pub fn format_tempo_duration(seconds: i32) -> String {
    TempoDurationFormatter::format(seconds)
}

#[uniffi::export]
pub fn parse_tempo_duration_seconds(input: String) -> Option<i32> {
    TempoDurationFormatter::parse_duration_seconds(&input)
}

#[uniffi::export]
pub fn format_tempo_clock(seconds_from_midnight: i32) -> String {
    TempoDurationFormatter::format_clock(seconds_from_midnight)
}

#[uniffi::export]
pub fn format_tempo_clock_for_api(seconds_from_midnight: i32) -> String {
    TempoDurationFormatter::format_clock_for_api(seconds_from_midnight)
}

#[uniffi::export]
pub fn parse_tempo_start_time_seconds(value: Option<String>) -> i32 {
    TempoDurationFormatter::parse_start_time_seconds(value.as_deref())
}

#[uniffi::export]
pub fn week_range_label(monday_date_key: String) -> String {
    let date = TempoWeekMath::parse_date_key(&monday_date_key)
        .unwrap_or_else(|| Local::now().date_naive());
    TempoWeekMath::week_range_label(date)
}

#[uniffi::export]
pub fn shift_week_date_key(monday_date_key: String, delta_weeks: i32) -> String {
    let date = TempoWeekMath::parse_date_key(&monday_date_key)
        .unwrap_or_else(|| Local::now().date_naive());
    TempoWeekMath::date_key(TempoWeekMath::shift_week(date, delta_weeks))
}

#[uniffi::export]
pub fn monday_date_key_for(date_key: String) -> String {
    let date = TempoWeekMath::parse_date_key(&date_key).unwrap_or_else(|| Local::now().date_naive());
    TempoWeekMath::date_key(TempoWeekMath::monday_of(date))
}

#[uniffi::export]
pub fn layout_tempo_entries(
    entries: Vec<TempoCalendarEntry>,
    minimum_visual_seconds: i32,
) -> Vec<TempoPositionedEntry> {
    TempoWeekMath::layout_entries(&entries, minimum_visual_seconds)
}

#[uniffi::export]
pub fn snap_moved_worklog(
    pointer_x: f64,
    pointer_y: f64,
    grab_offset_y: f64,
    duration_seconds: i32,
    hour_height: f64,
    grid_width: f64,
    day_count: i32,
) -> SnappedWorklogDrop {
    TempoWeekMath::snap_moved_worklog(
        pointer_x,
        pointer_y,
        grab_offset_y,
        duration_seconds,
        hour_height,
        grid_width,
        day_count,
    )
}

#[uniffi::export]
pub fn company_domain_from_email(email: String) -> Option<String> {
    CompanyCalendarFilter::domain_from_email(&email)
}

#[uniffi::export]
pub fn calendar_matches_company(
    calendar_title: String,
    source_title: String,
    user_email: String,
    company_domain: String,
) -> bool {
    CompanyCalendarFilter::calendar_matches_company(
        &calendar_title,
        &source_title,
        &user_email,
        &company_domain,
    )
}

#[uniffi::export]
pub fn filter_company_calendar_events(
    events: Vec<TempoCalendarSourceEvent>,
    user_email: String,
) -> Vec<TempoCalendarSourceEvent> {
    CompanyCalendarFilter::filter_company_events(&events, &user_email)
}

#[uniffi::export]
pub fn build_jira_suggestions(
    events: Vec<TempoActivityEvent>,
    logged_worklogs: Vec<TempoWorklog>,
    week_date_keys: Vec<String>,
) -> HashMap<String, Vec<TempoSuggestion>> {
    let key_set: HashSet<String> = week_date_keys.into_iter().collect();
    TempoSuggestionBuilder::build_suggestions_local(&events, &logged_worklogs, &key_set)
}

#[uniffi::export]
pub fn build_jira_suggestions_utc(
    events: Vec<TempoActivityEvent>,
    logged_worklogs: Vec<TempoWorklog>,
    week_date_keys: Vec<String>,
    cluster_gap_ms: i64,
    max_session_seconds: i32,
) -> HashMap<String, Vec<TempoSuggestion>> {
    let key_set: HashSet<String> = week_date_keys.into_iter().collect();
    TempoSuggestionBuilder::build_suggestions_utc(
        &events,
        &logged_worklogs,
        &key_set,
        cluster_gap_ms,
        max_session_seconds,
    )
}

#[uniffi::export]
pub fn build_calendar_suggestions(
    calendar_events: Vec<TempoCalendarSourceEvent>,
    logged_worklogs: Vec<TempoWorklog>,
    week_date_keys: Vec<String>,
    known_issues_by_key: HashMap<String, TempoIssueSummary>,
) -> HashMap<String, Vec<TempoSuggestion>> {
    let key_set: HashSet<String> = week_date_keys.into_iter().collect();
    TempoSuggestionBuilder::build_calendar_suggestions_in_tz(
        &calendar_events,
        &logged_worklogs,
        &key_set,
        &known_issues_by_key,
        &Local,
    )
}

#[uniffi::export]
pub fn build_calendar_suggestions_utc(
    calendar_events: Vec<TempoCalendarSourceEvent>,
    logged_worklogs: Vec<TempoWorklog>,
    week_date_keys: Vec<String>,
    known_issues_by_key: HashMap<String, TempoIssueSummary>,
) -> HashMap<String, Vec<TempoSuggestion>> {
    let key_set: HashSet<String> = week_date_keys.into_iter().collect();
    TempoSuggestionBuilder::build_calendar_suggestions_in_tz(
        &calendar_events,
        &logged_worklogs,
        &key_set,
        &known_issues_by_key,
        &Utc,
    )
}

#[uniffi::export]
pub fn merge_tempo_suggestions(
    jira: HashMap<String, Vec<TempoSuggestion>>,
    calendar: HashMap<String, Vec<TempoSuggestion>>,
) -> HashMap<String, Vec<TempoSuggestion>> {
    TempoSuggestionBuilder::merge_suggestions(jira, calendar)
}

#[uniffi::export]
pub fn filter_board_sections_ffi(
    snapshot: BoardSnapshot,
    criteria: BoardFilterCriteria,
) -> Vec<BacklogSection> {
    filter_board_sections(&snapshot, &criteria)
}

#[uniffi::export]
pub fn default_expanded_sections(snapshot: BoardSnapshot) -> Vec<String> {
    default_expanded_section_ids(&snapshot)
}

#[uniffi::export]
pub fn move_ticket_optimistically(
    snapshot: BoardSnapshot,
    ticket_key: String,
    destination_section_id: String,
    before_ticket_key: Option<String>,
) -> Option<BoardSnapshot> {
    move_ticket_in_snapshot(
        &snapshot,
        &ticket_key,
        &destination_section_id,
        before_ticket_key.as_deref(),
    )
}

#[uniffi::export]
pub fn load_demo_bundle() -> DemoBundle {
    make_demo_bundle(None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use jiraffe_core::state::SidebarTab;

    #[test]
    fn parse_markdown_to_blocks_roundtrips_headings_and_paragraphs() {
        let blocks = parse_markdown_to_blocks("# Title\n\nHello **world**".to_string());
        assert_eq!(blocks.len(), 2);
        let md = adf_markdown_from_blocks(blocks);
        assert!(md.contains("Title"));
        assert!(md.contains("Hello **world**"));
    }

    #[test]
    fn engine_sync_persistence_queue_flushes_atomically() {
        let dir = std::env::temp_dir().join(format!(
            "jiraffe-ffi-test-{}-{}",
            std::process::id(),
            now_epoch_ms()
        ));
        let engine = JiraffeEngine::with_storage_directory(dir.to_string_lossy().into_owned())
            .expect("create engine");

        let tabs_state = PersistedTabsState {
            tabs: vec![SidebarTab::tempo_tab("My Work", Some("Week".into()))],
            selected_tab_id: Some("tempo-my-work".into()),
        };
        engine.save_tabs_state_sync(tabs_state.clone());
        engine.flush_persistence_sync();

        let loaded = engine.load_tabs_state_sync();
        assert_eq!(loaded, Some(tabs_state));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn company_calendar_helpers_match_expected_domain() {
        assert_eq!(
            company_domain_from_email("Grace@Savanna.Dev".into()),
            Some("savanna.dev".into())
        );
        assert!(calendar_matches_company(
            "grace@savanna.dev".into(),
            "Google".into(),
            "grace@savanna.dev".into(),
            "savanna.dev".into()
        ));
    }

    #[test]
    fn tempo_suggestion_helpers_produce_and_merge_entries() {
        let ev = TempoCalendarSourceEvent {
            id: "ev-1".into(),
            title: "JRF-404 sync".into(),
            notes: None,
            location: None,
            start_date_ms: 1_767_261_600_000, // 2026-01-01 10:00:00 UTC
            end_date_ms: 1_767_265_200_000,   // 2026-01-01 11:00:00 UTC
            calendar_title: "Work".into(),
            source_title: "savanna.dev".into(),
            organizer_email: Some("grace@savanna.dev".into()),
            attendee_emails: vec![],
            is_all_day: false,
            is_declined: false,
            is_canceled: false,
            is_free: false,
        };
        let cal = build_calendar_suggestions_utc(
            vec![ev],
            vec![],
            vec!["2026-01-01".into()],
            HashMap::new(),
        );
        assert_eq!(cal.get("2026-01-01").map(Vec::len), Some(1));
    }
}
