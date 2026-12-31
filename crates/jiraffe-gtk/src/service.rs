use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use chrono::{Local, NaiveDate};
use tokio::sync::RwLock;

use jiraffe_core::api::{HttpTransport, JiraClient, ReqwestTransport, TempoClient};
use jiraffe_core::config::{CredentialProvider, JiraConfig, SettingsSnapshot, StoredSettings};
use jiraffe_core::demo::{make_demo_bundle, DemoBundle};
use jiraffe_core::error::JiraffeError;
use jiraffe_core::models::{
    now_epoch_ms, AdfBuilder, AdfParser, Assignee, BoardSnapshot, DynamicFieldChildOption,
    DynamicFieldEditKind, DynamicFieldOption, DynamicFieldUpdatePayload, DynamicFieldValue,
    JiraPriorityOption, JiraTransition, JiraTransitionField, Sprint, StatusCategory,
    TempoActivityEvent, TempoDayColumn, TempoIssueSummary, TempoSuggestionBuilder, TempoWeekMath,
    TempoWeekSnapshot, TempoWorklog, Ticket, TicketComment, TicketDetail, TicketStatus,
};
use jiraffe_core::services::TempoCalendarSourceEvent;
use jiraffe_core::state::{move_ticket_in_snapshot, RecentTicket};
use jiraffe_core::storage::{
    PersistedBacklogState, PersistedInspectorLayout, PersistedTabsState, PersistedTicketCacheEntry,
    PersistenceStore,
};

struct DemoState {
    bundle: DemoBundle,
    next_comment_id: i64,
    next_worklog_id: i64,
    favorites: Vec<TempoIssueSummary>,
    activity: Vec<TempoActivityEvent>,
    extra_worklogs: HashMap<String, Vec<TempoWorklog>>,
}

impl DemoState {
    fn new() -> Self {
        let mut bundle = make_demo_bundle(None);
        // Synthesize rich fallback details for every board ticket so opening any ticket in --demo works.
        let all_tickets: Vec<Ticket> = bundle
            .board_snapshot
            .sections
            .iter()
            .flat_map(|s| s.tickets.iter().cloned())
            .collect();

        for ticket in &all_tickets {
            bundle
                .ticket_details
                .entry(ticket.key.clone())
                .or_insert_with(|| synthesize_demo_detail(ticket, &bundle.current_user));
        }

        let mut favorites = Vec::new();
        if let Some(first) = all_tickets.first() {
            if let Ok(id) = first.id.parse::<i64>() {
                favorites.push(TempoIssueSummary {
                    id,
                    key: first.key.clone(),
                    summary: first.summary.clone(),
                    issue_type_name: first.issue_type_name.clone(),
                    status_name: Some(first.status.name.clone()),
                });
            }
        }

        let mut extra_worklogs: HashMap<String, Vec<TempoWorklog>> = HashMap::new();
        for day in &bundle.tempo_week.days {
            if !day.worklogs.is_empty() {
                extra_worklogs.insert(day.date_key.clone(), day.worklogs.clone());
            }
        }

        Self {
            bundle,
            next_comment_id: 200,
            next_worklog_id: 9500,
            favorites,
            activity: Vec::new(),
            extra_worklogs,
        }
    }

    fn demo_users(&self) -> Vec<Assignee> {
        vec![
            Assignee::new(Some("acc-ada".into()), "Ada Leafelace", None),
            Assignee::new(Some("acc-grace".into()), "Grace Hopper", None),
            Assignee::new(Some("acc-linus".into()), "Linus Canopy", None),
            Assignee::new(Some("acc-margaret".into()), "Margaret Orbit", None),
        ]
    }

    fn demo_transitions(&self) -> Vec<JiraTransition> {
        vec![
            JiraTransition {
                id: "11".into(),
                name: "To Do".into(),
                to_status: TicketStatus::new("To Do", StatusCategory::Todo),
                has_screen: false,
                fields: Vec::new(),
            },
            JiraTransition {
                id: "21".into(),
                name: "In Progress".into(),
                to_status: TicketStatus::new("In Progress", StatusCategory::InProgress),
                has_screen: false,
                fields: Vec::new(),
            },
            JiraTransition {
                id: "31".into(),
                name: "Code Review".into(),
                to_status: TicketStatus::new("Code Review", StatusCategory::InProgress),
                has_screen: false,
                fields: Vec::new(),
            },
            JiraTransition {
                id: "41".into(),
                name: "Done".into(),
                to_status: TicketStatus::new("Done", StatusCategory::Done),
                has_screen: true,
                fields: vec![
                    JiraTransitionField {
                        id: "resolution".into(),
                        name: "Resolution".into(),
                        is_required: true,
                        is_sprint_field: false,
                        is_rich_text_field: false,
                        edit_kind: DynamicFieldEditKind::SingleOption {
                            is_numeric_id: false,
                        },
                        allowed_options: vec![
                            DynamicFieldOption {
                                id: "10000".into(),
                                label: "Done".into(),
                                children: Vec::new(),
                            },
                            DynamicFieldOption {
                                id: "10001".into(),
                                label: "Won't Do".into(),
                                children: Vec::new(),
                            },
                            DynamicFieldOption {
                                id: "10002".into(),
                                label: "Duplicate".into(),
                                children: Vec::new(),
                            },
                        ],
                        default_option_ids: vec!["10000".into()],
                        default_child_option_id: None,
                        default_text: None,
                    },
                    JiraTransitionField {
                        id: "customfield_10120".into(),
                        name: "Partner".into(),
                        is_required: false,
                        is_sprint_field: false,
                        is_rich_text_field: false,
                        edit_kind: DynamicFieldEditKind::CascadingOption,
                        allowed_options: vec![DynamicFieldOption {
                            id: "1".into(),
                            label: "Savanna".into(),
                            children: vec![
                                DynamicFieldChildOption {
                                    id: "10".into(),
                                    label: "Core".into(),
                                },
                                DynamicFieldChildOption {
                                    id: "11".into(),
                                    label: "Desktop".into(),
                                },
                            ],
                        }],
                        default_option_ids: vec!["1".into()],
                        default_child_option_id: Some("10".into()),
                        default_text: None,
                    },
                    JiraTransitionField {
                        id: "duedate".into(),
                        name: "Release Date".into(),
                        is_required: false,
                        is_sprint_field: false,
                        is_rich_text_field: false,
                        edit_kind: DynamicFieldEditKind::Date,
                        allowed_options: Vec::new(),
                        default_option_ids: Vec::new(),
                        default_child_option_id: None,
                        default_text: None,
                    },
                ],
            },
        ]
    }

