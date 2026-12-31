use std::cell::RefCell;
use std::collections::HashSet;
use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use chrono::NaiveDate;
use gtk4::gdk;
use gtk4::{
    Align, Box as GtkBox, Button, Calendar, DropDown, Entry, EventControllerKey, Label,
    Orientation, PolicyType, Popover, ScrolledWindow, SearchEntry, Separator, StringList,
    TextBuffer, TextView, WrapMode,
};

use jiraffe_core::models::{
    TempoDurationFormatter, TempoIssueSummary, TempoWeekMath, TempoWorklog,
};

use crate::runtime::{AppRuntime, TaskHandle};
use crate::service::CoreService;
use crate::state::AppState;
use crate::ui::icons::build_issue_type_badge;

#[derive(Clone, Debug)]
pub struct TempoLogTimeDraft {
    pub date: NaiveDate,
    pub start_time_seconds: i32,
    pub duration_seconds: i32,
    pub preselected_issue: Option<TempoIssueSummary>,
    pub initial_description: String,
    pub editing_worklog: Option<TempoWorklog>,
}

impl TempoLogTimeDraft {
    pub fn new(date: NaiveDate, start_time_seconds: i32, duration_seconds: i32) -> Self {
        Self {
            date,
            start_time_seconds: start_time_seconds.clamp(0, 85_500),
            duration_seconds: duration_seconds.clamp(900, 24 * 3600),
            preselected_issue: None,
            initial_description: String::new(),
            editing_worklog: None,
        }
    }
}

#[derive(Clone)]
pub struct LogTimeCallbacks {
    pub on_saved: Rc<dyn Fn(Option<i64>, TempoWorklog)>,
    pub on_toggle_favorite: Rc<dyn Fn(TempoIssueSummary)>,
}

const QUICK_DURATIONS: &[(&str, i32)] = &[
    ("15m", 900),
    ("30m", 1800),
    ("1h", 3600),
    ("1h 30m", 5400),
    ("2h", 7200),
    ("4h", 14_400),
];

