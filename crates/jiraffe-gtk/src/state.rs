use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Local, NaiveDate};

use jiraffe_core::config::JiraConfig;
use jiraffe_core::models::{
    now_epoch_ms, Assignee, BacklogSection, BacklogSectionKind, BoardSnapshot, JiraPriorityOption,
    PointsSummary, Sprint, TempoActivityEvent, TempoActivityEventKind, TempoCalendarEntry,
    TempoIssueSummary, TempoPositionedEntry, TempoWeekMath, TempoWeekSnapshot, TempoWorklog,
    Ticket, TicketDetail, TicketStatus,
};
use jiraffe_core::state::{
    default_expanded_section_ids, filter_board_sections, BoardFilterCriteria, InspectorLayoutState,
    SidebarTabKind, TabWorkspaceState, UNASSIGNED_FILTER_ID,
};
use jiraffe_core::storage::{
    PersistedBacklogState, PersistedInspectorLayout, PersistedTabsState, PersistedTicketCacheEntry,
    PersistenceStore,
};

use crate::service::StartupCache;

#[derive(Debug, Clone)]
pub struct AssigneeFilterOption {
    pub id: String,
    pub assignee: Assignee,
    pub issue_count: usize,
}

#[derive(Debug, Clone)]
pub struct StatusFilterOption {
    pub id: String,
    pub status: TicketStatus,
    pub issue_count: usize,
}

#[derive(Debug, Clone)]
pub struct SectionDestination {
    pub id: String,
    pub title: String,
}

#[derive(Debug, Clone, Default)]
pub struct TicketDetailEntry {
    pub key: String,
    pub preview: Option<Ticket>,
    pub detail: Option<TicketDetail>,
    pub is_loading: bool,
    pub error_message: Option<String>,
    pub updating_field_ids: HashSet<String>,
    pub is_posting_comment: bool,
    pub replying_to_comment_ids: HashSet<String>,
    pub updating_comment_ids: HashSet<String>,
    pub refreshed_this_session: bool,
}

pub struct AppState {
    pub is_demo: bool,
    pub active_config: Option<JiraConfig>,
    pub current_user: Option<Assignee>,
    pub zoom_level: f64,

    // Navigation & tabs (pure in-memory; persisted asynchronously via CoreService)
    pub tabs: TabWorkspaceState,

    // Board / Backlog state
    pub board_snapshot: Option<BoardSnapshot>,
    pub board_loading: bool,
    pub board_error: Option<String>,
    pub board_last_updated: Option<DateTime<Local>>,
    pub board_filters: BoardFilterCriteria,
    pub expanded_section_ids: HashSet<String>,
    pub has_loaded_expanded_state: bool,
    pub selected_ticket_id: Option<String>,
    pub updating_ticket_keys: HashSet<String>,
    pub available_priorities: Vec<JiraPriorityOption>,

    // Ticket detail cache + Inspector layout
    pub ticket_entries: HashMap<String, TicketDetailEntry>,
    pub inspector_layout: InspectorLayoutState,

    // Tempo state
    pub tempo_monday: NaiveDate,
    pub tempo_week: Option<TempoWeekSnapshot>,
    pub tempo_loading: bool,
    pub tempo_error: Option<String>,
    pub tempo_missing_token: bool,
    pub tempo_show_suggestions: bool,
    pub tempo_favorites: Vec<TempoIssueSummary>,
    pub local_activity: Vec<TempoActivityEvent>,
}

