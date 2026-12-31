use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use gtk4::gdk;
use gtk4::{
    Align, Box as GtkBox, Button, Calendar, CheckButton, DropDown, Entry, EventControllerKey,
    Label, Orientation, PolicyType, Popover, ScrolledWindow, Separator, StringList, TextBuffer,
    TextView, WrapMode,
};

use jiraffe_core::models::{
    format_story_points, Assignee, DynamicFieldEditKind, DynamicFieldOption,
    DynamicFieldUpdatePayload, JiraTransition, JiraTransitionField, Sprint, TicketStatus,
};

use crate::runtime::AppRuntime;
use crate::service::CoreService;
use crate::ui::icons::build_status_badge;

#[derive(Clone)]
pub struct PendingTransitionPrompt {
    pub ticket_key: String,
    pub ticket_summary: String,
    pub current_status: TicketStatus,
    pub transition: JiraTransition,
}

#[allow(clippy::too_many_arguments)]
pub fn present_transition_dialog(
    window: &adw::ApplicationWindow,
    prompt: PendingTransitionPrompt,
    available_sprints: Vec<Sprint>,
    board_assignees: Vec<Assignee>,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    on_completed: Rc<dyn Fn(String, TicketStatus)>,
) {
    let dialog = adw::Dialog::builder()
        .title(format!("Move to {}", prompt.transition.to_status.name))
        .content_width(540)
        .content_height(520)
        .build();

    let outer = GtkBox::new(Orientation::Vertical, 12);
    outer.set_margin_top(16);
    outer.set_margin_bottom(16);
    outer.set_margin_start(18);
    outer.set_margin_end(18);

    // Header
    let top_row = GtkBox::new(Orientation::Horizontal, 8);
    let key_lbl = Label::new(Some(&prompt.ticket_key));
    key_lbl.add_css_class("mono-key");
    key_lbl.set_hexpand(true);
    key_lbl.set_halign(Align::Start);
    top_row.append(&key_lbl);
    top_row.append(&build_status_badge(&prompt.current_status));
    top_row.append(&Label::new(Some("→")));
    top_row.append(&build_status_badge(&prompt.transition.to_status));
    outer.append(&top_row);

    let sum_lbl = Label::new(Some(&prompt.ticket_summary));
    sum_lbl.add_css_class("heading");
    sum_lbl.set_halign(Align::Start);
    sum_lbl.set_wrap(true);
    outer.append(&sum_lbl);
    outer.append(&Separator::new(Orientation::Horizontal));

    let fields_container = GtkBox::new(Orientation::Vertical, 12);
    let loading_box = GtkBox::new(Orientation::Horizontal, 8);
    loading_box.set_halign(Align::Center);
    loading_box.set_margin_top(24);
    loading_box.set_margin_bottom(24);
    loading_box.append(&adw::Spinner::new());
    loading_box.append(&Label::new(Some("Loading current field values…")));
    fields_container.append(&loading_box);

    let scroller = ScrolledWindow::builder()
        .hscrollbar_policy(PolicyType::Never)
        .vscrollbar_policy(PolicyType::Automatic)
        .vexpand(true)
        .child(&fields_container)
        .build();
    outer.append(&scroller);

    let error_lbl = Label::new(None);
    error_lbl.add_css_class("error");
    error_lbl.set_halign(Align::Start);
    error_lbl.set_wrap(true);
    error_lbl.set_visible(false);
    outer.append(&error_lbl);

    outer.append(&Separator::new(Orientation::Horizontal));

    let footer = GtkBox::new(Orientation::Horizontal, 8);
    let required_lbl = Label::new(Some("Ctrl+Enter to transition"));
    required_lbl.add_css_class("dim-subtitle");
    required_lbl.set_hexpand(true);
    required_lbl.set_halign(Align::Start);
    required_lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);

    let cancel_btn = Button::with_label("Cancel");
    let submit_btn = Button::with_label(&format!("Move to {}", prompt.transition.to_status.name));
    submit_btn.add_css_class("suggested-action");
    submit_btn.set_sensitive(false);

    footer.append(&required_lbl);
    footer.append(&cancel_btn);
    footer.append(&submit_btn);
    outer.append(&footer);

    dialog.set_child(Some(&outer));

    let values: Rc<RefCell<HashMap<String, DynamicFieldUpdatePayload>>> =
        Rc::new(RefCell::new(HashMap::new()));
    let modified: Rc<RefCell<HashSet<String>>> = Rc::new(RefCell::new(HashSet::new()));
    let comment_buf = TextBuffer::new(None);
    let is_loading = Rc::new(RefCell::new(true));
    let is_submitting = Rc::new(RefCell::new(false));
    let fields_spec = Rc::new(prompt.transition.fields.clone());

    let refresh_validation: Rc<dyn Fn()> = {
        let fields_spec = Rc::clone(&fields_spec);
        let values = Rc::clone(&values);
        let is_loading = Rc::clone(&is_loading);
        let is_submitting = Rc::clone(&is_submitting);
        let required_lbl = required_lbl.clone();
        let submit_btn = submit_btn.clone();
        Rc::new(move || {
            if *is_loading.borrow() || *is_submitting.borrow() {
                submit_btn.set_sensitive(false);
                return;
            }
            let vals = values.borrow();
            let missing: Vec<&str> = fields_spec
                .iter()
                .filter(|f| f.is_required && !matches!(f.edit_kind, DynamicFieldEditKind::ReadOnly))
                .filter(|f| vals.get(&f.id).map(|v| v.is_empty_value()).unwrap_or(true))
                .map(|f| f.name.as_str())
                .collect();
            if missing.is_empty() {
                required_lbl.set_text("Ctrl+Enter to transition");
                submit_btn.set_sensitive(true);
            } else {
                required_lbl.set_text(&format!("Required: {}", missing.join(", ")));
                submit_btn.set_sensitive(false);
            }
        })
    };

    // Fetch prefill values asynchronously
    {
        let svc = Arc::clone(&service);
        let key = prompt.ticket_key.clone();
        let fields_req = prompt.transition.fields.clone();
        let sprints_req = available_sprints.clone();
        let values = Rc::clone(&values);
        let modified = Rc::clone(&modified);
        let is_loading = Rc::clone(&is_loading);
        let fields_container = fields_container.clone();
        let comment_buf = comment_buf.clone();
        let refresh_validation = Rc::clone(&refresh_validation);
        let fields_ui = Rc::clone(&fields_spec);
        let available_sprints_ui = available_sprints.clone();
        let board_assignees_ui = board_assignees.clone();

        runtime.spawn_ui(
            async move {
                svc.fetch_transition_prefill(key, fields_req, sprints_req)
                    .await
            },
            move |res| {
                let mut initial = res.unwrap_or_default();
                for field in fields_ui.iter() {
                    if !initial.contains_key(&field.id) {
                        if let Some(def) = default_payload(field) {
                            initial.insert(field.id.clone(), def);
                        }
                    }
                }
                *values.borrow_mut() = initial;
                *is_loading.borrow_mut() = false;

                while let Some(c) = fields_container.first_child() {
                    fields_container.remove(&c);
                }

                for field in fields_ui.iter() {
                    let row = build_field_row(
                        field,
                        &available_sprints_ui,
                        &board_assignees_ui,
                        Rc::clone(&values),
                        Rc::clone(&modified),
                        Rc::clone(&refresh_validation),
                    );
                    fields_container.append(&row);
                }

                // Optional comment editor
                let c_box = GtkBox::new(Orientation::Vertical, 4);
                let c_lbl = Label::new(Some("Comment (optional)"));
                c_lbl.add_css_class("detail-card-title");
                c_lbl.set_halign(Align::Start);
                c_box.append(&c_lbl);

                let c_tv = TextView::with_buffer(&comment_buf);
                c_tv.set_wrap_mode(WrapMode::WordChar);
                c_tv.set_top_margin(6);
                c_tv.set_bottom_margin(6);
                c_tv.set_left_margin(8);
                c_tv.set_right_margin(8);
                let c_scroll = ScrolledWindow::builder()
                    .min_content_height(72)
                    .max_content_height(120)
                    .child(&c_tv)
                    .build();
                c_scroll.add_css_class("card");
                c_box.append(&c_scroll);
                fields_container.append(&c_box);

                refresh_validation();
            },
        );
    }

    let do_submit: Rc<dyn Fn()> = {
        let submit_btn = submit_btn.clone();
        let is_submitting = Rc::clone(&is_submitting);
        let values = Rc::clone(&values);
        let modified = Rc::clone(&modified);
        let fields_spec = Rc::clone(&fields_spec);
        let comment_buf = comment_buf.clone();
        let error_lbl = error_lbl.clone();
        let runtime = runtime.clone();
        let service = Arc::clone(&service);
        let dialog = dialog.clone();
        let on_completed = Rc::clone(&on_completed);
        let ticket_key = prompt.ticket_key.clone();
        let transition = prompt.transition.clone();
        let refresh_validation = Rc::clone(&refresh_validation);

        Rc::new(move || {
            if !submit_btn.is_sensitive() || *is_submitting.borrow() {
                return;
            }
            *is_submitting.borrow_mut() = true;
            submit_btn.set_sensitive(false);
            error_lbl.set_visible(false);

            let mut to_send = HashMap::new();
            {
                let vals = values.borrow();
                let mods = modified.borrow();
                for field in fields_spec.iter() {
                    if matches!(field.edit_kind, DynamicFieldEditKind::ReadOnly) {
                        continue;
                    }
                    if let Some(payload) = vals.get(&field.id) {
                        if field.is_required || mods.contains(&field.id) {
                            to_send.insert(field.id.clone(), payload.clone());
                        }
                    }
                }
            }

            let raw_comment = comment_buf
                .text(&comment_buf.start_iter(), &comment_buf.end_iter(), false)
                .trim()
                .to_string();
            let comment = if raw_comment.is_empty() {
                None
            } else {
                Some(raw_comment)
            };

            let svc = Arc::clone(&service);
            let key_req = ticket_key.clone();
            let key_done = ticket_key.clone();
            let tr_req = transition.clone();
            let target_status = transition.to_status.clone();
            let is_sub_done = Rc::clone(&is_submitting);
            let err_done = error_lbl.clone();
            let dlg_done = dialog.clone();
            let on_done = Rc::clone(&on_completed);
            let rv_done = Rc::clone(&refresh_validation);

            runtime.spawn_ui(
                async move { svc.transition_issue(key_req, tr_req, to_send, comment).await },
                move |res| {
                    *is_sub_done.borrow_mut() = false;
                    match res {
                        Ok(()) => {
                            on_done(key_done, target_status);
                            dlg_done.close();
                        }
                        Err(e) => {
                            err_done.set_text(&e.to_string());
                            err_done.set_visible(true);
                            rv_done();
                        }
                    }
                },
            );
        })
    };

    {
        let dlg = dialog.clone();
        cancel_btn.connect_clicked(move |_| {
            dlg.close();
        });
    }
    {
        let sub = Rc::clone(&do_submit);
        submit_btn.connect_clicked(move |_| sub());
    }
    {
        let sub = Rc::clone(&do_submit);
        let dlg = dialog.clone();
        let kc = EventControllerKey::new();
        kc.connect_key_pressed(move |_, key, _, mods| {
            if (key == gdk::Key::Return || key == gdk::Key::KP_Enter)
                && mods.contains(gdk::ModifierType::CONTROL_MASK)
            {
                sub();
                return gtk4::glib::Propagation::Stop;
            }
            if key == gdk::Key::Escape {
                dlg.close();
                return gtk4::glib::Propagation::Stop;
            }
            gtk4::glib::Propagation::Proceed
        });
        outer.add_controller(kc);
    }

    dialog.present(Some(window));
}

