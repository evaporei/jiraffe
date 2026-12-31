use std::cell::RefCell;
use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use gtk4::{
    Align, Box as GtkBox, Button, Label, MenuButton, Orientation, PolicyType, Popover,
    ScrolledWindow, SearchEntry, Separator, ToggleButton,
};

use jiraffe_core::models::{Assignee, JiraPriorityOption, JiraTransition, Ticket};

use crate::runtime::{AppRuntime, TaskHandle};
use crate::service::CoreService;
use crate::state::AppState;
use crate::ui::board::filter_bar::{build_filter_bar, FilterBarCallbacks};
use crate::ui::board::sprint_section::build_sprint_section;
use crate::ui::board::ticket_row::TicketRowCallbacks;
use crate::ui::icons::{open_external_url, AvatarCache};

#[derive(Clone)]
pub struct BacklogCallbacks {
    pub on_refresh: Rc<dyn Fn()>,
    pub on_open_settings: Rc<dyn Fn()>,
    pub on_search_changed: Rc<dyn Fn(String)>,
    pub on_toggle_hide_empty: Rc<dyn Fn(bool)>,
    pub on_expand_all: Rc<dyn Fn()>,
    pub on_collapse_all: Rc<dyn Fn()>,
    pub on_zoom_in: Rc<dyn Fn()>,
    pub on_zoom_out: Rc<dyn Fn()>,
    pub on_zoom_reset: Rc<dyn Fn()>,
    pub on_toggle_section: Rc<dyn Fn(String)>,
    pub on_toggle_assignee: Rc<dyn Fn(String)>,
    pub on_toggle_status_include: Rc<dyn Fn(String)>,
    pub on_toggle_status_exclude: Rc<dyn Fn(String)>,
    pub on_clear_filters: Rc<dyn Fn()>,
    pub on_select_ticket: Rc<dyn Fn(String)>,
    pub on_open_ticket: Rc<dyn Fn(Ticket)>,
    pub on_move_ticket: Rc<dyn Fn(String, String)>,
    pub on_update_summary: Rc<dyn Fn(Ticket, String)>,
    pub on_update_status: Rc<dyn Fn(Ticket, JiraTransition)>,
    pub on_update_priority: Rc<dyn Fn(Ticket, JiraPriorityOption)>,
    pub on_update_story_points: Rc<dyn Fn(Ticket, Option<f64>)>,
    pub on_update_assignee: Rc<dyn Fn(Ticket, Option<Assignee>)>,
}

pub struct BacklogView {
    pub root: adw::ToolbarView,
    title_widget: adw::WindowTitle,
    search_entry: SearchEntry,
    hide_empty_btn: ToggleButton,
    updated_label: Label,
    refresh_btn: Button,
    banner: adw::Banner,
    filter_slot: GtkBox,
    body_slot: GtkBox,
    window: adw::ApplicationWindow,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    avatars: Rc<RefCell<AvatarCache>>,
    callbacks: BacklogCallbacks,
    board_web_url: Rc<RefCell<Option<String>>>,
    suppress_search_signal: Rc<RefCell<bool>>,
    suppress_hide_empty_signal: Rc<RefCell<bool>>,
    _debounce_task: Rc<RefCell<Option<TaskHandle>>>,
}

