use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use gtk4::gdk;
use gtk4::glib;
use gtk4::{
    Align, Box as GtkBox, Button, Entry, EventControllerKey, Expander, Label, Orientation, Overlay,
    PolicyType, ScrolledWindow, SearchEntry, Separator, Stack, StackTransitionType,
};

use jiraffe_core::models::{
    Assignee, DynamicFieldUpdatePayload, DynamicFieldValue, JiraPriorityOption, JiraTransition,
    TicketDetail,
};
use jiraffe_core::state::{
    InspectorFieldDescriptor, MentionHelper, TicketFindHelper, TicketFindMatch, TicketKeyParser,
};

use crate::runtime::AppRuntime;
use crate::service::CoreService;
use crate::state::AppState;
use crate::ui::icons::{
    build_issue_type_badge, build_status_badge, open_external_url, AvatarCache,
};
use crate::ui::ticket::adf_view::build_editable_rich_text_card;
use crate::ui::ticket::comments::{build_comments_section, CommentsCallbacks};
use crate::ui::ticket::inspector::{build_inspector_column, InspectorCallbacks};

pub type OpenRelatedTicketCb =
    Rc<dyn Fn(String, String, Option<String>, String, Option<String>)>;
pub type AddCommentCb = Rc<dyn Fn(String, String, HashMap<String, String>)>;
pub type MutateCommentCb = Rc<dyn Fn(String, String, String, HashMap<String, String>)>;

#[derive(Clone)]
pub struct TicketDetailCallbacks {
    pub on_refresh: Rc<dyn Fn(String)>,
    pub on_close_tab: Rc<dyn Fn(String)>,
    pub on_copy_key: Rc<dyn Fn(String)>,
    pub on_open_related_ticket: OpenRelatedTicketCb,
    pub on_consume_comment_focus: Rc<dyn Fn(String)>,
    pub on_update_summary: Rc<dyn Fn(String, String)>,
    pub on_update_description: Rc<dyn Fn(String, String)>,
    pub on_update_rich_text_field: Rc<dyn Fn(String, String, String)>,
    pub on_transition: Rc<dyn Fn(String, JiraTransition)>,
    pub on_update_priority: Rc<dyn Fn(String, JiraPriorityOption)>,
    pub on_update_story_points: Rc<dyn Fn(String, Option<f64>)>,
    pub on_update_assignee: Rc<dyn Fn(String, Option<Assignee>)>,
    pub on_update_reporter: Rc<dyn Fn(String, Option<Assignee>)>,
    pub on_update_labels: Rc<dyn Fn(String, Vec<String>)>,
    pub on_update_dynamic_field: Rc<dyn Fn(String, String, DynamicFieldUpdatePayload)>,
    pub on_add_comment: AddCommentCb,
    pub on_reply_comment: MutateCommentCb,
    pub on_update_comment: MutateCommentCb,
    pub on_pin_field: Rc<dyn Fn(String, Vec<InspectorFieldDescriptor>)>,
    pub on_unpin_field: Rc<dyn Fn(String, Vec<InspectorFieldDescriptor>)>,
    pub on_move_pinned_field: Rc<dyn Fn(String, String, Vec<InspectorFieldDescriptor>)>,
    pub on_reset_layout: Rc<dyn Fn()>,
}

/// Keeps up to 5 recently visited open ticket tabs warm inside a `GtkStack` for instant switching.
pub struct TicketDetailHost {
    pub root: Stack,
    slots: RefCell<HashMap<String, Rc<TicketDetailTab>>>,
    lru: RefCell<Vec<String>>,
    active_key: RefCell<Option<String>>,
    window: adw::ApplicationWindow,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    avatars: Rc<RefCell<AvatarCache>>,
    callbacks: TicketDetailCallbacks,
}

impl TicketDetailHost {
    const MAX_WARM_TABS: usize = 5;

    pub fn new(
        window: adw::ApplicationWindow,
        runtime: AppRuntime,
        service: Arc<CoreService>,
        avatars: Rc<RefCell<AvatarCache>>,
        callbacks: TicketDetailCallbacks,
    ) -> Rc<Self> {
        let root = Stack::new();
        root.set_transition_type(StackTransitionType::None);
        Rc::new(Self {
            root,
            slots: RefCell::new(HashMap::new()),
            lru: RefCell::new(Vec::new()),
            active_key: RefCell::new(None),
            window,
            runtime,
            service,
            avatars,
            callbacks,
        })
    }

