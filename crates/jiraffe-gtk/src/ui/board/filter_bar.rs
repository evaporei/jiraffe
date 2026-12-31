use std::cell::RefCell;
use std::rc::Rc;

use gtk4::gdk;
use gtk4::prelude::*;
use gtk4::{
    Align, Box as GtkBox, Button, GestureClick, Label, Orientation, PolicyType, ScrolledWindow,
    Separator,
};

use jiraffe_core::state::UNASSIGNED_FILTER_ID;

use crate::runtime::AppRuntime;
use crate::state::AppState;
use crate::ui::icons::{build_avatar_widget, AvatarCache};

#[derive(Clone)]
pub struct FilterBarCallbacks {
    pub on_toggle_assignee: Rc<dyn Fn(String)>,
    pub on_toggle_status_include: Rc<dyn Fn(String)>,
    pub on_toggle_status_exclude: Rc<dyn Fn(String)>,
    pub on_clear_all: Rc<dyn Fn()>,
}

pub fn build_filter_bar(
    state: &AppState,
    runtime: &AppRuntime,
    avatars: &Rc<RefCell<AvatarCache>>,
    callbacks: &FilterBarCallbacks,
) -> Option<GtkBox> {
    let assignees = state.available_assignees();
    let unassigned_count = state.unassigned_ticket_count();
    let statuses = state.available_statuses();
    let has_assignee_row = !assignees.is_empty() || unassigned_count > 0;

    if !has_assignee_row && statuses.is_empty() {
        return None;
    }

    let container = GtkBox::new(Orientation::Vertical, 6);
    container.add_css_class("filter-bar");

    let filtering_assignee = !state.board_filters.selected_assignee_ids.is_empty();
    let has_included_status = !state.board_filters.selected_status_names.is_empty();

    if has_assignee_row {
        let row = GtkBox::new(Orientation::Horizontal, 10);

        let chips = GtkBox::new(Orientation::Horizontal, 6);
        for opt in &assignees {
            let is_selected = state
                .board_filters
                .selected_assignee_ids
                .iter()
                .any(|id| id == &opt.id);
            let btn = Button::new();
            btn.add_css_class("flat");
            btn.add_css_class("assignee-chip");
            if is_selected {
                btn.add_css_class("assignee-chip-selected");
            } else if filtering_assignee {
                btn.add_css_class("assignee-chip-dimmed");
            }
            btn.set_tooltip_text(Some(&format!(
                "{} · {} {}",
                opt.assignee.display_name,
                opt.issue_count,
                if opt.issue_count == 1 { "issue" } else { "issues" }
            )));
            let avatar = build_avatar_widget(Some(&opt.assignee), 24, runtime, avatars);
            btn.set_child(Some(&avatar));
            let id = opt.id.clone();
            let cb = Rc::clone(&callbacks.on_toggle_assignee);
            btn.connect_clicked(move |_| cb(id.clone()));
            chips.append(&btn);
        }

        if unassigned_count > 0 {
            if !assignees.is_empty() {
                let sep = Separator::new(Orientation::Vertical);
                sep.set_margin_top(4);
                sep.set_margin_bottom(4);
                chips.append(&sep);
            }
            let is_selected = state.is_unassigned_selected();
            let btn = Button::new();
            btn.add_css_class("flat");
            btn.add_css_class("assignee-chip");
            if is_selected {
                btn.add_css_class("assignee-chip-selected");
            } else if filtering_assignee {
                btn.add_css_class("assignee-chip-dimmed");
            }
            btn.set_tooltip_text(Some(&format!(
                "Unassigned · {} {}",
                unassigned_count,
                if unassigned_count == 1 { "issue" } else { "issues" }
            )));
            let avatar = build_avatar_widget(None, 24, runtime, avatars);
            btn.set_child(Some(&avatar));
            let cb = Rc::clone(&callbacks.on_toggle_assignee);
            btn.connect_clicked(move |_| cb(UNASSIGNED_FILTER_ID.to_string()));
            chips.append(&btn);
        }

        let scroller = ScrolledWindow::builder()
            .hscrollbar_policy(PolicyType::Automatic)
            .vscrollbar_policy(PolicyType::Never)
            .hexpand(true)
            .child(&chips)
            .build();
        row.append(&scroller);

        if state.has_active_filters() {
            let visible_count: usize = state
                .filtered_sections()
                .iter()
                .map(|s| s.tickets.len())
                .sum();
            let count_lbl = Label::new(Some(&format!(
                "{visible_count} {}",
                if visible_count == 1 { "issue" } else { "issues" }
            )));
            count_lbl.add_css_class("dim-subtitle");
            count_lbl.set_valign(Align::Center);
            row.append(&count_lbl);

            let clear_btn = Button::with_label("Clear Filters");
            clear_btn.set_valign(Align::Center);
            let cb = Rc::clone(&callbacks.on_clear_all);
            clear_btn.connect_clicked(move |_| cb());
            row.append(&clear_btn);
        }

        container.append(&row);
    }

    if !statuses.is_empty() {
        let pills = GtkBox::new(Orientation::Horizontal, 6);
        for opt in &statuses {
            let is_selected = state
                .board_filters
                .selected_status_names
                .iter()
                .any(|s| s == &opt.id);
            let is_excluded = state
                .board_filters
                .excluded_status_names
                .iter()
                .any(|s| s == &opt.id);

            let pill_box = GtkBox::new(Orientation::Horizontal, 5);
            if is_excluded {
                let minus = Label::new(Some("⊖"));
                pill_box.append(&minus);
            }
            let name_lbl = Label::new(Some(&opt.status.name));
            let count_lbl = Label::new(Some(&opt.issue_count.to_string()));
            count_lbl.add_css_class("dim-subtitle");
            pill_box.append(&name_lbl);
            pill_box.append(&count_lbl);

            let btn = Button::new();
            btn.add_css_class("flat");
            btn.add_css_class("status-pill");
            if is_excluded {
                btn.add_css_class("status-pill-excluded");
            } else if is_selected {
                btn.add_css_class("status-pill-selected");
            } else if has_included_status {
                btn.add_css_class("status-pill-dimmed");
            }
            btn.set_tooltip_text(Some("Click to filter • Alt+Click or right-click to exclude"));
            btn.set_child(Some(&pill_box));

            // Left click (Alt+Click excludes; regular click includes)
            {
                let id = opt.id.clone();
                let on_inc = Rc::clone(&callbacks.on_toggle_status_include);
                let on_exc = Rc::clone(&callbacks.on_toggle_status_exclude);
                let click = GestureClick::new();
                click.set_button(1);
                click.connect_released(move |gesture, _, _, _| {
                    let mods = gesture.current_event_state();
                    if mods.contains(gdk::ModifierType::ALT_MASK) {
                        on_exc(id.clone());
                    } else {
                        on_inc(id.clone());
                    }
                });
                btn.add_controller(click);
            }

            // Right-click excludes
            {
                let id = opt.id.clone();
                let on_exc = Rc::clone(&callbacks.on_toggle_status_exclude);
                let rclick = GestureClick::new();
                rclick.set_button(3);
                rclick.connect_released(move |_, _, _, _| {
                    on_exc(id.clone());
                });
                btn.add_controller(rclick);
            }

            pills.append(&btn);
        }

        let scroller = ScrolledWindow::builder()
            .hscrollbar_policy(PolicyType::Automatic)
            .vscrollbar_policy(PolicyType::Never)
            .hexpand(true)
            .child(&pills)
            .build();
        container.append(&scroller);
    }

    Some(container)
}
