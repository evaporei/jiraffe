use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::models::{BacklogSection, BoardSnapshot, Ticket};

pub const UNASSIGNED_FILTER_ID: &str = "__unassigned__";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct BoardFilterCriteria {
    pub search_text: String,
    pub hide_empty_sprints: bool,
    pub selected_assignee_ids: Vec<String>,
    pub selected_status_names: Vec<String>,
    pub excluded_status_names: Vec<String>,
}

impl Default for BoardFilterCriteria {
    fn default() -> Self {
        Self {
            search_text: String::new(),
            hide_empty_sprints: false,
            selected_assignee_ids: Vec::new(),
            selected_status_names: Vec::new(),
            excluded_status_names: Vec::new(),
        }
    }
}

pub fn default_expanded_section_ids(snapshot: &BoardSnapshot) -> Vec<String> {
    snapshot
        .sections
        .iter()
        .filter(|s| !s.is_backlog() && (s.is_active_sprint() || !s.tickets.is_empty()))
        .map(|s| s.id.clone())
        .collect()
}

pub fn filter_board_sections(
    snapshot: &BoardSnapshot,
    criteria: &BoardFilterCriteria,
) -> Vec<BacklogSection> {
    let query = criteria.search_text.trim().to_lowercase();
    let assignee_set: HashSet<&str> = criteria.selected_assignee_ids.iter().map(String::as_str).collect();
    let include_statuses: HashSet<String> = criteria
        .selected_status_names
        .iter()
        .map(|s| s.to_lowercase())
        .collect();
    let exclude_statuses: HashSet<String> = criteria
        .excluded_status_names
        .iter()
        .map(|s| s.to_lowercase())
        .collect();
    let has_active_filter =
        !query.is_empty() || !assignee_set.is_empty() || !include_statuses.is_empty() || !exclude_statuses.is_empty();

    let mut out = Vec::with_capacity(snapshot.sections.len());
    for section in &snapshot.sections {
        if criteria.hide_empty_sprints && !section.is_backlog() && section.tickets.is_empty() {
            continue;
        }
        let filtered_tickets: Vec<Ticket> = section
            .tickets
            .iter()
            .filter(|t| matches_ticket(t, &query, &assignee_set, &include_statuses, &exclude_statuses))
            .cloned()
            .collect();

        if has_active_filter && filtered_tickets.is_empty() && !section.is_backlog() {
            continue;
        }

        out.push(BacklogSection::new(
            section.kind.clone(),
            filtered_tickets,
            snapshot.board.id,
        ));
    }
    out
}

fn matches_ticket(
    ticket: &Ticket,
    query_lower: &str,
    assignee_set: &HashSet<&str>,
    include_statuses: &HashSet<String>,
    exclude_statuses: &HashSet<String>,
) -> bool {
    if !assignee_set.is_empty() {
        let matched_assignee = match &ticket.assignee {
            Some(a) => assignee_set.contains(a.filter_id()),
            None => assignee_set.contains(UNASSIGNED_FILTER_ID),
        };
        if !matched_assignee {
            return false;
        }
    }

    let status_lower = ticket.status.name.to_lowercase();
    if !include_statuses.is_empty() && !include_statuses.contains(&status_lower) {
        return false;
    }
    if exclude_statuses.contains(&status_lower) {
        return false;
    }

    if !query_lower.is_empty() {
        let key_hit = ticket.key.to_lowercase().contains(query_lower);
        let sum_hit = ticket.summary.to_lowercase().contains(query_lower);
        let status_hit = status_lower.contains(query_lower);
        let assignee_hit = ticket
            .assignee
            .as_ref()
            .map(|a| a.display_name.to_lowercase().contains(query_lower))
            .unwrap_or(false);
        if !(key_hit || sum_hit || status_hit || assignee_hit) {
            return false;
        }
    }

    true
}

/// Applies an optimistic ticket move between sprints/backlog (or intra-section reorder) and recomputes points.
pub fn move_ticket_in_snapshot(
    snapshot: &BoardSnapshot,
    ticket_key: &str,
    destination_section_id: &str,
    before_ticket_key: Option<&str>,
) -> Option<BoardSnapshot> {
    let mut moved_ticket: Option<Ticket> = None;
    let mut next_sections: Vec<BacklogSection> = Vec::with_capacity(snapshot.sections.len());

    for section in &snapshot.sections {
        let mut remaining = Vec::with_capacity(section.tickets.len());
        for t in &section.tickets {
            if t.key.eq_ignore_ascii_case(ticket_key) {
                moved_ticket = Some(t.clone());
            } else {
                remaining.push(t.clone());
            }
        }
        next_sections.push(BacklogSection::new(
            section.kind.clone(),
            remaining,
            snapshot.board.id,
        ));
    }

    let ticket = moved_ticket?;
    let dest_idx = next_sections.iter().position(|s| s.id == destination_section_id)?;
    let mut dest_tickets = next_sections[dest_idx].tickets.clone();
    if let Some(before_key) = before_ticket_key {
        if let Some(pos) = dest_tickets.iter().position(|t| t.key.eq_ignore_ascii_case(before_key)) {
            dest_tickets.insert(pos, ticket);
        } else {
            dest_tickets.push(ticket);
        }
    } else {
        dest_tickets.push(ticket);
    }
    next_sections[dest_idx] = BacklogSection::new(
        next_sections[dest_idx].kind.clone(),
        dest_tickets,
        snapshot.board.id,
    );

    Some(BoardSnapshot {
        board: snapshot.board.clone(),
        estimation_field_id: snapshot.estimation_field_id.clone(),
        sections: next_sections,
        fetched_at_ms: snapshot.fetched_at_ms,
    })
}
