use std::cell::RefCell;
use std::rc::Rc;

use gtk4::gdk;
use gtk4::prelude::*;
use gtk4::{Align, Box as GtkBox, Button, Label, Orientation, Popover, Separator, Widget};

use jiraffe_core::models::{
    TempoDurationFormatter, TempoIssueSummary, TempoSuggestion, TempoWorklog,
};

use crate::ui::icons::{build_issue_type_badge, open_external_url};

#[derive(Clone)]
pub struct EntryPopoverCallbacks {
    pub on_open_ticket: Rc<dyn Fn(TempoIssueSummary)>,
    pub on_toggle_favorite: Rc<dyn Fn(TempoIssueSummary)>,
    pub on_copy_worklog: Rc<dyn Fn(TempoWorklog)>,
    pub on_edit_worklog: Rc<dyn Fn(TempoWorklog)>,
    pub on_delete_worklog: Rc<dyn Fn(TempoWorklog)>,
    pub on_log_suggestion: Rc<dyn Fn(TempoSuggestion)>,
}

#[allow(clippy::too_many_arguments)]
pub fn show_worklog_popover(
    parent: &impl IsA<Widget>,
    rect: gdk::Rectangle,
    window: &adw::ApplicationWindow,
    worklog: &TempoWorklog,
    browse_url: Option<String>,
    is_favorite: bool,
    can_edit: bool,
    callbacks: &EntryPopoverCallbacks,
    holder: &Rc<RefCell<Option<Popover>>>,
) {
    let box_pop = GtkBox::new(Orientation::Vertical, 8);
    box_pop.set_margin_top(10);
    box_pop.set_margin_bottom(10);
    box_pop.set_margin_start(12);
    box_pop.set_margin_end(12);
    box_pop.set_size_request(290, -1);

    let pop = Popover::new();
    pop.set_parent(parent);
    pop.set_pointing_to(Some(&rect));
    pop.set_child(Some(&box_pop));

    // Issue header row
    let hdr = GtkBox::new(Orientation::Horizontal, 6);
    let issue_summary = worklog.issue.clone().unwrap_or_else(|| TempoIssueSummary {
        id: worklog.issue_id,
        key: worklog.display_key(),
        summary: worklog.display_title(),
        issue_type_name: "Task".into(),
        status_name: None,
    });

    let open_btn = Button::new();
    open_btn.add_css_class("flat");
    open_btn.set_hexpand(true);
    let h = GtkBox::new(Orientation::Horizontal, 6);
    h.append(&build_issue_type_badge(&issue_summary.issue_type_name));
    let kl = Label::new(Some(&issue_summary.key));
    kl.add_css_class("mono-key");
    h.append(&kl);
    open_btn.set_child(Some(&h));
    {
        let p = pop.clone();
        let cb = Rc::clone(&callbacks.on_open_ticket);
        let iss = issue_summary.clone();
        open_btn.connect_clicked(move |_| {
            p.popdown();
            cb(iss.clone());
        });
    }
    hdr.append(&open_btn);

    let star_btn = Button::from_icon_name(if is_favorite {
        "starred-symbolic"
    } else {
        "non-starred-symbolic"
    });
    star_btn.add_css_class("flat");
    star_btn.set_tooltip_text(Some(if is_favorite {
        "Remove from Favorites"
    } else {
        "Star as Favorite"
    }));
    {
        let p = pop.clone();
        let cb = Rc::clone(&callbacks.on_toggle_favorite);
        let iss = issue_summary.clone();
        star_btn.connect_clicked(move |_| {
            p.popdown();
            cb(iss.clone());
        });
    }
    hdr.append(&star_btn);

    if let Some(url) = browse_url {
        let web_btn = Button::from_icon_name("adw-external-link-symbolic");
        web_btn.add_css_class("flat");
        web_btn.set_tooltip_text(Some("Open ticket in browser"));
        let p = pop.clone();
        let win = window.clone();
        web_btn.connect_clicked(move |_| {
            p.popdown();
            open_external_url(Some(&win), &url, false);
        });
        hdr.append(&web_btn);
    }
    box_pop.append(&hdr);

    let title_lbl = Label::new(Some(&worklog.display_title()));
    title_lbl.add_css_class("heading");
    title_lbl.set_halign(Align::Start);
    title_lbl.set_wrap(true);
    box_pop.append(&title_lbl);

    let time_str = format!(
        "{} · {} – {} ({})",
        worklog.start_date,
        TempoDurationFormatter::format_clock(worklog.start_time_seconds),
        TempoDurationFormatter::format_clock(worklog.end_time_seconds()),
        TempoDurationFormatter::format(worklog.time_spent_seconds)
    );
    let time_lbl = Label::new(Some(&time_str));
    time_lbl.add_css_class("dim-subtitle");
    time_lbl.set_halign(Align::Start);
    box_pop.append(&time_lbl);

    if let Some(desc) = worklog.description.as_deref().filter(|s| !s.is_empty()) {
        let desc_lbl = Label::new(Some(desc));
        desc_lbl.set_halign(Align::Start);
        desc_lbl.set_wrap(true);
        box_pop.append(&desc_lbl);
    }

    if can_edit {
        box_pop.append(&Separator::new(Orientation::Horizontal));
        let actions = GtkBox::new(Orientation::Horizontal, 6);

        let copy_btn = Button::with_label("Copy");
        {
            let p = pop.clone();
            let cb = Rc::clone(&callbacks.on_copy_worklog);
            let wl = worklog.clone();
            copy_btn.connect_clicked(move |_| {
                p.popdown();
                cb(wl.clone());
            });
        }

        let edit_btn = Button::with_label("Edit");
        edit_btn.add_css_class("suggested-action");
        {
            let p = pop.clone();
            let cb = Rc::clone(&callbacks.on_edit_worklog);
            let wl = worklog.clone();
            edit_btn.connect_clicked(move |_| {
                p.popdown();
                cb(wl.clone());
            });
        }

        let del_btn = Button::with_label("Delete");
        del_btn.add_css_class("destructive-action");
        {
            let p = pop.clone();
            let cb = Rc::clone(&callbacks.on_delete_worklog);
            let wl = worklog.clone();
            del_btn.connect_clicked(move |_| {
                p.popdown();
                cb(wl.clone());
            });
        }

        actions.append(&copy_btn);
        actions.append(&edit_btn);
        let sp = GtkBox::new(Orientation::Horizontal, 0);
        sp.set_hexpand(true);
        actions.append(&sp);
        actions.append(&del_btn);
        box_pop.append(&actions);
    }

    mount_popover(pop, holder);
}