impl AppState {
    pub fn new(is_demo: bool) -> Self {
        Self {
            is_demo,
            active_config: None,
            current_user: None,
            zoom_level: 1.0,
            tabs: TabWorkspaceState::load(PersistenceStore::disabled()),
            board_snapshot: None,
            board_loading: false,
            board_error: None,
            board_last_updated: None,
            board_filters: BoardFilterCriteria::default(),
            expanded_section_ids: HashSet::new(),
            has_loaded_expanded_state: false,
            selected_ticket_id: None,
            updating_ticket_keys: HashSet::new(),
            available_priorities: JiraPriorityOption::default_fallbacks(),
            ticket_entries: HashMap::new(),
            inspector_layout: InspectorLayoutState::load(PersistenceStore::disabled()),
            tempo_monday: TempoWeekMath::monday_of(Local::now().date_naive()),
            tempo_week: None,
            tempo_loading: false,
            tempo_error: None,
            tempo_missing_token: false,
            tempo_show_suggestions: true,
            tempo_favorites: Vec::new(),
            local_activity: Vec::new(),
        }
    }

    pub fn apply_startup_cache(&mut self, cache: StartupCache) {
        if let Some(cfg) = cache.config {
            self.tempo_missing_token = cfg
                .tempo_api_token
                .as_deref()
                .map(str::trim)
                .unwrap_or("")
                .is_empty();
            self.active_config = Some(cfg);
        }
        if let Some(u) = cache.current_user {
            self.current_user = Some(u);
        }
        if let Some(saved_tabs) = cache.tabs {
            if !saved_tabs.tabs.is_empty() {
                let mut restored = saved_tabs.tabs;
                if !restored
                    .iter()
                    .any(|t| matches!(t.kind, SidebarTabKind::Tempo))
                {
                    restored.insert(
                        0,
                        jiraffe_core::state::SidebarTab::tempo_tab(
                            "My Work",
                            Some("Week View".into()),
                        ),
                    );
                }
                let selected = saved_tabs
                    .selected_tab_id
                    .filter(|sid| restored.iter().any(|t| &t.id == sid))
                    .or_else(|| {
                        restored
                            .iter()
                            .find(|t| matches!(t.kind, SidebarTabKind::Board { .. }))
                            .map(|t| t.id.clone())
                    })
                    .or_else(|| restored.first().map(|t| t.id.clone()));
                self.tabs.tabs = restored;
                self.tabs.selected_tab_id = selected;
            }
        }
        self.tabs.recent_tickets = cache.recents;

        if let Some(backlog) = cache.backlog {
            self.board_filters.hide_empty_sprints = backlog.hide_empty_sprints;
            if let Some(ids) = backlog.expanded_section_ids {
                self.expanded_section_ids = ids.into_iter().collect();
                self.has_loaded_expanded_state = true;
            }
            if let Some(assignees) = backlog.selected_assignee_ids {
                self.board_filters.selected_assignee_ids = assignees;
            }
            if let Some(statuses) = backlog.selected_status_names {
                self.board_filters.selected_status_names = statuses;
            }
            if let Some(excluded) = backlog.excluded_status_names {
                self.board_filters.excluded_status_names = excluded;
            }
        }

        if let Some(layout) = cache.inspector_layout {
            self.inspector_layout.pinned_field_ids = layout.pinned_field_ids;
            self.inspector_layout.has_customized_layout = true;
        }

        for (key, persisted) in cache.ticket_cache {
            let norm = key.to_ascii_uppercase();
            self.ticket_entries.insert(
                norm.clone(),
                TicketDetailEntry {
                    key: norm,
                    preview: persisted.preview,
                    detail: persisted.detail,
                    ..Default::default()
                },
            );
        }

        self.tempo_favorites = cache.tempo_favorites;
        self.local_activity = cache.ticket_activity;

        if let Some(snap) = cache.board {
            self.apply_board_snapshot(snap);
        }
    }

    pub fn apply_board_snapshot(&mut self, snapshot: BoardSnapshot) {
        if !self.has_loaded_expanded_state {
            self.expanded_section_ids = default_expanded_section_ids(&snapshot)
                .into_iter()
                .collect();
            self.has_loaded_expanded_state = true;
        }
        self.tabs.sync_primary_board_tab(&snapshot.board);
        self.board_snapshot = Some(snapshot);
        self.board_last_updated = Some(Local::now());
        self.board_error = None;
    }

