use std::cell::RefCell;
use std::collections::HashSet;
use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use gtk4::gdk;
use gtk4::{
    Align, Box as GtkBox, Button, EventControllerKey, Label, ListBox, ListBoxRow, Orientation,
    PolicyType, ScrolledWindow, SearchEntry, SelectionMode, Separator,
};

use jiraffe_core::models::{Ticket, TicketStatus};
use jiraffe_core::state::{JiraLinkTarget, TicketKeyParser};

use crate::runtime::{AppRuntime, TaskHandle};
use crate::service::CoreService;
use crate::state::AppState;
use crate::ui::icons::{build_issue_type_badge, build_status_badge};

#[derive(Clone)]
enum QuickOpenSource {
    DirectKey,
    Recent,
    Board,
    Remote,
}

#[derive(Clone)]
struct QuickOpenItem {
    key: String,
    summary: Option<String>,
    issue_type_name: String,
    status: Option<TicketStatus>,
    source: QuickOpenSource,
    preview_ticket: Option<Ticket>,
    is_synthetic_summary: bool,
}

pub type OpenByKeyCallback = Rc<dyn Fn(String, Option<String>, String, Option<String>)>;

#[derive(Clone)]
pub struct QuickOpenCallbacks {
    pub on_open_ticket: Rc<dyn Fn(Ticket, Option<String>)>,
    pub on_open_by_key: OpenByKeyCallback,
    pub on_clear_recents: Rc<dyn Fn()>,
}