    fn tempo_week_for(&self, monday: NaiveDate) -> TempoWeekSnapshot {
        let dates = TempoWeekMath::week_dates(monday);
        let week_start = TempoWeekMath::date_key(dates[0]);
        let week_end = TempoWeekMath::date_key(dates[6]);
        let week_keys: HashSet<String> = dates.iter().map(|&d| TempoWeekMath::date_key(d)).collect();

        let existing_suggestions: HashMap<&str, &Vec<_>> = self
            .bundle
            .tempo_week
            .days
            .iter()
            .map(|d| (d.date_key.as_str(), &d.suggestions))
            .collect();

        let mut all_week_worklogs = Vec::new();
        for &d in &dates {
            let dk = TempoWeekMath::date_key(d);
            if let Some(wls) = self.extra_worklogs.get(&dk) {
                all_week_worklogs.extend(wls.iter().cloned());
            }
        }

        let activity_suggestions = TempoSuggestionBuilder::build_suggestions_local(
            &self.activity,
            &all_week_worklogs,
            &week_keys,
        );

        let days: Vec<TempoDayColumn> = dates
            .into_iter()
            .map(|d| {
                let dk = TempoWeekMath::date_key(d);
                let required = TempoWeekMath::default_required_seconds(d);
                let mut worklogs = self.extra_worklogs.get(&dk).cloned().unwrap_or_default();
                worklogs.sort_by(|a, b| {
                    a.start_time_seconds
                        .cmp(&b.start_time_seconds)
                        .then_with(|| a.id.cmp(&b.id))
                });
                let mut suggestions = existing_suggestions
                    .get(dk.as_str())
                    .map(|v| (*v).clone())
                    .unwrap_or_default();
                if let Some(extra) = activity_suggestions.get(&dk) {
                    suggestions.extend(extra.iter().cloned());
                }
                TempoDayColumn {
                    date_key: dk,
                    required_seconds: required,
                    day_type: if required == 0 {
                        "NON_WORKING_DAY".into()
                    } else {
                        "WORKING_DAY".into()
                    },
                    worklogs,
                    suggestions,
                }
            })
            .collect();

        TempoWeekSnapshot {
            week_start,
            week_end,
            user: self.bundle.current_user.clone(),
            days,
            fetched_at_ms: now_epoch_ms(),
        }
    }

    fn mutate_ticket(&mut self, key: &str, f: impl Fn(&mut Ticket)) {
        for section in &mut self.bundle.board_snapshot.sections {
            let mut changed = false;
            for t in &mut section.tickets {
                if t.key.eq_ignore_ascii_case(key) {
                    f(t);
                    changed = true;
                }
            }
            if changed {
                section.points_summary =
                    jiraffe_core::models::PointsSummary::compute(&section.tickets);
            }
        }
    }
}

fn synthesize_demo_detail(ticket: &Ticket, current_user: &Assignee) -> TicketDetail {
    let now = now_epoch_ms();
    TicketDetail {
        id: ticket.id.clone(),
        key: ticket.key.clone(),
        summary: ticket.summary.clone(),
        issue_type_name: ticket.issue_type_name.clone(),
        status: ticket.status.clone(),
        priority_name: ticket.priority_name.clone(),
        story_points: ticket.story_points,
        assignee: ticket.assignee.clone(),
        reporter: Some(current_user.clone()),
        labels: vec!["gtk4".into(), "demo".into()],
        created_ms: Some(now - 2 * 86_400_000),
        updated_ms: Some(now - 1_800_000),
        parent: ticket.parent_key.as_ref().map(|pk| {
            jiraffe_core::models::ParentReference {
                key: pk.clone(),
                summary: Some("Platform Reliability Q4".into()),
                issue_type_name: Some("Epic".into()),
            }
        }),
        subtasks: Vec::new(),
        linked_issues: Vec::new(),
        pull_requests: Vec::new(),
        description_blocks: vec![jiraffe_core::models::RichBlock::Paragraph {
            id: "desc-0".into(),
            markdown: format!(
                "Demo ticket **{}** — {}. Edit this description or post a threaded comment to test live interactions.",
                ticket.key, ticket.summary
            ),
        }],
        comments: Vec::new(),
        dynamic_fields: Vec::new(),
    }
}