    pub fn persisted_tabs_state(&self) -> PersistedTabsState {
        PersistedTabsState {
            tabs: self.tabs.tabs.clone(),
            selected_tab_id: self.tabs.selected_tab_id.clone(),
        }
    }

    pub fn persisted_backlog_state(&self) -> PersistedBacklogState {
        PersistedBacklogState {
            expanded_section_ids: Some(self.expanded_section_ids.iter().cloned().collect()),
            hide_empty_sprints: self.board_filters.hide_empty_sprints,
            selected_assignee_ids: Some(self.board_filters.selected_assignee_ids.clone()),
            selected_status_names: Some(self.board_filters.selected_status_names.clone()),
            excluded_status_names: Some(self.board_filters.excluded_status_names.clone()),
        }
    }

    pub fn persisted_inspector_layout(&self) -> PersistedInspectorLayout {
        PersistedInspectorLayout {
            pinned_field_ids: self.inspector_layout.pinned_field_ids.clone(),
        }
    }

    pub fn all_tickets(&self) -> Vec<Ticket> {
        let Some(snap) = &self.board_snapshot else {
            return Vec::new();
        };
        snap.sections
            .iter()
            .flat_map(|s| s.tickets.iter().cloned())
            .collect()
    }

    pub fn available_sprints(&self) -> Vec<Sprint> {
        let Some(snap) = &self.board_snapshot else {
            return Vec::new();
        };
        snap.sections
            .iter()
            .filter_map(|s| s.sprint().cloned())
            .collect()
    }

    pub fn section_destinations(&self) -> Vec<SectionDestination> {
        let Some(snap) = &self.board_snapshot else {
            return Vec::new();
        };
        snap.sections
            .iter()
            .map(|s| SectionDestination {
                id: s.id.clone(),
                title: s.title().to_string(),
            })
            .collect()
    }

    pub fn filtered_sections(&self) -> Vec<BacklogSection> {
        let Some(snap) = &self.board_snapshot else {
            return Vec::new();
        };
        filter_board_sections(snap, &self.board_filters)
    }

    pub fn available_assignees(&self) -> Vec<AssigneeFilterOption> {
        let mut counts: HashMap<String, (Assignee, usize)> = HashMap::new();
        if let Some(snap) = &self.board_snapshot {
            for s in &snap.sections {
                for t in &s.tickets {
                    if let Some(a) = &t.assignee {
                        let id = a.filter_id().to_string();
                        counts
                            .entry(id)
                            .and_modify(|(_, c)| *c += 1)
                            .or_insert_with(|| (a.clone(), 1));
                    }
                }
            }
        }
        let mut list: Vec<AssigneeFilterOption> = counts
            .into_iter()
            .map(|(id, (assignee, issue_count))| AssigneeFilterOption {
                id,
                assignee,
                issue_count,
            })
            .collect();
        list.sort_by(|a, b| {
            b.issue_count
                .cmp(&a.issue_count)
                .then_with(|| a.assignee.display_name.cmp(&b.assignee.display_name))
        });
        list
    }

    pub fn unassigned_ticket_count(&self) -> usize {
        self.board_snapshot
            .as_ref()
            .map(|snap| {
                snap.sections
                    .iter()
                    .flat_map(|s| s.tickets.iter())
                    .filter(|t| t.assignee.is_none())
                    .count()
            })
            .unwrap_or(0)
    }

