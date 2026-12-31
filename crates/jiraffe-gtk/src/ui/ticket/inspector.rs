use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use chrono::{DateTime, Local};
use gtk4::gdk;
use gtk4::glib;
use gtk4::prelude::*;
use gtk4::{
    Align, Box as GtkBox, Button, Calendar, CheckButton, DragSource, DropTarget, Entry, Expander,
    FlowBox, Label, Orientation, Popover, SearchEntry, Separator,
};

use jiraffe_core::models::{
    format_iso_date_display, format_story_points, Assignee, DynamicFieldEditKind,
    DynamicFieldOption, DynamicFieldUpdatePayload, DynamicFieldValue, DynamicIssueField,
    JiraPriorityOption, JiraTransition, PullRequestStatus, Sprint, TicketDetail,
};
use jiraffe_core::state::{
    InspectorFieldDescriptor, INSPECTOR_ASSIGNEE, INSPECTOR_LABELS, INSPECTOR_PRIORITY,
    INSPECTOR_REPORTER, INSPECTOR_STORY_POINTS,
};

use crate::runtime::{AppRuntime, TaskHandle};
use crate::service::CoreService;
use crate::state::AppState;
use crate::ui::icons::{
    build_avatar_widget, build_priority_badge, build_status_badge, open_external_url, AvatarCache,
};

#[derive(Clone)]
pub struct InspectorCallbacks {
    pub on_transition: Rc<dyn Fn(JiraTransition)>,
    pub on_update_priority: Rc<dyn Fn(JiraPriorityOption)>,
    pub on_update_story_points: Rc<dyn Fn(Option<f64>)>,
    pub on_update_assignee: Rc<dyn Fn(Option<Assignee>)>,
    pub on_update_reporter: Rc<dyn Fn(Option<Assignee>)>,
    pub on_update_labels: Rc<dyn Fn(Vec<String>)>,
    pub on_update_dynamic_field: Rc<dyn Fn(String, DynamicFieldUpdatePayload)>,
    pub on_pin_field: Rc<dyn Fn(String, Vec<InspectorFieldDescriptor>)>,
    pub on_unpin_field: Rc<dyn Fn(String, Vec<InspectorFieldDescriptor>)>,
    pub on_move_pinned_field: Rc<dyn Fn(String, String, Vec<InspectorFieldDescriptor>)>,
    pub on_reset_layout: Rc<dyn Fn()>,
}