    pub fn sync(&self, active_ticket_key: Option<&str>, open_keys: &HashSet<String>, state: &AppState) {
        // Evict closed tabs
        let closed: Vec<String> = self
            .slots
            .borrow()
            .keys()
            .filter(|k| !open_keys.contains(*k))
            .cloned()
            .collect();
        for key in closed {
            self.evict(&key);
        }

        let Some(key) = active_ticket_key else {
            *self.active_key.borrow_mut() = None;
            return;
        };
        let norm = key.to_ascii_uppercase();

        let tab = {
            let existing = self.slots.borrow().get(&norm).cloned();
            if let Some(t) = existing {
                t
            } else {
                let created = TicketDetailTab::new(
                    norm.clone(),
                    self.window.clone(),
                    self.runtime.clone(),
                    Arc::clone(&self.service),
                    Rc::clone(&self.avatars),
                    self.callbacks.clone(),
                );
                self.root.add_named(&created.root, Some(&norm));
                self.slots.borrow_mut().insert(norm.clone(), Rc::clone(&created));
                created
            }
        };

        // Update LRU
        {
            let mut lru = self.lru.borrow_mut();
            lru.retain(|k| k != &norm);
            lru.push(norm.clone());
            while lru.len() > Self::MAX_WARM_TABS {
                if let Some(victim) = lru.iter().find(|k| *k != &norm).cloned() {
                    drop(lru);
                    self.evict(&victim);
                    lru = self.lru.borrow_mut();
                } else {
                    break;
                }
            }
        }

        *self.active_key.borrow_mut() = Some(norm.clone());
        self.root.set_visible_child_name(&norm);
        tab.render(state);
    }

    pub fn refresh_ticket(&self, key: &str, state: &AppState) {
        let norm = key.to_ascii_uppercase();
        if let Some(tab) = self.slots.borrow().get(&norm).cloned() {
            tab.render(state);
        }
    }

    pub fn open_find_on_active(&self) {
        if let Some(key) = self.active_key.borrow().clone() {
            if let Some(tab) = self.slots.borrow().get(&key).cloned() {
                tab.open_find_bar();
            }
        }
    }

    pub fn step_find_on_active(&self, delta: isize, state: &AppState) {
        if let Some(key) = self.active_key.borrow().clone() {
            if let Some(tab) = self.slots.borrow().get(&key).cloned() {
                tab.step_find_match(delta, state);
            }
        }
    }

    fn evict(&self, key: &str) {
        if let Some(tab) = self.slots.borrow_mut().remove(key) {
            self.root.remove(&tab.root);
        }
        self.lru.borrow_mut().retain(|k| k != key);
    }
}

struct TicketDetailTab {
    ticket_key: String,
    root: adw::ToolbarView,
    title_widget: adw::WindowTitle,
    refresh_btn: Button,
    open_web_btn: Button,
    scroller: ScrolledWindow,
    content_slot: GtkBox,
    find_bar: GtkBox,
    find_entry: SearchEntry,
    find_count_lbl: Label,
    find_prev_btn: Button,
    find_next_btn: Button,
    find_visible: Rc<RefCell<bool>>,
    find_query: Rc<RefCell<String>>,
    find_matches: Rc<RefCell<Vec<TicketFindMatch>>>,
    find_index: Rc<RefCell<usize>>,
    linked_expanded: Rc<RefCell<bool>>,
    highlighted_comment_id: Rc<RefCell<Option<String>>>,
    scroll_targets: Rc<RefCell<HashMap<String, gtk4::Widget>>>,
    last_detail: Rc<RefCell<Option<TicketDetail>>>,
    browse_url: Rc<RefCell<Option<String>>>,
    window: adw::ApplicationWindow,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    avatars: Rc<RefCell<AvatarCache>>,
    callbacks: TicketDetailCallbacks,
}

