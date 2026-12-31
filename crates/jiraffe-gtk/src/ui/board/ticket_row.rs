use std::cell::RefCell;
use std::rc::Rc;
use std::sync::Arc;

use gtk4::gdk;
use gtk4::prelude::*;
use gtk4::{
    Align, Box as GtkBox, Button, DragSource, Entry, EventControllerKey, GestureClick, Label,
    Orientation, Popover, SearchEntry, Separator,
};

use jiraffe_core::models::{
    format_story_points, Assignee, JiraPriorityOption, JiraTransition, StatusCategory, Ticket,
};

use crate::runtime::{AppRuntime, TaskHandle};
use crate::service::CoreService;
use crate::state::SectionDestination;
use crate::ui::icons::{
    build_avatar_widget, build_issue_type_badge, build_priority_badge, build_status_badge,
    open_external_url, AvatarCache,
};

#[derive(Clone)]
pub struct TicketRowCallbacks {
    pub on_select: Rc<dyn Fn(String)>,
    pub on_open_ticket: Rc<dyn Fn(Ticket)>,
    pub on_move_to_section: Rc<dyn Fn(String, String)>,
    pub on_update_summary: Rc<dyn Fn(Ticket, String)>,
    pub on_update_status: Rc<dyn Fn(Ticket, JiraTransition)>,
    pub on_update_priority: Rc<dyn Fn(Ticket, JiraPriorityOption)>,
    pub on_update_story_points: Rc<dyn Fn(Ticket, Option<f64>)>,
    pub on_update_assignee: Rc<dyn Fn(Ticket, Option<Assignee>)>,
}