#[allow(clippy::too_many_arguments)]
pub fn build_inspector_column(
    window: &adw::ApplicationWindow,
    ticket_key: &str,
    detail: Option<&TicketDetail>,
    updating_fields: &HashSet<String>,
    state: &AppState,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    callbacks: &InspectorCallbacks,
    scroll_targets: &mut HashMap<String, gtk4::Widget>,
) -> GtkBox {
    let col = GtkBox::new(Orientation::Vertical, 12);
    col.set_size_request(310, -1);

    let Some(detail) = detail else {
        let card = GtkBox::new(Orientation::Vertical, 8);
        card.add_css_class("detail-card");
        card.append(&Label::new(Some("Loading details…")));
        col.append(&card);
        return col;
    };

    // 1. Status Card
    let status_card = GtkBox::new(Orientation::Vertical, 8);
    status_card.add_css_class("detail-card");
    let st_hdr = Label::new(Some("Status"));
    st_hdr.add_css_class("detail-card-title");
    st_hdr.set_halign(Align::Start);
    status_card.append(&st_hdr);

    let status_btn = Button::new();
    let st_inner = GtkBox::new(Orientation::Horizontal, 8);
    st_inner.append(&build_status_badge(&detail.status));
    let sp = GtkBox::new(Orientation::Horizontal, 0);
    sp.set_hexpand(true);
    st_inner.append(&sp);
    if updating_fields.contains("status") {
        st_inner.append(&adw::Spinner::new());
    } else {
        st_inner.append(&Label::new(Some("▾")));
    }
    status_btn.set_child(Some(&st_inner));
    {
        let key = ticket_key.to_string();
        let current_name = detail.status.name.clone();
        let rt = runtime.clone();
        let svc = Arc::clone(service);
        let on_tr = Rc::clone(&callbacks.on_transition);
        let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        status_btn.connect_clicked(move |btn| {
            let content = GtkBox::new(Orientation::Vertical, 4);
            content.set_margin_top(6);
            content.set_margin_bottom(6);
            content.set_margin_start(6);
            content.set_margin_end(6);
            content.set_size_request(220, -1);
            let loading = GtkBox::new(Orientation::Horizontal, 8);
            loading.append(&adw::Spinner::new());
            loading.append(&Label::new(Some("Loading transitions…")));
            content.append(&loading);

            let pop = Popover::new();
            pop.set_parent(btn);
            pop.set_child(Some(&content));
            mount_popover(pop.clone(), &holder);

            let svc = Arc::clone(&svc);
            let key_req = key.clone();
            let cur = current_name.clone();
            let cb = Rc::clone(&on_tr);
            let content_done = content.clone();
            let pop_done = pop.clone();
            rt.spawn_ui(
                async move { svc.fetch_transitions(key_req).await },
                move |res| {
                    while let Some(c) = content_done.first_child() {
                        content_done.remove(&c);
                    }
                    match res {
                        Ok(transitions) => {
                            for tr in transitions {
                                let b = Button::new();
                                b.add_css_class("flat");
                                let row = GtkBox::new(Orientation::Horizontal, 8);
                                row.append(&build_status_badge(&tr.to_status));
                                if tr.requires_prompt() {
                                    let dots = Label::new(Some("…"));
                                    dots.add_css_class("dim-subtitle");
                                    row.append(&dots);
                                }
                                if tr.to_status.name.eq_ignore_ascii_case(&cur) {
                                    let chk = Label::new(Some("✓"));
                                    chk.set_hexpand(true);
                                    chk.set_halign(Align::End);
                                    row.append(&chk);
                                }
                                b.set_child(Some(&row));
                                let p = pop_done.clone();
                                let on_t = Rc::clone(&cb);
                                b.connect_clicked(move |_| {
                                    p.popdown();
                                    on_t(tr.clone());
                                });
                                content_done.append(&b);
                            }
                        }
                        Err(e) => {
                            let err = Label::new(Some(&e.to_string()));
                            err.add_css_class("error");
                            err.set_wrap(true);
                            content_done.append(&err);
                        }
                    }
                },
            );
        });
    }
    status_card.append(&status_btn);
    col.append(&status_card);

    // 2. Partitioned Details Card (Pinned + Other Populated + More Empty)
    let all_descriptors = build_descriptors(detail);
    let partitioned = state.inspector_layout.partition(&all_descriptors);
    let dynamic_map: HashMap<&str, &DynamicIssueField> = detail
        .dynamic_fields
        .iter()
        .map(|f| (f.id.as_str(), f))
        .collect();
    let board_assignees: Vec<Assignee> = state
        .available_assignees()
        .into_iter()
        .map(|a| a.assignee)
        .collect();
    let available_sprints = state.available_sprints();
    let project_key = state.board_project_key();

    let details_card = GtkBox::new(Orientation::Vertical, 8);
    details_card.add_css_class("detail-card");

    let det_hdr = GtkBox::new(Orientation::Horizontal, 8);
    let det_lbl = Label::new(Some("Details"));
    det_lbl.add_css_class("detail-card-title");
    det_lbl.set_halign(Align::Start);
    det_lbl.set_hexpand(true);
    det_hdr.append(&det_lbl);

    if state.inspector_layout.has_customized_layout {
        let reset_btn = Button::with_label("Reset Layout");
        reset_btn.add_css_class("flat");
        let on_reset = Rc::clone(&callbacks.on_reset_layout);
        reset_btn.connect_clicked(move |_| on_reset());
        det_hdr.append(&reset_btn);
    }
    details_card.append(&det_hdr);

    // Pinned fields (draggable to reorder + unpin button)
    for desc in &partitioned.pinned {
        let row = build_inspector_row(
            desc,
            true,
            detail,
            dynamic_map.get(desc.id.as_str()).copied(),
            updating_fields.contains(&desc.id),
            &all_descriptors,
            &state.available_priorities,
            &board_assignees,
            &available_sprints,
            &project_key,
            runtime,
            service,
            avatars,
            callbacks,
        );
        details_card.append(&row);
    }

    // Other populated fields (with pin button)
    if !partitioned.other_populated.is_empty() {
        details_card.append(&Separator::new(Orientation::Horizontal));
        let other_lbl = Label::new(Some("Other Fields"));
        other_lbl.add_css_class("dim-subtitle");
        other_lbl.set_halign(Align::Start);
        details_card.append(&other_lbl);

        for desc in &partitioned.other_populated {
            let row = build_inspector_row(
                desc,
                false,
                detail,
                dynamic_map.get(desc.id.as_str()).copied(),
                updating_fields.contains(&desc.id),
                &all_descriptors,
                &state.available_priorities,
                &board_assignees,
                &available_sprints,
                &project_key,
                runtime,
                service,
                avatars,
                callbacks,
            );
            details_card.append(&row);
        }
    }

    // More empty fields (collapsible expander)
    if !partitioned.more_empty.is_empty() {
        details_card.append(&Separator::new(Orientation::Horizontal));
        let exp = Expander::new(Some(&format!(
            "More Fields ({})",
            partitioned.more_empty.len()
        )));
        let more_box = GtkBox::new(Orientation::Vertical, 4);
        for desc in &partitioned.more_empty {
            let row = build_inspector_row(
                desc,
                false,
                detail,
                dynamic_map.get(desc.id.as_str()).copied(),
                updating_fields.contains(&desc.id),
                &all_descriptors,
                &state.available_priorities,
                &board_assignees,
                &available_sprints,
                &project_key,
                runtime,
                service,
                avatars,
                callbacks,
            );
            more_box.append(&row);
        }
        exp.set_child(Some(&more_box));
        details_card.append(&exp);
    }

    col.append(&details_card);

    // 3. Development Pull Requests Card
    if !detail.pull_requests.is_empty() {
        let dev_card = GtkBox::new(Orientation::Vertical, 8);
        dev_card.add_css_class("detail-card");
        scroll_targets.insert("development-section".to_string(), dev_card.clone().upcast());

        let title = Label::new(Some(&format!(
            "Development ({} PR{})",
            detail.pull_requests.len(),
            if detail.pull_requests.len() == 1 {
                ""
            } else {
                "s"
            }
        )));
        title.add_css_class("detail-card-title");
        title.set_halign(Align::Start);
        dev_card.append(&title);

        for pr in &detail.pull_requests {
            let btn = Button::new();
            btn.add_css_class("flat");
            let vbox = GtkBox::new(Orientation::Vertical, 3);

            let top = GtkBox::new(Orientation::Horizontal, 6);
            let badge = Label::new(Some(pr.status.display_label()));
            badge.add_css_class("status-badge");
            match pr.status {
                PullRequestStatus::Open => badge.add_css_class("status-badge-progress"),
                PullRequestStatus::Merged => badge.add_css_class("status-badge-done"),
                PullRequestStatus::Declined => badge.add_css_class("status-badge-blocked"),
                PullRequestStatus::Unknown => badge.add_css_class("status-badge-todo"),
            }
            top.append(&badge);

            let id_lbl = Label::new(Some(&pr.id));
            id_lbl.add_css_class("mono-key");
            top.append(&id_lbl);

            if pr.total_reviewer_count > 0 {
                let rev = Label::new(Some(&format!(
                    "✓ {}/{}",
                    pr.approved_reviewer_count, pr.total_reviewer_count
                )));
                rev.add_css_class("dim-subtitle");
                rev.set_hexpand(true);
                rev.set_halign(Align::End);
                top.append(&rev);
            }
            vbox.append(&top);

            let pr_title = Label::new(Some(&pr.title));
            pr_title.set_halign(Align::Start);
            pr_title.set_ellipsize(gtk4::pango::EllipsizeMode::End);
            vbox.append(&pr_title);

            if let Some(branch) = pr.source_branch.as_deref() {
                let br = Label::new(Some(branch));
                br.add_css_class("dim-subtitle");
                br.set_halign(Align::Start);
                br.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                vbox.append(&br);
            }

            btn.set_child(Some(&vbox));
            let win = window.clone();
            let url = pr.url.clone();
            btn.connect_clicked(move |_| open_external_url(Some(&win), &url, false));
            dev_card.append(&btn);
        }
        col.append(&dev_card);
    }

    // 4. Metadata timestamps
    let meta = GtkBox::new(Orientation::Vertical, 3);
    meta.set_margin_start(4);
    if let Some(ms) = detail.created_ms {
        if let Some(dt) = DateTime::from_timestamp_millis(ms) {
            let lbl = Label::new(Some(&format!(
                "Created {}",
                dt.with_timezone(&Local).format("%b %-d, %Y %H:%M")
            )));
            lbl.add_css_class("dim-subtitle");
            lbl.set_halign(Align::Start);
            meta.append(&lbl);
        }
    }
    if let Some(ms) = detail.updated_ms {
        if let Some(dt) = DateTime::from_timestamp_millis(ms) {
            let lbl = Label::new(Some(&format!(
                "Updated {}",
                dt.with_timezone(&Local).format("%b %-d, %Y %H:%M")
            )));
            lbl.add_css_class("dim-subtitle");
            lbl.set_halign(Align::Start);
            meta.append(&lbl);
        }
    }
    col.append(&meta);

    col
}

