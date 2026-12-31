use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use chrono::Local;
use gtk4::{CssProvider, Shortcut, ShortcutController, ShortcutTrigger, Stack, StackTransitionType};

use jiraffe_core::config::CredentialSource;
use jiraffe_core::error::JiraffeError;
use jiraffe_core::models::{
    Assignee, DynamicFieldUpdatePayload, JiraPriorityOption, JiraTransition,
    TempoActivityEventKind, TempoIssueSummary, TempoSuggestion, TempoWeekMath, TempoWorklog,
    Ticket,
};
use jiraffe_core::state::{
    move_ticket_in_snapshot, InspectorFieldDescriptor, SidebarTabKind,
};

use crate::runtime::AppRuntime;
use crate::service::{load_local_ics_events, CoreService};
use crate::state::{AppState, TicketDetailEntry};
use crate::ui::board::{BacklogCallbacks, BacklogView};
use crate::ui::icons::AvatarCache;
use crate::ui::quick_open::{present_quick_open_dialog, QuickOpenCallbacks};
use crate::ui::settings_dialog::present_settings_dialog;
use crate::ui::sidebar::{SidebarCallbacks, SidebarView};
use crate::ui::tempo::{
    present_log_time_dialog, LogTimeCallbacks, TempoLogTimeDraft, TempoWeekCallbacks,
    TempoWeekView,
};
use crate::ui::ticket::{
    present_transition_dialog, PendingTransitionPrompt, TicketDetailCallbacks, TicketDetailHost,
};

pub struct MainWindow {
    pub window: adw::ApplicationWindow,
    toast_overlay: adw::ToastOverlay,
    detail_stack: Stack,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    state: Rc<RefCell<AppState>>,
    avatars: Rc<RefCell<AvatarCache>>,
    zoom_provider: CssProvider,
    sidebar: RefCell<Option<Rc<SidebarView>>>,
    backlog: RefCell<Option<Rc<BacklogView>>>,
    ticket_host: RefCell<Option<Rc<TicketDetailHost>>>,
    tempo_view: RefCell<Option<Rc<TempoWeekView>>>,
}

