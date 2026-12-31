use std::cell::RefCell;
use std::collections::HashSet;
use std::rc::Rc;
use std::sync::Arc;

use chrono::{DateTime, Local};
use gtk4::gdk;
use gtk4::glib;
use gtk4::prelude::*;
use gtk4::{Align, Box as GtkBox, Button, DropTarget, Label, Orientation};

use jiraffe_core::models::{
    format_story_points, Assignee, BacklogSection, JiraPriorityOption,
};
use jiraffe_core::state::TicketKeyParser;

use crate::runtime::AppRuntime;
use crate::service::CoreService;
use crate::state::SectionDestination;
use crate::ui::board::ticket_row::{build_ticket_row, TicketRowCallbacks};
use crate::ui::icons::AvatarCache;

#[allow(clippy::too_many_arguments)]
pub fn build_sprint_section(
    window: &adw::ApplicationWindow,
    section: &BacklogSection,
    destinations: &[SectionDestination],
    is_expanded: bool,
    selected_ticket_id: Option<&str>,
    updating_ticket_keys: &HashSet<String>,
    available_priorities: &[JiraPriorityOption],
    board_assignees: &[Assignee],
    project_key: &str,
    browse_url_provider: &dyn Fn(&str) -> Option<String>,
    on_toggle: Rc<dyn Fn(String)>,
    on_move_ticket: Rc<dyn Fn(String, String)>,
    row_callbacks: &TicketRowCallbacks,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
) -> GtkBox {
    let card = GtkBox::new(Orientation::Vertical, 0);
    card.add_css_class("sprint-card");
    if section.is_active_sprint() {
        card.add_css_class("sprint-card-active");
    }

    // Collapsible header button
    let header_btn = Button::new();
    header_btn.add_css_class("flat");
    header_btn.add_css_class("sprint-header-btn");

    let header_row = GtkBox::new(Orientation::Horizontal, 10);
    let chevron = Label::new(Some(if is_expanded { "▾" } else { "▸" }));
    chevron.set_width_chars(2);
    header_row.append(&chevron);

    let title = Label::new(Some(section.title()));
    title.add_css_class("heading");
    title.set_ellipsize(gtk4::pango::EllipsizeMode::End);
    header_row.append(&title);

    if section.is_active_sprint() {
        let active = Label::new(Some("ACTIVE"));
        active.add_css_class("badge-active");
        header_row.append(&active);
    } else if section.is_external_sprint {
        let shared = Label::new(Some("SHARED"));
        shared.add_css_class("badge-shared");
        header_row.append(&shared);
    }

    if let Some(date_range) = format_sprint_dates(section) {
        let dr = Label::new(Some(&date_range));
        dr.add_css_class("dim-subtitle");
        header_row.append(&dr);
    }

    let count = section.tickets.len();
    let count_lbl = Label::new(Some(&if count == 1 {
        "(1 issue)".to_string()
    } else {
        format!("({count} issues)")
    }));
    count_lbl.add_css_class("dim-subtitle");
    header_row.append(&count_lbl);

    let spacer = GtkBox::new(Orientation::Horizontal, 0);
    spacer.set_hexpand(true);
    header_row.append(&spacer);

    // Story point bucket pills: To Do, In Progress, Done
    let pts_box = GtkBox::new(Orientation::Horizontal, 5);
    pts_box.append(&point_pill(
        section.points_summary.todo,
        "point-pill-todo",
        "To Do",
    ));
    pts_box.append(&point_pill(
        section.points_summary.in_progress,
        "point-pill-progress",
        "In Progress",
    ));
    pts_box.append(&point_pill(
        section.points_summary.done,
        "point-pill-done",
        "Done",
    ));
    header_row.append(&pts_box);

    header_btn.set_child(Some(&header_row));
    {
        let sec_id = section.id.clone();
        let cb = Rc::clone(&on_toggle);
        header_btn.connect_clicked(move |_| cb(sec_id.clone()));
    }
    card.append(&header_btn);

    if is_expanded {
        if section.tickets.is_empty() {
            let empty = Label::new(Some(if section.is_backlog() {
                "No issues in backlog"
            } else {
                "No issues in this sprint"
            }));
            empty.add_css_class("dim-subtitle");
            empty.set_halign(Align::Start);
            empty.set_margin_start(16);
            empty.set_margin_top(12);
            empty.set_margin_bottom(14);
            card.append(&empty);
        } else {
            card.append(&build_column_header());
            for ticket in &section.tickets {
                let is_sel = selected_ticket_id == Some(ticket.id.as_str());
                let is_upd = updating_ticket_keys.contains(&ticket.key);
                let row = build_ticket_row(
                    window,
                    ticket,
                    &section.id,
                    destinations,
                    is_sel,
                    is_upd,
                    browse_url_provider(&ticket.key),
                    available_priorities,
                    board_assignees,
                    project_key,
                    runtime,
                    service,
                    avatars,
                    row_callbacks,
                );
                card.append(&row);
            }
        }
    }

    // Drag-and-drop destination for moving tickets across sprints / backlog
    let existing_keys: HashSet<String> = section
        .tickets
        .iter()
        .map(|t| t.key.to_ascii_uppercase())
        .collect();
    let drop_target = DropTarget::new(glib::Type::STRING, gdk::DragAction::MOVE);
    {
        let c = card.clone();
        drop_target.connect_enter(move |_, _, _| {
            c.add_css_class("sprint-card-drop-target");
            gdk::DragAction::MOVE
        });
    }
    {
        let c = card.clone();
        drop_target.connect_leave(move |_| {
            c.remove_css_class("sprint-card-drop-target");
        });
    }
    {
        let c = card.clone();
        let sec_id = section.id.clone();
        let on_move = Rc::clone(&on_move_ticket);
        drop_target.connect_drop(move |_, value, _, _| {
            c.remove_css_class("sprint-card-drop-target");
            if let Ok(raw) = value.get::<String>() {
                let key = raw.strip_prefix("ticket-move:").unwrap_or(&raw).trim();
                if TicketKeyParser::is_valid_ticket_key(key)
                    && !existing_keys.contains(&key.to_ascii_uppercase())
                {
                    on_move(key.to_string(), sec_id.clone());
                    return true;
                }
            }
            false
        });
    }
    card.add_controller(drop_target);

    card
}