fn build_descriptors(detail: &TicketDetail) -> Vec<InspectorFieldDescriptor> {
    let mut descs = vec![
        InspectorFieldDescriptor {
            id: INSPECTOR_PRIORITY.into(),
            name: "Priority".into(),
            has_value: detail.priority_name.is_some(),
            is_sprint_field: false,
        },
        InspectorFieldDescriptor {
            id: INSPECTOR_ASSIGNEE.into(),
            name: "Assignee".into(),
            has_value: detail.assignee.is_some(),
            is_sprint_field: false,
        },
        InspectorFieldDescriptor {
            id: INSPECTOR_REPORTER.into(),
            name: "Reporter".into(),
            has_value: detail.reporter.is_some(),
            is_sprint_field: false,
        },
        InspectorFieldDescriptor {
            id: INSPECTOR_STORY_POINTS.into(),
            name: "Story Points".into(),
            has_value: detail.story_points.is_some(),
            is_sprint_field: false,
        },
        InspectorFieldDescriptor {
            id: INSPECTOR_LABELS.into(),
            name: "Labels".into(),
            has_value: !detail.labels.is_empty(),
            is_sprint_field: false,
        },
    ];

    for f in &detail.dynamic_fields {
        if f.is_rich_text_field
            || matches!(f.value, Some(DynamicFieldValue::RichText { .. }))
        {
            continue;
        }
        descs.push(InspectorFieldDescriptor {
            id: f.id.clone(),
            name: f.name.clone(),
            has_value: f.has_value(),
            is_sprint_field: f.is_sprint_field,
        });
    }
    descs
}