impl BacklogView {
    pub fn new(
        window: adw::ApplicationWindow,
        runtime: AppRuntime,
        service: Arc<CoreService>,
        avatars: Rc<RefCell<AvatarCache>>,
        callbacks: BacklogCallbacks,
    ) -> Rc<Self> {
        let header = adw::HeaderBar::new();
        let title_widget = adw::WindowTitle::new("Scrum Board", "");
        header.set_title_widget(Some(&title_widget));

        let search_entry = SearchEntry::new();
        search_entry.set_placeholder_text(Some("Filter board (Ctrl+F)"));
        search_entry.set_width_chars(22);

        let hide_empty_btn = ToggleButton::new();
        hide_empty_btn.set_icon_name("funnel-symbolic");
        hide_empty_btn.set_tooltip_text(Some("Hide empty future sprints"));

        // View Options popover menu
        let board_web_url: Rc<RefCell<Option<String>>> = Rc::new(RefCell::new(None));
        let options_btn = MenuButton::builder()
            .icon_name("view-more-symbolic")
            .tooltip_text("Board view options")
            .build();
        {
            let pop_box = GtkBox::new(Orientation::Vertical, 2);
            pop_box.set_margin_top(6);
            pop_box.set_margin_bottom(6);
            pop_box.set_margin_start(6);
            pop_box.set_margin_end(6);

            let pop = Popover::new();
            pop.set_child(Some(&pop_box));

            let add_item = |label: &str, cb: Rc<dyn Fn()>, p: Popover| {
                let b = Button::with_label(label);
                b.add_css_class("flat");
                if let Some(c) = b.child() {
                    c.set_halign(Align::Start);
                }
                b.connect_clicked(move |_| {
                    p.popdown();
                    cb();
                });
                b
            };

            pop_box.append(&add_item(
                "Expand All Sections",
                Rc::clone(&callbacks.on_expand_all),
                pop.clone(),
            ));
            pop_box.append(&add_item(
                "Collapse All Sections",
                Rc::clone(&callbacks.on_collapse_all),
                pop.clone(),
            ));
            pop_box.append(&Separator::new(Orientation::Horizontal));
            pop_box.append(&add_item(
                "Zoom In (Ctrl++)",
                Rc::clone(&callbacks.on_zoom_in),
                pop.clone(),
            ));
            pop_box.append(&add_item(
                "Zoom Out (Ctrl+-)",
                Rc::clone(&callbacks.on_zoom_out),
                pop.clone(),
            ));
            pop_box.append(&add_item(
                "Actual Size (Ctrl+0)",
                Rc::clone(&callbacks.on_zoom_reset),
                pop.clone(),
            ));
            pop_box.append(&Separator::new(Orientation::Horizontal));

            let web_btn = Button::with_label("Open Board in Browser");
            web_btn.add_css_class("flat");
            if let Some(c) = web_btn.child() {
                c.set_halign(Align::Start);
            }
            {
                let url_ref = Rc::clone(&board_web_url);
                let win = window.clone();
                let p = pop.clone();
                web_btn.connect_clicked(move |_| {
                    p.popdown();
                    if let Some(url) = url_ref.borrow().clone() {
                        open_external_url(Some(&win), &url, false);
                    }
                });
            }
            pop_box.append(&web_btn);
            options_btn.set_popover(Some(&pop));
        }

        let updated_label = Label::new(None);
        updated_label.add_css_class("dim-subtitle");

        let refresh_btn = Button::from_icon_name("view-refresh-symbolic");
        refresh_btn.set_tooltip_text(Some("Refresh board (Ctrl+R)"));
        {
            let cb = Rc::clone(&callbacks.on_refresh);
            refresh_btn.connect_clicked(move |_| cb());
        }

        let settings_btn = Button::from_icon_name("emblem-system-symbolic");
        settings_btn.set_tooltip_text(Some("Jira connection settings (Ctrl+,)"));
        {
            let cb = Rc::clone(&callbacks.on_open_settings);
            settings_btn.connect_clicked(move |_| cb());
        }

        header.pack_end(&settings_btn);
        header.pack_end(&refresh_btn);
        header.pack_end(&updated_label);
        header.pack_end(&options_btn);
        header.pack_end(&hide_empty_btn);
        header.pack_end(&search_entry);

        let banner = adw::Banner::new("");
        banner.set_button_label(Some("Retry"));
        banner.set_revealed(false);
        {
            let cb = Rc::clone(&callbacks.on_refresh);
            banner.connect_button_clicked(move |_| cb());
        }

        let filter_slot = GtkBox::new(Orientation::Vertical, 0);
        let body_slot = GtkBox::new(Orientation::Vertical, 0);
        body_slot.set_vexpand(true);

        let main_box = GtkBox::new(Orientation::Vertical, 0);
        main_box.append(&banner);
        main_box.append(&filter_slot);
        main_box.append(&body_slot);

        let root = adw::ToolbarView::new();
        root.add_top_bar(&header);
        root.set_content(Some(&main_box));

        let suppress_search_signal = Rc::new(RefCell::new(false));
        let suppress_hide_empty_signal = Rc::new(RefCell::new(false));
        let debounce_task: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));

        // Debounced search signal
        {
            let suppress = Rc::clone(&suppress_search_signal);
            let task_ref = Rc::clone(&debounce_task);
            let rt = runtime.clone();
            let cb = Rc::clone(&callbacks.on_search_changed);
            search_entry.connect_search_changed(move |entry| {
                if *suppress.borrow() {
                    return;
                }
                if let Some(prev) = task_ref.borrow_mut().take() {
                    prev.cancel();
                }
                let q = entry.text().to_string();
                if q.trim().is_empty() {
                    cb(String::new());
                    return;
                }
                let cb_done = Rc::clone(&cb);
                let handle = rt.spawn_debounced_ui(
                    100,
                    move || async move { q },
                    move |text| cb_done(text),
                );
                *task_ref.borrow_mut() = Some(handle);
            });
        }

        {
            let suppress = Rc::clone(&suppress_hide_empty_signal);
            let cb = Rc::clone(&callbacks.on_toggle_hide_empty);
            hide_empty_btn.connect_toggled(move |btn| {
                if *suppress.borrow() {
                    return;
                }
                cb(btn.is_active());
            });
        }

        Rc::new(Self {
            root,
            title_widget,
            search_entry,
            hide_empty_btn,
            updated_label,
            refresh_btn,
            banner,
            filter_slot,
            body_slot,
            window,
            runtime,
            service,
            avatars,
            callbacks,
            board_web_url,
            suppress_search_signal,
            suppress_hide_empty_signal,
            _debounce_task: debounce_task,
        })
    }

    pub fn focus_search(&self) {
        self.search_entry.grab_focus();
    }

    pub fn refresh(&self, state: &AppState) {
        if let Some(snap) = &state.board_snapshot {
            self.title_widget.set_title(&snap.board.name);
            let sub = snap
                .board
                .project_key
                .as_deref()
                .map(|pk| format!("{pk} · {} issues", snap.total_issue_count()))
                .unwrap_or_else(|| format!("{} issues", snap.total_issue_count()));
            self.title_widget.set_subtitle(&sub);
            *self.board_web_url.borrow_mut() = state
                .active_config
                .as_ref()
                .and_then(|c| c.backlog_web_url(snap.board.project_key.as_deref()));
        } else {
            self.title_widget.set_title("Scrum Board");
            self.title_widget
                .set_subtitle(if state.is_demo { "Demo Mode" } else { "" });
        }

        // Keep toolbar widgets synced without feedback loops
        if self.search_entry.text().as_str() != state.board_filters.search_text {
            *self.suppress_search_signal.borrow_mut() = true;
            self.search_entry.set_text(&state.board_filters.search_text);
            *self.suppress_search_signal.borrow_mut() = false;
        }
        if self.hide_empty_btn.is_active() != state.board_filters.hide_empty_sprints {
            *self.suppress_hide_empty_signal.borrow_mut() = true;
            self.hide_empty_btn
                .set_active(state.board_filters.hide_empty_sprints);
            *self.suppress_hide_empty_signal.borrow_mut() = false;
        }

        self.refresh_btn.set_sensitive(!state.board_loading);
        if let Some(ts) = state.board_last_updated {
            self.updated_label
                .set_text(&ts.format("%H:%M").to_string());
        } else {
            self.updated_label.set_text("");
        }

        // Error banner when we already have a snapshot
        if let (Some(err), Some(_)) = (&state.board_error, &state.board_snapshot) {
            self.banner.set_title(err);
            self.banner.set_revealed(true);
        } else {
            self.banner.set_revealed(false);
        }

        // Clear slots
        while let Some(c) = self.filter_slot.first_child() {
            self.filter_slot.remove(&c);
        }
        while let Some(c) = self.body_slot.first_child() {
            self.body_slot.remove(&c);
        }

        // Loading initial state
        if state.board_loading && state.board_snapshot.is_none() {
            let box_load = GtkBox::new(Orientation::Vertical, 12);
            box_load.set_vexpand(true);
            box_load.set_valign(Align::Center);
            box_load.set_halign(Align::Center);
            let sp = adw::Spinner::new();
            sp.set_size_request(32, 32);
            box_load.append(&sp);
            box_load.append(&Label::new(Some("Loading Scrum board backlog…")));
            self.body_slot.append(&box_load);
            return;
        }

        // Fatal error when no snapshot
        if let (Some(err), None) = (&state.board_error, &state.board_snapshot) {
            let status = adw::StatusPage::builder()
                .icon_name("dialog-warning-symbolic")
                .title("Unable to Load Board")
                .description(err)
                .vexpand(true)
                .build();
            let btns = GtkBox::new(Orientation::Horizontal, 8);
            btns.set_halign(Align::Center);
            let retry = Button::with_label("Retry");
            retry.add_css_class("suggested-action");
            {
                let cb = Rc::clone(&self.callbacks.on_refresh);
                retry.connect_clicked(move |_| cb());
            }
            let settings = Button::with_label("Settings…");
            {
                let cb = Rc::clone(&self.callbacks.on_open_settings);
                settings.connect_clicked(move |_| cb());
            }
            btns.append(&retry);
            btns.append(&settings);
            status.set_child(Some(&btns));
            self.body_slot.append(&status);
            return;
        }

        // Filter bar
        let filter_cbs = FilterBarCallbacks {
            on_toggle_assignee: Rc::clone(&self.callbacks.on_toggle_assignee),
            on_toggle_status_include: Rc::clone(&self.callbacks.on_toggle_status_include),
            on_toggle_status_exclude: Rc::clone(&self.callbacks.on_toggle_status_exclude),
            on_clear_all: Rc::clone(&self.callbacks.on_clear_filters),
        };
        if let Some(fb) = build_filter_bar(state, &self.runtime, &self.avatars, &filter_cbs) {
            self.filter_slot.append(&fb);
        }

        let sections = state.filtered_sections();
        if sections.is_empty() {
            let status = if !state.board_filters.search_text.trim().is_empty() {
                adw::StatusPage::builder()
                    .icon_name("system-search-symbolic")
                    .title("No Matching Tickets")
                    .description(format!(
                        "No issues match \"{}\".",
                        state.board_filters.search_text.trim()
                    ))
                    .vexpand(true)
                    .build()
            } else if state.has_active_filters() {
                let st = adw::StatusPage::builder()
                    .icon_name("funnel-symbolic")
                    .title("No Matching Issues")
                    .description("No tickets match the selected assignee or status filters.")
                    .vexpand(true)
                    .build();
                let clear = Button::with_label("Clear Filters");
                clear.add_css_class("suggested-action");
                clear.set_halign(Align::Center);
                let cb = Rc::clone(&self.callbacks.on_clear_filters);
                clear.connect_clicked(move |_| cb());
                st.set_child(Some(&clear));
                st
            } else {
                adw::StatusPage::builder()
                    .icon_name("view-list-symbolic")
                    .title("No Sprints or Backlog Items")
                    .description("This board currently has no active sprints or backlog issues.")
                    .vexpand(true)
                    .build()
            };
            self.body_slot.append(&status);
            return;
        }

        let destinations = state.section_destinations();
        let board_assignees: Vec<Assignee> = state
            .available_assignees()
            .into_iter()
            .map(|a| a.assignee)
            .collect();
        let project_key = state.board_project_key();

        let row_cbs = TicketRowCallbacks {
            on_select: Rc::clone(&self.callbacks.on_select_ticket),
            on_open_ticket: Rc::clone(&self.callbacks.on_open_ticket),
            on_move_to_section: Rc::clone(&self.callbacks.on_move_ticket),
            on_update_summary: Rc::clone(&self.callbacks.on_update_summary),
            on_update_status: Rc::clone(&self.callbacks.on_update_status),
            on_update_priority: Rc::clone(&self.callbacks.on_update_priority),
            on_update_story_points: Rc::clone(&self.callbacks.on_update_story_points),
            on_update_assignee: Rc::clone(&self.callbacks.on_update_assignee),
        };

        let sections_box = GtkBox::new(Orientation::Vertical, 12);
        sections_box.set_margin_top(14);
        sections_box.set_margin_bottom(20);
        sections_box.set_margin_start(16);
        sections_box.set_margin_end(16);

        for section in &sections {
            let expanded = state.is_section_expanded(section);
            let card = build_sprint_section(
                &self.window,
                section,
                &destinations,
                expanded,
                state.selected_ticket_id.as_deref(),
                &state.updating_ticket_keys,
                &state.available_priorities,
                &board_assignees,
                &project_key,
                &|key| state.browse_url_for_key(key),
                Rc::clone(&self.callbacks.on_toggle_section),
                Rc::clone(&self.callbacks.on_move_ticket),
                &row_cbs,
                &self.runtime,
                &self.service,
                &self.avatars,
            );
            sections_box.append(&card);
        }

        let scroller = ScrolledWindow::builder()
            .hscrollbar_policy(PolicyType::Never)
            .vscrollbar_policy(PolicyType::Automatic)
            .vexpand(true)
            .child(&sections_box)
            .build();
        self.body_slot.append(&scroller);
    }
}