fn default_payload(field: &JiraTransitionField) -> Option<DynamicFieldUpdatePayload> {
    match &field.edit_kind {
        DynamicFieldEditKind::SingleOption { is_numeric_id } => {
            let first = field.default_option_ids.first()?;
            let opt = field.allowed_options.iter().find(|o| &o.id == first)?.clone();
            Some(DynamicFieldUpdatePayload::SingleOption {
                option: Some(opt),
                is_numeric_id: *is_numeric_id,
            })
        }
        DynamicFieldEditKind::MultiOption => {
            let ids: HashSet<&str> = field.default_option_ids.iter().map(String::as_str).collect();
            let opts: Vec<DynamicFieldOption> = field
                .allowed_options
                .iter()
                .filter(|o| ids.contains(o.id.as_str()))
                .cloned()
                .collect();
            (!opts.is_empty()).then_some(DynamicFieldUpdatePayload::MultiOption { options: opts })
        }
        DynamicFieldEditKind::CascadingOption => {
            let pid = field.default_option_ids.first()?;
            let parent = field.allowed_options.iter().find(|o| &o.id == pid)?.clone();
            let child = field.default_child_option_id.as_deref().and_then(|cid| {
                parent.children.iter().find(|c| c.id == cid).cloned()
            });
            Some(DynamicFieldUpdatePayload::CascadingOption {
                parent: Some(parent),
                child,
            })
        }
        DynamicFieldEditKind::Text => field
            .default_text
            .as_deref()
            .filter(|s| !s.is_empty())
            .map(|s| DynamicFieldUpdatePayload::Text {
                value: Some(s.to_string()),
            }),
        DynamicFieldEditKind::RichText => field
            .default_text
            .as_deref()
            .filter(|s| !s.is_empty())
            .map(|s| DynamicFieldUpdatePayload::RichText {
                value: Some(s.to_string()),
            }),
        DynamicFieldEditKind::Number => field
            .default_text
            .as_deref()
            .and_then(|s| s.parse::<f64>().ok())
            .map(|n| DynamicFieldUpdatePayload::Number { value: Some(n) }),
        DynamicFieldEditKind::Date => field
            .default_text
            .as_deref()
            .filter(|s| !s.is_empty())
            .map(|s| DynamicFieldUpdatePayload::Date {
                iso: Some(s.to_string()),
            }),
        _ => None,
    }
}

