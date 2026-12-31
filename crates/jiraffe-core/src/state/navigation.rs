use serde::{Deserialize, Serialize};

use crate::config::DEFAULT_BOARD_ID;
use crate::models::{now_epoch_ms, BoardSummary, Ticket};
use crate::state::quick_open::RecentTicket;
use crate::storage::{PersistedTabsState, PersistenceStore};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum SidebarTabKind {
    Tempo,
    Board { board_id: i64 },
    Ticket { key: String },
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SidebarTab {
    pub id: String,
    pub kind: SidebarTabKind,
    pub title: String,
    pub subtitle: Option<String>,
    pub system_image: String,
    pub issue_type_name: Option<String>,
    pub is_pinned: bool,
}

impl SidebarTab {
    pub fn tempo_tab(title: impl Into<String>, subtitle: Option<String>) -> Self {
        Self {
            id: "tempo-my-work".to_string(),
            kind: SidebarTabKind::Tempo,
            title: title.into(),
            subtitle,
            system_image: "calendar.badge.clock".to_string(),
            issue_type_name: None,
            is_pinned: true,
        }
    }

    pub fn board_tab(board_id: i64, title: impl Into<String>, subtitle: Option<String>) -> Self {
        Self {
            id: format!("board-{board_id}"),
            kind: SidebarTabKind::Board { board_id },
            title: title.into(),
            subtitle,
            system_image: "rectangle.3.group".to_string(),
            issue_type_name: None,
            is_pinned: true,
        }
    }

    pub fn ticket_tab(key: impl Into<String>, summary: Option<String>, issue_type_name: &str) -> Self {
        let key_str = key.into();
        Self {
            id: format!("ticket-{key_str}"),
            kind: SidebarTabKind::Ticket {
                key: key_str.clone(),
            },
            title: key_str,
            subtitle: summary,
            system_image: Self::symbol_name(issue_type_name).to_string(),
            issue_type_name: Some(issue_type_name.to_string()),
            is_pinned: false,
        }
    }

    pub fn symbol_name(issue_type_name: &str) -> &'static str {
        let lower = issue_type_name.to_ascii_lowercase();
        if lower.contains("bug") || lower.contains("defect") {
            "ladybug.fill"
        } else if lower.contains("story") {
            "bookmark.fill"
        } else if lower.contains("spike") || lower.contains("research") {
            "bolt.fill"
        } else if lower.contains("epic") {
            "sparkles"
        } else if lower.contains("task") {
            "checkmark.square.fill"
        } else {
            "doc.text.fill"
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct CommentFocusRequest {
    pub ticket_key: String,
    pub comment_id: String,
    pub nonce: String,
}

#[derive(Debug, Clone)]
pub struct TabWorkspaceState {
    pub tabs: Vec<SidebarTab>,
    pub selected_tab_id: Option<String>,
    pub recent_tickets: Vec<RecentTicket>,
    pub pending_comment_focus: Option<CommentFocusRequest>,
    pub back_stack: Vec<String>,
    pub forward_stack: Vec<String>,
    persistence: PersistenceStore,
}

impl TabWorkspaceState {
    pub const MAX_RECENT_TICKETS: usize = 15;
    pub const MAX_NAVIGATION_HISTORY: usize = 50;

    pub fn load(persistence: PersistenceStore) -> Self {
        let recent_tickets = persistence.load_recent_tickets();
        let (tabs, selected_tab_id) = if let Some(saved) = persistence.load_tabs_state() {
            if !saved.tabs.is_empty() {
                let mut restored = saved.tabs;
                if !restored.iter().any(|t| matches!(t.kind, SidebarTabKind::Tempo)) {
                    restored.insert(0, SidebarTab::tempo_tab("My Work", Some("Week View".into())));
                }
                if !restored.iter().any(|t| matches!(t.kind, SidebarTabKind::Board { .. })) {
                    let insert_idx = restored
                        .iter()
                        .position(|t| !matches!(t.kind, SidebarTabKind::Tempo))
                        .unwrap_or(restored.len());
                    restored.insert(
                        insert_idx,
                        SidebarTab::board_tab(DEFAULT_BOARD_ID, "Scrum Board", Some("DEMO".into())),
                    );
                }
                let selected = saved
                    .selected_tab_id
                    .filter(|sid| restored.iter().any(|t| &t.id == sid))
                    .or_else(|| {
                        restored
                            .iter()
                            .find(|t| matches!(t.kind, SidebarTabKind::Board { .. }))
                            .map(|t| t.id.clone())
                    })
                    .or_else(|| restored.first().map(|t| t.id.clone()));
                (restored, selected)
            } else {
                Self::default_tabs()
            }
        } else {
            Self::default_tabs()
        };

        Self {
            tabs,
            selected_tab_id,
            recent_tickets,
            pending_comment_focus: None,
            back_stack: Vec::new(),
            forward_stack: Vec::new(),
            persistence,
        }
    }

    fn default_tabs() -> (Vec<SidebarTab>, Option<String>) {
        let tempo = SidebarTab::tempo_tab("My Work", Some("Week View".into()));
        let board = SidebarTab::board_tab(DEFAULT_BOARD_ID, "Scrum Board", Some("DEMO".into()));
        let selected = Some(board.id.clone());
        (vec![tempo, board], selected)
    }

    pub fn selected_tab(&self) -> Option<&SidebarTab> {
        if let Some(id) = self.selected_tab_id.as_deref() {
            if let Some(t) = self.tabs.iter().find(|t| t.id == id) {
                return Some(t);
            }
        }
        self.tabs.first()
    }

    pub fn tempo_tabs(&self) -> Vec<&SidebarTab> {
        self.tabs.iter().filter(|t| matches!(t.kind, SidebarTabKind::Tempo)).collect()
    }

    pub fn board_tabs(&self) -> Vec<&SidebarTab> {
        self.tabs
            .iter()
            .filter(|t| matches!(t.kind, SidebarTabKind::Board { .. }))
            .collect()
    }

    pub fn ticket_tabs(&self) -> Vec<&SidebarTab> {
        self.tabs
            .iter()
            .filter(|t| matches!(t.kind, SidebarTabKind::Ticket { .. }))
            .collect()
    }

    pub fn select(&mut self, tab_id: &str) {
        if !self.tabs.iter().any(|t| t.id == tab_id) {
            return;
        }
        if self.selected_tab_id.as_deref() == Some(tab_id) {
            return;
        }
        if let Some(prev) = self.selected_tab_id.clone() {
            if self.tabs.iter().any(|t| t.id == prev) {
                if self.back_stack.last().map(String::as_str) != Some(prev.as_str()) {
                    self.back_stack.push(prev);
                    if self.back_stack.len() > Self::MAX_NAVIGATION_HISTORY {
                        let excess = self.back_stack.len() - Self::MAX_NAVIGATION_HISTORY;
                        self.back_stack.drain(0..excess);
                    }
                }
                self.forward_stack.clear();
            }
        }
        self.selected_tab_id = Some(tab_id.to_string());
        self.persist_tabs();
    }

    pub fn back_tab(&self) -> Option<&SidebarTab> {
        let current = self.selected_tab_id.as_deref();
        for id in self.back_stack.iter().rev() {
            if Some(id.as_str()) == current {
                continue;
            }
            if let Some(tab) = self.tabs.iter().find(|t| t.id == *id) {
                return Some(tab);
            }
        }
        None
    }

    pub fn forward_tab(&self) -> Option<&SidebarTab> {
        let current = self.selected_tab_id.as_deref();
        for id in self.forward_stack.iter().rev() {
            if Some(id.as_str()) == current {
                continue;
            }
            if let Some(tab) = self.tabs.iter().find(|t| t.id == *id) {
                return Some(tab);
            }
        }
        None
    }

    pub fn can_go_back(&self) -> bool {
        self.back_tab().is_some()
    }

    pub fn can_go_forward(&self) -> bool {
        self.forward_tab().is_some()
    }

    pub fn go_back(&mut self) {
        let current = self.selected_tab_id.clone();
        let mut target: Option<String> = None;
        while let Some(cand) = self.back_stack.pop() {
            if Some(cand.as_str()) != current.as_deref() && self.tabs.iter().any(|t| t.id == cand) {
                target = Some(cand);
                break;
            }
        }
        let Some(target_id) = target else { return };
        if let Some(curr) = current {
            if self.tabs.iter().any(|t| t.id == curr)
                && self.forward_stack.last().map(String::as_str) != Some(curr.as_str())
            {
                self.forward_stack.push(curr);
                if self.forward_stack.len() > Self::MAX_NAVIGATION_HISTORY {
                    let excess = self.forward_stack.len() - Self::MAX_NAVIGATION_HISTORY;
                    self.forward_stack.drain(0..excess);
                }
            }
        }
        self.selected_tab_id = Some(target_id);
        self.persist_tabs();
    }

    pub fn go_forward(&mut self) {
        let current = self.selected_tab_id.clone();
        let mut target: Option<String> = None;
        while let Some(cand) = self.forward_stack.pop() {
            if Some(cand.as_str()) != current.as_deref() && self.tabs.iter().any(|t| t.id == cand) {
                target = Some(cand);
                break;
            }
        }
        let Some(target_id) = target else { return };
        if let Some(curr) = current {
            if self.tabs.iter().any(|t| t.id == curr)
                && self.back_stack.last().map(String::as_str) != Some(curr.as_str())
            {
                self.back_stack.push(curr);
                if self.back_stack.len() > Self::MAX_NAVIGATION_HISTORY {
                    let excess = self.back_stack.len() - Self::MAX_NAVIGATION_HISTORY;
                    self.back_stack.drain(0..excess);
                }
            }
        }
        self.selected_tab_id = Some(target_id);
        self.persist_tabs();
    }

    pub fn open_ticket(&mut self, ticket: &Ticket) {
        self.open_ticket_by_key(&ticket.key, Some(&ticket.summary), &ticket.issue_type_name, None);
    }

    pub fn open_ticket_by_key(
        &mut self,
        key: &str,
        summary: Option<&str>,
        issue_type_name: &str,
        comment_id: Option<&str>,
    ) {
        let normalized = key.trim().to_ascii_uppercase();
        if normalized.is_empty() {
            return;
        }
        self.record_recent_ticket(&normalized, summary, issue_type_name);
        let tab = SidebarTab::ticket_tab(&normalized, summary.map(ToOwned::to_owned), issue_type_name);
        self.open_or_select(tab);
        if let Some(cid) = comment_id.map(str::trim).filter(|s| !s.is_empty()) {
            self.pending_comment_focus = Some(CommentFocusRequest {
                ticket_key: normalized,
                comment_id: cid.to_string(),
                nonce: uuid::Uuid::new_v4().to_string(),
            });
        }
    }

    pub fn open_or_select(&mut self, tab: SidebarTab) {
        if let Some(existing_id) = self.tabs.iter().find(|t| t.id == tab.id).map(|t| t.id.clone()) {
            self.select(&existing_id);
            return;
        }
        let id = tab.id.clone();
        self.tabs.push(tab);
        self.select(&id);
    }

    pub fn close_tab(&mut self, tab_id: &str) {
        let Some(index) = self.tabs.iter().position(|t| t.id == tab_id) else {
            return;
        };
        if self.tabs[index].is_pinned {
            return;
        }
        self.tabs.remove(index);
        if self.selected_tab_id.as_deref() == Some(tab_id) {
            let fallback_idx = index.saturating_sub(1).min(self.tabs.len().saturating_sub(1));
            self.selected_tab_id = self.tabs.get(fallback_idx).map(|t| t.id.clone());
        }
        self.prune_history(tab_id);
        self.persist_tabs();
    }

    pub fn sync_primary_board_tab(&mut self, board: &BoardSummary) {
        let updated = SidebarTab::board_tab(board.id, &board.name, board.project_key.clone());
        if let Some(idx) = self
            .tabs
            .iter()
            .position(|t| matches!(t.kind, SidebarTabKind::Board { .. }))
        {
            if self.tabs[idx] == updated {
                return;
            }
            let prev_id = self.tabs[idx].id.clone();
            let was_selected = self.selected_tab_id.as_deref() == Some(prev_id.as_str());
            self.tabs[idx] = updated.clone();
            if prev_id != updated.id {
                self.back_stack = collapse_adjacent(
                    self.back_stack
                        .iter()
                        .map(|id| if id == &prev_id { updated.id.clone() } else { id.clone() })
                        .collect(),
                );
                self.forward_stack = collapse_adjacent(
                    self.forward_stack
                        .iter()
                        .map(|id| if id == &prev_id { updated.id.clone() } else { id.clone() })
                        .collect(),
                );
            }
            if was_selected {
                self.selected_tab_id = Some(updated.id);
            }
        } else {
            self.tabs.insert(0, updated.clone());
            if self.selected_tab_id.is_none() {
                self.selected_tab_id = Some(updated.id);
            }
        }
        self.persist_tabs();
    }

    pub fn update_ticket_tab(&mut self, key: &str, summary: &str, issue_type_name: Option<&str>) {
        if let Some(r) = self
            .recent_tickets
            .iter_mut()
            .find(|r| r.key.eq_ignore_ascii_case(key))
        {
            r.summary = Some(summary.to_string());
            if let Some(it) = issue_type_name {
                r.issue_type_name = it.to_string();
            }
            let _ = self.persistence.save_recent_tickets(&self.recent_tickets);
        }

        let tab_id = format!("ticket-{key}");
        if let Some(idx) = self.tabs.iter().position(|t| t.id == tab_id) {
            let resolved_type = issue_type_name
                .or(self.tabs[idx].issue_type_name.as_deref())
                .unwrap_or("Task");
            let updated = SidebarTab::ticket_tab(key, Some(summary.to_string()), resolved_type);
            if self.tabs[idx] != updated {
                self.tabs[idx] = updated;
                self.persist_tabs();
            }
        }
    }

    pub fn move_ticket_tab(&mut self, from_ticket_index: usize, to_ticket_index: usize) {
        let mut tickets: Vec<SidebarTab> = self
            .tabs
            .iter()
            .filter(|t| matches!(t.kind, SidebarTabKind::Ticket { .. }))
            .cloned()
            .collect();
        if from_ticket_index >= tickets.len() || to_ticket_index > tickets.len() {
            return;
        }
        let item = tickets.remove(from_ticket_index);
        let dest = if from_ticket_index < to_ticket_index {
            to_ticket_index.saturating_sub(1)
        } else {
            to_ticket_index
        }
        .min(tickets.len());
        tickets.insert(dest, item);

        let mut next: Vec<SidebarTab> = self
            .tabs
            .iter()
            .filter(|t| matches!(t.kind, SidebarTabKind::Tempo))
            .cloned()
            .collect();
        next.extend(
            self.tabs
                .iter()
                .filter(|t| matches!(t.kind, SidebarTabKind::Board { .. }))
                .cloned(),
        );
        next.extend(tickets);
        if next != self.tabs {
            self.tabs = next;
            self.persist_tabs();
        }
    }

    pub fn clear_pending_comment_focus(&mut self, ticket_key: &str) {
        if let Some(curr) = &self.pending_comment_focus {
            if curr.ticket_key.eq_ignore_ascii_case(ticket_key) {
                self.pending_comment_focus = None;
            }
        }
    }

    fn record_recent_ticket(&mut self, key: &str, summary: Option<&str>, issue_type_name: &str) {
        let existing = self
            .recent_tickets
            .iter()
            .find(|r| r.key.eq_ignore_ascii_case(key))
            .cloned();
        self.recent_tickets.retain(|r| !r.key.eq_ignore_ascii_case(key));

        let resolved_summary = summary
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| existing.as_ref().and_then(|e| e.summary.clone()));
        let resolved_type = if issue_type_name == "Task" {
            existing
                .as_ref()
                .map(|e| e.issue_type_name.clone())
                .unwrap_or_else(|| "Task".to_string())
        } else {
            issue_type_name.to_string()
        };

        self.recent_tickets.insert(
            0,
            RecentTicket {
                key: key.to_string(),
                summary: resolved_summary,
                issue_type_name: resolved_type,
                last_opened_at_ms: now_epoch_ms(),
            },
        );
        if self.recent_tickets.len() > Self::MAX_RECENT_TICKETS {
            self.recent_tickets.truncate(Self::MAX_RECENT_TICKETS);
        }
        let _ = self.persistence.save_recent_tickets(&self.recent_tickets);
    }

    fn prune_history(&mut self, removed_id: &str) {
        self.back_stack.retain(|id| id != removed_id);
        self.forward_stack.retain(|id| id != removed_id);
        self.back_stack = collapse_adjacent(std::mem::take(&mut self.back_stack));
        self.forward_stack = collapse_adjacent(std::mem::take(&mut self.forward_stack));
        while self.back_stack.last() == self.selected_tab_id.as_ref() {
            self.back_stack.pop();
        }
        while self.forward_stack.last() == self.selected_tab_id.as_ref() {
            self.forward_stack.pop();
        }
    }

    fn persist_tabs(&self) {
        let _ = self.persistence.save_tabs_state(&PersistedTabsState {
            tabs: self.tabs.clone(),
            selected_tab_id: self.selected_tab_id.clone(),
        });
    }
}

fn collapse_adjacent(items: Vec<String>) -> Vec<String> {
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        if out.last() != Some(&item) {
            out.push(item);
        }
    }
    out
}