    pub fn available_statuses(&self) -> Vec<StatusFilterOption> {
        let mut map: HashMap<String, (TicketStatus, usize)> = HashMap::new();
        if let Some(snap) = &self.board_snapshot {
            for s in &snap.sections {
                for t in &s.tickets {
                    let key = t.status.name.to_lowercase();
                    map.entry(key)
                        .and_modify(|(_, c)| *c += 1)
                        .or_insert_with(|| (t.status.clone(), 1));
                }
            }
        }
        let mut list: Vec<StatusFilterOption> = map
            .into_iter()
            .map(|(id, (status, issue_count))| StatusFilterOption {
                id,
                status,
                issue_count,
            })
            .collect();
        list.sort_by(|a, b| {
            let rank = |cat: jiraffe_core::models::StatusCategory| match cat {
                jiraffe_core::models::StatusCategory::Todo => 0,
                jiraffe_core::models::StatusCategory::InProgress => 1,
                jiraffe_core::models::StatusCategory::Done => 2,
            };
            rank(a.status.category)
                .cmp(&rank(b.status.category))
                .then_with(|| a.status.name.cmp(&b.status.name))
        });
        list
    }

    pub fn has_active_filters(&self) -> bool {
        !self.board_filters.selected_assignee_ids.is_empty()
            || !self.board_filters.selected_status_names.is_empty()
            || !self.board_filters.excluded_status_names.is_empty()
    }

    pub fn toggle_assignee_filter(&mut self, id: &str) {
        if let Some(pos) = self
            .board_filters
            .selected_assignee_ids
            .iter()
            .position(|x| x == id)
        {
            self.board_filters.selected_assignee_ids.remove(pos);
        } else {
            self.board_filters
                .selected_assignee_ids
                .push(id.to_string());
        }
    }

    pub fn toggle_status_include(&mut self, status_lower: &str) {
        self.board_filters
            .excluded_status_names
            .retain(|x| x != status_lower);
        if let Some(pos) = self
            .board_filters
            .selected_status_names
            .iter()
            .position(|x| x == status_lower)
        {
            self.board_filters.selected_status_names.remove(pos);
        } else {
            self.board_filters
                .selected_status_names
                .push(status_lower.to_string());
        }
    }

    pub fn toggle_status_exclude(&mut self, status_lower: &str) {
        self.board_filters
            .selected_status_names
            .retain(|x| x != status_lower);
        if let Some(pos) = self
            .board_filters
            .excluded_status_names
            .iter()
            .position(|x| x == status_lower)
        {
            self.board_filters.excluded_status_names.remove(pos);
        } else {
            self.board_filters
                .excluded_status_names
                .push(status_lower.to_string());
        }
    }

    pub fn clear_all_filters(&mut self) {
        self.board_filters.selected_assignee_ids.clear();
        self.board_filters.selected_status_names.clear();
        self.board_filters.excluded_status_names.clear();
    }

    pub fn is_section_expanded(&self, section: &BacklogSection) -> bool {
        if !self.board_filters.search_text.trim().is_empty() || self.has_active_filters() {
            return true;
        }
        self.expanded_section_ids.contains(&section.id)
    }

    pub fn toggle_section(&mut self, section_id: &str) {
        if !self.expanded_section_ids.remove(section_id) {
            self.expanded_section_ids.insert(section_id.to_string());
        }
    }

    pub fn expand_all_sections(&mut self) {
        if let Some(snap) = &self.board_snapshot {
            self.expanded_section_ids = snap.sections.iter().map(|s| s.id.clone()).collect();
        }
    }

    pub fn collapse_all_sections(&mut self) {
        self.expanded_section_ids.clear();
    }

    pub fn local_board_ticket_matches(&self, query: &str, limit: usize) -> Vec<Ticket> {
        let q = query.trim().to_lowercase();
        if q.is_empty() {
            return Vec::new();
        }
        let mut exact = Vec::new();
        let mut key_prefix = Vec::new();
        let mut rest = Vec::new();
        for t in self.all_tickets() {
            let k = t.key.to_lowercase();
            let s = t.summary.to_lowercase();
            if k == q {
                exact.push(t);
            } else if k.starts_with(&q) {
                key_prefix.push(t);
            } else if k.contains(&q) || s.contains(&q) {
                rest.push(t);
            }
        }
        exact
            .into_iter()
            .chain(key_prefix)
            .chain(rest)
            .take(limit)
            .collect()
    }