#[allow(clippy::too_many_arguments)]
fn build_inspector_row(
    desc: &InspectorFieldDescriptor,
    is_pinned: bool,
    detail: &TicketDetail,
    dynamic_field: Option<&DynamicIssueField>,
    is_updating: bool,
    all_descriptors: &[InspectorFieldDescriptor],
    available_priorities: &[JiraPriorityOption],
    board_assignees: &[Assignee],
    available_sprints: &[Sprint],
    project_key: &str,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    callbacks: &InspectorCallbacks,
) -> GtkBox {
    let row = GtkBox::new(Orientation::Vertical, 4);
    row.add_css_class("inspector-field-row");

    let header = GtkBox::new(Orientation::Horizontal, 4);
    let name_lbl = Label::new(Some(&desc.name));
    name_lbl.add_css_class("dim-subtitle");
    name_lbl.set_halign(Align::Start);
    name_lbl.set_hexpand(true);
    header.append(&name_lbl);

    if is_updating {
        header.append(&adw::Spinner::new());
    }

    let pin_btn = Button::from_icon_name(if is_pinned {
        "view-pin-symbolic"
    } else {
        "list-add-symbolic"
    });
    pin_btn.add_css_class("flat");
    pin_btn.set_tooltip_text(Some(if is_pinned {
        "Unpin field"
    } else {
        "Pin field to top section"
    }));
    {
        let fid = desc.id.clone();
        let all_d = all_descriptors.to_vec();
        let cb = if is_pinned {
            Rc::clone(&callbacks.on_unpin_field)
        } else {
            Rc::clone(&callbacks.on_pin_field)
        };
        pin_btn.connect_clicked(move |_| cb(fid.clone(), all_d.clone()));
    }
    header.append(&pin_btn);
    row.append(&header);

    // Value / Editor widget
    match desc.id.as_str() {
        INSPECTOR_PRIORITY => {
            let btn = Button::new();
            btn.add_css_class("flat");
            let h = GtkBox::new(Orientation::Horizontal, 6);
            h.append(&build_priority_badge(detail.priority_name.as_deref()));
            let lbl = Label::new(Some(detail.priority_name.as_deref().unwrap_or("None")));
            lbl.set_halign(Align::Start);
            lbl.set_hexpand(true);
            h.append(&lbl);
            btn.set_child(Some(&h));
            let prios = available_priorities.to_vec();
            let on_prio = Rc::clone(&callbacks.on_update_priority);
            let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
            btn.connect_clicked(move |b| {
                let box_p = GtkBox::new(Orientation::Vertical, 2);
                box_p.set_margin_top(6);
                box_p.set_margin_bottom(6);
                box_p.set_margin_start(6);
                box_p.set_margin_end(6);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_p));
                for p_opt in &prios {
                    let ib = Button::with_label(&p_opt.name);
                    ib.add_css_class("flat");
                    let p2 = pop.clone();
                    let cb = Rc::clone(&on_prio);
                    let pr = p_opt.clone();
                    ib.connect_clicked(move |_| {
                        p2.popdown();
                        cb(pr.clone());
                    });
                    box_p.append(&ib);
                }
                mount_popover(pop, &holder);
            });
            row.append(&btn);
        }
        INSPECTOR_ASSIGNEE | INSPECTOR_REPORTER => {
            let is_assignee = desc.id == INSPECTOR_ASSIGNEE;
            let user = if is_assignee {
                detail.assignee.as_ref()
            } else {
                detail.reporter.as_ref()
            };
            let btn = Button::new();
            btn.add_css_class("flat");
            let h = GtkBox::new(Orientation::Horizontal, 8);
            h.append(&build_avatar_widget(user, 22, runtime, avatars));
            let lbl = Label::new(Some(
                user.map(|u| u.display_name.as_str()).unwrap_or("Unassigned"),
            ));
            lbl.set_halign(Align::Start);
            lbl.set_hexpand(true);
            lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
            h.append(&lbl);
            btn.set_child(Some(&h));

            let on_pick = if is_assignee {
                Rc::clone(&callbacks.on_update_assignee)
            } else {
                Rc::clone(&callbacks.on_update_reporter)
            };
            attach_user_picker(
                &btn,
                board_assignees.to_vec(),
                project_key.to_string(),
                runtime.clone(),
                Arc::clone(service),
                Rc::clone(avatars),
                on_pick,
            );
            row.append(&btn);
        }
        INSPECTOR_STORY_POINTS => {
            let txt = detail
                .story_points
                .map(format_story_points)
                .unwrap_or_else(|| "None".into());
            let btn = Button::with_label(&txt);
            btn.add_css_class("flat");
            if let Some(c) = btn.child() {
                c.set_halign(Align::Start);
            }
            let current_pts = detail.story_points;
            let on_pts = Rc::clone(&callbacks.on_update_story_points);
            let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
            btn.connect_clicked(move |b| {
                let box_p = GtkBox::new(Orientation::Vertical, 6);
                box_p.set_margin_top(8);
                box_p.set_margin_bottom(8);
                box_p.set_margin_start(8);
                box_p.set_margin_end(8);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_p));
                let entry = Entry::new();
                entry.set_placeholder_text(Some("Points"));
                if let Some(v) = current_pts {
                    entry.set_text(&format_story_points(v));
                }
                let r = GtkBox::new(Orientation::Horizontal, 6);
                let set_b = Button::with_label("Set");
                set_b.add_css_class("suggested-action");
                let clr_b = Button::with_label("Clear");
                r.append(&entry);
                r.append(&set_b);
                r.append(&clr_b);
                box_p.append(&r);

                let e2 = entry.clone();
                let p2 = pop.clone();
                let cb = Rc::clone(&on_pts);
                let commit = Rc::new(move || {
                    let t = e2.text().trim().replace(',', ".");
                    p2.popdown();
                    if t.is_empty() {
                        cb(None);
                    } else if let Ok(n) = t.parse::<f64>() {
                        cb(Some(n));
                    }
                });
                {
                    let c = Rc::clone(&commit);
                    set_b.connect_clicked(move |_| c());
                }
                {
                    let c = Rc::clone(&commit);
                    entry.connect_activate(move |_| c());
                }
                {
                    let p3 = pop.clone();
                    let cb3 = Rc::clone(&on_pts);
                    clr_b.connect_clicked(move |_| {
                        p3.popdown();
                        cb3(None);
                    });
                }
                mount_popover(pop, &holder);
            });
            row.append(&btn);
        }
        INSPECTOR_LABELS => {
            let flow = FlowBox::new();
            flow.set_selection_mode(gtk4::SelectionMode::None);
            flow.set_row_spacing(4);
            flow.set_column_spacing(4);
            for label_txt in &detail.labels {
                let chip = GtkBox::new(Orientation::Horizontal, 4);
                chip.add_css_class("tag-chip");
                chip.append(&Label::new(Some(label_txt)));
                let rm = Button::with_label("×");
                rm.add_css_class("flat");
                let mut next = detail.labels.clone();
                next.retain(|l| l != label_txt);
                let on_upd = Rc::clone(&callbacks.on_update_labels);
                rm.connect_clicked(move |_| on_upd(next.clone()));
                chip.append(&rm);
                flow.append(&chip);
            }
            let add_btn = Button::with_label("+ Label");
            add_btn.add_css_class("flat");
            {
                let existing = detail.labels.clone();
                let rt = runtime.clone();
                let svc = Arc::clone(service);
                let on_upd = Rc::clone(&callbacks.on_update_labels);
                let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
                add_btn.connect_clicked(move |b| {
                    let box_l = GtkBox::new(Orientation::Vertical, 6);
                    box_l.set_margin_top(8);
                    box_l.set_margin_bottom(8);
                    box_l.set_margin_start(8);
                    box_l.set_margin_end(8);
                    box_l.set_size_request(220, -1);

                    let entry = SearchEntry::new();
                    entry.set_placeholder_text(Some("Add or search label…"));
                    box_l.append(&entry);

                    let suggestions_box = GtkBox::new(Orientation::Vertical, 2);
                    box_l.append(&suggestions_box);

                    let pop = Popover::new();
                    pop.set_parent(b);
                    pop.set_child(Some(&box_l));

                    let add_label = {
                        let ex = existing.clone();
                        let on_u = Rc::clone(&on_upd);
                        let p2 = pop.clone();
                        Rc::new(move |val: String| {
                            let clean = val.trim().replace(' ', "-");
                            if !clean.is_empty() && !ex.iter().any(|l| l == &clean) {
                                let mut next = ex.clone();
                                next.push(clean);
                                p2.popdown();
                                on_u(next);
                            }
                        })
                    };
                    {
                        let al = Rc::clone(&add_label);
                        entry.connect_activate(move |e| al(e.text().to_string()));
                    }
                    {
                        let rt = rt.clone();
                        let svc = Arc::clone(&svc);
                        let sb = suggestions_box.clone();
                        let al = Rc::clone(&add_label);
                        let task: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));
                        entry.connect_search_changed(move |e| {
                            if let Some(prev) = task.borrow_mut().take() {
                                prev.cancel();
                            }
                            let q = e.text().trim().to_string();
                            let svc = Arc::clone(&svc);
                            let sb_done = sb.clone();
                            let al_done = Rc::clone(&al);
                            let h = rt.spawn_debounced_ui(
                                180,
                                move || async move { svc.search_labels(q).await },
                                move |res| {
                                    while let Some(c) = sb_done.first_child() {
                                        sb_done.remove(&c);
                                    }
                                    if let Ok(list) = res {
                                        for item in list.into_iter().take(6) {
                                            let ib = Button::with_label(&item);
                                            ib.add_css_class("flat");
                                            let al_i = Rc::clone(&al_done);
                                            ib.connect_clicked(move |_| al_i(item.clone()));
                                            sb_done.append(&ib);
                                        }
                                    }
                                },
                            );
                            *task.borrow_mut() = Some(h);
                        });
                    }
                    mount_popover(pop, &holder);
                });
            }
            flow.append(&add_btn);
            row.append(&flow);
        }
        _ => {
            if let Some(df) = dynamic_field {
                row.append(&build_dynamic_field_control(
                    df,
                    board_assignees,
                    available_sprints,
                    project_key,
                    runtime,
                    service,
                    avatars,
                    Rc::clone(&callbacks.on_update_dynamic_field),
                ));
            }
        }
    }

    // Drag-to-reorder pinned inspector fields
    if is_pinned {
        let drag = DragSource::new();
        drag.set_actions(gdk::DragAction::MOVE);
        let payload = format!("inspector-field:{}", desc.id);
        drag.connect_prepare(move |_, _, _| {
            Some(gdk::ContentProvider::for_value(&payload.to_value()))
        });
        row.add_controller(drag);

        let drop = DropTarget::new(glib::Type::STRING, gdk::DragAction::MOVE);
        let r_enter = row.clone();
        drop.connect_enter(move |_, _, _| {
            r_enter.add_css_class("inspector-field-drop");
            gdk::DragAction::MOVE
        });
        let r_leave = row.clone();
        drop.connect_leave(move |_| {
            r_leave.remove_css_class("inspector-field-drop");
        });
        let r_drop = row.clone();
        let target_id = desc.id.clone();
        let all_d = all_descriptors.to_vec();
        let on_move = Rc::clone(&callbacks.on_move_pinned_field);
        drop.connect_drop(move |_, value, _, _| {
            r_drop.remove_css_class("inspector-field-drop");
            if let Ok(raw) = value.get::<String>() {
                if let Some(src_id) = raw.strip_prefix("inspector-field:") {
                    if src_id != target_id {
                        on_move(src_id.to_string(), target_id.clone(), all_d.clone());
                        return true;
                    }
                }
            }
            false
        });
        row.add_controller(drop);
    }

    row
}