fn build_field_row(
    field: &JiraTransitionField,
    available_sprints: &[Sprint],
    board_assignees: &[Assignee],
    values: Rc<RefCell<HashMap<String, DynamicFieldUpdatePayload>>>,
    modified: Rc<RefCell<HashSet<String>>>,
    on_change: Rc<dyn Fn()>,
) -> GtkBox {
    let row = GtkBox::new(Orientation::Vertical, 4);

    let title_row = GtkBox::new(Orientation::Horizontal, 4);
    let lbl = Label::new(Some(&field.name));
    lbl.add_css_class("detail-card-title");
    lbl.set_halign(Align::Start);
    title_row.append(&lbl);
    if field.is_required {
        let star = Label::new(Some("*"));
        star.add_css_class("error");
        title_row.append(&star);
    }
    row.append(&title_row);

    let set_val = {
        let values = Rc::clone(&values);
        let modified = Rc::clone(&modified);
        let on_change = Rc::clone(&on_change);
        let fid = field.id.clone();
        Rc::new(move |payload: DynamicFieldUpdatePayload| {
            values.borrow_mut().insert(fid.clone(), payload);
            modified.borrow_mut().insert(fid.clone());
            on_change();
        })
    };

    let current = values.borrow().get(&field.id).cloned();

    match &field.edit_kind {
        DynamicFieldEditKind::SingleOption { is_numeric_id } => {
            let mut labels = vec!["None".to_string()];
            let mut selected_idx = 0u32;
            let current_id = match &current {
                Some(DynamicFieldUpdatePayload::SingleOption {
                    option: Some(o), ..
                }) => Some(o.id.as_str()),
                _ => None,
            };
            for (idx, opt) in field.allowed_options.iter().enumerate() {
                labels.push(opt.label.clone());
                if current_id == Some(opt.id.as_str()) {
                    selected_idx = (idx + 1) as u32;
                }
            }
            let str_refs: Vec<&str> = labels.iter().map(String::as_str).collect();
            let dd = DropDown::new(Some(StringList::new(&str_refs)), gtk4::Expression::NONE);
            dd.set_selected(selected_idx);
            let opts = field.allowed_options.clone();
            let numeric = *is_numeric_id;
            let set_val = Rc::clone(&set_val);
            dd.connect_selected_notify(move |d| {
                let idx = d.selected() as usize;
                let opt = if idx == 0 {
                    None
                } else {
                    opts.get(idx - 1).cloned()
                };
                set_val(DynamicFieldUpdatePayload::SingleOption {
                    option: opt,
                    is_numeric_id: numeric,
                });
            });
            row.append(&dd);
        }
        DynamicFieldEditKind::MultiOption => {
            let selected_ids: Rc<RefCell<HashSet<String>>> = Rc::new(RefCell::new(
                match &current {
                    Some(DynamicFieldUpdatePayload::MultiOption { options }) => {
                        options.iter().map(|o| o.id.clone()).collect()
                    }
                    _ => HashSet::new(),
                },
            ));
            let checks = GtkBox::new(Orientation::Vertical, 4);
            for opt in &field.allowed_options {
                let cb = CheckButton::with_label(&opt.label);
                cb.set_active(selected_ids.borrow().contains(&opt.id));
                let oid = opt.id.clone();
                let sel_ref = Rc::clone(&selected_ids);
                let all_opts = field.allowed_options.clone();
                let set_val = Rc::clone(&set_val);
                cb.connect_toggled(move |b| {
                    {
                        let mut s = sel_ref.borrow_mut();
                        if b.is_active() {
                            s.insert(oid.clone());
                        } else {
                            s.remove(&oid);
                        }
                    }
                    let chosen: Vec<DynamicFieldOption> = all_opts
                        .iter()
                        .filter(|o| sel_ref.borrow().contains(&o.id))
                        .cloned()
                        .collect();
                    set_val(DynamicFieldUpdatePayload::MultiOption { options: chosen });
                });
                checks.append(&cb);
            }
            row.append(&checks);
        }
        DynamicFieldEditKind::CascadingOption => {
            let hbox = GtkBox::new(Orientation::Horizontal, 8);
            let mut parent_labels = vec!["None".to_string()];
            let (cur_parent, cur_child) = match &current {
                Some(DynamicFieldUpdatePayload::CascadingOption { parent, child }) => {
                    (parent.clone(), child.clone())
                }
                _ => (None, None),
            };
            let mut p_idx = 0u32;
            for (i, o) in field.allowed_options.iter().enumerate() {
                parent_labels.push(o.label.clone());
                if cur_parent.as_ref().map(|p| p.id.as_str()) == Some(o.id.as_str()) {
                    p_idx = (i + 1) as u32;
                }
            }
            let p_refs: Vec<&str> = parent_labels.iter().map(String::as_str).collect();
            let p_dd = DropDown::new(Some(StringList::new(&p_refs)), gtk4::Expression::NONE);
            p_dd.set_selected(p_idx);
            p_dd.set_hexpand(true);

            let c_dd = DropDown::new(Some(StringList::new(&["None"])), gtk4::Expression::NONE);
            c_dd.set_hexpand(true);

            let rebuild_children = {
                let c_dd = c_dd.clone();
                Rc::new(move |parent: Option<&DynamicFieldOption>, sel_child_id: Option<&str>| {
                    let mut c_labels = vec!["None".to_string()];
                    let mut c_sel = 0u32;
                    if let Some(p) = parent {
                        for (i, ch) in p.children.iter().enumerate() {
                            c_labels.push(ch.label.clone());
                            if sel_child_id == Some(ch.id.as_str()) {
                                c_sel = (i + 1) as u32;
                            }
                        }
                        c_dd.set_visible(!p.children.is_empty());
                    } else {
                        c_dd.set_visible(false);
                    }
                    let c_refs: Vec<&str> = c_labels.iter().map(String::as_str).collect();
                    c_dd.set_model(Some(&StringList::new(&c_refs)));
                    c_dd.set_selected(c_sel);
                })
            };

            rebuild_children(
                cur_parent.as_ref(),
                cur_child.as_ref().map(|c| c.id.as_str()),
            );

            let opts = field.allowed_options.clone();
            {
                let opts = opts.clone();
                let set_val = Rc::clone(&set_val);
                let rebuild_children = Rc::clone(&rebuild_children);
                p_dd.connect_selected_notify(move |d| {
                    let idx = d.selected() as usize;
                    let parent = if idx == 0 {
                        None
                    } else {
                        opts.get(idx - 1).cloned()
                    };
                    let first_child = parent.as_ref().and_then(|p| p.children.first().cloned());
                    rebuild_children(
                        parent.as_ref(),
                        first_child.as_ref().map(|c| c.id.as_str()),
                    );
                    set_val(DynamicFieldUpdatePayload::CascadingOption {
                        parent,
                        child: first_child,
                    });
                });
            }
            {
                let opts = opts.clone();
                let p_dd_ref = p_dd.clone();
                let set_val = Rc::clone(&set_val);
                c_dd.connect_selected_notify(move |d| {
                    let p_idx = p_dd_ref.selected() as usize;
                    let parent = if p_idx == 0 {
                        None
                    } else {
                        opts.get(p_idx - 1).cloned()
                    };
                    let c_idx = d.selected() as usize;
                    let child = parent.as_ref().and_then(|p| {
                        if c_idx == 0 {
                            None
                        } else {
                            p.children.get(c_idx - 1).cloned()
                        }
                    });
                    set_val(DynamicFieldUpdatePayload::CascadingOption { parent, child });
                });
            }

            hbox.append(&p_dd);
            hbox.append(&c_dd);
            row.append(&hbox);
        }
        DynamicFieldEditKind::Sprint => {
            let mut labels = vec!["Backlog (No Sprint)".to_string()];
            let cur_id = match &current {
                Some(DynamicFieldUpdatePayload::Sprint { sprint: Some(s) }) => Some(s.id),
                _ => None,
            };
            let mut sel = 0u32;
            for (i, sp) in available_sprints.iter().enumerate() {
                labels.push(sp.name.clone());
                if cur_id == Some(sp.id) {
                    sel = (i + 1) as u32;
                }
            }
            let refs: Vec<&str> = labels.iter().map(String::as_str).collect();
            let dd = DropDown::new(Some(StringList::new(&refs)), gtk4::Expression::NONE);
            dd.set_selected(sel);
            let sprints = available_sprints.to_vec();
            let set_val = Rc::clone(&set_val);
            dd.connect_selected_notify(move |d| {
                let idx = d.selected() as usize;
                let sp = if idx == 0 {
                    None
                } else {
                    sprints.get(idx - 1).cloned()
                };
                set_val(DynamicFieldUpdatePayload::Sprint { sprint: sp });
            });
            row.append(&dd);
        }
        DynamicFieldEditKind::User => {
            let mut labels = vec!["Unassigned".to_string()];
            let cur_id = match &current {
                Some(DynamicFieldUpdatePayload::User { assignee: Some(a) }) => {
                    a.account_id.as_deref()
                }
                _ => None,
            };
            let mut sel = 0u32;
            for (i, u) in board_assignees.iter().enumerate() {
                labels.push(u.display_name.clone());
                if cur_id.is_some() && cur_id == u.account_id.as_deref() {
                    sel = (i + 1) as u32;
                }
            }
            let refs: Vec<&str> = labels.iter().map(String::as_str).collect();
            let dd = DropDown::new(Some(StringList::new(&refs)), gtk4::Expression::NONE);
            dd.set_selected(sel);
            let users = board_assignees.to_vec();
            let set_val = Rc::clone(&set_val);
            dd.connect_selected_notify(move |d| {
                let idx = d.selected() as usize;
                let u = if idx == 0 {
                    None
                } else {
                    users.get(idx - 1).cloned()
                };
                set_val(DynamicFieldUpdatePayload::User { assignee: u });
            });
            row.append(&dd);
        }
        DynamicFieldEditKind::Date => {
            let hbox = GtkBox::new(Orientation::Horizontal, 6);
            let entry = Entry::new();
            entry.set_placeholder_text(Some("YYYY-MM-DD"));
            entry.set_hexpand(true);
            if let Some(DynamicFieldUpdatePayload::Date { iso: Some(s) }) = &current {
                entry.set_text(s);
            }
            let pick_btn = Button::from_icon_name("x-office-calendar-symbolic");
            pick_btn.set_tooltip_text(Some("Pick date"));
            {
                let e = entry.clone();
                let set_val = Rc::clone(&set_val);
                let pop_holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
                pick_btn.connect_clicked(move |btn| {
                    let cal = Calendar::new();
                    let pop = Popover::new();
                    pop.set_parent(btn);
                    pop.set_child(Some(&cal));
                    let e2 = e.clone();
                    let p2 = pop.clone();
                    let sv = Rc::clone(&set_val);
                    cal.connect_day_selected(move |c| {
                        let dt = c.date();
                        let iso = format!(
                            "{:04}-{:02}-{:02}",
                            dt.year(),
                            dt.month(),
                            dt.day_of_month()
                        );
                        e2.set_text(&iso);
                        sv(DynamicFieldUpdatePayload::Date { iso: Some(iso) });
                        p2.popdown();
                    });
                    if let Some(old) = pop_holder.borrow_mut().replace(pop.clone()) {
                        old.unparent();
                    }
                    let ph = Rc::clone(&pop_holder);
                    pop.connect_closed(move |p| {
                        p.unparent();
                        let _ = ph.borrow_mut().take();
                    });
                    pop.popup();
                });
            }
            {
                let set_val = Rc::clone(&set_val);
                entry.connect_changed(move |e| {
                    let t = e.text().trim().to_string();
                    set_val(DynamicFieldUpdatePayload::Date {
                        iso: (!t.is_empty()).then_some(t),
                    });
                });
            }
            hbox.append(&entry);
            hbox.append(&pick_btn);
            row.append(&hbox);
        }
        DynamicFieldEditKind::Number => {
            let entry = Entry::new();
            entry.set_placeholder_text(Some(&format!("Enter {}…", field.name.to_lowercase())));
            if let Some(DynamicFieldUpdatePayload::Number { value: Some(n) }) = &current {
                entry.set_text(&format_story_points(*n));
            }
            let set_val = Rc::clone(&set_val);
            entry.connect_changed(move |e| {
                let t = e.text().trim().replace(',', ".");
                let val = if t.is_empty() { None } else { t.parse::<f64>().ok() };
                set_val(DynamicFieldUpdatePayload::Number { value: val });
            });
            row.append(&entry);
        }
        DynamicFieldEditKind::Text => {
            let entry = Entry::new();
            entry.set_placeholder_text(Some(&format!("Enter {}…", field.name.to_lowercase())));
            if let Some(DynamicFieldUpdatePayload::Text { value: Some(s) }) = &current {
                entry.set_text(s);
            }
            let set_val = Rc::clone(&set_val);
            entry.connect_changed(move |e| {
                let t = e.text().to_string();
                set_val(DynamicFieldUpdatePayload::Text {
                    value: (!t.trim().is_empty()).then_some(t),
                });
            });
            row.append(&entry);
        }
        DynamicFieldEditKind::RichText => {
            let buf = TextBuffer::new(None);
            if let Some(DynamicFieldUpdatePayload::RichText { value: Some(s) }) = &current {
                buf.set_text(s);
            }
            let tv = TextView::with_buffer(&buf);
            tv.set_wrap_mode(WrapMode::WordChar);
            let sc = ScrolledWindow::builder()
                .min_content_height(68)
                .max_content_height(120)
                .child(&tv)
                .build();
            sc.add_css_class("card");
            let set_val = Rc::clone(&set_val);
            buf.connect_changed(move |b| {
                let t = b.text(&b.start_iter(), &b.end_iter(), false).to_string();
                set_val(DynamicFieldUpdatePayload::RichText {
                    value: (!t.trim().is_empty()).then_some(t),
                });
            });
            row.append(&sc);
        }
        DynamicFieldEditKind::ReadOnly => {
            let note = Label::new(Some("This field cannot be edited directly in Jiraffe."));
            note.add_css_class("dim-subtitle");
            note.set_halign(Align::Start);
            row.append(&note);
        }
    }

    row
}