    pub fn seed_ticket_preview(&mut self, ticket: &Ticket) {
        let key = ticket.key.to_ascii_uppercase();
        let entry = self
            .ticket_entries
            .entry(key.clone())
            .or_insert_with(|| TicketDetailEntry {
                key,
                ..Default::default()
            });
        entry.preview = Some(ticket.clone());
    }

    pub fn apply_ticket_edit_to_board(
        &mut self,
        key: &str,
        summary: Option<&str>,
        status: Option<&TicketStatus>,
        priority: Option<Option<&str>>,
        story_points: Option<Option<f64>>,
        assignee: Option<Option<&Assignee>>,
    ) {
        if let Some(snap) = &mut self.board_snapshot {
            for section in &mut snap.sections {
                let mut changed = false;
                for t in &mut section.tickets {
                    if t.key.eq_ignore_ascii_case(key) {
                        if let Some(s) = summary {
                            t.summary = s.to_string();
                        }
                        if let Some(st) = status {
                            t.status = st.clone();
                        }
                        if let Some(pr) = priority {
                            t.priority_name = pr.map(ToOwned::to_owned);
                        }
                        if let Some(sp) = story_points {
                            t.story_points = sp;
                        }
                        if let Some(a) = assignee {
                            t.assignee = a.cloned();
                        }
                        changed = true;
                    }
                }
                if changed {
                    section.points_summary = PointsSummary::compute(&section.tickets);
                }
            }
        }

        let norm = key.to_ascii_uppercase();
        if let Some(entry) = self.ticket_entries.get_mut(&norm) {
            if let Some(d) = &mut entry.detail {
                if let Some(s) = summary {
                    d.summary = s.to_string();
                }
                if let Some(st) = status {
                    d.status = st.clone();
                }
                if let Some(pr) = priority {
                    d.priority_name = pr.map(ToOwned::to_owned);
                }
                if let Some(sp) = story_points {
                    d.story_points = sp;
                }
                if let Some(a) = assignee {
                    d.assignee = a.cloned();
                }
            }
            if let Some(p) = &mut entry.preview {
                if let Some(s) = summary {
                    p.summary = s.to_string();
                }
                if let Some(st) = status {
                    p.status = st.clone();
                }
                if let Some(pr) = priority {
                    p.priority_name = pr.map(ToOwned::to_owned);
                }
                if let Some(sp) = story_points {
                    p.story_points = sp;
                }
                if let Some(a) = assignee {
                    p.assignee = a.cloned();
                }
            }
        }
    }

    pub fn persisted_ticket_entry(&self, key: &str) -> Option<PersistedTicketCacheEntry> {
        let entry = self.ticket_entries.get(&key.to_ascii_uppercase())?;
        Some(PersistedTicketCacheEntry {
            key: entry.key.clone(),
            preview: entry.preview.clone(),
            detail: entry.detail.clone(),
        })
    }

    pub fn record_activity(
        &mut self,
        issue_key: &str,
        issue_id: Option<i64>,
        summary: &str,
        issue_type_name: &str,
        kind: TempoActivityEventKind,
        detail: Option<String>,
    ) {
        let now = now_epoch_ms();
        self.local_activity.push(TempoActivityEvent {
            id: format!("local-{}-{now}", issue_key.to_ascii_uppercase()),
            issue_key: issue_key.to_ascii_uppercase(),
            issue_id,
            summary: summary.to_string(),
            issue_type_name: issue_type_name.to_string(),
            timestamp_ms: now,
            kind,
            detail,
        });
        // Keep last 400 activity events (~2 weeks)
        if self.local_activity.len() > 400 {
            let excess = self.local_activity.len() - 400;
            self.local_activity.drain(0..excess);
        }
    }

    pub fn browse_url_for_key(&self, key: &str) -> Option<String> {
        self.active_config
            .as_ref()
            .and_then(|c| c.browse_url(key))
    }

    pub fn is_favorite_issue(&self, key: &str) -> bool {
        self.tempo_favorites
            .iter()
            .any(|f| f.key.eq_ignore_ascii_case(key))
    }