#[allow(clippy::too_many_arguments)]
fn build_dynamic_field_control(
    field: &DynamicIssueField,
    board_assignees: &[Assignee],
    available_sprints: &[Sprint],
    project_key: &str,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    on_update: Rc<dyn Fn(String, DynamicFieldUpdatePayload)>,
) -> gtk4::Widget {
    let display_text = match &field.value {
        Some(DynamicFieldValue::Text { value }) => value.clone(),
        Some(DynamicFieldValue::Tags { values }) => values.join(", "),
        Some(DynamicFieldValue::Date { iso }) => format_iso_date_display(iso),
        Some(DynamicFieldValue::User { user }) => user.display_name.clone(),
        _ => "None".to_string(),
    };

    if !field.is_editable() {
        let lbl = Label::new(Some(&display_text));
        lbl.set_halign(Align::Start);
        lbl.set_wrap(true);
        if field.value.is_none() {
            lbl.add_css_class("dim-subtitle");
        }
        return lbl.upcast();
    }

    let btn = Button::with_label(&display_text);
    btn.add_css_class("flat");
    if let Some(c) = btn.child() {
        c.set_halign(Align::Start);
    }
    if field.value.is_none() {
        btn.add_css_class("dim-subtitle");
    }

    let fid = field.id.clone();
    let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));

    match &field.edit_kind {
        DynamicFieldEditKind::SingleOption { is_numeric_id } => {
            let opts = field.allowed_options.clone();
            let numeric = *is_numeric_id;
            btn.connect_clicked(move |b| {
                let box_o = GtkBox::new(Orientation::Vertical, 2);
                box_o.set_margin_top(6);
                box_o.set_margin_bottom(6);
                box_o.set_margin_start(6);
                box_o.set_margin_end(6);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_o));

                let none_b = Button::with_label("None");
                none_b.add_css_class("flat");
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    none_b.connect_clicked(move |_| {
                        p.popdown();
                        cb(
                            id.clone(),
                            DynamicFieldUpdatePayload::SingleOption {
                                option: None,
                                is_numeric_id: numeric,
                            },
                        );
                    });
                }
                box_o.append(&none_b);

                for opt in &opts {
                    let ob = Button::with_label(&opt.label);
                    ob.add_css_class("flat");
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    let o = opt.clone();
                    ob.connect_clicked(move |_| {
                        p.popdown();
                        cb(
                            id.clone(),
                            DynamicFieldUpdatePayload::SingleOption {
                                option: Some(o.clone()),
                                is_numeric_id: numeric,
                            },
                        );
                    });
                    box_o.append(&ob);
                }
                mount_popover(pop, &holder);
            });
        }
        DynamicFieldEditKind::MultiOption => {
            let opts = field.allowed_options.clone();
            let initial_ids: HashSet<String> = field.selected_option_ids.iter().cloned().collect();
            btn.connect_clicked(move |b| {
                let box_m = GtkBox::new(Orientation::Vertical, 6);
                box_m.set_margin_top(8);
                box_m.set_margin_bottom(8);
                box_m.set_margin_start(8);
                box_m.set_margin_end(8);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_m));

                let sel = Rc::new(RefCell::new(initial_ids.clone()));
                for opt in &opts {
                    let cb = CheckButton::with_label(&opt.label);
                    cb.set_active(sel.borrow().contains(&opt.id));
                    let oid = opt.id.clone();
                    let sref = Rc::clone(&sel);
                    cb.connect_toggled(move |w| {
                        let mut g = sref.borrow_mut();
                        if w.is_active() {
                            g.insert(oid.clone());
                        } else {
                            g.remove(&oid);
                        }
                    });
                    box_m.append(&cb);
                }
                let save = Button::with_label("Apply");
                save.add_css_class("suggested-action");
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    let all_o = opts.clone();
                    let sref = Rc::clone(&sel);
                    save.connect_clicked(move |_| {
                        p.popdown();
                        let chosen: Vec<DynamicFieldOption> = all_o
                            .iter()
                            .filter(|o| sref.borrow().contains(&o.id))
                            .cloned()
                            .collect();
                        cb(
                            id.clone(),
                            DynamicFieldUpdatePayload::MultiOption { options: chosen },
                        );
                    });
                }
                box_m.append(&save);
                mount_popover(pop, &holder);
            });
        }
        DynamicFieldEditKind::CascadingOption => {
            let opts = field.allowed_options.clone();
            btn.connect_clicked(move |b| {
                let box_c = GtkBox::new(Orientation::Vertical, 4);
                box_c.set_margin_top(6);
                box_c.set_margin_bottom(6);
                box_c.set_margin_start(6);
                box_c.set_margin_end(6);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_c));

                let clear_b = Button::with_label("None");
                clear_b.add_css_class("flat");
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    clear_b.connect_clicked(move |_| {
                        p.popdown();
                        cb(
                            id.clone(),
                            DynamicFieldUpdatePayload::CascadingOption {
                                parent: None,
                                child: None,
                            },
                        );
                    });
                }
                box_c.append(&clear_b);

                for parent in &opts {
                    if parent.children.is_empty() {
                        let pb = Button::with_label(&parent.label);
                        pb.add_css_class("flat");
                        let p = pop.clone();
                        let cb = Rc::clone(&on_update);
                        let id = fid.clone();
                        let par = parent.clone();
                        pb.connect_clicked(move |_| {
                            p.popdown();
                            cb(
                                id.clone(),
                                DynamicFieldUpdatePayload::CascadingOption {
                                    parent: Some(par.clone()),
                                    child: None,
                                },
                            );
                        });
                        box_c.append(&pb);
                    } else {
                        for child in &parent.children {
                            let lbl = format!("{} › {}", parent.label, child.label);
                            let cb_btn = Button::with_label(&lbl);
                            cb_btn.add_css_class("flat");
                            let p = pop.clone();
                            let cb = Rc::clone(&on_update);
                            let id = fid.clone();
                            let par = parent.clone();
                            let ch = child.clone();
                            cb_btn.connect_clicked(move |_| {
                                p.popdown();
                                cb(
                                    id.clone(),
                                    DynamicFieldUpdatePayload::CascadingOption {
                                        parent: Some(par.clone()),
                                        child: Some(ch.clone()),
                                    },
                                );
                            });
                            box_c.append(&cb_btn);
                        }
                    }
                }
                mount_popover(pop, &holder);
            });
        }
        DynamicFieldEditKind::Sprint => {
            let sprints = available_sprints.to_vec();
            btn.connect_clicked(move |b| {
                let box_s = GtkBox::new(Orientation::Vertical, 2);
                box_s.set_margin_top(6);
                box_s.set_margin_bottom(6);
                box_s.set_margin_start(6);
                box_s.set_margin_end(6);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_s));

                let back_b = Button::with_label("Backlog (No Sprint)");
                back_b.add_css_class("flat");
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    back_b.connect_clicked(move |_| {
                        p.popdown();
                        cb(id.clone(), DynamicFieldUpdatePayload::Sprint { sprint: None });
                    });
                }
                box_s.append(&back_b);

                for sp in &sprints {
                    let sb = Button::with_label(&sp.name);
                    sb.add_css_class("flat");
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    let s = sp.clone();
                    sb.connect_clicked(move |_| {
                        p.popdown();
                        cb(
                            id.clone(),
                            DynamicFieldUpdatePayload::Sprint {
                                sprint: Some(s.clone()),
                            },
                        );
                    });
                    box_s.append(&sb);
                }
                mount_popover(pop, &holder);
            });
        }
        DynamicFieldEditKind::Date => {
            btn.connect_clicked(move |b| {
                let box_d = GtkBox::new(Orientation::Vertical, 6);
                box_d.set_margin_top(8);
                box_d.set_margin_bottom(8);
                box_d.set_margin_start(8);
                box_d.set_margin_end(8);
                let cal = Calendar::new();
                let clr = Button::with_label("Clear Date");
                box_d.append(&cal);
                box_d.append(&clr);

                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_d));
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    cal.connect_day_selected(move |c| {
                        let dt = c.date();
                        let iso = format!(
                            "{:04}-{:02}-{:02}",
                            dt.year(),
                            dt.month(),
                            dt.day_of_month()
                        );
                        p.popdown();
                        cb(id.clone(), DynamicFieldUpdatePayload::Date { iso: Some(iso) });
                    });
                }
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_update);
                    let id = fid.clone();
                    clr.connect_clicked(move |_| {
                        p.popdown();
                        cb(id.clone(), DynamicFieldUpdatePayload::Date { iso: None });
                    });
                }
                mount_popover(pop, &holder);
            });
        }
        DynamicFieldEditKind::User => {
            let id = fid.clone();
            attach_user_picker(
                &btn,
                board_assignees.to_vec(),
                project_key.to_string(),
                runtime.clone(),
                Arc::clone(service),
                Rc::clone(avatars),
                Rc::new(move |u| {
                    on_update(id.clone(), DynamicFieldUpdatePayload::User { assignee: u });
                }),
            );
        }
        DynamicFieldEditKind::Number | DynamicFieldEditKind::Text | DynamicFieldEditKind::RichText => {
            let is_num = matches!(field.edit_kind, DynamicFieldEditKind::Number);
            let cur_str = match &field.value {
                Some(DynamicFieldValue::Text { value }) => value.clone(),
                _ => String::new(),
            };
            btn.connect_clicked(move |b| {
                let box_t = GtkBox::new(Orientation::Horizontal, 6);
                box_t.set_margin_top(8);
                box_t.set_margin_bottom(8);
                box_t.set_margin_start(8);
                box_t.set_margin_end(8);
                let entry = Entry::new();
                entry.set_text(&cur_str);
                let save = Button::with_label("Save");
                save.add_css_class("suggested-action");
                box_t.append(&entry);
                box_t.append(&save);
                let pop = Popover::new();
                pop.set_parent(b);
                pop.set_child(Some(&box_t));

                let e2 = entry.clone();
                let p2 = pop.clone();
                let cb = Rc::clone(&on_update);
                let id = fid.clone();
                let commit = Rc::new(move || {
                    let raw = e2.text().trim().to_string();
                    p2.popdown();
                    let payload = if is_num {
                        DynamicFieldUpdatePayload::Number {
                            value: raw.replace(',', ".").parse::<f64>().ok(),
                        }
                    } else {
                        DynamicFieldUpdatePayload::Text {
                            value: (!raw.is_empty()).then_some(raw),
                        }
                    };
                    cb(id.clone(), payload);
                });
                {
                    let c = Rc::clone(&commit);
                    save.connect_clicked(move |_| c());
                }
                {
                    let c = Rc::clone(&commit);
                    entry.connect_activate(move |_| c());
                }
                mount_popover(pop, &holder);
            });
        }
        DynamicFieldEditKind::ReadOnly => {}
    }

    btn.upcast()
}