/// Direct-Rust async backend calling `jiraffe-core` with zero FFI.
pub struct CoreService {
    is_demo: bool,
    credentials: CredentialProvider,
    persistence: PersistenceStore,
    transport: Arc<dyn HttpTransport>,
    cached_config: RwLock<Option<JiraConfig>>,
    cached_user: RwLock<Option<Assignee>>,
    demo: Option<RwLock<DemoState>>,
}

impl CoreService {
    pub fn new(is_demo: bool) -> Result<Arc<Self>, JiraffeError> {
        let transport: Arc<dyn HttpTransport> = Arc::new(ReqwestTransport::new()?);
        let persistence = if is_demo {
            PersistenceStore::disabled()
        } else {
            PersistenceStore::system_default()
        };
        let demo = if is_demo {
            Some(RwLock::new(DemoState::new()))
        } else {
            None
        };
        Ok(Arc::new(Self {
            is_demo,
            credentials: CredentialProvider::system_default(),
            persistence,
            transport,
            cached_config: RwLock::new(None),
            cached_user: RwLock::new(None),
            demo,
        }))
    }

    #[allow(dead_code)]
    pub fn is_demo(&self) -> bool {
        self.is_demo
    }

    // MARK: - Credentials & Settings

    pub async fn resolve_config(&self) -> Result<JiraConfig, JiraffeError> {
        if let Some(demo) = &self.demo {
            return Ok(demo.read().await.bundle.config.clone());
        }
        if let Some(cfg) = self.cached_config.read().await.clone() {
            return Ok(cfg);
        }
        let creds = self.credentials.clone();
        let resolved = tokio::task::spawn_blocking(move || creds.resolve_process_env())
            .await
            .map_err(|e| JiraffeError::NetworkError {
                service: "Config".into(),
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
        if let Some(demo) = &self.demo {
            let cfg = &demo.read().await.bundle.config;
            return SettingsSnapshot {
                settings: StoredSettings {
                    base_url: cfg.base_url.clone(),
                    email: cfg.email.clone(),
                    board_id: cfg.board_id,
                },
                has_keychain_token: false,
                has_tempo_keychain_token: false,
                dot_env_path_display: "(demo mode)".into(),
            };
        }
        let creds = self.credentials.clone();
        tokio::task::spawn_blocking(move || creds.settings_snapshot())
            .await
            .unwrap_or_else(|_| SettingsSnapshot {
                settings: StoredSettings::default(),
                has_keychain_token: false,
                has_tempo_keychain_token: false,
                dot_env_path_display: ".env".into(),
            })
    }

    pub async fn save_settings(
        &self,
        settings: StoredSettings,
        api_token_override: Option<String>,
        tempo_token_override: Option<String>,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.bundle.config.base_url = settings.base_url;
            guard.bundle.config.email = settings.email;
            guard.bundle.config.board_id = settings.board_id;
            return Ok(());
        }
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
        if self.is_demo {
            return Ok(());
        }
        let creds = self.credentials.clone();
        tokio::task::spawn_blocking(move || creds.clear_overrides())
            .await
            .map_err(|e| JiraffeError::StorageError {
                detail: e.to_string(),
            })??;
        self.invalidate_config_cache().await;
        Ok(())
    }

    // MARK: - Board & Tickets

    pub async fn fetch_board_snapshot(&self) -> Result<BoardSnapshot, JiraffeError> {
        if let Some(demo) = &self.demo {
            return Ok(demo.read().await.bundle.board_snapshot.clone());
        }
        let client = self.jira_client().await?;
        let snapshot = client.fetch_board_snapshot().await?;
        let p = self.persistence.clone();
        let snap_clone = snapshot.clone();
        tokio::task::spawn_blocking(move || {
            let _ = p.save_board_snapshot(&snap_clone);
        });
        Ok(snapshot)
    }

    pub async fn fetch_priorities(&self) -> Result<Vec<JiraPriorityOption>, JiraffeError> {
        if self.is_demo {
            return Ok(JiraPriorityOption::default_fallbacks());
        }
        self.jira_client().await?.fetch_priorities().await
    }

    pub async fn fetch_current_user(&self) -> Result<Assignee, JiraffeError> {
        if let Some(demo) = &self.demo {
            return Ok(demo.read().await.bundle.current_user.clone());
        }
        if let Some(u) = self.cached_user.read().await.clone() {
            return Ok(u);
        }
        let user = self.jira_client().await?.fetch_current_user().await?;
        *self.cached_user.write().await = Some(user.clone());
        Ok(user)
    }

    pub async fn fetch_ticket_detail(
        &self,
        key: String,
        estimation_field_id: Option<String>,
    ) -> Result<TicketDetail, JiraffeError> {
        if let Some(demo) = &self.demo {
            let guard = demo.read().await;
            let norm = key.trim().to_ascii_uppercase();
            if let Some(detail) = guard.bundle.ticket_details.get(&norm) {
                return Ok(detail.clone());
            }
            let fallback = Ticket {
                id: "19999".into(),
                key: norm.clone(),
                summary: format!("Demo issue {norm}"),
                issue_type_name: "Task".into(),
                is_subtask: false,
                status: TicketStatus::new("To Do", StatusCategory::Todo),
                priority_name: Some("Medium".into()),
                story_points: None,
                assignee: Some(guard.bundle.current_user.clone()),
                parent_key: None,
            };
            return Ok(synthesize_demo_detail(&fallback, &guard.bundle.current_user));
        }
        self.jira_client()
            .await?
            .fetch_ticket_detail(&key, estimation_field_id.as_deref())
            .await
    }

    pub async fn fetch_transitions(&self, key: String) -> Result<Vec<JiraTransition>, JiraffeError> {
        if let Some(demo) = &self.demo {
            return Ok(demo.read().await.demo_transitions());
        }
        self.jira_client().await?.fetch_transitions(&key).await
    }

    pub async fn fetch_transition_prefill(
        &self,
        key: String,
        fields: Vec<JiraTransitionField>,
        available_sprints: Vec<Sprint>,
    ) -> Result<HashMap<String, DynamicFieldUpdatePayload>, JiraffeError> {
        if let Some(demo) = &self.demo {
            let guard = demo.read().await;
            let mut out = HashMap::new();
            if let Some(detail) = guard.bundle.ticket_details.get(&key.to_ascii_uppercase()) {
                for field in &fields {
                    if let Some(existing) = detail.dynamic_fields.iter().find(|f| f.id == field.id)
                    {
                        if let Some(DynamicFieldValue::Text { .. }) = &existing.value {
                            if matches!(field.edit_kind, DynamicFieldEditKind::CascadingOption) {
                                if let Some(parent) = field
                                    .allowed_options
                                    .iter()
                                    .find(|o| existing.selected_option_ids.contains(&o.id))
                                    .cloned()
                                {
                                    let child = existing.selected_child_option_id.as_deref().and_then(
                                        |cid| parent.children.iter().find(|c| c.id == cid).cloned(),
                                    );
                                    out.insert(
                                        field.id.clone(),
                                        DynamicFieldUpdatePayload::CascadingOption {
                                            parent: Some(parent),
                                            child,
                                        },
                                    );
                                }
                            }
                        }
                    }
                }
            }
            return Ok(out);
        }
        self.jira_client()
            .await?
            .fetch_issue_transition_prefill(&key, &fields, &available_sprints)
            .await
    }

    pub async fn transition_issue(
        &self,
        key: String,
        transition: JiraTransition,
        fields: HashMap<String, DynamicFieldUpdatePayload>,
        comment: Option<String>,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            let new_status = transition.to_status.clone();
            guard.mutate_ticket(&key, |t| t.status = new_status.clone());
            let author = guard.bundle.current_user.clone();
            let next_cid = {
                guard.next_comment_id += 1;
                format!("c-{}", guard.next_comment_id)
            };
            if let Some(detail) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                detail.status = new_status;
                detail.updated_ms = Some(now_epoch_ms());
                for (fid, payload) in &fields {
                    if let Some(df) = detail.dynamic_fields.iter_mut().find(|f| &f.id == fid) {
                        *df = df.applying(payload);
                    }
                }
                if let Some(c) = comment.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                    let doc = AdfBuilder::document_value(c, &HashMap::new());
                    let blocks = AdfParser::parse_blocks(&doc, &next_cid);
                    detail.comments.push(TicketComment {
                        id: next_cid,
                        parent_id: None,
                        author: Some(author),
                        created_ms: Some(now_epoch_ms()),
                        updated_ms: None,
                        blocks,
                    });
                }
            }
            return Ok(());
        }
        self.jira_client()
            .await?
            .transition_issue(&key, &transition.id, &fields, comment.as_deref())
            .await
    }

    pub async fn update_issue_summary(
        &self,
        key: String,
        summary: String,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.mutate_ticket(&key, |t| t.summary = summary.clone());
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.summary = summary;
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
        self.jira_client()
            .await?
            .update_issue_summary(&key, &summary)
            .await
    }

    pub async fn update_issue_description(
        &self,
        key: String,
        text: String,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            let blocks = if text.trim().is_empty() {
                Vec::new()
            } else {
                let doc = AdfBuilder::document_value(&text, &HashMap::new());
                AdfParser::parse_blocks(&doc, "desc")
            };
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.description_blocks = blocks;
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
        self.jira_client()
            .await?
            .update_issue_description(&key, &text)
            .await
    }

    pub async fn update_issue_rich_text_field(
        &self,
        key: String,
        field_id: String,
        text: String,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            let blocks = if text.trim().is_empty() {
                Vec::new()
            } else {
                let doc = AdfBuilder::document_value(&text, &HashMap::new());
                AdfParser::parse_blocks(&doc, &format!("rf-{field_id}"))
            };
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                if let Some(df) = d.dynamic_fields.iter_mut().find(|f| f.id == field_id) {
                    df.value = if blocks.is_empty() {
                        None
                    } else {
                        Some(DynamicFieldValue::RichText { blocks })
                    };
                }
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.mutate_ticket(&key, |t| t.priority_name = Some(priority.name.clone()));
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.priority_name = Some(priority.name);
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.mutate_ticket(&key, |t| t.story_points = points);
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.story_points = points;
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
        self.jira_client()
            .await?
            .update_issue_story_points(&key, points, &estimation_field_id)
            .await
    }

    pub async fn update_issue_assignee(
        &self,
        key: String,
        assignee: Option<Assignee>,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.mutate_ticket(&key, |t| t.assignee = assignee.clone());
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.assignee = assignee;
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
        let account_id = assignee.and_then(|a| a.account_id);
        self.jira_client()
            .await?
            .update_issue_assignee(&key, account_id.as_deref())
            .await
    }

    pub async fn update_issue_reporter(
        &self,
        key: String,
        reporter: Option<Assignee>,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.reporter = reporter;
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
        let account_id = reporter.and_then(|a| a.account_id);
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                d.labels = labels;
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&key.to_ascii_uppercase())
            {
                if let Some(df) = d.dynamic_fields.iter_mut().find(|f| f.id == field_id) {
                    *df = df.applying(&payload);
                }
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(());
        }
        self.jira_client()
            .await?
            .update_issue_dynamic_field(&key, &field_id, &payload)
            .await
    }

    pub async fn move_issue_to_section(
        &self,
        key: String,
        destination_section_id: String,
        sprint_id: Option<i64>,
        rank_before_issue: Option<String>,
    ) -> Result<(), JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            if let Some(next) = move_ticket_in_snapshot(
                &guard.bundle.board_snapshot,
                &key,
                &destination_section_id,
                rank_before_issue.as_deref(),
            ) {
                guard.bundle.board_snapshot = next;
            }
            return Ok(());
        }
        let client = self.jira_client().await?;
        if let Some(sid) = sprint_id {
            client
                .move_issue_to_sprint(&key, sid, rank_before_issue.as_deref())
                .await
        } else {
            client.move_issue_to_backlog(&key).await?;
            if let Some(before) = rank_before_issue.as_deref().filter(|b| !b.is_empty()) {
                let _ = client.rank_issue(&key, before).await;
            }
            Ok(())
        }
    }

    pub async fn add_comment(
        &self,
        issue_key: String,
        text: String,
        parent_id: Option<String>,
        mentions: HashMap<String, String>,
    ) -> Result<TicketComment, JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.next_comment_id += 1;
            let cid = format!("c-{}", guard.next_comment_id);
            let doc = AdfBuilder::document_value(&text, &mentions);
            let blocks = AdfParser::parse_blocks(&doc, &cid);
            let comment = TicketComment {
                id: cid,
                parent_id,
                author: Some(guard.bundle.current_user.clone()),
                created_ms: Some(now_epoch_ms()),
                updated_ms: None,
                blocks,
            };
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&issue_key.to_ascii_uppercase())
            {
                d.comments.push(comment.clone());
                d.updated_ms = Some(now_epoch_ms());
            }
            return Ok(comment);
        }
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            let doc = AdfBuilder::document_value(&text, &mentions);
            let blocks = AdfParser::parse_blocks(&doc, &comment_id);
            let author = guard.bundle.current_user.clone();
            if let Some(d) = guard
                .bundle
                .ticket_details
                .get_mut(&issue_key.to_ascii_uppercase())
            {
                if let Some(existing) = d.comments.iter_mut().find(|c| c.id == comment_id) {
                    existing.blocks = blocks;
                    existing.updated_ms = Some(now_epoch_ms());
                    let updated = existing.clone();
                    d.updated_ms = Some(now_epoch_ms());
                    return Ok(updated);
                }
            }
            return Ok(TicketComment {
                id: comment_id,
                parent_id: None,
                author: Some(author),
                created_ms: Some(now_epoch_ms()),
                updated_ms: Some(now_epoch_ms()),
                blocks,
            });
        }
        self.jira_client()
            .await?
            .update_comment(&issue_key, &comment_id, &text, &mentions)
            .await
    }

    pub async fn search_users(
        &self,
        query: String,
        max_results: usize,
    ) -> Result<Vec<Assignee>, JiraffeError> {
        if let Some(demo) = &self.demo {
            let q = query.trim().to_lowercase();
            let users: Vec<Assignee> = demo
                .read()
                .await
                .demo_users()
                .into_iter()
                .filter(|u| q.is_empty() || u.display_name.to_lowercase().contains(&q))
                .take(max_results)
                .collect();
            return Ok(users);
        }
        self.jira_client()
            .await?
            .search_users(&query, max_results)
            .await
    }

    pub async fn search_assignable_users(
        &self,
        project_key: String,
        query: String,
        max_results: usize,
    ) -> Result<Vec<Assignee>, JiraffeError> {
        if self.is_demo {
            return self.search_users(query, max_results).await;
        }
        self.jira_client()
            .await?
            .search_assignable_users(&project_key, &query, max_results)
            .await
    }

    pub async fn search_labels(&self, query: String) -> Result<Vec<String>, JiraffeError> {
        if self.is_demo {
            let q = query.trim().to_lowercase();
            let all = [
                "rust-core",
                "gtk4",
                "performance",
                "tempo",
                "ux",
                "backend",
                "release",
            ];
            return Ok(all
                .into_iter()
                .filter(|l| q.is_empty() || l.contains(&q))
                .map(ToOwned::to_owned)
                .collect());
        }
        self.jira_client().await?.search_labels(&query).await
    }

    pub async fn search_issues(
        &self,
        query: String,
        max_results: usize,
        estimation_field_id: Option<String>,
    ) -> Result<Vec<Ticket>, JiraffeError> {
        if let Some(demo) = &self.demo {
            let q = query.trim().to_lowercase();
            let guard = demo.read().await;
            let matches: Vec<Ticket> = guard
                .bundle
                .board_snapshot
                .sections
                .iter()
                .flat_map(|s| s.tickets.iter())
                .filter(|t| {
                    q.is_empty()
                        || t.key.to_lowercase().contains(&q)
                        || t.summary.to_lowercase().contains(&q)
                })
                .take(max_results)
                .cloned()
                .collect();
            return Ok(matches);
        }
        self.jira_client()
            .await?
            .search_issues(&query, max_results, estimation_field_id.as_deref())
            .await
    }

    // MARK: - Tempo Week Operations (Direct jiraffe-core Orchestration, Zero FFI)

    pub async fn fetch_tempo_week(
        &self,
        monday: NaiveDate,
        known_tickets: Vec<Ticket>,
        local_activity: Vec<TempoActivityEvent>,
        calendar_events: Vec<TempoCalendarSourceEvent>,
    ) -> Result<TempoWeekSnapshot, JiraffeError> {
        let monday = TempoWeekMath::monday_of(monday);
        if let Some(demo) = &self.demo {
            return Ok(demo.read().await.tempo_week_for(monday));
        }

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
                service: "Tempo".into(),
                detail: "Current Jira user does not have an accountId.".into(),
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
        let jira_suggestions = TempoSuggestionBuilder::build_suggestions_local(
            &combined_events,
            &enriched_worklogs,
            &week_keys,
        );
        let cal_suggestions = TempoSuggestionBuilder::build_calendar_suggestions_in_tz(
            &calendar_events,
            &enriched_worklogs,
            &week_keys,
            &issues_by_key,
            &Local,
        );
        let merged_suggestions =
            TempoSuggestionBuilder::merge_suggestions(jira_suggestions, cal_suggestions);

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
                let day_type = sched.map(|s| s.day_type.clone()).unwrap_or_else(|| {
                    if required == 0 {
                        "NON_WORKING_DAY".into()
                    } else {
                        "WORKING_DAY".into()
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.next_worklog_id += 1;
            let wl = TempoWorklog {
                id: guard.next_worklog_id,
                issue_id: issue.id,
                issue: Some(issue),
                start_date: start_date.clone(),
                start_time_seconds,
                time_spent_seconds: time_spent_seconds.max(60),
                billable_seconds: Some(time_spent_seconds.max(60)),
                description: description
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToOwned::to_owned),
            };
            guard
                .extra_worklogs
                .entry(start_date)
                .or_default()
                .push(wl.clone());
            return Ok(wl);
        }

        let (jira_client, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user.account_id.ok_or_else(|| JiraffeError::DecodingError {
            service: "Tempo".into(),
            detail: "Current Jira user does not have an accountId.".into(),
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            for list in guard.extra_worklogs.values_mut() {
                list.retain(|w| w.id != existing.id);
            }
            let target_issue = new_issue.or(existing.issue.clone());
            let target_issue_id = target_issue
                .as_ref()
                .map(|i| i.id)
                .unwrap_or(existing.issue_id);
            let reassigned = target_issue_id != existing.issue_id;
            let new_id = if reassigned {
                guard.next_worklog_id += 1;
                guard.next_worklog_id
            } else {
                existing.id
            };
            let updated = TempoWorklog {
                id: new_id,
                issue_id: target_issue_id,
                issue: target_issue,
                start_date: start_date.clone(),
                start_time_seconds,
                time_spent_seconds: time_spent_seconds.max(60),
                billable_seconds: Some(time_spent_seconds.max(60)),
                description: description
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToOwned::to_owned),
            };
            guard
                .extra_worklogs
                .entry(start_date)
                .or_default()
                .push(updated.clone());
            return Ok(updated);
        }

        let (jira_client, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user.account_id.ok_or_else(|| JiraffeError::DecodingError {
            service: "Tempo".into(),
            detail: "Current Jira user does not have an accountId.".into(),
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
        let attached = target_issue
            .filter(|i| i.id == saved.issue_id)
            .or(existing.issue);
        Ok(saved.with_issue(attached))
    }

    pub async fn duplicate_worklog(
        &self,
        existing: TempoWorklog,
    ) -> Result<TempoWorklog, JiraffeError> {
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            guard.next_worklog_id += 1;
            let mut copy = existing;
            copy.id = guard.next_worklog_id;
            guard
                .extra_worklogs
                .entry(copy.start_date.clone())
                .or_default()
                .push(copy.clone());
            return Ok(copy);
        }
        let (_, tempo_client) = self.jira_and_tempo_clients().await?;
        let user = self.fetch_current_user().await?;
        let account_id = user.account_id.ok_or_else(|| JiraffeError::DecodingError {
            service: "Tempo".into(),
            detail: "Current Jira user does not have an accountId.".into(),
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
        if let Some(demo) = &self.demo {
            let mut guard = demo.write().await;
            for list in guard.extra_worklogs.values_mut() {
                list.retain(|w| w.id != worklog_id);
            }
            return Ok(());
        }
        let (_, tempo_client) = self.jira_and_tempo_clients().await?;
        tempo_client.delete_worklog(worklog_id).await
    }

    // MARK: - Non-Blocking Persistence Wrappers

    pub async fn load_startup_cache(&self) -> StartupCache {
        if let Some(demo) = &self.demo {
            let guard = demo.read().await;
            return StartupCache {
                tabs: None,
                backlog: None,
                board: Some(guard.bundle.board_snapshot.clone()),
                inspector_layout: None,
                recents: Vec::new(),
                ticket_cache: HashMap::new(),
                tempo_favorites: guard.favorites.clone(),
                ticket_activity: guard.activity.clone(),
                config: Some(guard.bundle.config.clone()),
                current_user: Some(guard.bundle.current_user.clone()),
            };
        }
        let p = self.persistence.clone();
        let creds = self.credentials.clone();
        tokio::task::spawn_blocking(move || StartupCache {
            tabs: p.load_tabs_state(),
            backlog: p.load_backlog_state(),
            board: p.load_board_snapshot(),
            inspector_layout: p.load_inspector_layout(),
            recents: p.load_recent_tickets(),
            ticket_cache: p.load_ticket_cache(),
            tempo_favorites: p.load_tempo_favorites(),
            ticket_activity: p.load_ticket_activity(),
            config: creds.resolve_process_env().ok(),
            current_user: None,
        })
        .await
        .unwrap_or_default()
    }

    pub async fn save_tabs_state(&self, state: PersistedTabsState) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_tabs_state(&state)).await;
    }

    pub async fn save_recent_tickets(&self, recents: Vec<RecentTicket>) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_recent_tickets(&recents)).await;
    }

    pub async fn save_backlog_state(&self, state: PersistedBacklogState) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_backlog_state(&state)).await;
    }

    pub async fn save_ticket_entry(&self, entry: PersistedTicketCacheEntry) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_ticket_entry(&entry)).await;
    }

    pub async fn delete_ticket_entry(&self, key: String) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.delete_ticket_entry(&key)).await;
    }

    pub async fn save_inspector_layout(&self, layout: PersistedInspectorLayout) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_inspector_layout(&layout)).await;
    }

    pub async fn clear_inspector_layout(&self) {
        if self.is_demo {
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.clear_inspector_layout()).await;
    }

    pub async fn save_tempo_favorites(&self, favorites: Vec<TempoIssueSummary>) {
        if let Some(demo) = &self.demo {
            demo.write().await.favorites = favorites;
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_tempo_favorites(&favorites)).await;
    }

    pub async fn save_ticket_activity(&self, events: Vec<TempoActivityEvent>) {
        if let Some(demo) = &self.demo {
            demo.write().await.activity = events;
            return;
        }
        let p = self.persistence.clone();
        let _ = tokio::task::spawn_blocking(move || p.save_ticket_activity(&events)).await;
    }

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

