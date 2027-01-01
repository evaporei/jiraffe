use std::collections::{HashMap, VecDeque};

use jiraffe_core::models::{now_epoch_ms, TicketDetail};
use jiraffe_core::state::{RecentTicket, SidebarTab, SidebarTabKind};
use jiraffe_core::storage::PersistedTabsState;

/// Bounded LRU cache for `TicketDetail` so switching open ticket tabs is instant (0 ms).
#[derive(Clone, Debug)]
pub struct LruTicketCache {
    capacity: usize,
    entries: HashMap<String, TicketDetail>,
    order: VecDeque<String>,
}

impl LruTicketCache {
    pub fn new(capacity: usize) -> Self {
        Self {
            capacity: capacity.max(4),
            entries: HashMap::new(),
            order: VecDeque::new(),
        }
    }

    pub fn get(&mut self, key: &str) -> Option<&TicketDetail> {
        let norm = key.to_ascii_uppercase();
        if self.entries.contains_key(&norm) {
            self.touch(&norm);
            return self.entries.get(&norm);
        }
        None
    }

    pub fn peek(&self, key: &str) -> Option<&TicketDetail> {
        self.entries.get(&key.to_ascii_uppercase())
    }

    pub fn insert(&mut self, detail: TicketDetail) {
        let norm = detail.key.to_ascii_uppercase();
        self.entries.insert(norm.clone(), detail);
        self.touch(&norm);
        while self.entries.len() > self.capacity {
            if let Some(oldest) = self.order.pop_front() {
                self.entries.remove(&oldest);
            }
        }
    }