#[allow(clippy::too_many_arguments)]
pub fn build_ticket_row(
    window: &adw::ApplicationWindow,
    ticket: &Ticket,
    section_id: &str,
    destinations: &[SectionDestination],
    is_selected: bool,
    is_updating: bool,
    browse_url: Option<String>,
    available_priorities: &[JiraPriorityOption],
    board_assignees: &[Assignee],
    project_key: &str,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    callbacks: &TicketRowCallbacks,
) -> GtkBox {
    let row = GtkBox::new(Orientation::Horizontal, 12);
    row.add_css_class("ticket-row");
    if is_selected {
        row.add_css_class("ticket-row-selected");
    }

    // Column 1: Issue type + Key + Summary (with inline summary edit)
    let left = GtkBox::new(Orientation::Horizontal, 8);
    left.set_hexpand(true);
    left.append(&build_issue_type_badge(&ticket.issue_type_name));

    let display_group = GtkBox::new(Orientation::Horizontal, 8);
    display_group.set_hexpand(true);

    let open_btn = Button::new();
    open_btn.add_css_class("flat");
    open_btn.add_css_class("ticket-key-btn");
    open_btn.set_hexpand(true);
    let open_inner = GtkBox::new(Orientation::Horizontal, 8);
    open_inner.set_hexpand(true);
    let key_lbl = Label::new(Some(&ticket.key));
    key_lbl.add_css_class("mono-key");
    key_lbl.set_halign(Align::Start);
    let sum_lbl = Label::new(Some(&ticket.summary));
    sum_lbl.set_halign(Align::Start);
    sum_lbl.set_hexpand(true);
    sum_lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
    sum_lbl.set_tooltip_text(Some(&ticket.summary));
    if ticket.status.category == StatusCategory::Done {
        sum_lbl.add_css_class("ticket-summary-done");
    }
    open_inner.append(&key_lbl);
    open_inner.append(&sum_lbl);
    open_btn.set_child(Some(&open_inner));
    {
        let t = ticket.clone();
        let on_sel = Rc::clone(&callbacks.on_select);
        let on_open = Rc::clone(&callbacks.on_open_ticket);
        open_btn.connect_clicked(move |_| {
            on_sel(t.id.clone());
            on_open(t.clone());
        });
    }
    display_group.append(&open_btn);

    let edit_summary_btn = Button::from_icon_name("document-edit-symbolic");
    edit_summary_btn.add_css_class("flat");
    edit_summary_btn.set_tooltip_text(Some("Edit summary"));
    display_group.append(&edit_summary_btn);

    if is_updating {
        let sp = adw::Spinner::new();
        display_group.append(&sp);
    }

    // Inline summary editor (initially hidden)
    let editor_group = GtkBox::new(Orientation::Horizontal, 6);
    editor_group.set_hexpand(true);
    editor_group.set_visible(false);
    let edit_key = Label::new(Some(&ticket.key));
    edit_key.add_css_class("mono-key");
    let summary_entry = Entry::new();
    summary_entry.set_hexpand(true);
    summary_entry.set_text(&ticket.summary);
    let save_sum_btn = Button::with_label("Save");
    save_sum_btn.add_css_class("suggested-action");
    let cancel_sum_btn = Button::with_label("Cancel");
    editor_group.append(&edit_key);
    editor_group.append(&summary_entry);
    editor_group.append(&save_sum_btn);
    editor_group.append(&cancel_sum_btn);

    {
        let dg = display_group.clone();
        let eg = editor_group.clone();
        let entry = summary_entry.clone();
        let orig = ticket.summary.clone();
        edit_summary_btn.connect_clicked(move |_| {
            entry.set_text(&orig);
            dg.set_visible(false);
            eg.set_visible(true);
            entry.grab_focus();
        });
    }
    {
        let dg = display_group.clone();
        let eg = editor_group.clone();
        cancel_sum_btn.connect_clicked(move |_| {
            eg.set_visible(false);
            dg.set_visible(true);
        });
    }
    {
        let dg = display_group.clone();
        let eg = editor_group.clone();
        let entry = summary_entry.clone();
        let t = ticket.clone();
        let on_save = Rc::clone(&callbacks.on_update_summary);
        let commit = Rc::new(move || {
            let trimmed = entry.text().trim().to_string();
            eg.set_visible(false);
            dg.set_visible(true);
            if !trimmed.is_empty() && trimmed != t.summary {
                on_save(t.clone(), trimmed);
            }
        });
        {
            let commit = Rc::clone(&commit);
            save_sum_btn.connect_clicked(move |_| commit());
        }
        {
            let commit = Rc::clone(&commit);
            summary_entry.connect_activate(move |_| commit());
        }
        let dg_esc = display_group.clone();
        let eg_esc = editor_group.clone();
        let kc = EventControllerKey::new();
        kc.connect_key_pressed(move |_, key, _, _| {
            if key == gdk::Key::Escape {
                eg_esc.set_visible(false);
                dg_esc.set_visible(true);
                gtk4::glib::Propagation::Stop
            } else {
                gtk4::glib::Propagation::Proceed
            }
        });
        summary_entry.add_controller(kc);
    }

    left.append(&display_group);
    left.append(&editor_group);
    row.append(&left);

    // Column 2: Status (inline transition popover)
    let status_btn = Button::new();
    status_btn.add_css_class("flat");
    status_btn.set_size_request(125, -1);
    let sb = build_status_badge(&ticket.status);
    sb.set_halign(Align::Start);
    status_btn.set_child(Some(&sb));
    {
        let t = ticket.clone();
        let rt = runtime.clone();
        let svc = Arc::clone(service);
        let on_sel = Rc::clone(&callbacks.on_select);
        let on_status = Rc::clone(&callbacks.on_update_status);
        let active_pop: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        status_btn.connect_clicked(move |btn| {
            on_sel(t.id.clone());
            show_status_popover(
                btn,
                &t,
                &rt,
                &svc,
                Rc::clone(&on_status),
                Rc::clone(&active_pop),
            );
        });
    }
    row.append(&status_btn);

    // Column 3: Priority (inline popover)
    let priority_btn = Button::new();
    priority_btn.add_css_class("flat");
    priority_btn.set_size_request(56, -1);
    priority_btn.set_child(Some(&build_priority_badge(ticket.priority_name.as_deref())));
    {
        let t = ticket.clone();
        let prios = available_priorities.to_vec();
        let on_sel = Rc::clone(&callbacks.on_select);
        let on_prio = Rc::clone(&callbacks.on_update_priority);
        let active_pop: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        priority_btn.connect_clicked(move |btn| {
            on_sel(t.id.clone());
            show_priority_popover(btn, &t, &prios, Rc::clone(&on_prio), Rc::clone(&active_pop));
        });
    }
    row.append(&priority_btn);

    // Column 4: Story Points (inline popover)
    let pts_text = ticket
        .formatted_story_points()
        .unwrap_or_else(|| "–".to_string());
    let pts_btn = Button::with_label(&pts_text);
    pts_btn.add_css_class("flat");
    pts_btn.add_css_class("point-pill");
    pts_btn.add_css_class("point-pill-todo");
    pts_btn.set_size_request(52, -1);
    pts_btn.set_tooltip_text(Some("Edit story points"));
    {
        let t = ticket.clone();
        let on_sel = Rc::clone(&callbacks.on_select);
        let on_pts = Rc::clone(&callbacks.on_update_story_points);
        let active_pop: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        pts_btn.connect_clicked(move |btn| {
            on_sel(t.id.clone());
            show_points_popover(btn, &t, Rc::clone(&on_pts), Rc::clone(&active_pop));
        });
    }
    row.append(&pts_btn);

    // Column 5: Assignee (inline popover with remote assignable search)
    let assignee_btn = Button::new();
    assignee_btn.add_css_class("flat");
    assignee_btn.set_size_request(150, -1);
    let a_box = GtkBox::new(Orientation::Horizontal, 6);
    a_box.append(&build_avatar_widget(
        ticket.assignee.as_ref(),
        22,
        runtime,
        avatars,
    ));
    let a_lbl = Label::new(Some(
        ticket
            .assignee
            .as_ref()
            .map(|a| a.display_name.as_str())
            .unwrap_or("Unassigned"),
    ));
    a_lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
    a_lbl.set_halign(Align::Start);
    a_lbl.set_hexpand(true);
    if ticket.assignee.is_none() {
        a_lbl.add_css_class("dim-subtitle");
    }
    a_box.append(&a_lbl);
    assignee_btn.set_child(Some(&a_box));
    {
        let t = ticket.clone();
        let board_users = board_assignees.to_vec();
        let pk = project_key.to_string();
        let rt = runtime.clone();
        let svc = Arc::clone(service);
        let av = Rc::clone(avatars);
        let on_sel = Rc::clone(&callbacks.on_select);
        let on_assignee = Rc::clone(&callbacks.on_update_assignee);
        let active_pop: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        assignee_btn.connect_clicked(move |btn| {
            on_sel(t.id.clone());
            show_assignee_popover(
                btn,
                &t,
                &board_users,
                &pk,
                &rt,
                &svc,
                &av,
                Rc::clone(&on_assignee),
                Rc::clone(&active_pop),
            );
        });
    }
    row.append(&assignee_btn);

    // DragSource carrying ticket key for cross-sprint moves
    let drag = DragSource::new();
    drag.set_actions(gdk::DragAction::MOVE);
    let key_payload = format!("ticket-move:{}", ticket.key);
    drag.connect_prepare(move |_, _, _| {
        Some(gdk::ContentProvider::for_value(&key_payload.to_value()))
    });
    row.add_controller(drag);

    // Right-click context menu (Open in Tab, Open in Browser, Move to...)
    let other_dests: Vec<SectionDestination> = destinations
        .iter()
        .filter(|d| d.id != section_id)
        .cloned()
        .collect();
    let rclick = GestureClick::new();
    rclick.set_button(3);
    {
        let row_ref = row.clone();
        let t = ticket.clone();
        let win = window.clone();
        let on_open = Rc::clone(&callbacks.on_open_ticket);
        let on_move = Rc::clone(&callbacks.on_move_to_section);
        let active_pop: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        rclick.connect_released(move |_, _, x, y| {
            let box_menu = GtkBox::new(Orientation::Vertical, 2);
            box_menu.set_margin_top(4);
            box_menu.set_margin_bottom(4);
            box_menu.set_margin_start(4);
            box_menu.set_margin_end(4);

            let pop = Popover::new();
            pop.set_parent(&row_ref);
            pop.set_has_arrow(false);
            pop.set_pointing_to(Some(&gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
            pop.set_child(Some(&box_menu));

            let open_item = menu_btn("Open in Tab");
            {
                let p = pop.clone();
                let cb = Rc::clone(&on_open);
                let tk = t.clone();
                open_item.connect_clicked(move |_| {
                    p.popdown();
                    cb(tk.clone());
                });
            }
            box_menu.append(&open_item);

            if let Some(url) = browse_url.clone() {
                let web_item = menu_btn("Open in Browser");
                let p = pop.clone();
                let w = win.clone();
                web_item.connect_clicked(move |_| {
                    p.popdown();
                    open_external_url(Some(&w), &url, false);
                });
                box_menu.append(&web_item);
            }

            if !other_dests.is_empty() {
                box_menu.append(&Separator::new(Orientation::Horizontal));
                let hdr = Label::new(Some("Move to"));
                hdr.add_css_class("sidebar-section-header");
                hdr.set_halign(Align::Start);
                box_menu.append(&hdr);

                for dest in &other_dests {
                    let b = menu_btn(&dest.title);
                    let p = pop.clone();
                    let cb = Rc::clone(&on_move);
                    let key = t.key.clone();
                    let did = dest.id.clone();
                    b.connect_clicked(move |_| {
                        p.popdown();
                        cb(key.clone(), did.clone());
                    });
                    box_menu.append(&b);
                }
            }

            mount_popover(pop, &active_pop);
        });
    }
    row.add_controller(rclick);

    row
}

fn show_status_popover(
    anchor: &Button,
    ticket: &Ticket,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    on_select: Rc<dyn Fn(Ticket, JiraTransition)>,
    holder: Rc<RefCell<Option<Popover>>>,
) {
    let content = GtkBox::new(Orientation::Vertical, 4);
    content.set_margin_top(6);
    content.set_margin_bottom(6);
    content.set_margin_start(6);
    content.set_margin_end(6);
    content.set_size_request(200, -1);

    let loading_box = GtkBox::new(Orientation::Horizontal, 8);
    loading_box.append(&adw::Spinner::new());
    loading_box.append(&Label::new(Some("Loading transitions…")));
    content.append(&loading_box);

    let pop = Popover::new();
    pop.set_parent(anchor);
    pop.set_child(Some(&content));
    mount_popover(pop.clone(), &holder);

    let svc = Arc::clone(service);
    let key = ticket.key.clone();
    let t = ticket.clone();
    let content_done = content.clone();
    let pop_done = pop.clone();
    runtime.spawn_ui(
        async move { svc.fetch_transitions(key).await },
        move |res| {
            while let Some(c) = content_done.first_child() {
                content_done.remove(&c);
            }
            match res {
                Ok(transitions) if !transitions.is_empty() => {
                    for tr in transitions {
                        let btn = Button::new();
                        btn.add_css_class("flat");
                        let hbox = GtkBox::new(Orientation::Horizontal, 8);
                        hbox.append(&build_status_badge(&tr.to_status));
                        if tr.requires_prompt() {
                            let dots = Label::new(Some("…"));
                            dots.add_css_class("dim-subtitle");
                            hbox.append(&dots);
                        }
                        if tr.to_status.name.eq_ignore_ascii_case(&t.status.name) {
                            let chk = Label::new(Some("✓"));
                            chk.set_hexpand(true);
                            chk.set_halign(Align::End);
                            hbox.append(&chk);
                        }
                        btn.set_child(Some(&hbox));
                        let p = pop_done.clone();
                        let cb = Rc::clone(&on_select);
                        let tk = t.clone();
                        btn.connect_clicked(move |_| {
                            p.popdown();
                            cb(tk.clone(), tr.clone());
                        });
                        content_done.append(&btn);
                    }
                }
                Ok(_) => {
                    let lbl = Label::new(Some("No transitions available"));
                    lbl.add_css_class("dim-subtitle");
                    content_done.append(&lbl);
                }
                Err(e) => {
                    let lbl = Label::new(Some(&e.to_string()));
                    lbl.add_css_class("error");
                    lbl.set_wrap(true);
                    content_done.append(&lbl);
                }
            }
        },
    );
}

fn show_priority_popover(
    anchor: &Button,
    ticket: &Ticket,
    priorities: &[JiraPriorityOption],
    on_select: Rc<dyn Fn(Ticket, JiraPriorityOption)>,
    holder: Rc<RefCell<Option<Popover>>>,
) {
    let content = GtkBox::new(Orientation::Vertical, 2);
    content.set_margin_top(6);
    content.set_margin_bottom(6);
    content.set_margin_start(6);
    content.set_margin_end(6);

    let pop = Popover::new();
    pop.set_parent(anchor);
    pop.set_child(Some(&content));

    for prio in priorities {
        let btn = Button::new();
        btn.add_css_class("flat");
        let hbox = GtkBox::new(Orientation::Horizontal, 8);
        hbox.append(&build_priority_badge(Some(&prio.name)));
        let lbl = Label::new(Some(&prio.name));
        lbl.set_halign(Align::Start);
        lbl.set_hexpand(true);
        hbox.append(&lbl);
        if ticket
            .priority_name
            .as_deref()
            .map(|p| p.eq_ignore_ascii_case(&prio.name))
            .unwrap_or(false)
        {
            hbox.append(&Label::new(Some("✓")));
        }
        btn.set_child(Some(&hbox));
        let p = pop.clone();
        let cb = Rc::clone(&on_select);
        let tk = ticket.clone();
        let pr = prio.clone();
        btn.connect_clicked(move |_| {
            p.popdown();
            cb(tk.clone(), pr.clone());
        });
        content.append(&btn);
    }

    mount_popover(pop, &holder);
}

fn show_points_popover(
    anchor: &Button,
    ticket: &Ticket,
    on_save: Rc<dyn Fn(Ticket, Option<f64>)>,
    holder: Rc<RefCell<Option<Popover>>>,
) {
    let content = GtkBox::new(Orientation::Vertical, 8);
    content.set_margin_top(8);
    content.set_margin_bottom(8);
    content.set_margin_start(8);
    content.set_margin_end(8);

    let pop = Popover::new();
    pop.set_parent(anchor);
    pop.set_child(Some(&content));

    let presets = GtkBox::new(Orientation::Horizontal, 4);
    for val in [1.0, 2.0, 3.0, 5.0, 8.0, 13.0] {
        let b = Button::with_label(&format_story_points(val));
        b.add_css_class("flat");
        let p = pop.clone();
        let cb = Rc::clone(&on_save);
        let tk = ticket.clone();
        b.connect_clicked(move |_| {
            p.popdown();
            cb(tk.clone(), Some(val));
        });
        presets.append(&b);
    }
    content.append(&presets);

    let row = GtkBox::new(Orientation::Horizontal, 6);
    let entry = Entry::new();
    entry.set_width_chars(8);
    entry.set_placeholder_text(Some("Points"));
    if let Some(pts) = ticket.story_points {
        entry.set_text(&format_story_points(pts));
    }
    let save_btn = Button::with_label("Set");
    save_btn.add_css_class("suggested-action");
    let clear_btn = Button::with_label("Clear");
    row.append(&entry);
    row.append(&save_btn);
    row.append(&clear_btn);
    content.append(&row);

    {
        let p = pop.clone();
        let cb = Rc::clone(&on_save);
        let tk = ticket.clone();
        let e = entry.clone();
        let commit = Rc::new(move || {
            let trimmed = e.text().trim().replace(',', ".");
            if trimmed.is_empty() {
                p.popdown();
                cb(tk.clone(), None);
            } else if let Ok(v) = trimmed.parse::<f64>() {
                p.popdown();
                cb(tk.clone(), Some(v));
            }
        });
        {
            let commit = Rc::clone(&commit);
            save_btn.connect_clicked(move |_| commit());
        }
        {
            let commit = Rc::clone(&commit);
            entry.connect_activate(move |_| commit());
        }
    }
    {
        let p = pop.clone();
        let cb = Rc::clone(&on_save);
        let tk = ticket.clone();
        clear_btn.connect_clicked(move |_| {
            p.popdown();
            cb(tk.clone(), None);
        });
    }

    mount_popover(pop, &holder);
}

#[allow(clippy::too_many_arguments)]
fn show_assignee_popover(
    anchor: &Button,
    ticket: &Ticket,
    board_assignees: &[Assignee],
    project_key: &str,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    on_select: Rc<dyn Fn(Ticket, Option<Assignee>)>,
    holder: Rc<RefCell<Option<Popover>>>,
) {
    let content = GtkBox::new(Orientation::Vertical, 6);
    content.set_margin_top(8);
    content.set_margin_bottom(8);
    content.set_margin_start(8);
    content.set_margin_end(8);
    content.set_size_request(240, -1);

    let search = SearchEntry::new();
    search.set_placeholder_text(Some("Search assignable users…"));
    content.append(&search);

    let list_box = GtkBox::new(Orientation::Vertical, 2);
    content.append(&list_box);

    let pop = Popover::new();
    pop.set_parent(anchor);
    pop.set_child(Some(&content));

    let populate = {
        let list_box = list_box.clone();
        let pop = pop.clone();
        let t = ticket.clone();
        let rt = runtime.clone();
        let av = Rc::clone(avatars);
        let on_select = Rc::clone(&on_select);
        Rc::new(move |users: &[Assignee]| {
            while let Some(c) = list_box.first_child() {
                list_box.remove(&c);
            }
            // Unassigned option
            let un_btn = Button::new();
            un_btn.add_css_class("flat");
            let un_row = GtkBox::new(Orientation::Horizontal, 8);
            un_row.append(&build_avatar_widget(None, 20, &rt, &av));
            let un_lbl = Label::new(Some("Unassigned"));
            un_lbl.set_halign(Align::Start);
            un_lbl.set_hexpand(true);
            un_row.append(&un_lbl);
            un_btn.set_child(Some(&un_row));
            {
                let p = pop.clone();
                let cb = Rc::clone(&on_select);
                let tk = t.clone();
                un_btn.connect_clicked(move |_| {
                    p.popdown();
                    cb(tk.clone(), None);
                });
            }
            list_box.append(&un_btn);

            for user in users.iter().take(10) {
                let btn = Button::new();
                btn.add_css_class("flat");
                let hbox = GtkBox::new(Orientation::Horizontal, 8);
                hbox.append(&build_avatar_widget(Some(user), 20, &rt, &av));
                let lbl = Label::new(Some(&user.display_name));
                lbl.set_halign(Align::Start);
                lbl.set_hexpand(true);
                lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                hbox.append(&lbl);
                btn.set_child(Some(&hbox));
                let p = pop.clone();
                let cb = Rc::clone(&on_select);
                let tk = t.clone();
                let u = user.clone();
                btn.connect_clicked(move |_| {
                    p.popdown();
                    cb(tk.clone(), Some(u.clone()));
                });
                list_box.append(&btn);
            }
        })
    };

    populate(board_assignees);

    let search_task: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));
    {
        let local_users = board_assignees.to_vec();
        let pk = project_key.to_string();
        let rt = runtime.clone();
        let svc = Arc::clone(service);
        let populate = Rc::clone(&populate);
        let task_ref = Rc::clone(&search_task);
        search.connect_search_changed(move |entry| {
            if let Some(prev) = task_ref.borrow_mut().take() {
                prev.cancel();
            }
            let q = entry.text().trim().to_string();
            let q_lower = q.to_lowercase();
            let filtered: Vec<Assignee> = local_users
                .iter()
                .filter(|u| {
                    q_lower.is_empty() || u.display_name.to_lowercase().contains(&q_lower)
                })
                .cloned()
                .collect();
            populate(&filtered);

            if q.len() >= 2 {
                let svc = Arc::clone(&svc);
                let pk = pk.clone();
                let pop_done = Rc::clone(&populate);
                let handle = rt.spawn_debounced_ui(
                    220,
                    move || async move { svc.search_assignable_users(pk, q, 10).await },
                    move |res| {
                        if let Ok(remote) = res {
                            if !remote.is_empty() {
                                pop_done(&remote);
                            }
                        }
                    },
                );
                *task_ref.borrow_mut() = Some(handle);
            }
        });
    }

    mount_popover(pop, &holder);
}

fn mount_popover(pop: Popover, holder: &Rc<RefCell<Option<Popover>>>) {
    if let Some(old) = holder.borrow_mut().replace(pop.clone()) {
        old.unparent();
    }
    let holder_clone = Rc::clone(holder);
    pop.connect_closed(move |p| {
        p.unparent();
        let _ = holder_clone.borrow_mut().take();
    });
    pop.popup();
}

fn menu_btn(label: &str) -> Button {
    let btn = Button::with_label(label);
    btn.add_css_class("flat");
    if let Some(c) = btn.child() {
        c.set_halign(Align::Start);
    }
    btn
}