fn build_column_header() -> GtkBox {
    let hdr = GtkBox::new(Orientation::Horizontal, 12);
    hdr.add_css_class("sprint-col-header");

    let t = Label::new(Some("Ticket"));
    t.set_hexpand(true);
    t.set_halign(Align::Start);

    let st = Label::new(Some("Status"));
    st.set_size_request(125, -1);
    st.set_halign(Align::Start);

    let pr = Label::new(Some("Priority"));
    pr.set_size_request(56, -1);
    pr.set_halign(Align::Center);

    let pt = Label::new(Some("Points"));
    pt.set_size_request(52, -1);
    pt.set_halign(Align::Center);

    let asg = Label::new(Some("Assignee"));
    asg.set_size_request(150, -1);
    asg.set_halign(Align::Start);

    hdr.append(&t);
    hdr.append(&st);
    hdr.append(&pr);
    hdr.append(&pt);
    hdr.append(&asg);
    hdr
}

fn point_pill(value: f64, css_class: &str, label: &str) -> Label {
    let formatted = format_story_points(value);
    let lbl = Label::new(Some(&formatted));
    lbl.add_css_class("point-pill");
    lbl.add_css_class(css_class);
    lbl.set_tooltip_text(Some(&format!("{label}: {formatted} pts")));
    lbl
}

fn format_sprint_dates(section: &BacklogSection) -> Option<String> {
    let sprint = section.sprint()?;
    let fmt = |ms: i64| -> Option<String> {
        let utc = DateTime::from_timestamp_millis(ms)?;
        Some(utc.with_timezone(&Local).format("%b %-d").to_string())
    };
    match (
        sprint.start_date_ms.and_then(fmt),
        sprint.end_date_ms.and_then(fmt),
    ) {
        (Some(s), Some(e)) => Some(format!("{s} – {e}")),
        (Some(s), None) => Some(format!("Starts {s}")),
        (None, Some(e)) => Some(format!("Ends {e}")),
        (None, None) => None,
    }
}