pub fn present_quick_open_dialog(
    window: &adw::ApplicationWindow,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    state: Rc<RefCell<AppState>>,
    callbacks: QuickOpenCallbacks,
) {
    let dialog = adw::Dialog::builder()
        .title("Quick Open")
        .content_width(580)
        .content_height(430)
        .build();

    let outer = GtkBox::new(Orientation::Vertical, 0);

    // Top search bar
    let search_bar = GtkBox::new(Orientation::Horizontal, 8);
    search_bar.set_margin_top(12);
    search_bar.set_margin_bottom(10);
    search_bar.set_margin_start(14);
    search_bar.set_margin_end(14);

    let entry = SearchEntry::new();
    entry.set_hexpand(true);
    entry.set_placeholder_text(Some(
        "Open ticket (e.g. JRF-404), paste Jira URL, or search…",
    ));
    search_bar.append(&entry);

    let spinner = adw::Spinner::new();
    spinner.set_visible(false);
    search_bar.append(&spinner);

    outer.append(&search_bar);
    outer.append(&Separator::new(Orientation::Horizontal));

    let section_label = Label::new(Some("Recent Tickets"));
    section_label.set_halign(Align::Start);
    section_label.add_css_class("sidebar-section-header");
    section_label.set_margin_start(6);
    outer.append(&section_label);

    let list = ListBox::new();
    list.set_selection_mode(SelectionMode::Single);
    list.add_css_class("navigation-sidebar");

    let empty_lbl = Label::new(Some(
        "Type a ticket key like JRF-404, paste a Jira URL, or search by summary.",
    ));
    empty_lbl.add_css_class("dim-subtitle");
    empty_lbl.set_margin_top(28);
    empty_lbl.set_margin_bottom(28);
    empty_lbl.set_wrap(true);
    empty_lbl.set_visible(false);

    let scroller = ScrolledWindow::builder()
        .hscrollbar_policy(PolicyType::Never)
        .vscrollbar_policy(PolicyType::Automatic)
        .vexpand(true)
        .child(&list)
        .build();

    outer.append(&empty_lbl);
    outer.append(&scroller);
    outer.append(&Separator::new(Orientation::Horizontal));

    // Footer bar
    let footer = GtkBox::new(Orientation::Horizontal, 12);
    footer.set_margin_top(8);
    footer.set_margin_bottom(8);
    footer.set_margin_start(14);
    footer.set_margin_end(14);

    let hints = Label::new(Some("↑↓ Navigate   ↵ Open in Tab   Esc Close"));
    hints.add_css_class("dim-subtitle");
    hints.set_hexpand(true);
    hints.set_halign(Align::Start);
    footer.append(&hints);

    let clear_recents_btn = Button::with_label("Clear Recents");
    clear_recents_btn.add_css_class("flat");
    footer.append(&clear_recents_btn);
    outer.append(&footer);

    dialog.set_child(Some(&outer));

    let displayed_items: Rc<RefCell<Vec<QuickOpenItem>>> = Rc::new(RefCell::new(Vec::new()));
    let remote_matches: Rc<RefCell<Vec<Ticket>>> = Rc::new(RefCell::new(Vec::new()));
    let cached_direct: Rc<RefCell<Option<JiraLinkTarget>>> = Rc::new(RefCell::new(None));
    let search_task: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));

    let rebuild: Rc<dyn Fn(&str)> = {
        let state = Rc::clone(&state);
        let list = list.clone();
        let empty_lbl = empty_lbl.clone();
        let scroller = scroller.clone();
        let section_label = section_label.clone();
        let clear_recents_btn = clear_recents_btn.clone();
        let displayed_items = Rc::clone(&displayed_items);
        let remote_matches = Rc::clone(&remote_matches);
        let cached_direct = Rc::clone(&cached_direct);

        Rc::new(move |raw_query: &str| {
            let trimmed = raw_query.trim();
            let jira_host = state.borrow().active_config.as_ref().and_then(|c| {
                url::Url::parse(&c.base_url)
                    .ok()
                    .and_then(|u| u.host_str().map(ToOwned::to_owned))
            });
            let direct = TicketKeyParser::extract_link_target(trimmed, jira_host.as_deref());
            *cached_direct.borrow_mut() = direct.clone();

            let items = build_items(
                trimmed,
                direct.as_ref(),
                &state.borrow(),
                &remote_matches.borrow(),
            );
            *displayed_items.borrow_mut() = items.clone();

            clear_recents_btn
                .set_visible(trimmed.is_empty() && !state.borrow().tabs.recent_tickets.is_empty());
            section_label.set_visible(trimmed.is_empty() && !items.is_empty());

            while let Some(child) = list.first_child() {
                list.remove(&child);
            }

            if items.is_empty() {
                scroller.set_visible(false);
                empty_lbl.set_visible(true);
                empty_lbl.set_text(if trimmed.is_empty() {
                    "No recent tickets yet. Type a ticket key (e.g. JRF-404), paste a Jira URL, or search by title."
                } else {
                    "No matching tickets found. Type an exact key like JRF-404 to open directly."
                });
                return;
            }

            empty_lbl.set_visible(false);
            scroller.set_visible(true);

            for item in &items {
                list.append(&make_quick_open_row(item));
            }
            if let Some(first_row) = list.row_at_index(0) {
                list.select_row(Some(&first_row));
            }
        })
    };

    let open_index: Rc<dyn Fn(usize)> = {
        let displayed_items = Rc::clone(&displayed_items);
        let cached_direct = Rc::clone(&cached_direct);
        let callbacks = callbacks.clone();
        let dialog = dialog.clone();
        Rc::new(move |idx: usize| {
            let item = displayed_items.borrow().get(idx).cloned();
            let direct = cached_direct.borrow().clone();
            if let Some(it) = item {
                let comment_id = match it.source {
                    QuickOpenSource::DirectKey => direct.and_then(|d| d.comment_id),
                    _ => None,
                };
                dialog.close();
                if let Some(preview) = it.preview_ticket {
                    (callbacks.on_open_ticket)(preview, comment_id);
                } else {
                    let summary = if it.is_synthetic_summary {
                        None
                    } else {
                        it.summary
                    };
                    (callbacks.on_open_by_key)(it.key, summary, it.issue_type_name, comment_id);
                }
            } else if let Some(target) = direct {
                dialog.close();
                (callbacks.on_open_by_key)(
                    target.ticket_key,
                    None,
                    "Task".into(),
                    target.comment_id,
                );
            }
        })
    };

    // Row click activates item
    {
        let open_index = Rc::clone(&open_index);
        list.connect_row_activated(move |_, row| {
            let idx = row.index();
            if idx >= 0 {
                open_index(idx as usize);
            }
        });
    }

    // Clear recents
    {
        let on_clear = Rc::clone(&callbacks.on_clear_recents);
        let rebuild = Rc::clone(&rebuild);
        let entry = entry.clone();
        clear_recents_btn.connect_clicked(move |_| {
            on_clear();
            rebuild(&entry.text());
        });
    }

    // Search changed -> instant local rebuild + debounced remote search
    {
        let rebuild = Rc::clone(&rebuild);
        let runtime = runtime.clone();
        let service = Arc::clone(&service);
        let state = Rc::clone(&state);
        let remote_matches = Rc::clone(&remote_matches);
        let search_task = Rc::clone(&search_task);
        let spinner = spinner.clone();
        let entry_ref = entry.clone();

        entry.connect_search_changed(move |e| {
            let q = e.text().to_string();
            if let Some(prev) = search_task.borrow_mut().take() {
                prev.cancel();
            }
            rebuild(&q);

            let trimmed = q.trim().to_string();
            if trimmed.len() < 2 {
                remote_matches.borrow_mut().clear();
                spinner.set_visible(false);
                return;
            }

            let est_field = Some(state.borrow().estimation_field_id());
            let svc = Arc::clone(&service);
            let spinner_done = spinner.clone();
            let remote_done = Rc::clone(&remote_matches);
            let rebuild_done = Rc::clone(&rebuild);
            let entry_done = entry_ref.clone();

            spinner.set_visible(true);
            let handle = runtime.spawn_debounced_ui(
                220,
                move || async move { svc.search_issues(trimmed, 10, est_field).await },
                move |res| {
                    spinner_done.set_visible(false);
                    if let Ok(hits) = res {
                        *remote_done.borrow_mut() = hits;
                        rebuild_done(&entry_done.text());
                    }
                },
            );
            *search_task.borrow_mut() = Some(handle);
        });
    }

    // Keyboard navigation on search entry (Up / Down / Return / Esc)
    {
        let list_nav = list.clone();
        let open_index_nav = Rc::clone(&open_index);
        let dialog_esc = dialog.clone();
        let key_ctrl = EventControllerKey::new();
        key_ctrl.connect_key_pressed(move |_, key, _, _| match key {
            gdk::Key::Down => {
                let next = list_nav
                    .selected_row()
                    .map(|r| r.index() + 1)
                    .unwrap_or(0);
                if let Some(row) = list_nav.row_at_index(next) {
                    list_nav.select_row(Some(&row));
                }
                gtk4::glib::Propagation::Stop
            }
            gdk::Key::Up => {
                let prev = list_nav
                    .selected_row()
                    .map(|r| (r.index() - 1).max(0))
                    .unwrap_or(0);
                if let Some(row) = list_nav.row_at_index(prev) {
                    list_nav.select_row(Some(&row));
                }
                gtk4::glib::Propagation::Stop
            }
            gdk::Key::Return | gdk::Key::KP_Enter => {
                let idx = list_nav
                    .selected_row()
                    .map(|r| r.index().max(0) as usize)
                    .unwrap_or(0);
                open_index_nav(idx);
                gtk4::glib::Propagation::Stop
            }
            gdk::Key::Escape => {
                dialog_esc.close();
                gtk4::glib::Propagation::Stop
            }
            _ => gtk4::glib::Propagation::Proceed,
        });
        entry.add_controller(key_ctrl);
    }

    // Cancel pending search when dialog closes
    {
        let search_task = Rc::clone(&search_task);
        dialog.connect_closed(move |_| {
            if let Some(prev) = search_task.borrow_mut().take() {
                prev.cancel();
            }
        });
    }

    rebuild("");
    dialog.present(Some(window));
    entry.grab_focus();
}