fn attach_user_picker(
    anchor: &Button,
    board_assignees: Vec<Assignee>,
    project_key: String,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    avatars: Rc<RefCell<AvatarCache>>,
    on_select: Rc<dyn Fn(Option<Assignee>)>,
) {
    let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
    anchor.connect_clicked(move |btn| {
        let content = GtkBox::new(Orientation::Vertical, 6);
        content.set_margin_top(8);
        content.set_margin_bottom(8);
        content.set_margin_start(8);
        content.set_margin_end(8);
        content.set_size_request(240, -1);

        let search = SearchEntry::new();
        search.set_placeholder_text(Some("Search users…"));
        content.append(&search);

        let list = GtkBox::new(Orientation::Vertical, 2);
        content.append(&list);

        let pop = Popover::new();
        pop.set_parent(btn);
        pop.set_child(Some(&content));

        type PopulateUsersFn = Rc<dyn Fn(&[Assignee])>;
        let populate: PopulateUsersFn = {
            let list = list.clone();
            let pop = pop.clone();
            let rt = runtime.clone();
            let av = Rc::clone(&avatars);
            let on_select = Rc::clone(&on_select);
            Rc::new(move |users: &[Assignee]| {
                while let Some(c) = list.first_child() {
                    list.remove(&c);
                }
                let un = Button::with_label("Unassigned");
                un.add_css_class("flat");
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_select);
                    un.connect_clicked(move |_| {
                        p.popdown();
                        cb(None);
                    });
                }
                list.append(&un);

                for u in users.iter().take(10) {
                    let ub = Button::new();
                    ub.add_css_class("flat");
                    let h = GtkBox::new(Orientation::Horizontal, 8);
                    h.append(&build_avatar_widget(Some(u), 20, &rt, &av));
                    let lbl = Label::new(Some(&u.display_name));
                    lbl.set_halign(Align::Start);
                    lbl.set_hexpand(true);
                    h.append(&lbl);
                    ub.set_child(Some(&h));
                    let p = pop.clone();
                    let cb = Rc::clone(&on_select);
                    let user_c = u.clone();
                    ub.connect_clicked(move |_| {
                        p.popdown();
                        cb(Some(user_c.clone()));
                    });
                    list.append(&ub);
                }
            })
        };

        populate(&board_assignees);

        let task_ref: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));
        {
            let local = board_assignees.clone();
            let pk = project_key.clone();
            let rt = runtime.clone();
            let svc = Arc::clone(&service);
            let populate = Rc::clone(&populate);
            search.connect_search_changed(move |e| {
                if let Some(prev) = task_ref.borrow_mut().take() {
                    prev.cancel();
                }
                let q = e.text().trim().to_string();
                let ql = q.to_lowercase();
                let filtered: Vec<Assignee> = local
                    .iter()
                    .filter(|u| ql.is_empty() || u.display_name.to_lowercase().contains(&ql))
                    .cloned()
                    .collect();
                populate(&filtered);
                if q.len() >= 2 {
                    let svc = Arc::clone(&svc);
                    let pk = pk.clone();
                    let pop_done = Rc::clone(&populate);
                    let h = rt.spawn_debounced_ui(
                        200,
                        move || async move { svc.search_assignable_users(pk, q, 10).await },
                        move |res| {
                            if let Ok(remote) = res {
                                if !remote.is_empty() {
                                    pop_done(&remote);
                                }
                            }
                        },
                    );
                    *task_ref.borrow_mut() = Some(h);
                }
            });
        }

        mount_popover(pop, &holder);
    });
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