impl TicketDetailTab {
    fn new(
        ticket_key: String,
        window: adw::ApplicationWindow,
        runtime: AppRuntime,
        service: Arc<CoreService>,
        avatars: Rc<RefCell<AvatarCache>>,
        callbacks: TicketDetailCallbacks,
    ) -> Rc<Self> {
        let header = adw::HeaderBar::new();
        let title_widget = adw::WindowTitle::new(&ticket_key, "");
        header.set_title_widget(Some(&title_widget));

        let browse_url: Rc<RefCell<Option<String>>> = Rc::new(RefCell::new(None));

        let copy_btn = Button::from_icon_name("edit-copy-symbolic");
        copy_btn.set_tooltip_text(Some(&format!("Copy ticket key ({ticket_key})")));
        {
            let k = ticket_key.clone();
            let cb = Rc::clone(&callbacks.on_copy_key);
            copy_btn.connect_clicked(move |_| cb(k.clone()));
        }

        let open_web_btn = Button::from_icon_name("adw-external-link-symbolic");
        open_web_btn.set_tooltip_text(Some(&format!("Open {ticket_key} in Jira web")));
        {
            let url_ref = Rc::clone(&browse_url);
            let win = window.clone();
            open_web_btn.connect_clicked(move |_| {
                if let Some(url) = url_ref.borrow().clone() {
                    open_external_url(Some(&win), &url, false);
                }
            });
        }

        let refresh_btn = Button::from_icon_name("view-refresh-symbolic");
        refresh_btn.set_tooltip_text(Some("Refresh ticket (Ctrl+R)"));
        {
            let k = ticket_key.clone();
            let cb = Rc::clone(&callbacks.on_refresh);
            refresh_btn.connect_clicked(move |_| cb(k.clone()));
        }

        let close_btn = Button::from_icon_name("window-close-symbolic");
        close_btn.set_tooltip_text(Some("Close tab (Ctrl+W)"));
        {
            let k = ticket_key.clone();
            let cb = Rc::clone(&callbacks.on_close_tab);
            close_btn.connect_clicked(move |_| cb(format!("ticket-{k}")));
        }

        header.pack_end(&close_btn);
        header.pack_end(&refresh_btn);
        header.pack_end(&open_web_btn);
        header.pack_end(&copy_btn);

        let content_slot = GtkBox::new(Orientation::Vertical, 0);
        let scroller = ScrolledWindow::builder()
            .hscrollbar_policy(PolicyType::Never)
            .vscrollbar_policy(PolicyType::Automatic)
            .vexpand(true)
            .child(&content_slot)
            .build();

        // Floating In-Ticket Find Bar (Ctrl+F)
        let find_bar = GtkBox::new(Orientation::Horizontal, 6);
        find_bar.add_css_class("find-bar-overlay");
        find_bar.set_halign(Align::End);
        find_bar.set_valign(Align::Start);
        find_bar.set_margin_top(10);
        find_bar.set_margin_end(18);
        find_bar.set_visible(false);

        let find_entry = SearchEntry::new();
        find_entry.set_placeholder_text(Some("Find in ticket…"));
        find_entry.set_width_chars(22);

        let find_count_lbl = Label::new(None);
        find_count_lbl.add_css_class("dim-subtitle");

        let find_prev_btn = Button::from_icon_name("go-up-symbolic");
        find_prev_btn.add_css_class("flat");
        find_prev_btn.set_tooltip_text(Some("Previous match (Shift+Ctrl+G)"));
        find_prev_btn.set_sensitive(false);

        let find_next_btn = Button::from_icon_name("go-down-symbolic");
        find_next_btn.add_css_class("flat");
        find_next_btn.set_tooltip_text(Some("Next match (Ctrl+G)"));
        find_next_btn.set_sensitive(false);

        let find_close_btn = Button::from_icon_name("window-close-symbolic");
        find_close_btn.add_css_class("flat");
        find_close_btn.set_tooltip_text(Some("Close Find bar (Esc)"));

        find_bar.append(&find_entry);
        find_bar.append(&find_count_lbl);
        find_bar.append(&find_prev_btn);
        find_bar.append(&find_next_btn);
        find_bar.append(&find_close_btn);

        let overlay = Overlay::new();
        overlay.set_child(Some(&scroller));
        overlay.add_overlay(&find_bar);

        let root = adw::ToolbarView::new();
        root.add_top_bar(&header);
        root.set_content(Some(&overlay));

        let tab = Rc::new(Self {
            ticket_key,
            root,
            title_widget,
            refresh_btn,
            open_web_btn,
            scroller,
            content_slot,
            find_bar,
            find_entry,
            find_count_lbl,
            find_prev_btn,
            find_next_btn,
            find_visible: Rc::new(RefCell::new(false)),
            find_query: Rc::new(RefCell::new(String::new())),
            find_matches: Rc::new(RefCell::new(Vec::new())),
            find_index: Rc::new(RefCell::new(0)),
            linked_expanded: Rc::new(RefCell::new(true)),
            highlighted_comment_id: Rc::new(RefCell::new(None)),
            scroll_targets: Rc::new(RefCell::new(HashMap::new())),
            last_detail: Rc::new(RefCell::new(None)),
            browse_url,
            window,
            runtime,
            service,
            avatars,
            callbacks,
        });

        // Wire Find bar controls
        {
            let t = Rc::clone(&tab);
            tab.find_entry.connect_search_changed(move |e| {
                *t.find_query.borrow_mut() = e.text().to_string();
                t.recompute_find_matches();
            });
        }
        {
            let t = Rc::clone(&tab);
            tab.find_entry.connect_activate(move |_| {
                t.step_find_internal(1);
            });
        }
        {
            let t = Rc::clone(&tab);
            tab.find_prev_btn.connect_clicked(move |_| t.step_find_internal(-1));
        }
        {
            let t = Rc::clone(&tab);
            tab.find_next_btn.connect_clicked(move |_| t.step_find_internal(1));
        }
        {
            let t = Rc::clone(&tab);
            find_close_btn.connect_clicked(move |_| t.close_find_bar());
        }
        {
            let t = Rc::clone(&tab);
            let kc = EventControllerKey::new();
            kc.connect_key_pressed(move |_, key, _, _| {
                if key == gdk::Key::Escape {
                    t.close_find_bar();
                    gtk4::glib::Propagation::Stop
                } else {
                    gtk4::glib::Propagation::Proceed
                }
            });
            tab.find_entry.add_controller(kc);
        }

        tab
    }