pub fn present_log_time_dialog(
    window: &adw::ApplicationWindow,
    draft: TempoLogTimeDraft,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    state: Rc<RefCell<AppState>>,
    callbacks: LogTimeCallbacks,
) {
    let is_editing = draft.editing_worklog.is_some();
    let dialog = adw::Dialog::builder()
        .title(if is_editing {
            "Edit Time Log"
        } else {
            "Log Time"
        })
        .content_width(500)
        .content_height(560)
        .build();

    let outer = GtkBox::new(Orientation::Vertical, 12);
    outer.set_margin_top(16);
    outer.set_margin_bottom(16);
    outer.set_margin_start(18);
    outer.set_margin_end(18);

    // Header
    let hdr = GtkBox::new(Orientation::Horizontal, 8);
    let title_lbl = Label::new(Some(if is_editing {
        "Edit Time Log"
    } else {
        "Log Time"
    }));
    title_lbl.add_css_class("title-3");
    title_lbl.set_halign(Align::Start);
    title_lbl.set_hexpand(true);
    let range_lbl = Label::new(None);
    range_lbl.add_css_class("dim-subtitle");
    hdr.append(&title_lbl);
    hdr.append(&range_lbl);
    outer.append(&hdr);
    outer.append(&Separator::new(Orientation::Horizontal));

    let selected_issue: Rc<RefCell<Option<TempoIssueSummary>>> =
        Rc::new(RefCell::new(draft.preselected_issue.clone()));
    let selected_date: Rc<RefCell<NaiveDate>> = Rc::new(RefCell::new(draft.date));
    let start_secs: Rc<RefCell<i32>> =
        Rc::new(RefCell::new((draft.start_time_seconds / 900) * 900));
    let duration_secs: Rc<RefCell<i32>> =
        Rc::new(RefCell::new(draft.duration_seconds.max(900)));
    let remote_hits: Rc<RefCell<Vec<TempoIssueSummary>>> = Rc::new(RefCell::new(Vec::new()));
    let search_task: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));
    let is_submitting: Rc<RefCell<bool>> = Rc::new(RefCell::new(false));
    let suppress_sync: Rc<RefCell<bool>> = Rc::new(RefCell::new(false));

    // 1. Issue Picker section
    let issue_section = GtkBox::new(Orientation::Vertical, 6);
    let issue_hdr = Label::new(Some("Issue"));
    issue_hdr.add_css_class("detail-card-title");
    issue_hdr.set_halign(Align::Start);
    issue_section.append(&issue_hdr);
    let issue_slot = GtkBox::new(Orientation::Vertical, 6);
    issue_section.append(&issue_slot);
    outer.append(&issue_section);

    // 2. Date / Start / End / Duration row
    let time_row = GtkBox::new(Orientation::Horizontal, 8);

    // Date picker button
    let date_col = GtkBox::new(Orientation::Vertical, 4);
    let date_lbl = Label::new(Some("Date"));
    date_lbl.add_css_class("dim-subtitle");
    date_lbl.set_halign(Align::Start);
    let date_btn = Button::with_label(&TempoWeekMath::date_key(*selected_date.borrow()));
    date_col.append(&date_lbl);
    date_col.append(&date_btn);
    {
        let sd = Rc::clone(&selected_date);
        let holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
        date_btn.connect_clicked(move |btn| {
            let cal = Calendar::new();
            let pop = Popover::new();
            pop.set_parent(btn);
            pop.set_child(Some(&cal));
            let sd2 = Rc::clone(&sd);
            let btn2 = btn.clone();
            let p2 = pop.clone();
            cal.connect_day_selected(move |c| {
                let d = c.date();
                if let Some(nd) =
                    NaiveDate::from_ymd_opt(d.year(), d.month() as u32, d.day_of_month() as u32)
                {
                    *sd2.borrow_mut() = nd;
                    btn2.set_label(&TempoWeekMath::date_key(nd));
                }
                p2.popdown();
            });
            if let Some(old) = holder.borrow_mut().replace(pop.clone()) {
                old.unparent();
            }
            let hc = Rc::clone(&holder);
            pop.connect_closed(move |p| {
                p.unparent();
                let _ = hc.borrow_mut().take();
            });
            pop.popup();
        });
    }
    time_row.append(&date_col);

    // Start dropdown (00:00..23:45 in 15m increments)
    let start_slots: Vec<i32> = (0..96).map(|i| i * 900).collect();
    let start_labels: Vec<String> = start_slots
        .iter()
        .map(|&s| TempoDurationFormatter::format_clock(s))
        .collect();
    let start_refs: Vec<&str> = start_labels.iter().map(String::as_str).collect();
    let start_dd = DropDown::new(Some(StringList::new(&start_refs)), gtk4::Expression::NONE);
    let start_col = GtkBox::new(Orientation::Vertical, 4);
    let s_lbl = Label::new(Some("Start"));
    s_lbl.add_css_class("dim-subtitle");
    s_lbl.set_halign(Align::Start);
    start_col.append(&s_lbl);
    start_col.append(&start_dd);
    time_row.append(&start_col);

    // End dropdown (00:15..24:00)
    let end_slots: Vec<i32> = (1..=96).map(|i| i * 900).collect();
    let end_labels: Vec<String> = end_slots
        .iter()
        .map(|&s| TempoDurationFormatter::format_clock(s))
        .collect();
    let end_refs: Vec<&str> = end_labels.iter().map(String::as_str).collect();
    let end_dd = DropDown::new(Some(StringList::new(&end_refs)), gtk4::Expression::NONE);
    let end_col = GtkBox::new(Orientation::Vertical, 4);
    let e_lbl = Label::new(Some("End"));
    e_lbl.add_css_class("dim-subtitle");
    e_lbl.set_halign(Align::Start);
    end_col.append(&e_lbl);
    end_col.append(&end_dd);
    time_row.append(&end_col);

    // Duration entry
    let dur_col = GtkBox::new(Orientation::Vertical, 4);
    dur_col.set_hexpand(true);
    let d_lbl = Label::new(Some("Duration"));
    d_lbl.add_css_class("dim-subtitle");
    d_lbl.set_halign(Align::Start);
    let dur_entry = Entry::new();
    dur_entry.set_placeholder_text(Some("1h 30m"));
    dur_entry.set_text(&TempoDurationFormatter::format(*duration_secs.borrow()));
    dur_col.append(&d_lbl);
    dur_col.append(&dur_entry);
    time_row.append(&dur_col);

    outer.append(&time_row);

    // Quick duration presets
    let presets_row = GtkBox::new(Orientation::Horizontal, 6);
    outer.append(&presets_row);

    // 3. Description
    let desc_lbl = Label::new(Some("Description"));
    desc_lbl.add_css_class("detail-card-title");
    desc_lbl.set_halign(Align::Start);
    outer.append(&desc_lbl);

    let desc_buf = TextBuffer::new(None);
    desc_buf.set_text(&draft.initial_description);
    let desc_tv = TextView::with_buffer(&desc_buf);
    desc_tv.set_wrap_mode(WrapMode::WordChar);
    desc_tv.set_top_margin(6);
    desc_tv.set_bottom_margin(6);
    desc_tv.set_left_margin(8);
    desc_tv.set_right_margin(8);
    let desc_scroll = ScrolledWindow::builder()
        .min_content_height(76)
        .max_content_height(120)
        .child(&desc_tv)
        .build();
    desc_scroll.add_css_class("card");
    outer.append(&desc_scroll);

    let error_lbl = Label::new(None);
    error_lbl.add_css_class("error");
    error_lbl.set_halign(Align::Start);
    error_lbl.set_wrap(true);
    error_lbl.set_visible(false);
    outer.append(&error_lbl);

    outer.append(&Separator::new(Orientation::Horizontal));

    // Footer buttons
    let footer = GtkBox::new(Orientation::Horizontal, 8);
    let hint = Label::new(Some(if is_editing {
        "Ctrl+Enter to save changes"
    } else {
        "Ctrl+Enter to log time"
    }));
    hint.add_css_class("dim-subtitle");
    hint.set_hexpand(true);
    hint.set_halign(Align::Start);
    let cancel_btn = Button::with_label("Cancel");
    let submit_btn = Button::with_label(if is_editing {
        "Save Changes"
    } else {
        "Log Time"
    });
    submit_btn.add_css_class("suggested-action");
    footer.append(&hint);
    footer.append(&cancel_btn);
    footer.append(&submit_btn);
    outer.append(&footer);

    dialog.set_child(Some(&outer));

    let refresh_time_ui: Rc<dyn Fn()> = {
        let start_secs = Rc::clone(&start_secs);
        let duration_secs = Rc::clone(&duration_secs);
        let start_dd = start_dd.clone();
        let end_dd = end_dd.clone();
        let dur_entry = dur_entry.clone();
        let range_lbl = range_lbl.clone();
        let submit_btn = submit_btn.clone();
        let selected_issue = Rc::clone(&selected_issue);
        let is_submitting = Rc::clone(&is_submitting);
        let suppress = Rc::clone(&suppress_sync);
        Rc::new(move || {
            let s = *start_secs.borrow();
            let d = *duration_secs.borrow();
            let e = (s + d).min(86_400);
            range_lbl.set_text(&format!(
                "{} – {}",
                TempoDurationFormatter::format_clock(s),
                TempoDurationFormatter::format_clock(e)
            ));

            *suppress.borrow_mut() = true;
            start_dd.set_selected(((s / 900).clamp(0, 95)) as u32);
            let snapped_end = (((e + 450) / 900) * 900).clamp(900, 86_400);
            end_dd.set_selected(((snapped_end / 900 - 1).clamp(0, 95)) as u32);
            let parsed_ok = TempoDurationFormatter::parse_duration_seconds(&dur_entry.text()).is_some();
            *suppress.borrow_mut() = false;

            submit_btn.set_sensitive(
                selected_issue.borrow().is_some() && parsed_ok && !*is_submitting.borrow(),
            );
        })
    };

    // Quick preset chips
    for &(label, secs) in QUICK_DURATIONS {
        let chip = Button::with_label(label);
        chip.add_css_class("flat");
        chip.add_css_class("status-pill");
        let ss = Rc::clone(&start_secs);
        let ds = Rc::clone(&duration_secs);
        let de = dur_entry.clone();
        let sup = Rc::clone(&suppress_sync);
        let refresh = Rc::clone(&refresh_time_ui);
        chip.connect_clicked(move |_| {
            let clamped = secs.min((86_400 - *ss.borrow()).max(900));
            *ds.borrow_mut() = clamped;
            *sup.borrow_mut() = true;
            de.set_text(&TempoDurationFormatter::format(clamped));
            *sup.borrow_mut() = false;
            refresh();
        });
        presets_row.append(&chip);
    }

    // Start / End / Duration wiring
    {
        let ss = Rc::clone(&start_secs);
        let ds = Rc::clone(&duration_secs);
        let de = dur_entry.clone();
        let sup = Rc::clone(&suppress_sync);
        let refresh = Rc::clone(&refresh_time_ui);
        start_dd.connect_selected_notify(move |dd| {
            if *sup.borrow() {
                return;
            }
            let new_start = (dd.selected() as i32) * 900;
            *ss.borrow_mut() = new_start;
            if new_start + *ds.borrow() > 86_400 {
                let clamped = (86_400 - new_start).max(900);
                *ds.borrow_mut() = clamped;
                *sup.borrow_mut() = true;
                de.set_text(&TempoDurationFormatter::format(clamped));
                *sup.borrow_mut() = false;
            }
            refresh();
        });
    }
    {
        let ss = Rc::clone(&start_secs);
        let ds = Rc::clone(&duration_secs);
        let de = dur_entry.clone();
        let sup = Rc::clone(&suppress_sync);
        let refresh = Rc::clone(&refresh_time_ui);
        end_dd.connect_selected_notify(move |dd| {
            if *sup.borrow() {
                return;
            }
            let new_end = ((dd.selected() as i32) + 1) * 900;
            let diff = (new_end - *ss.borrow()).max(900);
            *ds.borrow_mut() = diff;
            *sup.borrow_mut() = true;
            de.set_text(&TempoDurationFormatter::format(diff));
            *sup.borrow_mut() = false;
            refresh();
        });
    }
    {
        let ss = Rc::clone(&start_secs);
        let ds = Rc::clone(&duration_secs);
        let sup = Rc::clone(&suppress_sync);
        let refresh = Rc::clone(&refresh_time_ui);
        dur_entry.connect_changed(move |e| {
            if *sup.borrow() {
                return;
            }
            if let Some(parsed) = TempoDurationFormatter::parse_duration_seconds(&e.text()) {
                let clamped = parsed.min((86_400 - *ss.borrow()).max(900));
                *ds.borrow_mut() = clamped;
            }
            refresh();
        });
    }

    // Issue Picker builder (re-renders when issue selected/cleared or favorite toggled)
    type RenderPickerFn = Rc<RefCell<Option<Rc<dyn Fn()>>>>;
    let render_issue_picker: RenderPickerFn = Rc::new(RefCell::new(None));
    {
        let issue_slot = issue_slot.clone();
        let selected_issue = Rc::clone(&selected_issue);
        let remote_hits = Rc::clone(&remote_hits);
        let search_task = Rc::clone(&search_task);
        let state = Rc::clone(&state);
        let runtime = runtime.clone();
        let service = Arc::clone(&service);
        let callbacks = callbacks.clone();
        let refresh_time_ui = Rc::clone(&refresh_time_ui);
        let self_ref = Rc::clone(&render_issue_picker);

        *render_issue_picker.borrow_mut() = Some(Rc::new(move || {
            while let Some(c) = issue_slot.first_child() {
                issue_slot.remove(&c);
            }

            if let Some(issue) = selected_issue.borrow().clone() {
                let card = GtkBox::new(Orientation::Horizontal, 8);
                card.add_css_class("detail-card");
                card.append(&build_issue_type_badge(&issue.issue_type_name));

                let col = GtkBox::new(Orientation::Vertical, 1);
                col.set_hexpand(true);
                let kl = Label::new(Some(&issue.key));
                kl.add_css_class("mono-key");
                kl.set_halign(Align::Start);
                let sl = Label::new(Some(&issue.summary));
                sl.set_halign(Align::Start);
                sl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                col.append(&kl);
                col.append(&sl);
                card.append(&col);

                let is_fav = state.borrow().is_favorite_issue(&issue.key);
                let star_btn = Button::from_icon_name(if is_fav {
                    "starred-symbolic"
                } else {
                    "non-starred-symbolic"
                });
                star_btn.add_css_class("flat");
                star_btn.set_tooltip_text(Some(if is_fav {
                    "Remove from Favorites"
                } else {
                    "Add to Favorites"
                }));
                {
                    let iss = issue.clone();
                    let on_fav = Rc::clone(&callbacks.on_toggle_favorite);
                    let rerender = Rc::clone(&self_ref);
                    star_btn.connect_clicked(move |_| {
                        on_fav(iss.clone());
                        if let Some(f) = rerender.borrow().as_ref() {
                            f();
                        }
                    });
                }
                card.append(&star_btn);

                let clear_btn = Button::from_icon_name("window-close-symbolic");
                clear_btn.add_css_class("flat");
                clear_btn.set_tooltip_text(Some("Change / reassign issue"));
                {
                    let sel = Rc::clone(&selected_issue);
                    let rem = Rc::clone(&remote_hits);
                    let rerender = Rc::clone(&self_ref);
                    clear_btn.connect_clicked(move |_| {
                        *sel.borrow_mut() = None;
                        rem.borrow_mut().clear();
                        if let Some(f) = rerender.borrow().as_ref() {
                            f();
                        }
                    });
                }
                card.append(&clear_btn);
                issue_slot.append(&card);
                refresh_time_ui();
                return;
            }

            // Searchable list (Favorites + Recent/Board + debounced Jira search)
            let search = SearchEntry::new();
            search.set_placeholder_text(Some("Search by issue key (e.g. JRF-404) or summary…"));
            issue_slot.append(&search);

            let list_box = GtkBox::new(Orientation::Vertical, 2);
            let sc = ScrolledWindow::builder()
                .hscrollbar_policy(PolicyType::Never)
                .vscrollbar_policy(PolicyType::Automatic)
                .min_content_height(150)
                .max_content_height(190)
                .child(&list_box)
                .build();
            sc.add_css_class("card");
            issue_slot.append(&sc);

            let populate_list: Rc<dyn Fn(&str)> = {
                let list_box = list_box.clone();
                let state = Rc::clone(&state);
                let remote_hits = Rc::clone(&remote_hits);
                let selected_issue = Rc::clone(&selected_issue);
                let callbacks = callbacks.clone();
                let rerender = Rc::clone(&self_ref);

                Rc::new(move |raw_q: &str| {
                    while let Some(c) = list_box.first_child() {
                        list_box.remove(&c);
                    }
                    let q = raw_q.trim().to_lowercase();
                    let st = state.borrow();
                    let favs: Vec<TempoIssueSummary> = st
                        .tempo_favorites
                        .iter()
                        .filter(|i| {
                            q.is_empty()
                                || i.key.to_lowercase().contains(&q)
                                || i.summary.to_lowercase().contains(&q)
                        })
                        .cloned()
                        .collect();

                    let mut seen: HashSet<String> =
                        favs.iter().map(|f| f.key.to_ascii_uppercase()).collect();
                    let mut others = Vec::new();
                    for item in st
                        .tempo_candidate_issues()
                        .into_iter()
                        .chain(remote_hits.borrow().iter().cloned())
                    {
                        if (q.is_empty()
                            || item.key.to_lowercase().contains(&q)
                            || item.summary.to_lowercase().contains(&q))
                            && seen.insert(item.key.to_ascii_uppercase())
                        {
                            others.push(item);
                        }
                    }
                    others.truncate(if q.is_empty() { 8 } else { 10 });
                    drop(st);

                    let append_row = |item: TempoIssueSummary, is_fav: bool| {
                        let row = GtkBox::new(Orientation::Horizontal, 6);
                        let pick_btn = Button::new();
                        pick_btn.add_css_class("flat");
                        pick_btn.set_hexpand(true);
                        let h = GtkBox::new(Orientation::Horizontal, 6);
                        h.append(&build_issue_type_badge(&item.issue_type_name));
                        let kl = Label::new(Some(&item.key));
                        kl.add_css_class("mono-key");
                        let sl = Label::new(Some(&item.summary));
                        sl.set_halign(Align::Start);
                        sl.set_hexpand(true);
                        sl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                        h.append(&kl);
                        h.append(&sl);
                        pick_btn.set_child(Some(&h));
                        {
                            let sel = Rc::clone(&selected_issue);
                            let rr = Rc::clone(&rerender);
                            let it = item.clone();
                            pick_btn.connect_clicked(move |_| {
                                *sel.borrow_mut() = Some(it.clone());
                                if let Some(f) = rr.borrow().as_ref() {
                                    f();
                                }
                            });
                        }

                        let star = Button::from_icon_name(if is_fav {
                            "starred-symbolic"
                        } else {
                            "non-starred-symbolic"
                        });
                        star.add_css_class("flat");
                        {
                            let on_fav = Rc::clone(&callbacks.on_toggle_favorite);
                            let rr = Rc::clone(&rerender);
                            let it = item.clone();
                            star.connect_clicked(move |_| {
                                on_fav(it.clone());
                                if let Some(f) = rr.borrow().as_ref() {
                                    f();
                                }
                            });
                        }

                        row.append(&pick_btn);
                        row.append(&star);
                        list_box.append(&row);
                    };

                    if !favs.is_empty() {
                        let h = Label::new(Some("★ Favorites"));
                        h.add_css_class("sidebar-section-header");
                        h.set_halign(Align::Start);
                        list_box.append(&h);
                        for f in favs {
                            append_row(f, true);
                        }
                    }
                    if !others.is_empty() {
                        let h = Label::new(Some(if q.is_empty() {
                            "Recent & Board"
                        } else {
                            "Search Results"
                        }));
                        h.add_css_class("sidebar-section-header");
                        h.set_halign(Align::Start);
                        list_box.append(&h);
                        for o in others {
                            append_row(o, false);
                        }
                    }
                    if list_box.first_child().is_none() {
                        let empty = Label::new(Some("No matching Jira issues found."));
                        empty.add_css_class("dim-subtitle");
                        empty.set_margin_top(16);
                        list_box.append(&empty);
                    }
                })
            };

            populate_list("");

            {
                let pop = Rc::clone(&populate_list);
                let rt = runtime.clone();
                let svc = Arc::clone(&service);
                let rem = Rc::clone(&remote_hits);
                let task_ref = Rc::clone(&search_task);
                let search_ref = search.clone();
                search.connect_search_changed(move |e| {
                    if let Some(prev) = task_ref.borrow_mut().take() {
                        prev.cancel();
                    }
                    let q = e.text().to_string();
                    pop(&q);
                    let trimmed = q.trim().to_string();
                    if trimmed.len() >= 2 {
                        let svc = Arc::clone(&svc);
                        let rem_done = Rc::clone(&rem);
                        let pop_done = Rc::clone(&pop);
                        let s_done = search_ref.clone();
                        let h = rt.spawn_debounced_ui(
                            250,
                            move || async move { svc.search_issues(trimmed, 10, None).await },
                            move |res| {
                                if let Ok(tickets) = res {
                                    let mapped: Vec<TempoIssueSummary> = tickets
                                        .into_iter()
                                        .map(|t| TempoIssueSummary {
                                            id: t.id.parse::<i64>().unwrap_or(0),
                                            key: t.key,
                                            summary: t.summary,
                                            issue_type_name: t.issue_type_name,
                                            status_name: Some(t.status.name),
                                        })
                                        .collect();
                                    *rem_done.borrow_mut() = mapped;
                                    pop_done(&s_done.text());
                                }
                            },
                        );
                        *task_ref.borrow_mut() = Some(h);
                    }
                });
            }

            refresh_time_ui();
            search.grab_focus();
        }));
    }

    if let Some(f) = render_issue_picker.borrow().as_ref() {
        f();
    }

    // Submit logic
    let do_submit: Rc<dyn Fn()> = {
        let selected_issue = Rc::clone(&selected_issue);
        let selected_date = Rc::clone(&selected_date);
        let start_secs = Rc::clone(&start_secs);
        let dur_entry = dur_entry.clone();
        let desc_buf = desc_buf.clone();
        let is_submitting = Rc::clone(&is_submitting);
        let error_lbl = error_lbl.clone();
        let refresh = Rc::clone(&refresh_time_ui);
        let editing_worklog = draft.editing_worklog.clone();
        let runtime = runtime.clone();
        let service = Arc::clone(&service);
        let dialog = dialog.clone();
        let on_saved = Rc::clone(&callbacks.on_saved);

        Rc::new(move || {
            if *is_submitting.borrow() {
                return;
            }
            let Some(issue) = selected_issue.borrow().clone() else {
                return;
            };
            let Some(seconds) = TempoDurationFormatter::parse_duration_seconds(&dur_entry.text())
            else {
                return;
            };
            let start = *start_secs.borrow();
            let date_key = TempoWeekMath::date_key(*selected_date.borrow());
            let desc = desc_buf
                .text(&desc_buf.start_iter(), &desc_buf.end_iter(), false)
                .trim()
                .to_string();
            let desc_opt = (!desc.is_empty()).then_some(desc);

            *is_submitting.borrow_mut() = true;
            error_lbl.set_visible(false);
            refresh();

            let svc = Arc::clone(&service);
            let existing = editing_worklog.clone();
            let old_id = existing.as_ref().map(|w| w.id);
            let is_sub_done = Rc::clone(&is_submitting);
            let err_done = error_lbl.clone();
            let dlg_done = dialog.clone();
            let cb_done = Rc::clone(&on_saved);
            let refresh_done = Rc::clone(&refresh);

            runtime.spawn_ui(
                async move {
                    if let Some(ex) = existing {
                        svc.update_worklog(ex, Some(issue), date_key, start, seconds, desc_opt)
                            .await
                    } else {
                        svc.log_worklog(issue, date_key, start, seconds, desc_opt)
                            .await
                    }
                },
                move |res| {
                    *is_sub_done.borrow_mut() = false;
                    match res {
                        Ok(saved) => {
                            cb_done(old_id, saved);
                            dlg_done.close();
                        }
                        Err(e) => {
                            err_done.set_text(&e.to_string());
                            err_done.set_visible(true);
                            refresh_done();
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
    {
        let task = Rc::clone(&search_task);
        dialog.connect_closed(move |_| {
            if let Some(t) = task.borrow_mut().take() {
                t.cancel();
            }
        });
    }

    dialog.present(Some(window));
}