impl MainWindow {
    pub fn build(app: &adw::Application, is_demo: bool) -> Rc<Self> {
        let runtime = AppRuntime::new().expect("failed to initialize Tokio runtime");
        let service = CoreService::new(is_demo).expect("failed to initialize CoreService");
        let state = Rc::new(RefCell::new(AppState::new(is_demo)));
        let avatars = AvatarCache::new();

        let title = if is_demo {
            "Jiraffe (Demo)"
        } else {
            "Jiraffe"
        };

        let window = adw::ApplicationWindow::builder()
            .application(app)
            .title(title)
            .default_width(1380)
            .default_height(880)
            .build();

        let toast_overlay = adw::ToastOverlay::new();
        let detail_stack = Stack::new();
        detail_stack.set_transition_type(StackTransitionType::None);

        let zoom_provider = CssProvider::new();
        if let Some(display) = gtk4::gdk::Display::default() {
            gtk4::style_context_add_provider_for_display(
                &display,
                &zoom_provider,
                gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION + 2,
            );
        }

        let ctrl = Rc::new(Self {
            window: window.clone(),
            toast_overlay: toast_overlay.clone(),
            detail_stack: detail_stack.clone(),
            runtime,
            service,
            state,
            avatars,
            zoom_provider,
            sidebar: RefCell::new(None),
            backlog: RefCell::new(None),
            ticket_host: RefCell::new(None),
            tempo_view: RefCell::new(None),
        });

        // 1. Sidebar
        let sidebar_cbs = SidebarCallbacks {
            on_select_tab: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |tab_id| c.select_tab(&tab_id))
            },
            on_close_tab: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |tab_id| c.close_tab(&tab_id))
            },
            on_move_ticket_tab: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |from, to| c.move_ticket_tab(from, to))
            },
            on_go_back: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.go_back())
            },
            on_go_forward: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.go_forward())
            },
            on_open_quick_open: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.open_quick_open())
            },
        };
        let sidebar = SidebarView::new(window.clone(), sidebar_cbs);

        // 2. Board / Backlog View
        let backlog_cbs = BacklogCallbacks {
            on_refresh: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.refresh_board())
            },
            on_open_settings: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.open_settings())
            },
            on_search_changed: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |q| {
                    c.state.borrow_mut().board_filters.search_text = q;
                    c.render_board();
                })
            },
            on_toggle_hide_empty: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |hide| {
                    c.state.borrow_mut().board_filters.hide_empty_sprints = hide;
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_expand_all: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || {
                    c.state.borrow_mut().expand_all_sections();
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_collapse_all: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || {
                    c.state.borrow_mut().collapse_all_sections();
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_zoom_in: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.adjust_zoom(0.1))
            },
            on_zoom_out: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.adjust_zoom(-0.1))
            },
            on_zoom_reset: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.set_zoom(1.0))
            },
            on_toggle_section: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |sec_id| {
                    c.state.borrow_mut().toggle_section(&sec_id);
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_toggle_assignee: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |id| {
                    c.state.borrow_mut().toggle_assignee_filter(&id);
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_toggle_status_include: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |st| {
                    c.state.borrow_mut().toggle_status_include(&st);
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_toggle_status_exclude: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |st| {
                    c.state.borrow_mut().toggle_status_exclude(&st);
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_clear_filters: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || {
                    c.state.borrow_mut().clear_all_filters();
                    c.persist_backlog();
                    c.render_board();
                })
            },
            on_select_ticket: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |tid| {
                    c.state.borrow_mut().selected_ticket_id = Some(tid);
                    c.render_board();
                })
            },
            on_open_ticket: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |ticket| c.open_ticket(ticket, None))
            },
            on_move_ticket: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, dest_id| c.move_ticket_to_section(key, dest_id))
            },
            on_update_summary: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |ticket, new_summary| c.update_ticket_summary(ticket.key, new_summary))
            },
            on_update_status: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |ticket, tr| c.handle_transition_request(ticket.key, tr))
            },
            on_update_priority: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |ticket, prio| c.update_ticket_priority(ticket.key, prio))
            },
            on_update_story_points: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |ticket, pts| c.update_ticket_story_points(ticket.key, pts))
            },
            on_update_assignee: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |ticket, assignee| c.update_ticket_assignee(ticket.key, assignee))
            },
        };
        let backlog = BacklogView::new(
            window.clone(),
            ctrl.runtime.clone(),
            Arc::clone(&ctrl.service),
            Rc::clone(&ctrl.avatars),
            backlog_cbs,
        );

        // 3. Ticket Detail Host (Stage 2)
        let ticket_cbs = TicketDetailCallbacks {
            on_refresh: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key| c.refresh_ticket(&key))
            },
            on_close_tab: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |tab_id| c.close_tab(&tab_id))
            },
            on_copy_key: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key| {
                    if let Some(display) = gtk4::gdk::Display::default() {
                        display.clipboard().set_text(&key);
                        c.show_toast(&format!("Copied {key}"));
                    }
                })
            },
            on_open_related_ticket: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |source_key, related_key, summary, issue_type, comment_id| {
                    if related_key.eq_ignore_ascii_case(&source_key) {
                        if let Some(cid) = comment_id {
                            c.state.borrow_mut().tabs.open_ticket_by_key(
                                &related_key,
                                summary.as_deref(),
                                &issue_type,
                                Some(&cid),
                            );
                            c.render_all();
                            return;
                        }
                    }
                    c.open_ticket_by_key(related_key, summary, issue_type, comment_id);
                })
            },
            on_consume_comment_focus: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key| {
                    c.state
                        .borrow_mut()
                        .tabs
                        .clear_pending_comment_focus(&key);
                })
            },
            on_update_summary: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, summary| c.update_ticket_summary(key, summary))
            },
            on_update_description: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, text| c.update_ticket_description(key, text))
            },
            on_update_rich_text_field: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, field_id, text| c.update_rich_text_field(key, field_id, text))
            },
            on_transition: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, tr| c.handle_transition_request(key, tr))
            },
            on_update_priority: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, prio| c.update_ticket_priority(key, prio))
            },
            on_update_story_points: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, pts| c.update_ticket_story_points(key, pts))
            },
            on_update_assignee: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, a| c.update_ticket_assignee(key, a))
            },
            on_update_reporter: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, r| c.update_ticket_reporter(key, r))
            },
            on_update_labels: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, labels| c.update_ticket_labels(key, labels))
            },
            on_update_dynamic_field: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, fid, payload| c.update_dynamic_field(key, fid, payload))
            },
            on_add_comment: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, text, mentions| c.add_comment(key, None, text, mentions))
            },
            on_reply_comment: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, pid, text, mentions| {
                    c.add_comment(key, Some(pid), text, mentions)
                })
            },
            on_update_comment: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |key, cid, text, mentions| c.update_comment(key, cid, text, mentions))
            },
            on_pin_field: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |fid, all| c.pin_inspector_field(fid, all))
            },
            on_unpin_field: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |fid, all| c.unpin_inspector_field(fid, all))
            },
            on_move_pinned_field: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |src, dst, all| c.move_inspector_field(src, dst, all))
            },
            on_reset_layout: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.reset_inspector_layout())
            },
        };
        let ticket_host = TicketDetailHost::new(
            window.clone(),
            ctrl.runtime.clone(),
            Arc::clone(&ctrl.service),
            Rc::clone(&ctrl.avatars),
            ticket_cbs,
        );

        // 4. Tempo Week View (Stage 3)
        let tempo_cbs = TempoWeekCallbacks {
            on_refresh: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.refresh_tempo_week())
            },
            on_prev_week: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.shift_tempo_week(-1))
            },
            on_next_week: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.shift_tempo_week(1))
            },
            on_today: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.go_to_tempo_today())
            },
            on_toggle_suggestions: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |show| {
                    c.state.borrow_mut().tempo_show_suggestions = show;
                    c.render_tempo();
                })
            },
            on_open_settings: {
                let c = Rc::clone(&ctrl);
                Rc::new(move || c.open_settings())
            },
            on_log_time_for_day: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |date_key, start, dur| c.open_log_time_for_range(date_key, start, dur))
            },
            on_open_ticket: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |issue| {
                    c.open_ticket_by_key(
                        issue.key,
                        Some(issue.summary),
                        issue.issue_type_name,
                        None,
                    );
                })
            },
            on_toggle_favorite: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |issue| c.toggle_tempo_favorite(issue))
            },
            on_copy_worklog: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |wl| c.duplicate_tempo_worklog(wl))
            },
            on_edit_worklog: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |wl| c.open_edit_worklog_dialog(wl))
            },
            on_delete_worklog: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |wl| c.delete_tempo_worklog(wl))
            },
            on_log_suggestion: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |sug| c.open_log_suggestion_dialog(sug))
            },
            on_move_worklog: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |wl, dest_date, new_start| {
                    c.move_tempo_worklog(wl, dest_date, new_start)
                })
            },
            on_resize_worklog: {
                let c = Rc::clone(&ctrl);
                Rc::new(move |wl, new_start, new_dur| {
                    c.resize_tempo_worklog(wl, new_start, new_dur)
                })
            },
        };
        let tempo_view = TempoWeekView::new(
            window.clone(),
            ctrl.runtime.clone(),
            Rc::clone(&ctrl.avatars),
            tempo_cbs,
        );

        detail_stack.add_named(&backlog.root, Some("board"));
        detail_stack.add_named(&ticket_host.root, Some("ticket"));
        detail_stack.add_named(&tempo_view.root, Some("tempo"));

        let split = adw::NavigationSplitView::new();
        split.set_min_sidebar_width(220.0);
        split.set_max_sidebar_width(320.0);
        split.set_sidebar_width_fraction(0.22);
        split.set_sidebar(Some(&adw::NavigationPage::new(&sidebar.root, "Sidebar")));
        split.set_content(Some(&adw::NavigationPage::new(&detail_stack, "Workspace")));

        toast_overlay.set_child(Some(&split));
        window.set_content(Some(&toast_overlay));

        *ctrl.sidebar.borrow_mut() = Some(sidebar);
        *ctrl.backlog.borrow_mut() = Some(backlog);
        *ctrl.ticket_host.borrow_mut() = Some(ticket_host);
        *ctrl.tempo_view.borrow_mut() = Some(tempo_view);

        ctrl.install_shortcuts();
        ctrl.bootstrap_async();

        ctrl
    }

    fn install_shortcuts(self: &Rc<Self>) {
        let controller = ShortcutController::new();
        controller.set_scope(gtk4::ShortcutScope::Managed);

        let add = |trigger: &str, action: Box<dyn Fn()>| {
            if let Some(t) = ShortcutTrigger::parse_string(trigger) {
                let cb = gtk4::CallbackAction::new(move |_, _| {
                    action();
                    gtk4::glib::Propagation::Stop
                });
                controller.add_shortcut(Shortcut::new(Some(t), Some(cb)));
            }
        };

        {
            let c = Rc::clone(self);
            add("<Control>t", Box::new(move || c.open_quick_open()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>w", Box::new(move || c.close_active_ticket_tab()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>r", Box::new(move || c.refresh_active_tab()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>comma", Box::new(move || c.open_settings()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>f", Box::new(move || c.trigger_find()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>g", Box::new(move || c.step_ticket_find(1)));
        }
        {
            let c = Rc::clone(self);
            add("<Shift><Control>g", Box::new(move || c.step_ticket_find(-1)));
        }
        {
            let c = Rc::clone(self);
            add("<Control>Left", Box::new(move || c.go_back()));
        }
        {
            let c = Rc::clone(self);
            add("<Alt>Left", Box::new(move || c.go_back()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>Right", Box::new(move || c.go_forward()));
        }
        {
            let c = Rc::clone(self);
            add("<Alt>Right", Box::new(move || c.go_forward()));
        }
        {
            let c = Rc::clone(self);
            add("<Control>plus", Box::new(move || c.adjust_zoom(0.1)));
        }
        {
            let c = Rc::clone(self);
            add("<Control>equal", Box::new(move || c.adjust_zoom(0.1)));
        }
        {
            let c = Rc::clone(self);
            add("<Control>minus", Box::new(move || c.adjust_zoom(-0.1)));
        }
        {
            let c = Rc::clone(self);
            add("<Control>0", Box::new(move || c.set_zoom(1.0)));
        }

        self.window.add_controller(controller);
    }

    fn bootstrap_async(self: &Rc<Self>) {
        self.render_all();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        self.runtime.spawn_ui(
            async move { svc.load_startup_cache().await },
            move |cache| {
                c.state.borrow_mut().apply_startup_cache(cache);
                c.render_all();
                c.refresh_board();
                c.fetch_priorities_and_user();
                c.refresh_tempo_week();
                c.ensure_active_ticket_loaded();
            },
        );
    }

    fn fetch_priorities_and_user(self: &Rc<Self>) {
        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        self.runtime.spawn_ui(
            async move {
                let (prios, user, cfg) = tokio::join!(
                    svc.fetch_priorities(),
                    svc.fetch_current_user(),
                    svc.resolve_config(),
                );
                (prios, user, cfg)
            },
            move |(prios, user, cfg)| {
                let mut st = c.state.borrow_mut();
                if let Ok(p) = prios {
                    if !p.is_empty() {
                        st.available_priorities = p;
                    }
                }
                if let Ok(u) = user {
                    st.current_user = Some(u);
                }
                if let Ok(conf) = cfg {
                    st.tempo_missing_token = conf
                        .tempo_api_token
                        .as_deref()
                        .map(str::trim)
                        .unwrap_or("")
                        .is_empty();
                    st.active_config = Some(conf);
                }
                drop(st);
                c.render_all();
            },
        );
    }

    // MARK: - Board Operations

    pub fn refresh_board(self: &Rc<Self>) {
        {
            let mut st = self.state.borrow_mut();
            if st.board_loading {
                return;
            }
            st.board_loading = true;
            st.board_error = None;
        }
        self.render_board();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        self.runtime.spawn_ui(
            async move { svc.fetch_board_snapshot().await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.board_loading = false;
                    match res {
                        Ok(snap) => st.apply_board_snapshot(snap),
                        Err(e) => st.board_error = Some(e.to_string()),
                    }
                }
                c.persist_tabs();
                c.render_all();
            },
        );
    }

    fn move_ticket_to_section(self: &Rc<Self>, key: String, dest_section_id: String) {
        let (previous_snapshot, sprint_id) = {
            let mut st = self.state.borrow_mut();
            let prev = st.board_snapshot.clone();
            let sid = st.section_sprint_id(&dest_section_id);
            if let Some(snap) = &st.board_snapshot {
                if let Some(next) = move_ticket_in_snapshot(snap, &key, &dest_section_id, None) {
                    st.board_snapshot = Some(next);
                }
            }
            st.updating_ticket_keys.insert(key.clone());
            (prev, sid)
        };
        self.render_board();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let key_req = key.clone();
        self.runtime.spawn_ui(
            async move {
                svc.move_issue_to_section(key_req, dest_section_id, sprint_id, None)
                    .await
            },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.updating_ticket_keys.remove(&key);
                    if let Err(e) = &res {
                        st.board_snapshot = previous_snapshot;
                        st.board_error = Some(format!("Failed to move {key}: {e}"));
                    }
                }
                if res.is_ok() {
                    c.show_toast(&format!("Moved {key}"));
                }
                c.render_all();
            },
        );
    }

    // MARK: - Navigation & Tabs

    fn select_tab(self: &Rc<Self>, tab_id: &str) {
        self.state.borrow_mut().tabs.select(tab_id);
        self.persist_tabs();
        self.render_all();
        self.ensure_active_ticket_loaded();
        let is_tempo = matches!(
            self.state.borrow().tabs.selected_tab().map(|t| &t.kind),
            Some(SidebarTabKind::Tempo)
        );
        if is_tempo && self.state.borrow().tempo_week.is_none() {
            self.refresh_tempo_week();
        }
    }

    fn close_tab(self: &Rc<Self>, tab_id: &str) {
        let evicted_key = {
            let mut st = self.state.borrow_mut();
            let key = st.tabs.tabs.iter().find(|t| t.id == tab_id).and_then(|t| {
                if let SidebarTabKind::Ticket { key } = &t.kind {
                    Some(key.clone())
                } else {
                    None
                }
            });
            st.tabs.close_tab(tab_id);
            if let Some(k) = &key {
                st.ticket_entries.remove(&k.to_ascii_uppercase());
            }
            key
        };
        if let Some(key) = evicted_key {
            let svc = Arc::clone(&self.service);
            self.runtime
                .spawn_detached(async move { svc.delete_ticket_entry(key).await });
        }
        self.persist_tabs();
        self.render_all();
    }

    fn close_active_ticket_tab(self: &Rc<Self>) {
        let active_id = {
            let st = self.state.borrow();
            st.tabs.selected_tab().and_then(|t| {
                if matches!(t.kind, SidebarTabKind::Ticket { .. }) {
                    Some(t.id.clone())
                } else {
                    None
                }
            })
        };
        if let Some(id) = active_id {
            self.close_tab(&id);
        }
    }

    fn move_ticket_tab(self: &Rc<Self>, from: usize, to: usize) {
        self.state.borrow_mut().tabs.move_ticket_tab(from, to);
        self.persist_tabs();
        self.render_sidebar();
    }

    fn go_back(self: &Rc<Self>) {
        self.state.borrow_mut().tabs.go_back();
        self.persist_tabs();
        self.render_all();
        self.ensure_active_ticket_loaded();
    }

    fn go_forward(self: &Rc<Self>) {
        self.state.borrow_mut().tabs.go_forward();
        self.persist_tabs();
        self.render_all();
        self.ensure_active_ticket_loaded();
    }

    fn open_ticket(self: &Rc<Self>, ticket: Ticket, comment_id: Option<String>) {
        let key = ticket.key.clone();
        {
            let mut st = self.state.borrow_mut();
            st.seed_ticket_preview(&ticket);
            st.tabs.open_ticket_by_key(
                &ticket.key,
                Some(&ticket.summary),
                &ticket.issue_type_name,
                comment_id.as_deref(),
            );
            st.record_activity(
                &ticket.key,
                ticket.id.parse::<i64>().ok(),
                &ticket.summary,
                &ticket.issue_type_name,
                TempoActivityEventKind::Viewed,
                None,
            );
        }
        self.persist_tabs_and_recents();
        self.persist_activity();
        self.render_all();
        self.load_ticket_if_needed(&key);
    }

    fn open_ticket_by_key(
        self: &Rc<Self>,
        key: String,
        summary: Option<String>,
        issue_type_name: String,
        comment_id: Option<String>,
    ) {
        let norm = key.trim().to_ascii_uppercase();
        {
            let mut st = self.state.borrow_mut();
            st.tabs.open_ticket_by_key(
                &norm,
                summary.as_deref(),
                &issue_type_name,
                comment_id.as_deref(),
            );
            st.record_activity(
                &norm,
                None,
                summary.as_deref().unwrap_or(&norm),
                &issue_type_name,
                TempoActivityEventKind::Viewed,
                None,
            );
        }
        self.persist_tabs_and_recents();
        self.persist_activity();
        self.render_all();
        self.load_ticket_if_needed(&norm);
    }

    fn open_quick_open(self: &Rc<Self>) {
        let cbs = QuickOpenCallbacks {
            on_open_ticket: {
                let c = Rc::clone(self);
                Rc::new(move |t, cid| c.open_ticket(t, cid))
            },
            on_open_by_key: {
                let c = Rc::clone(self);
                Rc::new(move |k, s, it, cid| c.open_ticket_by_key(k, s, it, cid))
            },
            on_clear_recents: {
                let c = Rc::clone(self);
                Rc::new(move || {
                    c.state.borrow_mut().tabs.recent_tickets.clear();
                    let svc = Arc::clone(&c.service);
                    c.runtime
                        .spawn_detached(async move { svc.save_recent_tickets(Vec::new()).await });
                })
            },
        };
        present_quick_open_dialog(
            &self.window,
            self.runtime.clone(),
            Arc::clone(&self.service),
            Rc::clone(&self.state),
            cbs,
        );
    }

    fn open_settings(self: &Rc<Self>) {
        let source = self
            .state
            .borrow()
            .active_config
            .as_ref()
            .map(|c| c.source)
            .unwrap_or(CredentialSource::Missing);
        let c = Rc::clone(self);
        present_settings_dialog(
            &self.window,
            self.runtime.clone(),
            Arc::clone(&self.service),
            source,
            Rc::new(move || {
                c.show_toast("Settings saved — reloading workspace…");
                c.fetch_priorities_and_user();
                c.refresh_board();
                c.refresh_tempo_week();
            }),
        );
    }

    fn refresh_active_tab(self: &Rc<Self>) {
        let kind = self.state.borrow().tabs.selected_tab().map(|t| t.kind.clone());
        match kind {
            Some(SidebarTabKind::Board { .. }) | None => self.refresh_board(),
            Some(SidebarTabKind::Ticket { key }) => self.refresh_ticket(&key),
            Some(SidebarTabKind::Tempo) => self.refresh_tempo_week(),
        }
    }

    fn trigger_find(self: &Rc<Self>) {
        let kind = self.state.borrow().tabs.selected_tab().map(|t| t.kind.clone());
        match kind {
            Some(SidebarTabKind::Board { .. }) | None => {
                if let Some(backlog) = self.backlog.borrow().as_ref() {
                    backlog.focus_search();
                }
            }
            Some(SidebarTabKind::Ticket { .. }) => {
                if let Some(th) = self.ticket_host.borrow().as_ref() {
                    th.open_find_on_active();
                }
            }
            Some(SidebarTabKind::Tempo) => {}
        }
    }

    fn step_ticket_find(self: &Rc<Self>, delta: isize) {
        let st = self.state.borrow();
        if matches!(
            st.tabs.selected_tab().map(|t| &t.kind),
            Some(SidebarTabKind::Ticket { .. })
        ) {
            if let Some(th) = self.ticket_host.borrow().as_ref() {
                th.step_find_on_active(delta, &st);
            }
        }
    }

    // MARK: - Ticket Detail & Mutations (Stage 2)

    fn ensure_active_ticket_loaded(self: &Rc<Self>) {
        let key = self.state.borrow().tabs.selected_tab().and_then(|t| {
            if let SidebarTabKind::Ticket { key } = &t.kind {
                Some(key.clone())
            } else {
                None
            }
        });
        if let Some(k) = key {
            self.load_ticket_if_needed(&k);
        }
    }

    fn load_ticket_if_needed(self: &Rc<Self>, key: &str) {
        let norm = key.to_ascii_uppercase();
        let should_fetch = {
            let st = self.state.borrow();
            match st.ticket_entries.get(&norm) {
                Some(e) => !e.is_loading && (!e.refreshed_this_session || e.detail.is_none()),
                None => true,
            }
        };
        if should_fetch {
            self.refresh_ticket(&norm);
        }
    }

    fn refresh_ticket(self: &Rc<Self>, key: &str) {
        let norm = key.to_ascii_uppercase();
        let est_field = {
            let mut st = self.state.borrow_mut();
            let entry = st
                .ticket_entries
                .entry(norm.clone())
                .or_insert_with(|| TicketDetailEntry {
                    key: norm.clone(),
                    ..Default::default()
                });
            if entry.is_loading {
                return;
            }
            entry.is_loading = true;
            entry.error_message = None;
            Some(st.estimation_field_id())
        };
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let key_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.fetch_ticket_detail(key_req, est_field).await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    let entry = st
                        .ticket_entries
                        .entry(norm.clone())
                        .or_insert_with(|| TicketDetailEntry {
                            key: norm.clone(),
                            ..Default::default()
                        });
                    entry.is_loading = false;
                    match res {
                        Ok(detail) => {
                            let sum = detail.summary.clone();
                            let itype = detail.issue_type_name.clone();
                            entry.detail = Some(detail);
                            entry.refreshed_this_session = true;
                            entry.error_message = None;
                            st.tabs.update_ticket_tab(&norm, &sum, Some(&itype));
                        }
                        Err(e) => {
                            entry.error_message = Some(e.to_string());
                        }
                    }
                }
                c.persist_ticket_entry(&norm);
                c.render_all();
            },
        );
    }

    fn handle_transition_request(self: &Rc<Self>, key: String, transition: JiraTransition) {
        if transition.requires_prompt() {
            let (summary, current_status, sprints, assignees) = {
                let st = self.state.borrow();
                let norm = key.to_ascii_uppercase();
                let from_detail = st.ticket_entries.get(&norm).and_then(|e| {
                    e.detail
                        .as_ref()
                        .map(|d| (d.summary.clone(), d.status.clone()))
                        .or_else(|| {
                            e.preview
                                .as_ref()
                                .map(|p| (p.summary.clone(), p.status.clone()))
                        })
                });
                let from_board = st
                    .all_tickets()
                    .into_iter()
                    .find(|t| t.key.eq_ignore_ascii_case(&norm))
                    .map(|t| (t.summary, t.status));
                let (sum, status) = from_detail
                    .or(from_board)
                    .unwrap_or_else(|| (norm.clone(), transition.to_status.clone()));
                (
                    sum,
                    status,
                    st.available_sprints(),
                    st.available_assignees()
                        .into_iter()
                        .map(|a| a.assignee)
                        .collect(),
                )
            };

            let prompt = PendingTransitionPrompt {
                ticket_key: key.clone(),
                ticket_summary: summary,
                current_status,
                transition,
            };
            let c = Rc::clone(self);
            present_transition_dialog(
                &self.window,
                prompt,
                sprints,
                assignees,
                self.runtime.clone(),
                Arc::clone(&self.service),
                Rc::new(move |tkey, new_status| {
                    c.state.borrow_mut().apply_ticket_edit_to_board(
                        &tkey,
                        None,
                        Some(&new_status),
                        None,
                        None,
                        None,
                    );
                    c.show_toast(&format!("Moved {tkey} to {}", new_status.name));
                    c.render_all();
                    c.refresh_ticket(&tkey);
                }),
            );
            return;
        }

        // Direct transition without screen
        let norm = key.to_ascii_uppercase();
        let new_status = transition.to_status.clone();
        let old_status = {
            let mut st = self.state.borrow_mut();
            let old = st
                .ticket_entries
                .get(&norm)
                .and_then(|e| e.detail.as_ref().map(|d| d.status.clone()))
                .or_else(|| {
                    st.all_tickets()
                        .into_iter()
                        .find(|t| t.key.eq_ignore_ascii_case(&norm))
                        .map(|t| t.status)
                });
            st.updating_ticket_keys.insert(norm.clone());
            if let Some(e) = st.ticket_entries.get_mut(&norm) {
                e.updating_field_ids.insert("status".into());
            }
            st.apply_ticket_edit_to_board(&norm, None, Some(&new_status), None, None, None);
            old
        };
        self.render_all();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.transition_issue(k_req, transition, HashMap::new(), None).await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.updating_ticket_keys.remove(&norm);
                    if let Some(e) = st.ticket_entries.get_mut(&norm) {
                        e.updating_field_ids.remove("status");
                    }
                    if let Err(err) = res {
                        if let Some(old) = old_status {
                            st.apply_ticket_edit_to_board(
                                &norm,
                                None,
                                Some(&old),
                                None,
                                None,
                                None,
                            );
                        }
                        st.board_error = Some(format!("Failed to transition {norm}: {err}"));
                    }
                }
                c.render_all();
            },
        );
    }

    fn update_ticket_summary(self: &Rc<Self>, key: String, new_summary: String) {
        let norm = key.to_ascii_uppercase();
        let old_summary = {
            let mut st = self.state.borrow_mut();
            let old = st
                .ticket_entries
                .get(&norm)
                .and_then(|e| e.detail.as_ref().map(|d| d.summary.clone()))
                .or_else(|| {
                    st.all_tickets()
                        .into_iter()
                        .find(|t| t.key.eq_ignore_ascii_case(&norm))
                        .map(|t| t.summary)
                });
            st.updating_ticket_keys.insert(norm.clone());
            if let Some(e) = st.ticket_entries.get_mut(&norm) {
                e.updating_field_ids.insert("summary".into());
            }
            st.apply_ticket_edit_to_board(&norm, Some(&new_summary), None, None, None, None);
            st.tabs.update_ticket_tab(&norm, &new_summary, None);
            old
        };
        self.render_all();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_summary(k_req, new_summary).await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.updating_ticket_keys.remove(&norm);
                    if let Some(e) = st.ticket_entries.get_mut(&norm) {
                        e.updating_field_ids.remove("summary");
                    }
                    if let Err(err) = res {
                        if let Some(old) = old_summary {
                            st.apply_ticket_edit_to_board(
                                &norm,
                                Some(&old),
                                None,
                                None,
                                None,
                                None,
                            );
                            st.tabs.update_ticket_tab(&norm, &old, None);
                        }
                        st.board_error = Some(format!("Failed to update {norm}: {err}"));
                    }
                }
                c.render_all();
            },
        );
    }

    fn update_ticket_description(self: &Rc<Self>, key: String, text: String) {
        let norm = key.to_ascii_uppercase();
        if let Some(e) = self.state.borrow_mut().ticket_entries.get_mut(&norm) {
            e.updating_field_ids.insert("description".into());
        }
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_description(k_req, text).await },
            move |res| {
                if let Some(e) = c.state.borrow_mut().ticket_entries.get_mut(&norm) {
                    e.updating_field_ids.remove("description");
                    if let Err(err) = &res {
                        e.error_message = Some(format!("Failed to save description: {err}"));
                    }
                }
                if res.is_ok() {
                    c.show_toast("Description saved");
                    c.refresh_ticket(&norm);
                } else {
                    c.render_ticket(&norm);
                }
            },
        );
    }

    fn update_rich_text_field(self: &Rc<Self>, key: String, field_id: String, text: String) {
        let norm = key.to_ascii_uppercase();
        if let Some(e) = self.state.borrow_mut().ticket_entries.get_mut(&norm) {
            e.updating_field_ids.insert(field_id.clone());
        }
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        let fid_req = field_id.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_rich_text_field(k_req, fid_req, text).await },
            move |res| {
                if let Some(e) = c.state.borrow_mut().ticket_entries.get_mut(&norm) {
                    e.updating_field_ids.remove(&field_id);
                    if let Err(err) = &res {
                        e.error_message = Some(format!("Failed to save field: {err}"));
                    }
                }
                if res.is_ok() {
                    c.refresh_ticket(&norm);
                } else {
                    c.render_ticket(&norm);
                }
            },
        );
    }

    fn update_ticket_priority(self: &Rc<Self>, key: String, priority: JiraPriorityOption) {
        let norm = key.to_ascii_uppercase();
        let old_prio = {
            let mut st = self.state.borrow_mut();
            let old = st
                .ticket_entries
                .get(&norm)
                .and_then(|e| e.detail.as_ref().and_then(|d| d.priority_name.clone()))
                .or_else(|| {
                    st.all_tickets()
                        .into_iter()
                        .find(|t| t.key.eq_ignore_ascii_case(&norm))
                        .and_then(|t| t.priority_name)
                });
            st.updating_ticket_keys.insert(norm.clone());
            if let Some(e) = st.ticket_entries.get_mut(&norm) {
                e.updating_field_ids.insert("priority".into());
            }
            st.apply_ticket_edit_to_board(
                &norm,
                None,
                None,
                Some(Some(priority.name.as_str())),
                None,
                None,
            );
            old
        };
        self.render_all();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_priority(k_req, priority).await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.updating_ticket_keys.remove(&norm);
                    if let Some(e) = st.ticket_entries.get_mut(&norm) {
                        e.updating_field_ids.remove("priority");
                    }
                    if let Err(err) = res {
                        st.apply_ticket_edit_to_board(
                            &norm,
                            None,
                            None,
                            Some(old_prio.as_deref()),
                            None,
                            None,
                        );
                        st.board_error = Some(format!("Failed to update priority: {err}"));
                    }
                }
                c.render_all();
            },
        );
    }

    fn update_ticket_story_points(self: &Rc<Self>, key: String, points: Option<f64>) {
        let norm = key.to_ascii_uppercase();
        let (old_pts, est_field) = {
            let mut st = self.state.borrow_mut();
            let old = st
                .ticket_entries
                .get(&norm)
                .and_then(|e| e.detail.as_ref().and_then(|d| d.story_points))
                .or_else(|| {
                    st.all_tickets()
                        .into_iter()
                        .find(|t| t.key.eq_ignore_ascii_case(&norm))
                        .and_then(|t| t.story_points)
                });
            st.updating_ticket_keys.insert(norm.clone());
            if let Some(e) = st.ticket_entries.get_mut(&norm) {
                e.updating_field_ids.insert("storyPoints".into());
            }
            st.apply_ticket_edit_to_board(&norm, None, None, None, Some(points), None);
            (old, st.estimation_field_id())
        };
        self.render_all();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move {
                svc.update_issue_story_points(k_req, points, est_field)
                    .await
            },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.updating_ticket_keys.remove(&norm);
                    if let Some(e) = st.ticket_entries.get_mut(&norm) {
                        e.updating_field_ids.remove("storyPoints");
                    }
                    if let Err(err) = res {
                        st.apply_ticket_edit_to_board(&norm, None, None, None, Some(old_pts), None);
                        st.board_error = Some(format!("Failed to update story points: {err}"));
                    }
                }
                c.render_all();
            },
        );
    }

    fn update_ticket_assignee(self: &Rc<Self>, key: String, assignee: Option<Assignee>) {
        let norm = key.to_ascii_uppercase();
        let old_assignee = {
            let mut st = self.state.borrow_mut();
            let old = st
                .ticket_entries
                .get(&norm)
                .and_then(|e| e.detail.as_ref().and_then(|d| d.assignee.clone()))
                .or_else(|| {
                    st.all_tickets()
                        .into_iter()
                        .find(|t| t.key.eq_ignore_ascii_case(&norm))
                        .and_then(|t| t.assignee)
                });
            st.updating_ticket_keys.insert(norm.clone());
            if let Some(e) = st.ticket_entries.get_mut(&norm) {
                e.updating_field_ids.insert("assignee".into());
            }
            st.apply_ticket_edit_to_board(&norm, None, None, None, None, Some(assignee.as_ref()));
            old
        };
        self.render_all();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_assignee(k_req, assignee).await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.updating_ticket_keys.remove(&norm);
                    if let Some(e) = st.ticket_entries.get_mut(&norm) {
                        e.updating_field_ids.remove("assignee");
                    }
                    if let Err(err) = res {
                        st.apply_ticket_edit_to_board(
                            &norm,
                            None,
                            None,
                            None,
                            None,
                            Some(old_assignee.as_ref()),
                        );
                        st.board_error = Some(format!("Failed to update assignee: {err}"));
                    }
                }
                c.render_all();
            },
        );
    }

    fn update_ticket_reporter(self: &Rc<Self>, key: String, reporter: Option<Assignee>) {
        let norm = key.to_ascii_uppercase();
        let old = {
            let mut st = self.state.borrow_mut();
            let entry = st.ticket_entries.get_mut(&norm);
            entry.and_then(|e| {
                e.updating_field_ids.insert("reporter".into());
                e.detail.as_mut().map(|d| {
                    let prev = d.reporter.clone();
                    d.reporter = reporter.clone();
                    prev
                })
            })
        };
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_reporter(k_req, reporter).await },
            move |res| {
                if let Some(e) = c.state.borrow_mut().ticket_entries.get_mut(&norm) {
                    e.updating_field_ids.remove("reporter");
                    if let Err(err) = res {
                        if let (Some(d), Some(prev)) = (e.detail.as_mut(), old) {
                            d.reporter = prev;
                        }
                        e.error_message = Some(format!("Failed to update reporter: {err}"));
                    }
                }
                c.render_ticket(&norm);
            },
        );
    }

    fn update_ticket_labels(self: &Rc<Self>, key: String, labels: Vec<String>) {
        let norm = key.to_ascii_uppercase();
        let old = {
            let mut st = self.state.borrow_mut();
            st.ticket_entries.get_mut(&norm).and_then(|e| {
                e.updating_field_ids.insert("labels".into());
                e.detail.as_mut().map(|d| {
                    let prev = d.labels.clone();
                    d.labels = labels.clone();
                    prev
                })
            })
        };
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        self.runtime.spawn_ui(
            async move { svc.update_issue_labels(k_req, labels).await },
            move |res| {
                if let Some(e) = c.state.borrow_mut().ticket_entries.get_mut(&norm) {
                    e.updating_field_ids.remove("labels");
                    if let Err(err) = res {
                        if let (Some(d), Some(prev)) = (e.detail.as_mut(), old) {
                            d.labels = prev;
                        }
                        e.error_message = Some(format!("Failed to update labels: {err}"));
                    }
                }
                c.render_ticket(&norm);
            },
        );
    }

    fn update_dynamic_field(
        self: &Rc<Self>,
        key: String,
        field_id: String,
        payload: DynamicFieldUpdatePayload,
    ) {
        let norm = key.to_ascii_uppercase();
        if let Some(e) = self.state.borrow_mut().ticket_entries.get_mut(&norm) {
            e.updating_field_ids.insert(field_id.clone());
            if let Some(d) = e.detail.as_mut() {
                if let Some(df) = d.dynamic_fields.iter_mut().find(|f| f.id == field_id) {
                    *df = df.applying(&payload);
                }
            }
        }
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        let fid_req = field_id.clone();
        self.runtime.spawn_ui(
            async move {
                svc.update_issue_dynamic_field(k_req, fid_req, payload)
                    .await
            },
            move |res| {
                if let Some(e) = c.state.borrow_mut().ticket_entries.get_mut(&norm) {
                    e.updating_field_ids.remove(&field_id);
                    if let Err(err) = &res {
                        e.error_message = Some(format!("Failed to update field: {err}"));
                    }
                }
                if res.is_err() {
                    c.refresh_ticket(&norm);
                } else {
                    c.render_ticket(&norm);
                }
            },
        );
    }

    fn add_comment(
        self: &Rc<Self>,
        key: String,
        parent_id: Option<String>,
        text: String,
        mentions: HashMap<String, String>,
    ) {
        let norm = key.to_ascii_uppercase();
        {
            let mut st = self.state.borrow_mut();
            if let Some(e) = st.ticket_entries.get_mut(&norm) {
                if let Some(pid) = &parent_id {
                    e.replying_to_comment_ids.insert(pid.clone());
                } else {
                    e.is_posting_comment = true;
                }
            }
        }
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        let pid_req = parent_id.clone();
        self.runtime.spawn_ui(
            async move { svc.add_comment(k_req, text, pid_req, mentions).await },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    let mut summary_for_act = None;
                    let mut itype_for_act = None;
                    if let Some(e) = st.ticket_entries.get_mut(&norm) {
                        if let Some(pid) = &parent_id {
                            e.replying_to_comment_ids.remove(pid);
                        } else {
                            e.is_posting_comment = false;
                        }
                        match res {
                            Ok(comment) => {
                                if let Some(d) = e.detail.as_mut() {
                                    d.comments.push(comment);
                                    summary_for_act = Some(d.summary.clone());
                                    itype_for_act = Some(d.issue_type_name.clone());
                                }
                            }
                            Err(err) => {
                                e.error_message = Some(format!("Failed to post comment: {err}"));
                            }
                        }
                    }
                    if let Some(sum) = summary_for_act {
                        st.record_activity(
                            &norm,
                            None,
                            &sum,
                            itype_for_act.as_deref().unwrap_or("Task"),
                            TempoActivityEventKind::Commented,
                            Some("Commented".into()),
                        );
                    }
                }
                c.persist_activity();
                c.persist_ticket_entry(&norm);
                c.render_ticket(&norm);
            },
        );
    }

    fn update_comment(
        self: &Rc<Self>,
        key: String,
        comment_id: String,
        text: String,
        mentions: HashMap<String, String>,
    ) {
        let norm = key.to_ascii_uppercase();
        if let Some(e) = self.state.borrow_mut().ticket_entries.get_mut(&norm) {
            e.updating_comment_ids.insert(comment_id.clone());
        }
        self.render_ticket(&norm);

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let k_req = norm.clone();
        let cid_req = comment_id.clone();
        self.runtime.spawn_ui(
            async move { svc.update_comment(k_req, cid_req, text, mentions).await },
            move |res| {
                if let Some(e) = c.state.borrow_mut().ticket_entries.get_mut(&norm) {
                    e.updating_comment_ids.remove(&comment_id);
                    match res {
                        Ok(updated) => {
                            if let Some(d) = e.detail.as_mut() {
                                if let Some(slot) =
                                    d.comments.iter_mut().find(|cm| cm.id == updated.id)
                                {
                                    *slot = updated;
                                }
                            }
                        }
                        Err(err) => {
                            e.error_message = Some(format!("Failed to update comment: {err}"));
                        }
                    }
                }
                c.persist_ticket_entry(&norm);
                c.render_ticket(&norm);
            },
        );
    }

    fn pin_inspector_field(self: &Rc<Self>, field_id: String, all: Vec<InspectorFieldDescriptor>) {
        let layout = {
            let mut st = self.state.borrow_mut();
            st.inspector_layout.pin(&field_id, &all);
            st.persisted_inspector_layout()
        };
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_inspector_layout(layout).await });
        self.render_all();
    }

    fn unpin_inspector_field(self: &Rc<Self>, field_id: String, all: Vec<InspectorFieldDescriptor>) {
        let layout = {
            let mut st = self.state.borrow_mut();
            st.inspector_layout.unpin(&field_id, &all);
            st.persisted_inspector_layout()
        };
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_inspector_layout(layout).await });
        self.render_all();
    }

    fn move_inspector_field(
        self: &Rc<Self>,
        source_id: String,
        target_id: String,
        all: Vec<InspectorFieldDescriptor>,
    ) {
        let layout = {
            let mut st = self.state.borrow_mut();
            st.inspector_layout.move_field(&source_id, &target_id, &all);
            st.persisted_inspector_layout()
        };
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_inspector_layout(layout).await });
        self.render_all();
    }

    fn reset_inspector_layout(self: &Rc<Self>) {
        self.state.borrow_mut().inspector_layout.reset_to_defaults();
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.clear_inspector_layout().await });
        self.render_all();
    }

    // MARK: - Tempo Week Operations (Stage 3)

    pub fn refresh_tempo_week(self: &Rc<Self>) {
        let (monday, known_tickets, local_activity, user_email) = {
            let mut st = self.state.borrow_mut();
            if st.tempo_loading {
                return;
            }
            st.tempo_loading = true;
            st.tempo_error = None;
            let email = st
                .active_config
                .as_ref()
                .map(|c| c.email.clone())
                .unwrap_or_default();
            (
                st.tempo_monday,
                st.all_tickets(),
                st.local_activity.clone(),
                email,
            )
        };
        self.render_tempo();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        self.runtime.spawn_ui(
            async move {
                let cal_events = tokio::task::spawn_blocking(move || {
                    load_local_ics_events(&user_email)
                })
                .await
                .unwrap_or_default();
                svc.fetch_tempo_week(monday, known_tickets, local_activity, cal_events)
                    .await
            },
            move |res| {
                {
                    let mut st = c.state.borrow_mut();
                    st.tempo_loading = false;
                    match res {
                        Ok(week) => {
                            st.tempo_missing_token = false;
                            st.tempo_error = None;
                            st.tempo_week = Some(week);
                        }
                        Err(JiraffeError::MissingTempoToken) => {
                            st.tempo_missing_token = true;
                            st.tempo_error = None;
                        }
                        Err(e) => {
                            st.tempo_error = Some(e.to_string());
                        }
                    }
                }
                c.render_sidebar();
                c.render_tempo();
            },
        );
    }

    fn shift_tempo_week(self: &Rc<Self>, delta_weeks: i32) {
        {
            let mut st = self.state.borrow_mut();
            st.tempo_monday = TempoWeekMath::shift_week(st.tempo_monday, delta_weeks);
        }
        self.refresh_tempo_week();
    }

    fn go_to_tempo_today(self: &Rc<Self>) {
        {
            let mut st = self.state.borrow_mut();
            st.tempo_monday = TempoWeekMath::monday_of(Local::now().date_naive());
        }
        self.refresh_tempo_week();
    }

    fn open_log_time_for_range(self: &Rc<Self>, date_key: String, start_secs: i32, dur_secs: i32) {
        let date = TempoWeekMath::parse_date_key(&date_key)
            .unwrap_or_else(|| Local::now().date_naive());
        let draft = TempoLogTimeDraft::new(date, start_secs, dur_secs);
        self.present_log_dialog(draft);
    }

    fn open_edit_worklog_dialog(self: &Rc<Self>, worklog: TempoWorklog) {
        let date = TempoWeekMath::parse_date_key(&worklog.start_date)
            .unwrap_or_else(|| Local::now().date_naive());
        let issue = worklog.issue.clone().unwrap_or_else(|| TempoIssueSummary {
            id: worklog.issue_id,
            key: worklog.display_key(),
            summary: worklog.display_title(),
            issue_type_name: "Task".into(),
            status_name: None,
        });
        let draft = TempoLogTimeDraft {
            date,
            start_time_seconds: worklog.start_time_seconds,
            duration_seconds: worklog.time_spent_seconds.max(900),
            preselected_issue: Some(issue),
            initial_description: worklog.description.clone().unwrap_or_default(),
            editing_worklog: Some(worklog),
        };
        self.present_log_dialog(draft);
    }

    fn open_log_suggestion_dialog(self: &Rc<Self>, suggestion: TempoSuggestion) {
        let date = TempoWeekMath::parse_date_key(&suggestion.start_date)
            .unwrap_or_else(|| Local::now().date_naive());
        let desc = if suggestion.is_calendar_event() {
            suggestion.display_title().to_string()
        } else {
            suggestion.reason_summary()
        };
        let draft = TempoLogTimeDraft {
            date,
            start_time_seconds: suggestion.start_time_seconds,
            duration_seconds: suggestion.duration_seconds.max(900),
            preselected_issue: suggestion
                .has_linked_issue()
                .then_some(suggestion.issue.clone()),
            initial_description: desc,
            editing_worklog: None,
        };
        self.present_log_dialog(draft);
    }

    fn present_log_dialog(self: &Rc<Self>, draft: TempoLogTimeDraft) {
        let cbs = LogTimeCallbacks {
            on_saved: {
                let c = Rc::clone(self);
                Rc::new(move |old_id, saved| {
                    let key = saved.display_key();
                    c.state.borrow_mut().upsert_tempo_worklog(old_id, saved);
                    c.show_toast(&format!("Saved time log for {key}"));
                    c.render_sidebar();
                    c.render_tempo();
                })
            },
            on_toggle_favorite: {
                let c = Rc::clone(self);
                Rc::new(move |issue| c.toggle_tempo_favorite(issue))
            },
        };
        present_log_time_dialog(
            &self.window,
            draft,
            self.runtime.clone(),
            Arc::clone(&self.service),
            Rc::clone(&self.state),
            cbs,
        );
    }

    fn toggle_tempo_favorite(self: &Rc<Self>, issue: TempoIssueSummary) {
        let favs = {
            let mut st = self.state.borrow_mut();
            st.toggle_favorite_issue(issue);
            st.tempo_favorites.clone()
        };
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_tempo_favorites(favs).await });
        self.render_tempo();
    }

    fn duplicate_tempo_worklog(self: &Rc<Self>, worklog: TempoWorklog) {
        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        self.runtime.spawn_ui(
            async move { svc.duplicate_worklog(worklog).await },
            move |res| match res {
                Ok(copy) => {
                    c.state.borrow_mut().upsert_tempo_worklog(None, copy);
                    c.show_toast("Duplicated time log");
                    c.render_sidebar();
                    c.render_tempo();
                }
                Err(e) => {
                    c.state.borrow_mut().tempo_error = Some(e.to_string());
                    c.render_tempo();
                }
            },
        );
    }

    fn delete_tempo_worklog(self: &Rc<Self>, worklog: TempoWorklog) {
        let wid = worklog.id;
        let previous = self.state.borrow().tempo_week.clone();
        self.state.borrow_mut().remove_tempo_worklog(wid);
        self.render_sidebar();
        self.render_tempo();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        self.runtime.spawn_ui(
            async move { svc.delete_worklog(wid).await },
            move |res| {
                if let Err(e) = res {
                    let mut st = c.state.borrow_mut();
                    st.tempo_week = previous;
                    st.tempo_error = Some(format!("Failed to delete worklog: {e}"));
                } else {
                    c.show_toast("Deleted time log");
                }
                c.render_sidebar();
                c.render_tempo();
            },
        );
    }

    fn move_tempo_worklog(
        self: &Rc<Self>,
        worklog: TempoWorklog,
        dest_date_key: String,
        new_start_seconds: i32,
    ) {
        let previous = self.state.borrow().tempo_week.clone();
        let mut optimistic = worklog.clone();
        optimistic.start_date = dest_date_key.clone();
        optimistic.start_time_seconds = new_start_seconds;
        self.state
            .borrow_mut()
            .upsert_tempo_worklog(Some(worklog.id), optimistic);
        self.render_tempo();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let old_id = worklog.id;
        let dur = worklog.time_spent_seconds;
        let desc = worklog.description.clone();
        self.runtime.spawn_ui(
            async move {
                svc.update_worklog(worklog, None, dest_date_key, new_start_seconds, dur, desc)
                    .await
            },
            move |res| {
                match res {
                    Ok(saved) => {
                        c.state.borrow_mut().upsert_tempo_worklog(Some(old_id), saved);
                    }
                    Err(e) => {
                        let mut st = c.state.borrow_mut();
                        st.tempo_week = previous;
                        st.tempo_error = Some(format!("Failed to move worklog: {e}"));
                    }
                }
                c.render_sidebar();
                c.render_tempo();
            },
        );
    }

    fn resize_tempo_worklog(
        self: &Rc<Self>,
        worklog: TempoWorklog,
        new_start_seconds: i32,
        new_duration_seconds: i32,
    ) {
        let previous = self.state.borrow().tempo_week.clone();
        let mut optimistic = worklog.clone();
        optimistic.start_time_seconds = new_start_seconds;
        optimistic.time_spent_seconds = new_duration_seconds;
        self.state
            .borrow_mut()
            .upsert_tempo_worklog(Some(worklog.id), optimistic);
        self.render_sidebar();
        self.render_tempo();

        let svc = Arc::clone(&self.service);
        let c = Rc::clone(self);
        let old_id = worklog.id;
        let date_key = worklog.start_date.clone();
        let desc = worklog.description.clone();
        self.runtime.spawn_ui(
            async move {
                svc.update_worklog(
                    worklog,
                    None,
                    date_key,
                    new_start_seconds,
                    new_duration_seconds,
                    desc,
                )
                .await
            },
            move |res| {
                match res {
                    Ok(saved) => {
                        c.state.borrow_mut().upsert_tempo_worklog(Some(old_id), saved);
                    }
                    Err(e) => {
                        let mut st = c.state.borrow_mut();
                        st.tempo_week = previous;
                        st.tempo_error = Some(format!("Failed to resize worklog: {e}"));
                    }
                }
                c.render_sidebar();
                c.render_tempo();
            },
        );
    }

    // MARK: - Zoom, Toasts, Persistence & Rendering

    fn adjust_zoom(self: &Rc<Self>, delta: f64) {
        let next = (self.state.borrow().zoom_level + delta).clamp(0.8, 1.4);
        self.set_zoom(next);
    }

    fn set_zoom(self: &Rc<Self>, scale: f64) {
        let clamped = scale.clamp(0.8, 1.4);
        self.state.borrow_mut().zoom_level = clamped;
        let pct = (clamped * 100.0).round() as i32;
        if pct == 100 {
            self.zoom_provider.load_from_string("");
        } else {
            self.zoom_provider
                .load_from_string(&format!("window {{ font-size: {pct}%; }}"));
        }
        self.show_toast(&format!("Zoom {pct}%"));
    }

    /// Automated smoke test exercising Stage 1 (Board), Stage 2 (Ticket Detail + Find),
    /// and Stage 3 (Tempo 7-day calendar) on the real GTK4/GLib main loop.
    pub fn run_demo_smoke(self: &Rc<Self>, app: adw::Application) {
        let c1 = Rc::clone(self);
        gtk4::glib::timeout_add_local_once(std::time::Duration::from_millis(250), move || {
            // Stage 2: open JRF-404 and open Find bar
            c1.open_ticket_by_key("JRF-404".into(), None, "Bug".into(), None);
            c1.trigger_find();
        });

        let c2 = Rc::clone(self);
        gtk4::glib::timeout_add_local_once(std::time::Duration::from_millis(550), move || {
            // Stage 3: switch to Tempo 7-day calendar
            c2.select_tab("tempo-my-work");
        });

        let c3 = Rc::clone(self);
        gtk4::glib::timeout_add_local_once(std::time::Duration::from_millis(850), move || {
            let st = c3.state.borrow();
            let board_ok = st.board_snapshot.as_ref().map(|b| b.total_issue_count()).unwrap_or(0) >= 5;
            let ticket_ok = st
                .ticket_entries
                .get("JRF-404")
                .and_then(|e| e.detail.as_ref())
                .map(|d| !d.description_blocks.is_empty() && !d.comments.is_empty())
                .unwrap_or(false);
            let tempo_ok = st
                .tempo_week
                .as_ref()
                .map(|w| w.days.len() == 7 && w.total_logged_seconds() > 0)
                .unwrap_or(false);
            drop(st);

            println!("GTK_DEMO_SMOKE_OK board={board_ok} ticket={ticket_ok} tempo={tempo_ok}");
            assert!(board_ok && ticket_ok && tempo_ok, "Demo smoke check failed");
            app.quit();
        });
    }

    pub fn show_toast(&self, msg: &str) {
        let toast = adw::Toast::new(msg);
        toast.set_timeout(2);
        self.toast_overlay.add_toast(toast);
    }

    fn persist_tabs(&self) {
        let payload = self.state.borrow().persisted_tabs_state();
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_tabs_state(payload).await });
    }

    fn persist_tabs_and_recents(&self) {
        let (tabs, recents) = {
            let st = self.state.borrow();
            (st.persisted_tabs_state(), st.tabs.recent_tickets.clone())
        };
        let svc = Arc::clone(&self.service);
        self.runtime.spawn_detached(async move {
            svc.save_tabs_state(tabs).await;
            svc.save_recent_tickets(recents).await;
        });
    }

    fn persist_backlog(&self) {
        let payload = self.state.borrow().persisted_backlog_state();
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_backlog_state(payload).await });
    }

    fn persist_activity(&self) {
        let events = self.state.borrow().local_activity.clone();
        let svc = Arc::clone(&self.service);
        self.runtime
            .spawn_detached(async move { svc.save_ticket_activity(events).await });
    }

    fn persist_ticket_entry(&self, key: &str) {
        if let Some(entry) = self.state.borrow().persisted_ticket_entry(key) {
            let svc = Arc::clone(&self.service);
            self.runtime
                .spawn_detached(async move { svc.save_ticket_entry(entry).await });
        }
    }

    fn render_sidebar(&self) {
        let st = self.state.borrow();
        if let Some(sb) = self.sidebar.borrow().as_ref() {
            sb.refresh(&st);
        }
    }

    fn render_board(&self) {
        let st = self.state.borrow();
        if let Some(bv) = self.backlog.borrow().as_ref() {
            bv.refresh(&st);
        }
    }

    fn render_ticket(&self, key: &str) {
        let st = self.state.borrow();
        if let Some(th) = self.ticket_host.borrow().as_ref() {
            th.refresh_ticket(key, &st);
        }
    }

    fn render_tempo(&self) {
        let st = self.state.borrow();
        if let Some(tv) = self.tempo_view.borrow().as_ref() {
            tv.refresh(&st);
        }
    }

    fn render_all(&self) {
        let st = self.state.borrow();
        if let Some(sb) = self.sidebar.borrow().as_ref() {
            sb.refresh(&st);
        }
        if let Some(bv) = self.backlog.borrow().as_ref() {
            bv.refresh(&st);
        }
        if let Some(tv) = self.tempo_view.borrow().as_ref() {
            tv.refresh(&st);
        }

        let open_keys: HashSet<String> = st
            .tabs
            .tabs
            .iter()
            .filter_map(|t| match &t.kind {
                SidebarTabKind::Ticket { key } => Some(key.to_ascii_uppercase()),
                _ => None,
            })
            .collect();
        let active_ticket_key = st.tabs.selected_tab().and_then(|t| match &t.kind {
            SidebarTabKind::Ticket { key } => Some(key.as_str()),
            _ => None,
        });
        if let Some(th) = self.ticket_host.borrow().as_ref() {
            th.sync(active_ticket_key, &open_keys, &st);
        }

        match st.tabs.selected_tab().map(|t| &t.kind) {
            Some(SidebarTabKind::Tempo) => {
                self.detail_stack.set_visible_child_name("tempo");
            }
            Some(SidebarTabKind::Ticket { .. }) => {
                self.detail_stack.set_visible_child_name("ticket");
            }
            Some(SidebarTabKind::Board { .. }) | None => {
                self.detail_stack.set_visible_child_name("board");
            }
        }
    }
}