    fn open_find_bar(&self) {
        *self.find_visible.borrow_mut() = true;
        self.find_bar.set_visible(true);
        self.find_entry.grab_focus();
        self.recompute_find_matches();
    }

    fn close_find_bar(&self) {
        *self.find_visible.borrow_mut() = false;
        self.find_bar.set_visible(false);
        self.find_entry.set_text("");
        *self.find_query.borrow_mut() = String::new();
        self.find_matches.borrow_mut().clear();
        *self.find_index.borrow_mut() = 0;
        self.update_find_counter();
    }

    fn step_find_match(&self, delta: isize, _state: &AppState) {
        if !*self.find_visible.borrow() {
            return;
        }
        self.step_find_internal(delta);
    }

    fn step_find_internal(&self, delta: isize) {
        let count = self.find_matches.borrow().len();
        if count == 0 {
            return;
        }
        let cur = *self.find_index.borrow() as isize;
        let next = ((cur + delta).rem_euclid(count as isize)) as usize;
        *self.find_index.borrow_mut() = next;
        self.update_find_counter();
        self.scroll_to_active_find_match();
    }

    fn recompute_find_matches(&self) {
        let q = self.find_query.borrow().trim().to_string();
        if !*self.find_visible.borrow() || q.is_empty() {
            self.find_matches.borrow_mut().clear();
            *self.find_index.borrow_mut() = 0;
            self.update_find_counter();
            return;
        }
        if let Some(detail) = self.last_detail.borrow().as_ref() {
            let matches = TicketFindHelper::find_matches(detail, &q);
            *self.find_matches.borrow_mut() = matches;
            *self.find_index.borrow_mut() = 0;
        }
        self.update_find_counter();
        self.scroll_to_active_find_match();
    }

    fn update_find_counter(&self) {
        let q = self.find_query.borrow().trim().to_string();
        let count = self.find_matches.borrow().len();
        self.find_prev_btn.set_sensitive(count > 0);
        self.find_next_btn.set_sensitive(count > 0);
        if q.is_empty() {
            self.find_count_lbl.set_text("");
        } else if count == 0 {
            self.find_count_lbl.set_text("No matches");
        } else {
            let idx = (*self.find_index.borrow()).min(count - 1) + 1;
            self.find_count_lbl.set_text(&format!("{idx} of {count}"));
        }
    }

    fn scroll_to_active_find_match(&self) {
        let target_id = {
            let matches = self.find_matches.borrow();
            let idx = *self.find_index.borrow();
            matches.get(idx).map(|m| m.scroll_target_id.clone())
        };
        if let Some(tid) = target_id {
            if tid.starts_with("linked-") {
                *self.linked_expanded.borrow_mut() = true;
            }
            self.scroll_to_target(&tid);
        }
    }

    fn scroll_to_target(&self, target_id: &str) {
        let widget = self.scroll_targets.borrow().get(target_id).cloned();
        let Some(target) = widget else { return };
        let scroller = self.scroller.clone();
        let content = self.content_slot.clone();
        glib::idle_add_local_once(move || {
            if let Some(bounds) = target.compute_bounds(&content) {
                let adj = scroller.vadjustment();
                let desired = (bounds.y() as f64 - 80.0).max(0.0);
                adj.set_value(desired.min((adj.upper() - adj.page_size()).max(0.0)));
            }
        });
    }