#[derive(Default)]
pub struct StartupCache {
    pub tabs: Option<PersistedTabsState>,
    pub backlog: Option<PersistedBacklogState>,
    pub board: Option<BoardSnapshot>,
    pub inspector_layout: Option<PersistedInspectorLayout>,
    pub recents: Vec<RecentTicket>,
    pub ticket_cache: HashMap<String, PersistedTicketCacheEntry>,
    pub tempo_favorites: Vec<TempoIssueSummary>,
    pub ticket_activity: Vec<TempoActivityEvent>,
    pub config: Option<JiraConfig>,
    pub current_user: Option<Assignee>,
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

/// Optional local `.ics` calendar reader for Linux/GTK Tempo calendar suggestions.
/// Reads `JIRAFFE_CALENDAR_ICS` if set (colon-separated file paths), returning filtered
/// company events via `jiraffe_core::services::CompanyCalendarFilter`.
pub fn load_local_ics_events(user_email: &str) -> Vec<TempoCalendarSourceEvent> {
    let Ok(paths) = std::env::var("JIRAFFE_CALENDAR_ICS") else {
        return Vec::new();
    };
    let mut raw = Vec::new();
    for path in paths.split(':').map(str::trim).filter(|s| !s.is_empty()) {
        if let Ok(content) = std::fs::read_to_string(path) {
            raw.extend(parse_ics_events(&content, path));
        }
    }
    jiraffe_core::services::CompanyCalendarFilter::filter_company_events(&raw, user_email)
}

pub fn parse_ics_events(content: &str, calendar_title: &str) -> Vec<TempoCalendarSourceEvent> {
    let mut events = Vec::new();
    let mut in_event = false;
    let mut uid = String::new();
    let mut summary = String::new();
    let mut description: Option<String> = None;
    let mut location: Option<String> = None;
    let mut organizer: Option<String> = None;
    let mut attendees: Vec<String> = Vec::new();
    let mut dtstart_ms: Option<i64> = None;
    let mut dtend_ms: Option<i64> = None;
    let mut is_all_day = false;
    let mut is_canceled = false;

    for raw_line in content.lines() {
        let line = raw_line.trim();
        if line == "BEGIN:VEVENT" {
            in_event = true;
            uid.clear();
            summary.clear();
            description = None;
            location = None;
            organizer = None;
            attendees.clear();
            dtstart_ms = None;
            dtend_ms = None;
            is_all_day = false;
            is_canceled = false;
            continue;
        }
        if line == "END:VEVENT" && in_event {
            in_event = false;
            if let (Some(start), Some(end)) = (dtstart_ms, dtend_ms) {
                if !summary.is_empty() && end > start {
                    events.push(TempoCalendarSourceEvent {
                        id: if uid.is_empty() {
                            format!("ics-{start}")
                        } else {
                            uid.clone()
                        },
                        title: summary.clone(),
                        notes: description.clone(),
                        location: location.clone(),
                        start_date_ms: start,
                        end_date_ms: end,
                        calendar_title: calendar_title.to_string(),
                        source_title: calendar_title.to_string(),
                        organizer_email: organizer.clone(),
                        attendee_emails: attendees.clone(),
                        is_all_day,
                        is_declined: false,
                        is_canceled,
                        is_free: false,
                    });
                }
            }
            continue;
        }
        if !in_event {
            continue;
        }
        if let Some((key_part, val)) = line.split_once(':') {
            let key_upper = key_part.to_ascii_uppercase();
            let base_key = key_upper.split(';').next().unwrap_or("");
            match base_key {
                "UID" => uid = val.trim().to_string(),
                "SUMMARY" => summary = val.trim().replace("\\,", ",").replace("\\n", " "),
                "DESCRIPTION" => {
                    description = Some(val.trim().replace("\\n", "\n").replace("\\,", ","))
                }
                "LOCATION" => location = Some(val.trim().to_string()),
                "STATUS" => is_canceled = val.trim().eq_ignore_ascii_case("CANCELLED"),
                "ORGANIZER" => {
                    if let Some(mail) = val.trim().strip_prefix("mailto:").or_else(|| val.trim().strip_prefix("MAILTO:")) {
                        organizer = Some(mail.to_string());
                    }
                }
                "ATTENDEE" => {
                    if let Some(mail) = val.trim().strip_prefix("mailto:").or_else(|| val.trim().strip_prefix("MAILTO:")) {
                        attendees.push(mail.to_string());
                    }
                }
                "DTSTART" => {
                    if key_upper.contains("VALUE=DATE") && !key_upper.contains("DATE-TIME") {
                        is_all_day = true;
                    } else {
                        dtstart_ms = parse_ics_datetime_ms(val.trim());
                    }
                }
                "DTEND" => {
                    dtend_ms = parse_ics_datetime_ms(val.trim());
                }
                _ => {}
            }
        }
    }
    events
}

fn parse_ics_datetime_ms(raw: &str) -> Option<i64> {
    if let Ok(dt) = chrono::DateTime::parse_from_str(raw, "%Y%m%dT%H%M%SZ") {
        return Some(dt.timestamp_millis());
    }
    if raw.ends_with('Z') {
        if let Ok(ndt) = chrono::NaiveDateTime::parse_from_str(raw.trim_end_matches('Z'), "%Y%m%dT%H%M%S") {
            return Some(ndt.and_utc().timestamp_millis());
        }
    }
    if let Ok(ndt) = chrono::NaiveDateTime::parse_from_str(raw, "%Y%m%dT%H%M%S") {
        use chrono::TimeZone;
        if let Some(local) = Local.from_local_datetime(&ndt).earliest() {
            return Some(local.timestamp_millis());
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::runtime::AppRuntime;
    use chrono::Duration;

    #[test]
    fn demo_service_board_and_tempo_mutations() {
        let rt = AppRuntime::new().unwrap();
        let svc = CoreService::new(true).unwrap();

        rt.block_on(async move {
            let snap = svc.fetch_board_snapshot().await.unwrap();
            assert_eq!(snap.board.name, "Savanna Core");
            assert!(snap.total_issue_count() >= 5);

            // Move JRF-404 to Backlog
            svc.move_issue_to_section("JRF-404".into(), "backlog".into(), None, None)
                .await
                .unwrap();
            let updated = svc.fetch_board_snapshot().await.unwrap();
            let backlog = updated.sections.iter().find(|s| s.is_backlog()).unwrap();
            assert!(backlog.tickets.iter().any(|t| t.key == "JRF-404"));

            // Add threaded comment
            let reply = svc
                .add_comment(
                    "JRF-404".into(),
                    "Looks great @Grace Hopper".into(),
                    Some("c-100".into()),
                    HashMap::from([("Grace Hopper".into(), "acc-grace".into())]),
                )
                .await
                .unwrap();
            assert_eq!(reply.parent_id.as_deref(), Some("c-100"));

            // Tempo log + reassign + delete
            let monday = TempoWeekMath::monday_of(Local::now().date_naive());
            let dk = TempoWeekMath::date_key(monday + Duration::days(2));
            let created = svc
                .log_worklog(
                    TempoIssueSummary {
                        id: 10404,
                        key: "JRF-404".into(),
                        summary: "Connector".into(),
                        issue_type_name: "Bug".into(),
                        status_name: None,
                    },
                    dk.clone(),
                    9 * 3600,
                    3600,
                    Some("Testing".into()),
                )
                .await
                .unwrap();
            assert_eq!(created.time_spent_seconds, 3600);

            let reassigned = svc
                .update_worklog(
                    created.clone(),
                    Some(TempoIssueSummary {
                        id: 10405,
                        key: "JRF-405".into(),
                        summary: "Tempo".into(),
                        issue_type_name: "Story".into(),
                        status_name: None,
                    }),
                    dk.clone(),
                    10 * 3600,
                    5400,
                    Some("Reassigned".into()),
                )
                .await
                .unwrap();
            assert_eq!(reassigned.issue_id, 10405);
            assert_ne!(reassigned.id, created.id);

            svc.delete_worklog(reassigned.id).await.unwrap();
            let week = svc
                .fetch_tempo_week(monday, Vec::new(), Vec::new(), Vec::new())
                .await
                .unwrap();
            let day = week.days.iter().find(|d| d.date_key == dk).unwrap();
            assert!(!day.worklogs.iter().any(|w| w.id == reassigned.id));
        });
    }

    #[test]
    fn ics_parser_extracts_timed_event() {
        let ics = "\
BEGIN:VCALENDAR
BEGIN:VEVENT
UID:evt-1
SUMMARY:Sprint Planning JRF-404
DTSTART:20261228T140000Z
DTEND:20261228T150000Z
ORGANIZER:mailto:ada@savanna.dev
END:VEVENT
END:VCALENDAR";
        let events = parse_ics_events(ics, "ada@savanna.dev");
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].title, "Sprint Planning JRF-404");
        assert_eq!(events[0].end_date_ms - events[0].start_date_ms, 3_600_000);
    }
}