    fn touch(&mut self, norm_key: &str) {
        if let Some(pos) = self.order.iter().position(|k| k == norm_key) {
            self.order.remove(pos);
        }
        self.order.push_back(norm_key.to_string());
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WorkspaceRoute {
    Board,
    Backlog,
    Tempo,
    Ticket(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OpenTicketTab {
    pub key: String,
    pub summary: String,
    pub issue_type_name: String,
}

/// Manages open ticket tabs, recent tickets, and Back/Forward history.
#[derive(Clone, Debug)]
pub struct WorkspaceNav {
    pub current: WorkspaceRoute,
    pub back_stack: Vec<WorkspaceRoute>,
    pub forward_stack: Vec<WorkspaceRoute>,
    pub open_tabs: Vec<OpenTicketTab>,
    pub recents: Vec<RecentTicket>,
}

impl Default for WorkspaceNav {
    fn default() -> Self {
        Self {
            current: WorkspaceRoute::Board,
            back_stack: Vec::new(),
            forward_stack: Vec::new(),
            open_tabs: Vec::new(),
            recents: Vec::new(),
        }
    }
}

impl WorkspaceNav {
    const MAX_HISTORY: usize = 50;
    const MAX_RECENTS: usize = 15;

    pub fn can_go_back(&self) -> bool {
        !self.back_stack.is_empty()
    }

    pub fn can_go_forward(&self) -> bool {
        !self.forward_stack.is_empty()
    }

    pub fn navigate(&mut self, next: WorkspaceRoute) {
        if self.current == next {
            return;
        }
        if let WorkspaceRoute::Ticket(ref key) = next {
            self.ensure_tab(key, None, None);
        }
        let prev = std::mem::replace(&mut self.current, next);
        self.back_stack.push(prev);
        if self.back_stack.len() > Self::MAX_HISTORY {
            self.back_stack.remove(0);
        }
        self.forward_stack.clear();
    }

    pub fn open_ticket(&mut self, key: &str, summary: Option<&str>, issue_type_name: Option<&str>) {
        let norm = key.trim().to_ascii_uppercase();
        if norm.is_empty() {
            return;
        }
        self.ensure_tab(&norm, summary, issue_type_name);
        self.record_recent(
            &norm,
            summary.map(ToOwned::to_owned),
            issue_type_name.unwrap_or("Task"),
        );
        self.navigate(WorkspaceRoute::Ticket(norm));
    }

    pub fn go_back(&mut self) -> Option<WorkspaceRoute> {
        let prev = self.back_stack.pop()?;
        let cur = std::mem::replace(&mut self.current, prev.clone());
        self.forward_stack.push(cur);
        if let WorkspaceRoute::Ticket(ref key) = prev {
            self.ensure_tab(key, None, None);
        }
        Some(prev)
    }

    pub fn go_forward(&mut self) -> Option<WorkspaceRoute> {
        let next = self.forward_stack.pop()?;
        let cur = std::mem::replace(&mut self.current, next.clone());
        self.back_stack.push(cur);
        if let WorkspaceRoute::Ticket(ref key) = next {
            self.ensure_tab(key, None, None);
        }
        Some(next)
    }

    pub fn close_tab(&mut self, key: &str) {
        let norm = key.to_ascii_uppercase();
        let was_active = matches!(&self.current, WorkspaceRoute::Ticket(k) if k.eq_ignore_ascii_case(&norm));
        if let Some(i) = self
            .open_tabs
            .iter()
            .position(|t| t.key.eq_ignore_ascii_case(&norm))
        {
            self.open_tabs.remove(i);
            if was_active {
                let fallback = if !self.open_tabs.is_empty() {
                    let next_idx = i.min(self.open_tabs.len() - 1);
                    WorkspaceRoute::Ticket(self.open_tabs[next_idx].key.clone())
                } else {
                    WorkspaceRoute::Board
                };
                self.navigate(fallback);
            }
        }
    }

    pub fn update_tab_metadata(&mut self, key: &str, summary: &str, issue_type_name: &str) {
        let norm = key.to_ascii_uppercase();
        if let Some(tab) = self
            .open_tabs
            .iter_mut()
            .find(|t| t.key.eq_ignore_ascii_case(&norm))
        {
            tab.summary = summary.to_string();
            tab.issue_type_name = issue_type_name.to_string();
        }
        if let Some(rec) = self
            .recents
            .iter_mut()
            .find(|r| r.key.eq_ignore_ascii_case(&norm))
        {
            rec.summary = Some(summary.to_string());
            rec.issue_type_name = issue_type_name.to_string();
        }
    }

    pub fn restore_from_persisted(&mut self, state: &PersistedTabsState) {
        self.open_tabs.clear();
        for tab in &state.tabs {
            if let SidebarTabKind::Ticket { key } = &tab.kind {
                self.open_tabs.push(OpenTicketTab {
                    key: key.to_ascii_uppercase(),
                    summary: tab.subtitle.clone().unwrap_or_else(|| key.clone()),
                    issue_type_name: tab
                        .issue_type_name
                        .clone()
                        .unwrap_or_else(|| "Task".into()),
                });
            }
        }
        if let Some(sel) = state.selected_tab_id.as_deref() {
            if sel == "tempo-my-work" {
                self.current = WorkspaceRoute::Tempo;
            } else if let Some(key) = sel.strip_prefix("ticket-") {
                let norm = key.to_ascii_uppercase();
                self.ensure_tab(&norm, None, None);
                self.current = WorkspaceRoute::Ticket(norm);
            } else {
                self.current = WorkspaceRoute::Board;
            }
        }
    }

    pub fn to_persisted(&self, board_id: i64, board_name: &str) -> PersistedTabsState {
        let mut tabs = vec![
            SidebarTab::tempo_tab("Tempo", Some("Week View".into())),
            SidebarTab::board_tab(board_id, board_name, None),
        ];
        for t in &self.open_tabs {
            tabs.push(SidebarTab::ticket_tab(
                t.key.clone(),
                Some(t.summary.clone()),
                &t.issue_type_name,
            ));
        }
        let selected_tab_id = Some(match &self.current {
            WorkspaceRoute::Tempo => "tempo-my-work".into(),
            WorkspaceRoute::Board | WorkspaceRoute::Backlog => format!("board-{board_id}"),
            WorkspaceRoute::Ticket(k) => format!("ticket-{k}"),
        });
        PersistedTabsState {
            tabs,
            selected_tab_id,
        }
    }

    fn ensure_tab(&mut self, key: &str, summary: Option<&str>, issue_type_name: Option<&str>) {
        let norm = key.to_ascii_uppercase();
        if let Some(tab) = self
            .open_tabs
            .iter_mut()
            .find(|t| t.key.eq_ignore_ascii_case(&norm))
        {
            if let Some(s) = summary.filter(|s| !s.is_empty()) {
                tab.summary = s.to_string();
            }
            if let Some(it) = issue_type_name.filter(|s| !s.is_empty()) {
                tab.issue_type_name = it.to_string();
            }
            return;
        }
        let existing_recent = self
            .recents
            .iter()
            .find(|r| r.key.eq_ignore_ascii_case(&norm));
        let fallback_summary = summary
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| existing_recent.and_then(|r| r.summary.clone()))
            .unwrap_or_else(|| norm.clone());
        let fallback_type = issue_type_name
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| existing_recent.map(|r| r.issue_type_name.clone()))
            .unwrap_or_else(|| "Task".into());
        self.open_tabs.push(OpenTicketTab {
            key: norm,
            summary: fallback_summary,
            issue_type_name: fallback_type,
        });
    }

    fn record_recent(&mut self, key: &str, summary: Option<String>, issue_type_name: &str) {
        let norm = key.to_ascii_uppercase();
        let prev_summary = self
            .recents
            .iter()
            .find(|r| r.key.eq_ignore_ascii_case(&norm))
            .and_then(|r| r.summary.clone());
        self.recents.retain(|r| !r.key.eq_ignore_ascii_case(&norm));
        self.recents.insert(
            0,
            RecentTicket {
                key: norm,
                summary: summary.or(prev_summary),
                issue_type_name: issue_type_name.to_string(),
                last_opened_at_ms: now_epoch_ms(),
            },
        );
        self.recents.truncate(Self::MAX_RECENTS);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use jiraffe_core::models::{StatusCategory, TicketStatus};

    fn dummy_detail(key: &str) -> TicketDetail {
        TicketDetail {
            id: key.into(),
            key: key.into(),
            summary: format!("Summary {key}"),
            issue_type_name: "Task".into(),
            status: TicketStatus::new("To Do", StatusCategory::Todo),
            priority_name: None,
            story_points: None,
            assignee: None,
            reporter: None,
            labels: Vec::new(),
            created_ms: None,
            updated_ms: None,
            parent: None,
            subtasks: Vec::new(),
            linked_issues: Vec::new(),
            pull_requests: Vec::new(),
            description_blocks: Vec::new(),
            comments: Vec::new(),
            dynamic_fields: Vec::new(),
        }
    }

    #[test]
    fn lru_ticket_cache_evicts_least_recently_used() {
        let mut cache = LruTicketCache::new(4);
        for i in 1..=4 {
            cache.insert(dummy_detail(&format!("JRF-{i}")));
        }
        // Touch JRF-1 so JRF-2 becomes oldest
        assert!(cache.get("JRF-1").is_some());
        cache.insert(dummy_detail("JRF-5"));
        assert!(cache.peek("JRF-1").is_some());
        assert!(cache.peek("JRF-2").is_none());
        assert!(cache.peek("JRF-5").is_some());
    }

    #[test]
    fn workspace_nav_back_forward_and_tab_close() {
        let mut nav = WorkspaceNav::default();
        assert_eq!(nav.current, WorkspaceRoute::Board);
        nav.open_ticket("jrf-404", Some("First"), Some("Bug"));
        nav.open_ticket("jrf-405", Some("Second"), Some("Story"));
        assert_eq!(nav.open_tabs.len(), 2);
        assert!(nav.can_go_back());

        assert_eq!(nav.go_back(), Some(WorkspaceRoute::Ticket("JRF-404".into())));
        assert!(nav.can_go_forward());
        assert_eq!(
            nav.go_forward(),
            Some(WorkspaceRoute::Ticket("JRF-405".into()))
        );

        nav.close_tab("JRF-405");
        assert_eq!(nav.current, WorkspaceRoute::Ticket("JRF-404".into()));
        nav.close_tab("JRF-404");
        assert_eq!(nav.current, WorkspaceRoute::Board);
    }
}