    fn render(&self, state: &AppState) {
        let entry = state.ticket_entries.get(&self.ticket_key);
        let detail = entry.and_then(|e| e.detail.as_ref());
        let preview = entry.and_then(|e| e.preview.as_ref());
        let is_loading = entry.map(|e| e.is_loading).unwrap_or(false);
        let error_msg = entry.and_then(|e| e.error_message.as_deref());
        let updating_fields = entry
            .map(|e| e.updating_field_ids.clone())
            .unwrap_or_default();

        *self.last_detail.borrow_mut() = detail.cloned();
        let browse = state.browse_url_for_key(&self.ticket_key);
        self.open_web_btn.set_sensitive(browse.is_some());
        *self.browse_url.borrow_mut() = browse;

        let summary = detail
            .map(|d| d.summary.as_str())
            .or_else(|| preview.map(|p| p.summary.as_str()))
            .unwrap_or(&self.ticket_key);
        let issue_type = detail
            .map(|d| d.issue_type_name.as_str())
            .or_else(|| preview.map(|p| p.issue_type_name.as_str()))
            .unwrap_or("Task");

        self.title_widget.set_title(&self.ticket_key);
        self.title_widget.set_subtitle(issue_type);
        self.refresh_btn.set_sensitive(!is_loading);

        // Handle pending comment deep-link focus
        let pending_focus = state.tabs.pending_comment_focus.as_ref().filter(|f| {
            f.ticket_key.eq_ignore_ascii_case(&self.ticket_key)
        });
        let mut focus_scroll_target: Option<String> = None;
        if let Some(req) = pending_focus {
            if let Some(d) = detail {
                if d.comments.iter().any(|c| c.id == req.comment_id) {
                    *self.highlighted_comment_id.borrow_mut() = Some(req.comment_id.clone());
                    focus_scroll_target = Some(format!("comment-{}", req.comment_id));
                    (self.callbacks.on_consume_comment_focus)(self.ticket_key.clone());
                    // Clear highlight after 2.6s
                    let hl_ref = Rc::clone(&self.highlighted_comment_id);
                    let target_cid = req.comment_id.clone();
                    glib::timeout_add_local_once(std::time::Duration::from_millis(2600), move || {
                        if hl_ref.borrow().as_deref() == Some(target_cid.as_str()) {
                            *hl_ref.borrow_mut() = None;
                        }
                    });
                } else if entry.map(|e| e.refreshed_this_session).unwrap_or(false) && !is_loading {
                    focus_scroll_target = Some("comments-section".into());
                    (self.callbacks.on_consume_comment_focus)(self.ticket_key.clone());
                }
            }
        }

        let active_find_query = if *self.find_visible.borrow() {
            self.find_query.borrow().trim().to_string()
        } else {
            String::new()
        };
        let active_scroll_target_id = {
            let matches = self.find_matches.borrow();
            let idx = *self.find_index.borrow();
            matches.get(idx).map(|m| m.scroll_target_id.clone())
        };

        while let Some(c) = self.content_slot.first_child() {
            self.content_slot.remove(&c);
        }
        let mut targets: HashMap<String, gtk4::Widget> = HashMap::new();

        // Two-column layout
        let columns = GtkBox::new(Orientation::Horizontal, 20);
        columns.set_margin_top(18);
        columns.set_margin_bottom(24);
        columns.set_margin_start(20);
        columns.set_margin_end(20);

        let main_col = GtkBox::new(Orientation::Vertical, 16);
        main_col.set_hexpand(true);

        // Link opener routing Jira ticket/comment URLs into in-app tabs
        let jira_host = state.active_config.as_ref().and_then(|c| {
            url::Url::parse(&c.base_url)
                .ok()
                .and_then(|u| u.host_str().map(ToOwned::to_owned))
        });
        let local_tickets_lookup = state.all_tickets();
        let on_open_url: Rc<dyn Fn(String)> = {
            let source_key = self.ticket_key.clone();
            let on_rel = Rc::clone(&self.callbacks.on_open_related_ticket);
            let win = self.window.clone();
            Rc::new(move |url_str: String| {
                if let Some(target) =
                    TicketKeyParser::extract_link_target(&url_str, jira_host.as_deref())
                {
                    if let Some(local) = local_tickets_lookup
                        .iter()
                        .find(|t| t.key.eq_ignore_ascii_case(&target.ticket_key))
                    {
                        on_rel(
                            source_key.clone(),
                            local.key.clone(),
                            Some(local.summary.clone()),
                            local.issue_type_name.clone(),
                            target.comment_id,
                        );
                    } else {
                        on_rel(
                            source_key.clone(),
                            target.ticket_key,
                            None,
                            "Task".into(),
                            target.comment_id,
                        );
                    }
                } else {
                    open_external_url(Some(&win), &url_str, true);
                }
            })
        };

        // 1. Header (Parent Epic + Key + Inline-Editable Title)
        let title_header = self.build_title_header(
            summary,
            issue_type,
            detail.and_then(|d| d.parent.as_ref()),
            updating_fields.contains("summary"),
        );
        targets.insert("ticket-header".into(), title_header.clone().upcast());
        main_col.append(&title_header);

        // 2. Error banner if present
        if let Some(err) = error_msg {
            let err_box = GtkBox::new(Orientation::Horizontal, 10);
            err_box.add_css_class("adf-panel-warning");
            let err_lbl = Label::new(Some(err));
            err_lbl.set_hexpand(true);
            err_lbl.set_halign(Align::Start);
            err_lbl.set_wrap(true);
            let retry = Button::with_label("Retry");
            let k = self.ticket_key.clone();
            let on_ref = Rc::clone(&self.callbacks.on_refresh);
            retry.connect_clicked(move |_| on_ref(k.clone()));
            err_box.append(&err_lbl);
            err_box.append(&retry);
            main_col.append(&err_box);
        }

        // 3. Description Card (Rich ADF + Inline Edit)
        let desc_card = build_editable_rich_text_card(
            "Description",
            "No description provided.",
            detail.map(|d| d.description_blocks.as_slice()),
            is_loading && detail.is_none(),
            detail.is_some(),
            updating_fields.contains("description"),
            &active_find_query,
            "desc",
            active_scroll_target_id.as_deref(),
            Rc::clone(&on_open_url),
            {
                let k = self.ticket_key.clone();
                let on_save = Rc::clone(&self.callbacks.on_update_description);
                Rc::new(move |text| on_save(k.clone(), text))
            },
            &mut targets,
        );
        main_col.append(&desc_card);

        // 4. Dynamic Rich-Text Custom Fields
        if let Some(d) = detail {
            for field in d.populated_rich_text_fields() {
                if let Some(DynamicFieldValue::RichText { blocks }) = &field.value {
                    let rf_card = build_editable_rich_text_card(
                        &field.name,
                        "No content.",
                        Some(blocks.as_slice()),
                        false,
                        true,
                        updating_fields.contains(&field.id),
                        &active_find_query,
                        &format!("rf-{}", field.id),
                        active_scroll_target_id.as_deref(),
                        Rc::clone(&on_open_url),
                        {
                            let k = self.ticket_key.clone();
                            let fid = field.id.clone();
                            let on_save = Rc::clone(&self.callbacks.on_update_rich_text_field);
                            Rc::new(move |text| on_save(k.clone(), fid.clone(), text))
                        },
                        &mut targets,
                    );
                    main_col.append(&rf_card);
                }
            }
        }

        // 5. Subtasks Card
        if let Some(d) = detail {
            if !d.subtasks.is_empty() {
                let sub_card = GtkBox::new(Orientation::Vertical, 6);
                sub_card.add_css_class("detail-card");
                let hdr = Label::new(Some(&format!("Subtasks ({})", d.subtasks.len())));
                hdr.add_css_class("detail-card-title");
                hdr.set_halign(Align::Start);
                sub_card.append(&hdr);

                for sub in &d.subtasks {
                    let tid = format!("subtask-{}", sub.id);
                    let btn = Button::new();
                    btn.add_css_class("flat");
                    if active_scroll_target_id.as_deref() == Some(tid.as_str()) {
                        btn.add_css_class("find-match-card");
                    }
                    let row = GtkBox::new(Orientation::Horizontal, 8);
                    row.append(&build_issue_type_badge(&sub.issue_type_name));
                    let kl = Label::new(Some(&sub.key));
                    kl.add_css_class("mono-key");
                    let sl = Label::new(Some(&sub.summary));
                    sl.set_hexpand(true);
                    sl.set_halign(Align::Start);
                    sl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                    row.append(&kl);
                    row.append(&sl);
                    row.append(&build_status_badge(&sub.status));
                    btn.set_child(Some(&row));

                    let src = self.ticket_key.clone();
                    let rk = sub.key.clone();
                    let rs = sub.summary.clone();
                    let rt = sub.issue_type_name.clone();
                    let on_rel = Rc::clone(&self.callbacks.on_open_related_ticket);
                    btn.connect_clicked(move |_| {
                        on_rel(src.clone(), rk.clone(), Some(rs.clone()), rt.clone(), None)
                    });

                    targets.insert(tid, btn.clone().upcast());
                    sub_card.append(&btn);
                }
                main_col.append(&sub_card);
            }
        }

        // 6. Collapsible Linked Work Items Card
        if let Some(d) = detail {
            if !d.linked_issues.is_empty() {
                let card = GtkBox::new(Orientation::Vertical, 6);
                card.add_css_class("detail-card");
                let exp = Expander::new(Some(&format!(
                    "Linked Work Items ({})",
                    d.linked_issues.len()
                )));
                exp.set_expanded(*self.linked_expanded.borrow());
                {
                    let le = Rc::clone(&self.linked_expanded);
                    exp.connect_expanded_notify(move |e| *le.borrow_mut() = e.is_expanded());
                }
                let list_box = GtkBox::new(Orientation::Vertical, 4);
                for linked in &d.linked_issues {
                    let tid = format!("linked-{}", linked.id);
                    let btn = Button::new();
                    btn.add_css_class("flat");
                    if active_scroll_target_id.as_deref() == Some(tid.as_str()) {
                        btn.add_css_class("find-match-card");
                    }
                    let row = GtkBox::new(Orientation::Horizontal, 8);
                    let rel_lbl = Label::new(Some(&linked.relationship));
                    rel_lbl.add_css_class("dim-subtitle");
                    row.append(&rel_lbl);
                    row.append(&build_issue_type_badge(&linked.issue_type_name));
                    let kl = Label::new(Some(&linked.key));
                    kl.add_css_class("mono-key");
                    let sl = Label::new(Some(&linked.summary));
                    sl.set_hexpand(true);
                    sl.set_halign(Align::Start);
                    sl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                    row.append(&kl);
                    row.append(&sl);
                    row.append(&build_status_badge(&linked.status));
                    btn.set_child(Some(&row));

                    let src = self.ticket_key.clone();
                    let rk = linked.key.clone();
                    let rs = linked.summary.clone();
                    let rt = linked.issue_type_name.clone();
                    let on_rel = Rc::clone(&self.callbacks.on_open_related_ticket);
                    btn.connect_clicked(move |_| {
                        on_rel(src.clone(), rk.clone(), Some(rs.clone()), rt.clone(), None)
                    });

                    targets.insert(tid, btn.clone().upcast());
                    list_box.append(&btn);
                }
                exp.set_child(Some(&list_box));
                card.append(&exp);
                main_col.append(&card);
            }
        }

        // 7. Threaded Comments Section
        let board_assignees: Vec<Assignee> = state
            .available_assignees()
            .into_iter()
            .map(|a| a.assignee)
            .collect();
        let local_mentions = MentionHelper::collect_local_candidates(detail, &board_assignees);
        let thread_items = detail
            .map(TicketDetail::comment_thread_items)
            .unwrap_or_default();
        let comment_cbs = CommentsCallbacks {
            on_add_comment: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_add_comment);
                Rc::new(move |text, mentions| cb(k.clone(), text, mentions))
            },
            on_reply_comment: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_reply_comment);
                Rc::new(move |pid, text, mentions| cb(k.clone(), pid, text, mentions))
            },
            on_update_comment: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_comment);
                Rc::new(move |cid, text, mentions| cb(k.clone(), cid, text, mentions))
            },
            on_open_url: Rc::clone(&on_open_url),
        };
        let base_browse = state.browse_url_for_key(&self.ticket_key);
        let comments_widget = build_comments_section(
            &self.window,
            &thread_items,
            detail.is_some(),
            entry.map(|e| e.is_posting_comment).unwrap_or(false),
            &entry
                .map(|e| e.replying_to_comment_ids.clone())
                .unwrap_or_default(),
            &entry
                .map(|e| e.updating_comment_ids.clone())
                .unwrap_or_default(),
            self.highlighted_comment_id.borrow().as_deref(),
            &active_find_query,
            active_scroll_target_id.as_deref(),
            state.current_user.as_ref(),
            local_mentions,
            &|cid| base_browse.as_ref().map(|b| format!("{b}?focusedCommentId={cid}")),
            &self.runtime,
            &self.service,
            &self.avatars,
            &comment_cbs,
            &mut targets,
        );
        main_col.append(&comments_widget);

        // Right Column: Dynamic Inspector
        let insp_cbs = InspectorCallbacks {
            on_transition: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_transition);
                Rc::new(move |tr| cb(k.clone(), tr))
            },
            on_update_priority: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_priority);
                Rc::new(move |p| cb(k.clone(), p))
            },
            on_update_story_points: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_story_points);
                Rc::new(move |pts| cb(k.clone(), pts))
            },
            on_update_assignee: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_assignee);
                Rc::new(move |a| cb(k.clone(), a))
            },
            on_update_reporter: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_reporter);
                Rc::new(move |r| cb(k.clone(), r))
            },
            on_update_labels: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_labels);
                Rc::new(move |labels| cb(k.clone(), labels))
            },
            on_update_dynamic_field: {
                let k = self.ticket_key.clone();
                let cb = Rc::clone(&self.callbacks.on_update_dynamic_field);
                Rc::new(move |fid, payload| cb(k.clone(), fid, payload))
            },
            on_pin_field: Rc::clone(&self.callbacks.on_pin_field),
            on_unpin_field: Rc::clone(&self.callbacks.on_unpin_field),
            on_move_pinned_field: Rc::clone(&self.callbacks.on_move_pinned_field),
            on_reset_layout: Rc::clone(&self.callbacks.on_reset_layout),
        };
        let inspector = build_inspector_column(
            &self.window,
            &self.ticket_key,
            detail,
            &updating_fields,
            state,
            &self.runtime,
            &self.service,
            &self.avatars,
            &insp_cbs,
            &mut targets,
        );

        columns.append(&main_col);
        columns.append(&Separator::new(Orientation::Vertical));
        columns.append(&inspector);

        self.content_slot.append(&columns);
        *self.scroll_targets.borrow_mut() = targets;

        if let Some(ft) = focus_scroll_target {
            self.scroll_to_target(&ft);
        }
    }

    fn build_title_header(
        &self,
        summary: &str,
        issue_type: &str,
        parent: Option<&jiraffe_core::models::ParentReference>,
        is_updating: bool,
    ) -> GtkBox {
        let header = GtkBox::new(Orientation::Vertical, 6);

        let crumb = GtkBox::new(Orientation::Horizontal, 8);
        if let Some(p) = parent {
            let p_btn = Button::new();
            p_btn.add_css_class("flat");
            let pb = GtkBox::new(Orientation::Horizontal, 4);
            pb.append(&build_issue_type_badge(
                p.issue_type_name.as_deref().unwrap_or("Epic"),
            ));
            let pk = Label::new(Some(&p.key));
            pk.add_css_class("mono-key");
            pb.append(&pk);
            if let Some(ps) = p.summary.as_deref() {
                let psl = Label::new(Some(ps));
                psl.add_css_class("dim-subtitle");
                psl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                pb.append(&psl);
            }
            p_btn.set_child(Some(&pb));
            let src = self.ticket_key.clone();
            let rkey = p.key.clone();
            let rsum = p.summary.clone();
            let rtype = p.issue_type_name.clone().unwrap_or_else(|| "Epic".into());
            let on_rel = Rc::clone(&self.callbacks.on_open_related_ticket);
            p_btn.connect_clicked(move |_| {
                on_rel(src.clone(), rkey.clone(), rsum.clone(), rtype.clone(), None)
            });
            crumb.append(&p_btn);
            crumb.append(&Label::new(Some("/")));
        }

        crumb.append(&build_issue_type_badge(issue_type));
        let key_lbl = Label::new(Some(&self.ticket_key));
        key_lbl.add_css_class("mono-key");
        crumb.append(&key_lbl);
        if is_updating {
            crumb.append(&adw::Spinner::new());
        }
        header.append(&crumb);

        // Display title + inline edit toggle
        let disp_row = GtkBox::new(Orientation::Horizontal, 8);
        let title_lbl = Label::new(Some(summary));
        title_lbl.add_css_class("title-2");
        title_lbl.set_halign(Align::Start);
        title_lbl.set_hexpand(true);
        title_lbl.set_wrap(true);
        title_lbl.set_selectable(true);

        let edit_btn = Button::from_icon_name("document-edit-symbolic");
        edit_btn.add_css_class("flat");
        edit_btn.set_valign(Align::Start);
        edit_btn.set_tooltip_text(Some("Edit summary"));
        disp_row.append(&title_lbl);
        disp_row.append(&edit_btn);
        header.append(&disp_row);

        let edit_row = GtkBox::new(Orientation::Horizontal, 6);
        edit_row.set_visible(false);
        let entry = Entry::new();
        entry.set_hexpand(true);
        entry.set_text(summary);
        let save_btn = Button::with_label("Save");
        save_btn.add_css_class("suggested-action");
        let cancel_btn = Button::with_label("Cancel");
        edit_row.append(&entry);
        edit_row.append(&save_btn);
        edit_row.append(&cancel_btn);
        header.append(&edit_row);

        {
            let dr = disp_row.clone();
            let er = edit_row.clone();
            let e = entry.clone();
            let orig = summary.to_string();
            edit_btn.connect_clicked(move |_| {
                e.set_text(&orig);
                dr.set_visible(false);
                er.set_visible(true);
                e.grab_focus();
            });
        }
        {
            let dr = disp_row.clone();
            let er = edit_row.clone();
            cancel_btn.connect_clicked(move |_| {
                er.set_visible(false);
                dr.set_visible(true);
            });
        }
        {
            let dr = disp_row.clone();
            let er = edit_row.clone();
            let e = entry.clone();
            let k = self.ticket_key.clone();
            let orig = summary.to_string();
            let on_save = Rc::clone(&self.callbacks.on_update_summary);
            let commit = Rc::new(move || {
                let next = e.text().trim().to_string();
                er.set_visible(false);
                dr.set_visible(true);
                if !next.is_empty() && next != orig {
                    on_save(k.clone(), next);
                }
            });
            {
                let c = Rc::clone(&commit);
                save_btn.connect_clicked(move |_| c());
            }
            {
                let c = Rc::clone(&commit);
                entry.connect_activate(move |_| c());
            }
        }

        header
    }
}