fn build_items(
    trimmed: &str,
    direct: Option<&JiraLinkTarget>,
    state: &AppState,
    remote_matches: &[Ticket],
) -> Vec<QuickOpenItem> {
    if trimmed.is_empty() {
        return state
            .tabs
            .recent_tickets
            .iter()
            .map(|r| QuickOpenItem {
                key: r.key.clone(),
                summary: r.summary.clone(),
                issue_type_name: r.issue_type_name.clone(),
                status: None,
                source: QuickOpenSource::Recent,
                preview_ticket: None,
                is_synthetic_summary: false,
            })
            .collect();
    }

    let mut items = Vec::new();
    let mut seen = HashSet::new();
    let local = state.local_board_ticket_matches(trimmed, 8);
    let is_url =
        trimmed.to_ascii_lowercase().starts_with("http://") || trimmed.to_ascii_lowercase().starts_with("https://");

    if let Some(target) = direct {
        let key = &target.ticket_key;
        if let Some(exact) = local
            .iter()
            .find(|t| t.key.eq_ignore_ascii_case(key))
            .or_else(|| remote_matches.iter().find(|t| t.key.eq_ignore_ascii_case(key)))
        {
            seen.insert(exact.key.to_ascii_uppercase());
            items.push(QuickOpenItem {
                key: exact.key.clone(),
                summary: Some(exact.summary.clone()),
                issue_type_name: exact.issue_type_name.clone(),
                status: Some(exact.status.clone()),
                source: QuickOpenSource::DirectKey,
                preview_ticket: Some(exact.clone()),
                is_synthetic_summary: false,
            });
        } else {
            let recent = state
                .tabs
                .recent_tickets
                .iter()
                .find(|r| r.key.eq_ignore_ascii_case(key));
            seen.insert(key.to_ascii_uppercase());
            let fallback = if target.comment_id.is_some() {
                "Jump to comment from Jira URL"
            } else if is_url {
                "Extracted from Jira URL"
            } else {
                "Open ticket in new tab"
            };
            items.push(QuickOpenItem {
                key: key.clone(),
                summary: Some(
                    recent
                        .and_then(|r| r.summary.clone())
                        .unwrap_or_else(|| fallback.into()),
                ),
                issue_type_name: recent
                    .map(|r| r.issue_type_name.clone())
                    .unwrap_or_else(|| "Task".into()),
                status: None,
                source: QuickOpenSource::DirectKey,
                preview_ticket: None,
                is_synthetic_summary: recent.and_then(|r| r.summary.as_ref()).is_none(),
            });
        }
    }

    for ticket in local {
        if seen.insert(ticket.key.to_ascii_uppercase()) {
            items.push(QuickOpenItem {
                key: ticket.key.clone(),
                summary: Some(ticket.summary.clone()),
                issue_type_name: ticket.issue_type_name.clone(),
                status: Some(ticket.status.clone()),
                source: QuickOpenSource::Board,
                preview_ticket: Some(ticket),
                is_synthetic_summary: false,
            });
        }
    }

    for ticket in remote_matches {
        if seen.insert(ticket.key.to_ascii_uppercase()) {
            items.push(QuickOpenItem {
                key: ticket.key.clone(),
                summary: Some(ticket.summary.clone()),
                issue_type_name: ticket.issue_type_name.clone(),
                status: Some(ticket.status.clone()),
                source: QuickOpenSource::Remote,
                preview_ticket: Some(ticket.clone()),
                is_synthetic_summary: false,
            });
        }
    }

    items
}

