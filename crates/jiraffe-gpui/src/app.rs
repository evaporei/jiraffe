use std::collections::{HashMap, HashSet};
use std::time::Duration;

use chrono::{Local, NaiveDate};
use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::{InputEvent, InputState, TextareaState};
use gpui_kit::component::{
    ActiveTheme as _, Disableable as _, Sizable as _, StyledExt as _, TitleBar, h_flex, v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    App, AppContext as _, ClipboardItem, Context, Entity, FocusHandle, Focusable,
    InteractiveElement as _, IntoElement, ParentElement as _, Render, SharedString,
    Styled as _, Subscription, Window, actions, div, px, rgb,
};

use jiraffe_core::config::{JiraConfig, SettingsSnapshot, StoredSettings};
use jiraffe_core::models::{
    Assignee, BoardSnapshot, JiraPriorityOption, JiraTransition, TempoActivityEvent,
    TempoIssueSummary, TempoWeekMath, TempoWeekSnapshot, TempoWorklog, Ticket, TicketDetail,
};
use jiraffe_core::state::{
    ActiveMentionQuery, BoardFilterCriteria, MentionHelper, TicketFindHelper, TicketFindMatch,
    default_expanded_section_ids,
};
use jiraffe_core::storage::PersistedTicketCacheEntry;

use crate::service::{AppService, load_local_ics_events};
use crate::state::{LruTicketCache, WorkspaceNav, WorkspaceRoute};
use crate::theme::{ThemePreference, apply_jiraffe_theme};
use crate::utils::{byte_offset_to_utf16, open_external_url, rich_blocks_to_markdown};

actions!(
    jiraffe,
    [
        NavigateBack,
        NavigateForward,
        OpenQuickOpen,
        OpenSettings,
        RefreshActive,
        CopyActiveLink,
        CloseActiveTab,
        ToggleSidebar,
        ToggleFind,
        DismissOverlay,
    ]
);

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum InspectorPicker {
    Status,
    Assignee,
    Priority,
    StoryPoints,
    Labels,
}

#[derive(Clone, Debug)]
pub enum TempoDragMode {
    Create {
        date_key: String,
        anchor_secs: i32,
        current_secs: i32,
    },
    Move {
        worklog: TempoWorklog,
        target_date_key: String,
        target_start_secs: i32,
    },
    Resize {
        worklog: TempoWorklog,
        target_end_secs: i32,
    },
}

#[derive(Clone)]
pub struct TransitionModalState {
    pub ticket_key: String,
    pub ticket_summary: String,
    pub from_status_name: String,
    pub transition: JiraTransition,
    pub selected_option_ids: HashMap<String, Vec<String>>,
    pub selected_child_ids: HashMap<String, String>,
    pub text_inputs: HashMap<String, Entity<InputState>>,
    pub comment_input: Entity<TextareaState>,
    pub saving: bool,
    pub error: Option<String>,
}

#[derive(Clone)]
pub struct LogTimeModalState {
    pub existing: Option<TempoWorklog>,
    pub selected_issue: Option<TempoIssueSummary>,
    pub search_input: Entity<InputState>,
    pub search_results: Vec<TempoIssueSummary>,
    pub searching: bool,
    pub search_gen: u64,
    pub date_input: Entity<InputState>,
    pub start_input: Entity<InputState>,
    pub end_input: Entity<InputState>,
    pub desc_input: Entity<TextareaState>,
    pub saving: bool,
    pub error: Option<String>,
}

#[derive(Clone)]
pub struct SettingsModalState {
    pub snapshot: SettingsSnapshot,
    pub url_input: Entity<InputState>,
    pub email_input: Entity<InputState>,
    pub board_id_input: Entity<InputState>,
    pub api_token_input: Entity<InputState>,
    pub tempo_token_input: Entity<InputState>,
    pub saving: bool,
    pub status_msg: Option<(String, bool)>,
}

#[derive(Clone)]
pub enum ActiveModal {
    QuickOpen,
    Settings(SettingsModalState),
    Transition(TransitionModalState),
    LogTime(LogTimeModalState),
}

pub struct JiraffeApp {
    pub service: AppService,
    pub focus_handle: FocusHandle,
    pub theme_pref: ThemePreference,
    pub sidebar_visible: bool,
    pub inspector_visible: bool,

    pub nav: WorkspaceNav,
    pub ticket_cache: LruTicketCache,
    pub config: Option<JiraConfig>,
    pub current_user: Option<Assignee>,
    pub priorities: Vec<JiraPriorityOption>,

    // Board & Backlog
    pub board_snapshot: Option<BoardSnapshot>,
    pub board_loading: bool,
    pub board_error: Option<String>,
    pub selected_board_sprint_id: Option<String>,
    pub board_filter: BoardFilterCriteria,
    pub my_issues_only: bool,
    pub expanded_backlog_sections: HashSet<String>,
    pub board_search_input: Entity<InputState>,

    // Ticket Detail
    pub ticket_request_gen: u64,
    pub active_ticket_loading: bool,
    pub active_ticket_error: Option<String>,
    pub active_transitions: Vec<JiraTransition>,
    pub editing_summary: bool,
    pub summary_input: Entity<InputState>,
    pub editing_description: bool,
    pub description_input: Entity<TextareaState>,
    pub comment_composer: Entity<TextareaState>,
    pub reply_to_comment_id: Option<String>,
    pub editing_comment_id: Option<String>,
    pub comment_mentions_map: HashMap<String, String>,
    pub active_mention_query: Option<ActiveMentionQuery>,
    pub mention_candidates: Vec<Assignee>,
    pub comment_reactions: HashMap<String, Vec<(String, u32, bool)>>,
    pub show_find_bar: bool,
    pub find_input: Entity<InputState>,
    pub find_matches: Vec<TicketFindMatch>,
    pub find_index: usize,
    pub inspector_picker: Option<InspectorPicker>,
    pub inspector_user_input: Entity<InputState>,
    pub inspector_user_results: Vec<Assignee>,
    pub inspector_points_input: Entity<InputState>,
    pub inspector_labels_input: Entity<InputState>,