    pub fn toggle_favorite_issue(&mut self, issue: TempoIssueSummary) {
        if let Some(pos) = self
            .tempo_favorites
            .iter()
            .position(|f| f.key.eq_ignore_ascii_case(&issue.key))
        {
            self.tempo_favorites.remove(pos);
        } else {
            self.tempo_favorites.insert(0, issue);
        }
    }

    pub fn tempo_candidate_issues(&self) -> Vec<TempoIssueSummary> {
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        if let Some(week) = &self.tempo_week {
            for day in &week.days {
                for wl in &day.worklogs {
                    if let Some(issue) = &wl.issue {
                        if seen.insert(issue.key.to_ascii_uppercase()) {
                            out.push(issue.clone());
                        }
                    }
                }
            }
        }
        for t in self.all_tickets() {
            if seen.insert(t.key.to_ascii_uppercase()) {
                out.push(TempoIssueSummary {
                    id: t.id.parse::<i64>().unwrap_or(0),
                    key: t.key,
                    summary: t.summary,
                    issue_type_name: t.issue_type_name,
                    status_name: Some(t.status.name),
                });
            }
        }
        out
    }

    pub fn positioned_tempo_entries(&self, date_key: &str) -> Vec<TempoPositionedEntry> {
        let Some(week) = &self.tempo_week else {
            return Vec::new();
        };
        let Some(day) = week.days.iter().find(|d| d.date_key == date_key) else {
            return Vec::new();
        };
        let mut entries: Vec<TempoCalendarEntry> = day
            .worklogs
            .iter()
            .cloned()
            .map(|worklog| TempoCalendarEntry::Worklog { worklog })
            .collect();
        if self.tempo_show_suggestions {
            entries.extend(
                day.suggestions
                    .iter()
                    .cloned()
                    .map(|suggestion| TempoCalendarEntry::Suggestion { suggestion }),
            );
        }
        TempoWeekMath::layout_entries(&entries, 1800)
    }

    pub fn upsert_tempo_worklog(&mut self, old_id: Option<i64>, saved: TempoWorklog) {
        if let Some(week) = &mut self.tempo_week {
            for day in &mut week.days {
                day.worklogs
                    .retain(|w| w.id != saved.id && Some(w.id) != old_id);
                if day.date_key == saved.start_date {
                    day.worklogs.push(saved.clone());
                    day.worklogs.sort_by(|a, b| {
                        a.start_time_seconds
                            .cmp(&b.start_time_seconds)
                            .then_with(|| a.id.cmp(&b.id))
                    });
                }
            }
        }
    }

    pub fn remove_tempo_worklog(&mut self, id: i64) {
        if let Some(week) = &mut self.tempo_week {
            for day in &mut week.days {
                day.worklogs.retain(|w| w.id != id);
            }
        }
    }

    pub fn board_project_key(&self) -> String {
        self.board_snapshot
            .as_ref()
            .and_then(|s| s.board.project_key.clone())
            .unwrap_or_else(|| "JRF".into())
    }

    pub fn estimation_field_id(&self) -> String {
        self.board_snapshot
            .as_ref()
            .map(|s| s.estimation_field_id.clone())
            .unwrap_or_else(|| jiraffe_core::api::FALLBACK_ESTIMATION_FIELD_ID.to_string())
    }

    pub fn is_unassigned_selected(&self) -> bool {
        self.board_filters
            .selected_assignee_ids
            .iter()
            .any(|id| id == UNASSIGNED_FILTER_ID)
    }

    pub fn section_sprint_id(&self, section_id: &str) -> Option<i64> {
        let snap = self.board_snapshot.as_ref()?;
        let sec = snap.sections.iter().find(|s| s.id == section_id)?;
        match &sec.kind {
            BacklogSectionKind::Sprint { sprint } => Some(sprint.id),
            BacklogSectionKind::Backlog => None,
        }
    }
}