fn make_quick_open_row(item: &QuickOpenItem) -> ListBoxRow {
    let row = ListBoxRow::new();
    let hbox = GtkBox::new(Orientation::Horizontal, 10);
    hbox.set_margin_top(6);
    hbox.set_margin_bottom(6);
    hbox.set_margin_start(10);
    hbox.set_margin_end(10);

    hbox.append(&build_issue_type_badge(&item.issue_type_name));

    let key_lbl = Label::new(Some(&item.key));
    key_lbl.add_css_class("mono-key");
    hbox.append(&key_lbl);

    if let Some(sum) = item.summary.as_deref().filter(|s| !s.is_empty()) {
        let sum_lbl = Label::new(Some(sum));
        sum_lbl.set_hexpand(true);
        sum_lbl.set_halign(Align::Start);
        sum_lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
        hbox.append(&sum_lbl);
    } else {
        let spacer = GtkBox::new(Orientation::Horizontal, 0);
        spacer.set_hexpand(true);
        hbox.append(&spacer);
    }

    if let Some(status) = &item.status {
        hbox.append(&build_status_badge(status));
    } else {
        let tag = match item.source {
            QuickOpenSource::DirectKey => Some("Open"),
            QuickOpenSource::Recent => Some("Recent"),
            _ => None,
        };
        if let Some(t) = tag {
            let lbl = Label::new(Some(t));
            lbl.add_css_class("dim-subtitle");
            hbox.append(&lbl);
        }
    }

    row.set_child(Some(&hbox));
    row
}