    // Tempo
    pub tempo_monday: NaiveDate,
    pub tempo_week: Option<TempoWeekSnapshot>,
    pub tempo_loading: bool,
    pub tempo_error: Option<String>,
    pub tempo_request_gen: u64,
    pub tempo_show_suggestions: bool,
    pub tempo_favorites: Vec<TempoIssueSummary>,
    pub tempo_activity: Vec<TempoActivityEvent>,
    pub tempo_selected_worklog: Option<TempoWorklog>,
    pub tempo_drag: Option<TempoDragMode>,

    // Quick Open
    pub quick_open_input: Entity<InputState>,
    pub quick_open_selected: usize,
    pub quick_open_remote: Vec<Ticket>,
    pub quick_open_searching: bool,
    pub quick_open_gen: u64,

    // Modals & Notifications
    pub active_modal: Option<ActiveModal>,
    pub modal_subscriptions: Vec<Subscription>,
    pub toast: Option<(String, bool)>,
    pub toast_gen: u64,

    pub _subscriptions: Vec<Subscription>,
}

impl Focusable for JiraffeApp {
    fn focus_handle(&self, _cx: &App) -> FocusHandle {
        self.focus_handle.clone()
    }
}

impl JiraffeApp {
    pub fn new(service: AppService, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let focus_handle = cx.focus_handle();

        let board_search_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("Filter issues by key, title, assignee…"));
        let summary_input = cx.new(|cx| InputState::new(window, cx).placeholder("Ticket summary"));
        let description_input = cx.new(|cx| {
            TextareaState::new(window, cx)
                .placeholder("Write description in Markdown…")
                .rows(8)
                .auto_grow(6, 18)
        });
        let comment_composer = cx.new(|cx| {
            TextareaState::new(window, cx)
                .placeholder("Add a comment… (type @ to mention, ⌘↵ to post)")
                .rows(3)
                .auto_grow(3, 10)
        });
        let find_input = cx.new(|cx| InputState::new(window, cx).placeholder("Find in ticket…"));
        let quick_open_input = cx.new(|cx| {
            InputState::new(window, cx).placeholder("Jump to ticket key, Jira URL, or search…")
        });
        let inspector_user_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("Search user…"));
        let inspector_points_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("e.g. 3"));
        let inspector_labels_input =
            cx.new(|cx| InputState::new(window, cx).placeholder("Comma-separated labels"));

        let mut subscriptions = Vec::new();

        // Live board search filter
        subscriptions.push(cx.subscribe(&board_search_input, |this, input, event, cx| {
            if matches!(event, InputEvent::Change) {
                this.board_filter.search_text = input.read(cx).value().to_string();
                cx.notify();
            }
        }));

        // Ticket find input
        subscriptions.push(cx.subscribe(&find_input, |this, input, event, cx| {
            match event {
                InputEvent::Change => {
                    let q = input.read(cx).value().to_string();
                    this.recompute_find_matches(&q);
                    cx.notify();
                }
                InputEvent::PressEnter { shift, .. } if !this.find_matches.is_empty() => {
                    if *shift {
                        this.find_index = if this.find_index == 0 {
                            this.find_matches.len() - 1
                        } else {
                            this.find_index - 1
                        };
                    } else {
                        this.find_index = (this.find_index + 1) % this.find_matches.len();
                    }
                    cx.notify();
                }
                _ => {}
            }
        }));

        // Comment composer: @mention detection + Cmd+Enter submit
        subscriptions.push(
            cx.subscribe_in(&comment_composer, window, |this, input, event, window, cx| {
                match event {
                    InputEvent::Change => {
                        let text = input.read(cx).value().to_string();
                        let cursor_byte = input.read(cx).cursor();
                        this.update_mention_autocomplete(&text, cursor_byte, cx);
                    }
                    InputEvent::PressEnter { secondary: true, .. } => {
                        this.submit_comment(window, cx);
                    }
                    _ => {}
                }
            }),
        );

        // Quick Open search + enter to open
        subscriptions.push(
            cx.subscribe_in(&quick_open_input, window, |this, input, event, window, cx| {
                match event {
                    InputEvent::Change => {
                        let q = input.read(cx).value().to_string();
                        this.quick_open_selected = 0;
                        this.trigger_quick_open_remote_search(q, cx);
                        cx.notify();
                    }
                    InputEvent::PressEnter { .. } => {
                        this.confirm_quick_open(window, cx);
                    }
                    _ => {}
                }
            }),
        );

        // Inspector user search
        subscriptions.push(cx.subscribe(&inspector_user_input, |this, input, event, cx| {
            if matches!(event, InputEvent::Change) {
                let q = input.read(cx).value().to_string();
                this.search_inspector_users(q, cx);
            }
        }));

        let today = Local::now().date_naive();
        let mut app = Self {
            service,
            focus_handle,
            theme_pref: ThemePreference::System,
            sidebar_visible: true,
            inspector_visible: true,
            nav: WorkspaceNav::default(),
            ticket_cache: LruTicketCache::new(32),
            config: None,
            current_user: None,
            priorities: JiraPriorityOption::default_fallbacks(),
            board_snapshot: None,
            board_loading: true,
            board_error: None,
            selected_board_sprint_id: None,
            board_filter: BoardFilterCriteria::default(),
            my_issues_only: false,
            expanded_backlog_sections: HashSet::new(),
            board_search_input,
            ticket_request_gen: 0,
            active_ticket_loading: false,
            active_ticket_error: None,
            active_transitions: Vec::new(),
            editing_summary: false,
            summary_input,
            editing_description: false,
            description_input,
            comment_composer,
            reply_to_comment_id: None,
            editing_comment_id: None,
            comment_mentions_map: HashMap::new(),
            active_mention_query: None,
            mention_candidates: Vec::new(),
            comment_reactions: Self::seed_demo_reactions(),
            show_find_bar: false,
            find_input,
            find_matches: Vec::new(),
            find_index: 0,
            inspector_picker: None,
            inspector_user_input,
            inspector_user_results: Vec::new(),
            inspector_points_input,
            inspector_labels_input,
            tempo_monday: TempoWeekMath::monday_of(today),
            tempo_week: None,
            tempo_loading: false,
            tempo_error: None,
            tempo_request_gen: 0,
            tempo_show_suggestions: true,
            tempo_favorites: Vec::new(),
            tempo_activity: Vec::new(),
            tempo_selected_worklog: None,
            tempo_drag: None,
            quick_open_input,
            quick_open_selected: 0,
            quick_open_remote: Vec::new(),
            quick_open_searching: false,
            quick_open_gen: 0,
            active_modal: None,
            modal_subscriptions: Vec::new(),
            toast: None,
            toast_gen: 0,
            _subscriptions: subscriptions,
        };

        app.bootstrap(cx);
        app
    }

    fn seed_demo_reactions() -> HashMap<String, Vec<(String, u32, bool)>> {
        let mut map = HashMap::new();
        map.insert(
            "c-100".into(),
            vec![("👍".into(), 2, true), ("🚀".into(), 1, false)],
        );
        map
    }

    fn bootstrap(&mut self, cx: &mut Context<Self>) {
        let rx = self
            .service
            .spawn(|core| async move { core.load_startup_cache().await });
        cx.spawn(async move |this, cx| {
            let Ok(cache) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                this.config = cache.config;
                this.current_user = cache.current_user;
                this.tempo_favorites = cache.tempo_favorites;
                this.tempo_activity = cache.ticket_activity;
                this.nav.recents = cache.recents;
                if let Some(tabs) = cache.tabs {
                    this.nav.restore_from_persisted(&tabs);
                }
                for (_, entry) in cache.ticket_cache {
                    if let Some(detail) = entry.detail {
                        this.ticket_cache.insert(detail);
                    }
                }
                if let Some(board) = cache.board {
                    this.expanded_backlog_sections =
                        default_expanded_section_ids(&board).into_iter().collect();
                    this.board_snapshot = Some(board);
                    this.board_loading = false;
                }
                if let Some(bl) = cache.backlog {
                    if let Some(exp) = bl.expanded_section_ids {
                        this.expanded_backlog_sections = exp.into_iter().collect();
                    }
                    this.board_filter.hide_empty_sprints = bl.hide_empty_sprints;
                    if let Some(a) = bl.selected_assignee_ids {
                        this.board_filter.selected_assignee_ids = a;
                    }
                    if let Some(s) = bl.selected_status_names {
                        this.board_filter.selected_status_names = s;
                    }
                    if let Some(e) = bl.excluded_status_names {
                        this.board_filter.excluded_status_names = e;
                    }
                }

                // Kick off live/demo board + user + priorities load without blocking UI
                this.refresh_board(cx);
                this.load_user_and_priorities(cx);
                if let WorkspaceRoute::Ticket(key) = this.nav.current.clone() {
                    this.load_ticket(&key, false, cx);
                } else if matches!(this.nav.current, WorkspaceRoute::Tempo) {
                    this.refresh_tempo_week(cx);
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn show_toast(&mut self, msg: impl Into<String>, is_error: bool, cx: &mut Context<Self>) {
        self.toast_gen += 1;
        let gen = self.toast_gen;
        self.toast = Some((msg.into(), is_error));
        cx.notify();
        cx.spawn(async move |this, cx| {
            cx.background_executor()
                .timer(Duration::from_millis(3400))
                .await;
            let _ = this.update(cx, |this, cx| {
                if this.toast_gen == gen {
                    this.toast = None;
                    cx.notify();
                }
            });
        })
        .detach();
    }

    pub fn load_user_and_priorities(&mut self, cx: &mut Context<Self>) {
        let rx = self.service.spawn(|core| async move {
            let user = core.fetch_current_user().await.ok();
            let priorities = core.fetch_priorities().await.ok();
            let cfg = core.resolve_config().await.ok();
            (user, priorities, cfg)
        });
        cx.spawn(async move |this, cx| {
            let Ok((user, priorities, cfg)) = rx.await else {
                return;
            };
            let _ = this.update(cx, |this, cx| {
                if let Some(u) = user {
                    this.current_user = Some(u);
                }
                if let Some(p) = priorities.filter(|v| !v.is_empty()) {
                    this.priorities = p;
                }
                if let Some(c) = cfg {
                    this.config = Some(c);
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn refresh_board(&mut self, cx: &mut Context<Self>) {
        self.board_loading = true;
        self.board_error = None;
        cx.notify();

        let rx = self
            .service
            .spawn(|core| async move { core.fetch_board_snapshot().await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                this.board_loading = false;
                match res {
                    Ok(snap) => {
                        if this.expanded_backlog_sections.is_empty() {
                            this.expanded_backlog_sections =
                                default_expanded_section_ids(&snap).into_iter().collect();
                        }
                        this.board_snapshot = Some(snap);
                        this.board_error = None;
                    }
                    Err(err) => {
                        this.board_error = Some(err.to_string());
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn persist_tabs(&self) {
        let (board_id, board_name) = self
            .board_snapshot
            .as_ref()
            .map(|b| (b.board.id, b.board.name.clone()))
            .unwrap_or((1, "Board".into()));
        let persisted = self.nav.to_persisted(board_id, &board_name);
        let recents = self.nav.recents.clone();
        self.service.spawn_detached(move |core| async move {
            core.save_tabs_state(persisted).await;
            core.save_recent_tickets(recents).await;
        });
    }

    pub fn navigate_to(&mut self, route: WorkspaceRoute, cx: &mut Context<Self>) {
        self.nav.navigate(route.clone());
        self.inspector_picker = None;
        self.tempo_selected_worklog = None;
        self.editing_summary = false;
        self.editing_description = false;
        self.persist_tabs();
        match route {
            WorkspaceRoute::Ticket(key) => self.load_ticket(&key, false, cx),
            WorkspaceRoute::Tempo => {
                if self.tempo_week.is_none() {
                    self.refresh_tempo_week(cx);
                }
            }
            WorkspaceRoute::Board | WorkspaceRoute::Backlog => {}
        }
        cx.notify();
    }

    pub fn open_ticket(
        &mut self,
        key: &str,
        summary: Option<&str>,
        issue_type: Option<&str>,
        cx: &mut Context<Self>,
    ) {
        self.nav.open_ticket(key, summary, issue_type);
        self.inspector_picker = None;
        self.editing_summary = false;
        self.editing_description = false;
        self.reply_to_comment_id = None;
        self.editing_comment_id = None;
        self.active_mention_query = None;
        self.persist_tabs();
        self.load_ticket(key, false, cx);
        cx.notify();
    }

    pub fn close_ticket_tab(&mut self, key: &str, cx: &mut Context<Self>) {
        self.nav.close_tab(key);
        self.persist_tabs();
        if let WorkspaceRoute::Ticket(active) = self.nav.current.clone() {
            self.load_ticket(&active, false, cx);
        }
        cx.notify();
    }

    pub fn go_back(&mut self, cx: &mut Context<Self>) {
        if let Some(dest) = self.nav.go_back() {
            self.persist_tabs();
            if let WorkspaceRoute::Ticket(key) = dest {
                self.load_ticket(&key, false, cx);
            } else if matches!(dest, WorkspaceRoute::Tempo) && self.tempo_week.is_none() {
                self.refresh_tempo_week(cx);
            }
            cx.notify();
        }
    }

    pub fn go_forward(&mut self, cx: &mut Context<Self>) {
        if let Some(dest) = self.nav.go_forward() {
            self.persist_tabs();
            if let WorkspaceRoute::Ticket(key) = dest {
                self.load_ticket(&key, false, cx);
            } else if matches!(dest, WorkspaceRoute::Tempo) && self.tempo_week.is_none() {
                self.refresh_tempo_week(cx);
            }
            cx.notify();
        }
    }

    pub fn load_ticket(&mut self, key: &str, force_refresh: bool, cx: &mut Context<Self>) {
        let norm = key.trim().to_ascii_uppercase();
        if norm.is_empty() {
            return;
        }
        let has_cached = self.ticket_cache.get(&norm).is_some();
        self.active_ticket_loading = !has_cached || force_refresh;
        self.active_ticket_error = None;
        self.active_transitions.clear();
        self.ticket_request_gen += 1;
        let gen = self.ticket_request_gen;
        let est_field = self
            .board_snapshot
            .as_ref()
            .map(|b| b.estimation_field_id.clone());

        let key_for_task = norm.clone();
        let rx = self.service.spawn(move |core| async move {
            let (detail_res, trans_res) = tokio::join!(
                core.fetch_ticket_detail(key_for_task.clone(), est_field),
                core.fetch_transitions(key_for_task),
            );
            (detail_res, trans_res.unwrap_or_default())
        });

        cx.spawn(async move |this, cx| {
            let Ok((detail_res, transitions)) = rx.await else {
                return;
            };
            let _ = this.update(cx, |this, cx| {
                if this.ticket_request_gen != gen {
                    return;
                }
                this.active_ticket_loading = false;
                this.active_transitions = transitions;
                match detail_res {
                    Ok(detail) => {
                        this.nav.update_tab_metadata(
                            &detail.key,
                            &detail.summary,
                            &detail.issue_type_name,
                        );
                        let cache_entry = PersistedTicketCacheEntry {
                            key: detail.key.clone(),
                            preview: None,
                            detail: Some(detail.clone()),
                        };
                        this.ticket_cache.insert(detail);
                        this.service.spawn_detached(move |core| async move {
                            core.save_ticket_entry(cache_entry).await;
                        });
                        if this.show_find_bar {
                            let q = this.find_input.read(cx).value().to_string();
                            this.recompute_find_matches(&q);
                        }
                    }
                    Err(err) => {
                        if this.ticket_cache.peek(&norm).is_none() {
                            this.active_ticket_error = Some(err.to_string());
                        } else {
                            this.show_toast(format!("Refresh failed: {err}"), true, cx);
                        }
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn active_ticket_detail(&self) -> Option<&TicketDetail> {
        match &self.nav.current {
            WorkspaceRoute::Ticket(key) => self.ticket_cache.peek(key),
            _ => None,
        }
    }

    pub fn active_ticket_url(&self) -> Option<String> {
        let base = self
            .config
            .as_ref()
            .map(|c| c.base_url.trim_end_matches('/').to_string())
            .filter(|s| !s.is_empty())?;
        match &self.nav.current {
            WorkspaceRoute::Ticket(key) => Some(format!("{base}/browse/{key}")),
            WorkspaceRoute::Board | WorkspaceRoute::Backlog => {
                let id = self
                    .board_snapshot
                    .as_ref()
                    .map(|b| b.board.id)
                    .unwrap_or(1);
                Some(format!("{base}/jira/software/c/projects/boards/{id}"))
            }
            WorkspaceRoute::Tempo => Some(format!("{base}/plugins/servlet/ac/io.tempo.jira/tempo-app")),
        }
    }

    pub fn copy_active_link(&mut self, cx: &mut Context<Self>) {
        if let Some(url) = self.active_ticket_url() {
            cx.write_to_clipboard(ClipboardItem::new_string(url.clone()));
            self.show_toast(format!("Copied {url}"), false, cx);
        } else {
            self.show_toast("Configure Jira Base URL in Settings first", true, cx);
        }
    }

    pub fn open_active_in_browser(&mut self, cx: &mut Context<Self>) {
        if let Some(url) = self.active_ticket_url() {
            open_external_url(&url);
        } else {
            self.show_toast("Configure Jira Base URL in Settings first", true, cx);
        }
    }

    pub fn refresh_tempo_week(&mut self, cx: &mut Context<Self>) {
        self.tempo_loading = true;
        self.tempo_error = None;
        self.tempo_request_gen += 1;
        let gen = self.tempo_request_gen;
        let monday = self.tempo_monday;
        let known_tickets: Vec<Ticket> = self
            .board_snapshot
            .as_ref()
            .map(|b| {
                b.sections
                    .iter()
                    .flat_map(|s| s.tickets.iter().cloned())
                    .collect()
            })
            .unwrap_or_default();
        let activity = self.tempo_activity.clone();
        let user_email = self
            .config
            .as_ref()
            .map(|c| c.email.clone())
            .unwrap_or_default();

        let rx = self.service.spawn(move |core| async move {
            let cal_events = if !core.is_demo() && !user_email.is_empty() {
                tokio::task::spawn_blocking(move || load_local_ics_events(&user_email))
                    .await
                    .unwrap_or_default()
            } else {
                Vec::new()
            };
            core.fetch_tempo_week(monday, known_tickets, activity, cal_events)
                .await
        });

        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                if this.tempo_request_gen != gen {
                    return;
                }
                this.tempo_loading = false;
                match res {
                    Ok(week) => {
                        this.tempo_week = Some(week);
                        this.tempo_error = None;
                    }
                    Err(err) => {
                        this.tempo_error = Some(err.to_string());
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn recompute_find_matches(&mut self, query: &str) {
        self.find_matches = self
            .active_ticket_detail()
            .map(|d| TicketFindHelper::find_matches(d, query))
            .unwrap_or_default();
        self.find_index = 0;
    }

    pub fn update_mention_autocomplete(
        &mut self,
        text: &str,
        cursor_byte: usize,
        cx: &mut Context<Self>,
    ) {
        let cursor_u16 = byte_offset_to_utf16(text, cursor_byte) as u32;
        let query = MentionHelper::active_mention_query(text, cursor_u16);
        self.active_mention_query = query.clone();
        let Some(active) = query else {
            self.mention_candidates.clear();
            cx.notify();
            return;
        };

        let board_assignees: Vec<Assignee> = self
            .board_snapshot
            .as_ref()
            .map(|b| {
                b.sections
                    .iter()
                    .flat_map(|s| s.tickets.iter().filter_map(|t| t.assignee.clone()))
                    .collect()
            })
            .unwrap_or_default();
        let local =
            MentionHelper::collect_local_candidates(self.active_ticket_detail(), &board_assignees);
        let needle = active.query.to_lowercase();
        let filtered: Vec<Assignee> = local
            .into_iter()
            .filter(|u| needle.is_empty() || u.display_name.to_lowercase().contains(&needle))
            .take(6)
            .collect();
        self.mention_candidates = filtered;
        cx.notify();

        if active.query.len() >= 2 {
            let q = active.query.clone();
            let rx = self
                .service
                .spawn(move |core| async move { core.search_users(q, 6).await });
            cx.spawn(async move |this, cx| {
                let Ok(Ok(remote)) = rx.await else { return };
                let _ = this.update(cx, |this, cx| {
                    if let Some(cur) = &this.active_mention_query {
                        if cur.query.eq_ignore_ascii_case(&active.query) {
                            let mut merged = this.mention_candidates.clone();
                            for u in remote {
                                if !merged.iter().any(|m| m.display_name == u.display_name) {
                                    merged.push(u);
                                }
                            }
                            merged.truncate(6);
                            this.mention_candidates = merged;
                            cx.notify();
                        }
                    }
                });
            })
            .detach();
        }
    }

    pub fn submit_comment(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let WorkspaceRoute::Ticket(key) = self.nav.current.clone() else {
            return;
        };
        let text = self.comment_composer.read(cx).value().to_string();
        if text.trim().is_empty() {
            return;
        }
        let parent_id = self.reply_to_comment_id.clone();
        let editing_id = self.editing_comment_id.clone();
        let mentions = self.comment_mentions_map.clone();

        self.comment_composer
            .update(cx, |s, cx| s.set_value("", window, cx));
        self.reply_to_comment_id = None;
        self.editing_comment_id = None;
        self.active_mention_query = None;
        self.mention_candidates.clear();
        cx.notify();

        let key_c = key.clone();
        let rx = self.service.spawn(move |core| async move {
            if let Some(cid) = editing_id {
                core.update_comment(key_c, cid, text, mentions).await
            } else {
                core.add_comment(key_c, text, parent_id, mentions).await
            }
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(_) => {
                    this.show_toast("Comment saved", false, cx);
                    this.load_ticket(&key, true, cx);
                }
                Err(err) => {
                    this.show_toast(format!("Comment failed: {err}"), true, cx);
                }
            });
        })
        .detach();
    }

    pub fn search_inspector_users(&mut self, query: String, cx: &mut Context<Self>) {
        let project_key = match &self.nav.current {
            WorkspaceRoute::Ticket(k) => k.split('-').next().unwrap_or("").to_string(),
            _ => String::new(),
        };
        let rx = self.service.spawn(move |core| async move {
            if project_key.is_empty() {
                core.search_users(query, 8).await
            } else {
                core.search_assignable_users(project_key, query, 8).await
            }
        });
        cx.spawn(async move |this, cx| {
            let Ok(Ok(users)) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                this.inspector_user_results = users;
                cx.notify();
            });
        })
        .detach();
    }

    pub fn begin_edit_summary(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(detail) = self.active_ticket_detail() {
            let s = detail.summary.clone();
            self.summary_input
                .update(cx, |inp, cx| inp.set_value(s, window, cx));
            self.editing_summary = true;
            self.summary_input.focus_handle(cx).focus(window, cx);
            cx.notify();
        }
    }

    pub fn save_summary(&mut self, cx: &mut Context<Self>) {
        let WorkspaceRoute::Ticket(key) = self.nav.current.clone() else {
            return;
        };
        let summary = self.summary_input.read(cx).value().trim().to_string();
        self.editing_summary = false;
        if summary.is_empty() {
            cx.notify();
            return;
        }
        let key_c = key.clone();
        let rx = self
            .service
            .spawn(move |core| async move { core.update_issue_summary(key_c, summary).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Summary updated", false, cx);
                    this.load_ticket(&key, true, cx);
                    this.refresh_board(cx);
                }
                Err(e) => this.show_toast(format!("Summary update failed: {e}"), true, cx),
            });
        })
        .detach();
        cx.notify();
    }

    pub fn begin_edit_description(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(detail) = self.active_ticket_detail() {
            let md = rich_blocks_to_markdown(&detail.description_blocks);
            self.description_input
                .update(cx, |inp, cx| inp.set_value(md, window, cx));
            self.editing_description = true;
            self.description_input.focus_handle(cx).focus(window, cx);
            cx.notify();
        }
    }

    pub fn save_description(&mut self, cx: &mut Context<Self>) {
        let WorkspaceRoute::Ticket(key) = self.nav.current.clone() else {
            return;
        };
        let text = self.description_input.read(cx).value().to_string();
        self.editing_description = false;
        let key_c = key.clone();
        let rx = self
            .service
            .spawn(move |core| async move { core.update_issue_description(key_c, text).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Description saved", false, cx);
                    this.load_ticket(&key, true, cx);
                }
                Err(e) => this.show_toast(format!("Description save failed: {e}"), true, cx),
            });
        })
        .detach();
        cx.notify();
    }

    pub fn trigger_transition(
        &mut self,
        transition: JiraTransition,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(detail) = self.active_ticket_detail().cloned() else {
            return;
        };
        self.inspector_picker = None;
        if transition.has_screen || !transition.fields.is_empty() {
            self.open_transition_modal(detail, transition, window, cx);
            return;
        }
        let key = detail.key.clone();
        let to_name = transition.to_status.name.clone();
        let rx = self.service.spawn(move |core| async move {
            core.transition_issue(key, transition, HashMap::new(), None)
                .await
        });
        let ticket_key = detail.key;
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast(format!("Moved to {to_name}"), false, cx);
                    this.load_ticket(&ticket_key, true, cx);
                    this.refresh_board(cx);
                }
                Err(e) => this.show_toast(format!("Transition failed: {e}"), true, cx),
            });
        })
        .detach();
    }

    pub fn open_quick_open_modal(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.quick_open_input
            .update(cx, |i, cx| i.set_value("", window, cx));
        self.quick_open_selected = 0;
        self.quick_open_remote.clear();
        self.quick_open_searching = false;
        self.active_modal = Some(ActiveModal::QuickOpen);
        self.quick_open_input.focus_handle(cx).focus(window, cx);
        cx.notify();
    }

    pub fn open_settings_modal(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let rx = self
            .service
            .spawn(|core| async move { core.load_settings_snapshot().await });
        cx.spawn_in(window, async move |this, cx| {
            let Ok(snapshot) = rx.await else { return };
            let _ = this.update_in(cx, |this, window, cx| {
                let url_input = cx.new(|cx| {
                    InputState::new(window, cx)
                        .placeholder("https://your-company.atlassian.net")
                        .default_value(snapshot.settings.base_url.clone())
                });
                let email_input = cx.new(|cx| {
                    InputState::new(window, cx)
                        .placeholder("you@company.com")
                        .default_value(snapshot.settings.email.clone())
                });
                let board_id_input = cx.new(|cx| {
                    InputState::new(window, cx)
                        .placeholder("e.g. 42")
                        .default_value(snapshot.settings.board_id.to_string())
                });
                let api_token_input = cx.new(|cx| {
                    InputState::new(window, cx)
                        .placeholder(if snapshot.has_keychain_token {
                            "Saved in OS Keychain (leave blank to keep)"
                        } else {
                            "Jira API token"
                        })
                        .masked(true)
                });
                let tempo_token_input = cx.new(|cx| {
                    InputState::new(window, cx)
                        .placeholder(if snapshot.has_tempo_keychain_token {
                            "Saved in OS Keychain (leave blank to keep)"
                        } else {
                            "Tempo API token (optional)"
                        })
                        .masked(true)
                });
                this.active_modal = Some(ActiveModal::Settings(SettingsModalState {
                    snapshot,
                    url_input,
                    email_input,
                    board_id_input,
                    api_token_input,
                    tempo_token_input,
                    saving: false,
                    status_msg: None,
                }));
                cx.notify();
            });
        })
        .detach();
    }

    pub fn save_settings_from_modal(&mut self, cx: &mut Context<Self>) {
        let Some(ActiveModal::Settings(ref mut s)) = self.active_modal else {
            return;
        };
        let base_url = s.url_input.read(cx).value().trim().to_string();
        let email = s.email_input.read(cx).value().trim().to_string();
        let board_id: i64 = s
            .board_id_input
            .read(cx)
            .value()
            .trim()
            .parse()
            .unwrap_or(1);
        let api_tok = s.api_token_input.read(cx).value().trim().to_string();
        let tempo_tok = s.tempo_token_input.read(cx).value().trim().to_string();

        s.saving = true;
        s.status_msg = None;
        cx.notify();

        let settings = StoredSettings {
            base_url,
            email,
            board_id,
        };
        let api_override = (!api_tok.is_empty()).then_some(api_tok);
        let tempo_override = (!tempo_tok.is_empty()).then_some(tempo_tok);

        let rx = self.service.spawn(move |core| async move {
            core.save_settings(settings, api_override, tempo_override)
                .await
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                if let Some(ActiveModal::Settings(ref mut st)) = this.active_modal {
                    st.saving = false;
                    match res {
                        Ok(()) => {
                            st.status_msg = Some(("Saved and reloaded!".into(), false));
                            this.load_user_and_priorities(cx);
                            this.refresh_board(cx);
                            if matches!(this.nav.current, WorkspaceRoute::Tempo) {
                                this.refresh_tempo_week(cx);
                            }
                        }
                        Err(err) => {
                            st.status_msg = Some((err.to_string(), true));
                        }
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn cycle_theme(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.theme_pref = self.theme_pref.next();
        apply_jiraffe_theme(self.theme_pref, Some(window), cx);
        self.show_toast(format!("Theme: {}", self.theme_pref.label()), false, cx);
        cx.notify();
    }

    fn route_breadcrumb(&self) -> (String, Option<String>) {
        match &self.nav.current {
            WorkspaceRoute::Board => {
                let name = self
                    .board_snapshot
                    .as_ref()
                    .map(|b| b.board.name.clone())
                    .unwrap_or_else(|| "Board".into());
                (name, Some("Active Sprint Board".into()))
            }
            WorkspaceRoute::Backlog => {
                let name = self
                    .board_snapshot
                    .as_ref()
                    .map(|b| b.board.name.clone())
                    .unwrap_or_else(|| "Backlog".into());
                (format!("{name} · Backlog"), Some("Sprints & Planning".into()))
            }
            WorkspaceRoute::Tempo => {
                let range = self
                    .tempo_week
                    .as_ref()
                    .map(|w| format!("{} – {}", w.week_start, w.week_end));
                ("Tempo Timesheets".into(), range)
            }
            WorkspaceRoute::Ticket(key) => {
                let sub = self
                    .ticket_cache
                    .peek(key)
                    .map(|d| d.summary.clone())
                    .or_else(|| {
                        self.nav
                            .open_tabs
                            .iter()
                            .find(|t| t.key.eq_ignore_ascii_case(key))
                            .map(|t| t.summary.clone())
                    });
                (key.clone(), sub)
            }
        }
    }

    fn render_title_bar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        let (title, subtitle) = self.route_breadcrumb();
        let can_back = self.nav.can_go_back();
        let can_fwd = self.nav.can_go_forward();
        let is_ticket = matches!(self.nav.current, WorkspaceRoute::Ticket(_));
        let is_demo = self.service.is_demo();

        TitleBar::new().child(
            h_flex()
                .w_full()
                .items_center()
                .justify_between()
                .gap_2()
                .pr_2()
                .child(
                    // Left group: Sidebar toggle + Back / Forward right after it!
                    h_flex()
                        .items_center()
                        .gap_1()
                        .child(
                            Button::new("toggle-sidebar")
                                .ghost()
                                .xsmall()
                                .icon(IconName::PanelLeft)
                                .tooltip("Toggle Sidebar (⌘B)")
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.sidebar_visible = !this.sidebar_visible;
                                    cx.notify();
                                })),
                        )
                        .child(
                            Button::new("nav-back")
                                .ghost()
                                .xsmall()
                                .icon(IconName::ChevronLeft)
                                .disabled(!can_back)
                                .tooltip("Back (⌘←)")
                                .on_click(cx.listener(|this, _, _, cx| this.go_back(cx))),
                        )
                        .child(
                            Button::new("nav-forward")
                                .ghost()
                                .xsmall()
                                .icon(IconName::ChevronRight)
                                .disabled(!can_fwd)
                                .tooltip("Forward (⌘→)")
                                .on_click(cx.listener(|this, _, _, cx| this.go_forward(cx))),
                        )
                        .child(div().w(px(1.0)).h(px(14.0)).mx_1().bg(theme.border))
                        .child(
                            h_flex()
                                .items_center()
                                .gap_2()
                                .min_w_0()
                                .child(
                                    div()
                                        .text_xs()
                                        .font_semibold()
                                        .text_color(theme.foreground)
                                        .child(title),
                                )
                                .when_some(subtitle, |el, sub| {
                                    el.child(
                                        div()
                                            .text_xs()
                                            .text_color(theme.muted_foreground)
                                            .max_w(px(360.0))
                                            .truncate()
                                            .child(sub),
                                    )
                                })
                                .when(is_demo, |el| {
                                    el.child(
                                        div()
                                            .px_1p5()
                                            .py(px(1.0))
                                            .rounded(px(4.0))
                                            .bg(rgb(0x3b82f6).opacity(0.18))
                                            .text_color(rgb(0x60a5fa))
                                            .text_xs()
                                            .font_semibold()
                                            .child("DEMO"),
                                    )
                                }),
                        ),
                )
                .child(
                    // Right group: Quick Open, Copy Link, Browser, Refresh, Inspector, Theme, Settings
                    h_flex()
                        .items_center()
                        .gap_1()
                        .child(
                            Button::new("quick-open-btn")
                                .ghost()
                                .xsmall()
                                .icon(IconName::Search)
                                .label("Quick Open  ⌘K")
                                .on_click(cx.listener(|this, _, window, cx| {
                                    this.open_quick_open_modal(window, cx);
                                })),
                        )
                        .child(
                            Button::new("copy-link-btn")
                                .ghost()
                                .xsmall()
                                .icon(IconName::Link)
                                .tooltip("Copy Jira Link (⌘L)")
                                .on_click(cx.listener(|this, _, _, cx| this.copy_active_link(cx))),
                        )
                        .child(
                            Button::new("open-browser-btn")
                                .ghost()
                                .xsmall()
                                .icon(IconName::ExternalLink)
                                .tooltip("Open in Browser")
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.open_active_in_browser(cx);
                                })),
                        )
                        .child(
                            Button::new("refresh-btn")
                                .ghost()
                                .xsmall()
                                .icon(IconName::RefreshCw)
                                .tooltip("Refresh (⌘R)")
                                .on_click(cx.listener(|this, _, _, cx| this.refresh_active(cx))),
                        )
                        .when(is_ticket, |el| {
                            el.child(
                                Button::new("toggle-inspector-btn")
                                    .ghost()
                                    .xsmall()
                                    .icon(IconName::PanelRight)
                                    .tooltip("Toggle Inspector")
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.inspector_visible = !this.inspector_visible;
                                        cx.notify();
                                    })),
                            )
                        })
                        .child(
                            Button::new("theme-toggle-btn")
                                .ghost()
                                .xsmall()
                                .icon(if theme.is_dark() {
                                    IconName::Moon
                                } else {
                                    IconName::Sun
                                })
                                .tooltip(format!("Theme: {} (click to cycle)", self.theme_pref.label()))
                                .on_click(cx.listener(|this, _, window, cx| {
                                    this.cycle_theme(window, cx);
                                })),
                        )
                        .child(
                            Button::new("settings-btn")
                                .ghost()
                                .xsmall()
                                .icon(IconName::Settings)
                                .tooltip("Settings (⌘,)")
                                .on_click(cx.listener(|this, _, window, cx| {
                                    this.open_settings_modal(window, cx);
                                })),
                        ),
                ),
        )
    }

    pub fn refresh_active(&mut self, cx: &mut Context<Self>) {
        match self.nav.current.clone() {
            WorkspaceRoute::Board | WorkspaceRoute::Backlog => self.refresh_board(cx),
            WorkspaceRoute::Tempo => self.refresh_tempo_week(cx),
            WorkspaceRoute::Ticket(key) => self.load_ticket(&key, true, cx),
        }
    }
}

impl Render for JiraffeApp {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme().clone();
        let route = self.nav.current.clone();

        v_flex()
            .id("jiraffe-root")
            .track_focus(&self.focus_handle)
            .size_full()
            .bg(theme.background)
            .text_color(theme.foreground)
            .relative()
            .on_action(cx.listener(|this, _: &NavigateBack, _, cx| this.go_back(cx)))
            .on_action(cx.listener(|this, _: &NavigateForward, _, cx| this.go_forward(cx)))
            .on_action(cx.listener(|this, _: &OpenQuickOpen, window, cx| {
                this.open_quick_open_modal(window, cx);
            }))
            .on_action(cx.listener(|this, _: &OpenSettings, window, cx| {
                this.open_settings_modal(window, cx);
            }))
            .on_action(cx.listener(|this, _: &RefreshActive, _, cx| this.refresh_active(cx)))
            .on_action(cx.listener(|this, _: &CopyActiveLink, _, cx| this.copy_active_link(cx)))
            .on_action(cx.listener(|this, _: &CloseActiveTab, _, cx| {
                if let WorkspaceRoute::Ticket(key) = this.nav.current.clone() {
                    this.close_ticket_tab(&key, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &ToggleSidebar, _, cx| {
                this.sidebar_visible = !this.sidebar_visible;
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &ToggleFind, window, cx| {
                if matches!(this.nav.current, WorkspaceRoute::Ticket(_)) {
                    this.show_find_bar = !this.show_find_bar;
                    if this.show_find_bar {
                        this.find_input.focus_handle(cx).focus(window, cx);
                    }
                    cx.notify();
                }
            }))
            .on_action(cx.listener(|this, _: &DismissOverlay, _, cx| {
                if this.active_modal.is_some() {
                    this.active_modal = None;
                    this.modal_subscriptions.clear();
                } else if this.inspector_picker.is_some() {
                    this.inspector_picker = None;
                } else if this.tempo_selected_worklog.is_some() {
                    this.tempo_selected_worklog = None;
                } else if this.show_find_bar {
                    this.show_find_bar = false;
                }
                cx.notify();
            }))
            .child(self.render_title_bar(cx))
            .child(
                h_flex()
                    .flex_1()
                    .min_h_0()
                    .w_full()
                    .when(self.sidebar_visible, |el| el.child(self.render_sidebar(cx)))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .h_full()
                            .overflow_hidden()
                            .child(match route {
                                WorkspaceRoute::Board => {
                                    self.render_board_view(window, cx).into_any_element()
                                }
                                WorkspaceRoute::Backlog => {
                                    self.render_backlog_view(window, cx).into_any_element()
                                }
                                WorkspaceRoute::Tempo => {
                                    self.render_tempo_view(window, cx).into_any_element()
                                }
                                WorkspaceRoute::Ticket(key) => {
                                    self.render_ticket_detail_view(&key, window, cx)
                                        .into_any_element()
                                }
                            }),
                    ),
            )
            // Modal overlay layer
            .when_some(self.active_modal.clone(), |el, modal| {
                el.child(self.render_modal_overlay(modal, window, cx))
            })
            // Toast notification pill
            .when_some(self.toast.clone(), |el, (msg, is_err)| {
                let (bg, border, fg) = if is_err {
                    (rgb(0x450a0a), rgb(0xef4444), rgb(0xfecaca))
                } else if theme.is_dark() {
                    (rgb(0x1f2937), rgb(0x3b82f6), rgb(0xe5e7eb))
                } else {
                    (rgb(0x1e293b), rgb(0x2563eb), rgb(0xf8fafc))
                };
                el.child(
                    div()
                        .absolute()
                        .bottom_4()
                        .right_4()
                        .px_3()
                        .py_2()
                        .rounded(px(8.0))
                        .bg(bg)
                        .border_1()
                        .border_color(border)
                        .text_xs()
                        .font_medium()
                        .text_color(fg)
                        .shadow_lg()
                        .child(SharedString::from(msg)),
                )
            })
    }
}