pub fn show_suggestion_popover(
    parent: &impl IsA<Widget>,
    rect: gdk::Rectangle,
    suggestion: &TempoSuggestion,
    can_log_time: bool,
    callbacks: &EntryPopoverCallbacks,
    holder: &Rc<RefCell<Option<Popover>>>,
) {
    let box_pop = GtkBox::new(Orientation::Vertical, 8);
    box_pop.set_margin_top(10);
    box_pop.set_margin_bottom(10);
    box_pop.set_margin_start(12);
    box_pop.set_margin_end(12);
    box_pop.set_size_request(290, -1);

    let pop = Popover::new();
    pop.set_parent(parent);
    pop.set_pointing_to(Some(&rect));
    pop.set_child(Some(&box_pop));

    let badge_lbl = Label::new(Some(if suggestion.is_calendar_event() {
        "Calendar Suggestion"
    } else {
        "Jira Activity Suggestion"
    }));
    badge_lbl.add_css_class("status-badge");
    badge_lbl.add_css_class(if suggestion.is_calendar_event() {
        "status-badge-blocked"
    } else {
        "status-badge-progress"
    });
    badge_lbl.set_halign(Align::Start);
    box_pop.append(&badge_lbl);

    let title_lbl = Label::new(Some(suggestion.display_title()));
    title_lbl.add_css_class("heading");
    title_lbl.set_halign(Align::Start);
    title_lbl.set_wrap(true);
    box_pop.append(&title_lbl);

    let time_str = format!(
        "{} · {} – {} ({})",
        suggestion.start_date,
        TempoDurationFormatter::format_clock(suggestion.start_time_seconds),
        TempoDurationFormatter::format_clock(suggestion.end_time_seconds()),
        TempoDurationFormatter::format(suggestion.duration_seconds)
    );
    let time_lbl = Label::new(Some(&time_str));
    time_lbl.add_css_class("dim-subtitle");
    time_lbl.set_halign(Align::Start);
    box_pop.append(&time_lbl);

    let reason = Label::new(Some(&suggestion.reason_summary()));
    reason.add_css_class("dim-subtitle");
    reason.set_halign(Align::Start);
    reason.set_wrap(true);
    box_pop.append(&reason);

    box_pop.append(&Separator::new(Orientation::Horizontal));
    let actions = GtkBox::new(Orientation::Horizontal, 6);
    if suggestion.has_linked_issue() {
        let open_btn = Button::with_label(&format!("Open {}", suggestion.issue.key));
        let p = pop.clone();
        let cb = Rc::clone(&callbacks.on_open_ticket);
        let iss = suggestion.issue.clone();
        open_btn.connect_clicked(move |_| {
            p.popdown();
            cb(iss.clone());
        });
        actions.append(&open_btn);
    }

    let sp = GtkBox::new(Orientation::Horizontal, 0);
    sp.set_hexpand(true);
    actions.append(&sp);

    let log_btn = Button::with_label("Log Time");
    log_btn.add_css_class("suggested-action");
    log_btn.set_sensitive(can_log_time);
    {
        let p = pop.clone();
        let cb = Rc::clone(&callbacks.on_log_suggestion);
        let sug = suggestion.clone();
        log_btn.connect_clicked(move |_| {
            p.popdown();
            cb(sug.clone());
        });
    }
    actions.append(&log_btn);
    box_pop.append(&actions);

    mount_popover(pop, holder);
}

fn mount_popover(pop: Popover, holder: &Rc<RefCell<Option<Popover>>>) {
    if let Some(old) = holder.borrow_mut().replace(pop.clone()) {
        old.unparent();
    }
    let hc = Rc::clone(holder);
    pop.connect_closed(move |p| {
        p.unparent();
        let _ = hc.borrow_mut().take();
    });
    pop.popup();
}
