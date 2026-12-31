use std::cell::RefCell;
use std::rc::Rc;

use adw::prelude::*;
use gtk4::gdk;
use gtk4::glib;
use gtk4::{
    Align, Box as GtkBox, Button, DragSource, DropTarget, GestureClick, Label, Orientation,
    PolicyType, Popover, ScrolledWindow, Separator,
};

use jiraffe_core::state::{SidebarTab, SidebarTabKind};

use crate::state::AppState;
use crate::ui::icons::{build_issue_type_badge, open_external_url};

#[derive(Clone)]
pub struct SidebarCallbacks {
    pub on_select_tab: Rc<dyn Fn(String)>,
    pub on_close_tab: Rc<dyn Fn(String)>,
    pub on_move_ticket_tab: Rc<dyn Fn(usize, usize)>,
    pub on_go_back: Rc<dyn Fn()>,
    pub on_go_forward: Rc<dyn Fn()>,
    pub on_open_quick_open: Rc<dyn Fn()>,
}

pub struct SidebarView {
    pub root: adw::ToolbarView,
    back_btn: Button,
    forward_btn: Button,
    list_box: GtkBox,
    callbacks: SidebarCallbacks,
    window: adw::ApplicationWindow,
}

impl SidebarView {
    pub fn new(window: adw::ApplicationWindow, callbacks: SidebarCallbacks) -> Rc<Self> {
        let header = adw::HeaderBar::new();
        header.set_show_title(true);

        let title = Label::new(Some("Jiraffe"));
        title.add_css_class("heading");
        header.set_title_widget(Some(&title));

        let nav_box = GtkBox::new(Orientation::Horizontal, 2);
        nav_box.add_css_class("linked");

        let back_btn = Button::from_icon_name("go-previous-symbolic");
        back_btn.set_tooltip_text(Some("Back (Ctrl+← / Alt+←)"));
        back_btn.set_sensitive(false);
        {
            let cb = Rc::clone(&callbacks.on_go_back);
            back_btn.connect_clicked(move |_| cb());
        }

        let forward_btn = Button::from_icon_name("go-next-symbolic");
        forward_btn.set_tooltip_text(Some("Forward (Ctrl+→ / Alt+→)"));
        forward_btn.set_sensitive(false);
        {
            let cb = Rc::clone(&callbacks.on_go_forward);
            forward_btn.connect_clicked(move |_| cb());
        }

        nav_box.append(&back_btn);
        nav_box.append(&forward_btn);
        header.pack_start(&nav_box);

        let list_box = GtkBox::new(Orientation::Vertical, 2);
        list_box.set_margin_top(6);
        list_box.set_margin_bottom(12);

        let scroller = ScrolledWindow::builder()
            .hscrollbar_policy(PolicyType::Never)
            .vscrollbar_policy(PolicyType::Automatic)
            .vexpand(true)
            .child(&list_box)
            .build();

        let root = adw::ToolbarView::new();
        root.add_top_bar(&header);
        root.set_content(Some(&scroller));

        Rc::new(Self {
            root,
            back_btn,
            forward_btn,
            list_box,
            callbacks,
            window,
        })
    }

    pub fn refresh(&self, state: &AppState) {
        self.back_btn.set_sensitive(state.tabs.can_go_back());
        if let Some(bt) = state.tabs.back_tab() {
            self.back_btn
                .set_tooltip_text(Some(&format!("Back to {} (Ctrl+← / Alt+←)", bt.title)));
        } else {
            self.back_btn
                .set_tooltip_text(Some("Back (Ctrl+← / Alt+←)"));
        }

        self.forward_btn.set_sensitive(state.tabs.can_go_forward());
        if let Some(ft) = state.tabs.forward_tab() {
            self.forward_btn
                .set_tooltip_text(Some(&format!("Forward to {} (Ctrl+→ / Alt+→)", ft.title)));
        } else {
            self.forward_btn
                .set_tooltip_text(Some("Forward (Ctrl+→ / Alt+→)"));
        }

        while let Some(child) = self.list_box.first_child() {
            self.list_box.remove(&child);
        }

        let selected_id = state.tabs.selected_tab_id.as_deref();
        let tempo_badge = state.tempo_week.as_ref().map(|w| w.sidebar_badge_text());
        let board_badge = state
            .board_snapshot
            .as_ref()
            .map(|s| s.total_issue_count().to_string());

        // Section 1: Tempo
        self.list_box.append(&section_header("Tempo", None));
        for tab in state.tabs.tempo_tabs() {
            self.list_box.append(&self.build_tab_row(
                tab,
                selected_id == Some(tab.id.as_str()),
                tempo_badge.as_deref(),
                None,
                0,
                0,
                None,
            ));
        }

        // Section 2: Boards
        self.list_box.append(&section_header("Boards", None));
        for tab in state.tabs.board_tabs() {
            self.list_box.append(&self.build_tab_row(
                tab,
                selected_id == Some(tab.id.as_str()),
                board_badge.as_deref(),
                None,
                0,
                0,
                None,
            ));
        }

        // Section 3: Tickets (with + Quick Open button and drag-reorder)
        let add_btn = Button::from_icon_name("list-add-symbolic");
        add_btn.add_css_class("flat");
        add_btn.set_tooltip_text(Some("Open ticket (Ctrl+T)"));
        {
            let cb = Rc::clone(&self.callbacks.on_open_quick_open);
            add_btn.connect_clicked(move |_| cb());
        }
        self.list_box
            .append(&section_header("Tickets", Some(&add_btn)));

        let ticket_tabs = state.tabs.ticket_tabs();
        let ticket_count = ticket_tabs.len();
        if ticket_count == 0 {
            let empty = Label::new(Some("Press Ctrl+T to open a ticket"));
            empty.add_css_class("dim-subtitle");
            empty.set_halign(Align::Start);
            empty.set_margin_start(14);
            empty.set_margin_top(4);
            self.list_box.append(&empty);
        } else {
            for (idx, tab) in ticket_tabs.iter().enumerate() {
                let browse_url = match &tab.kind {
                    SidebarTabKind::Ticket { key } => state.browse_url_for_key(key),
                    _ => None,
                };
                self.list_box.append(&self.build_tab_row(
                    tab,
                    selected_id == Some(tab.id.as_str()),
                    None,
                    Some(idx),
                    idx,
                    ticket_count,
                    browse_url,
                ));
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn build_tab_row(
        &self,
        tab: &SidebarTab,
        is_selected: bool,
        badge: Option<&str>,
        ticket_index: Option<usize>,
        idx: usize,
        ticket_count: usize,
        browse_url: Option<String>,
    ) -> GtkBox {
        let row = GtkBox::new(Orientation::Horizontal, 8);
        row.add_css_class("sidebar-row");
        if is_selected {
            row.add_css_class("sidebar-row-selected");
        }

        match &tab.kind {
            SidebarTabKind::Tempo => {
                let icon = gtk4::Image::from_icon_name("x-office-calendar-symbolic");
                icon.set_pixel_size(15);
                row.append(&icon);
            }
            SidebarTabKind::Board { .. } => {
                let icon = gtk4::Image::from_icon_name("view-grid-symbolic");
                icon.set_pixel_size(15);
                row.append(&icon);
            }
            SidebarTabKind::Ticket { .. } => {
                let badge_icon =
                    build_issue_type_badge(tab.issue_type_name.as_deref().unwrap_or("Task"));
                row.append(&badge_icon);
            }
        }

        let text_col = GtkBox::new(Orientation::Vertical, 1);
        text_col.set_hexpand(true);

        let title = Label::new(Some(&tab.title));
        title.set_halign(Align::Start);
        title.set_ellipsize(gtk4::pango::EllipsizeMode::End);
        if matches!(tab.kind, SidebarTabKind::Ticket { .. }) {
            title.add_css_class("mono-key");
        }
        text_col.append(&title);

        if let Some(sub) = tab.subtitle.as_deref().filter(|s| !s.is_empty()) {
            let sub_lbl = Label::new(Some(sub));
            sub_lbl.set_halign(Align::Start);
            sub_lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
            sub_lbl.add_css_class("dim-subtitle");
            text_col.append(&sub_lbl);
        }

        row.append(&text_col);

        if ticket_index.is_some() {
            let close_btn = Button::from_icon_name("window-close-symbolic");
            close_btn.add_css_class("flat");
            close_btn.add_css_class("circular");
            close_btn.set_valign(Align::Center);
            close_btn.set_tooltip_text(Some("Close tab"));
            let tab_id = tab.id.clone();
            let on_close = Rc::clone(&self.callbacks.on_close_tab);
            close_btn.connect_clicked(move |_| on_close(tab_id.clone()));
            row.append(&close_btn);
        } else if let Some(b) = badge {
            let badge_lbl = Label::new(Some(b));
            badge_lbl.add_css_class("sidebar-badge");
            badge_lbl.set_valign(Align::Center);
            row.append(&badge_lbl);
        }

        // Primary click selects tab
        let click = GestureClick::new();
        click.set_button(1);
        {
            let tab_id = tab.id.clone();
            let on_select = Rc::clone(&self.callbacks.on_select_tab);
            click.connect_released(move |_, _, _, _| {
                on_select(tab_id.clone());
            });
        }
        row.add_controller(click);

        // Ticket tab drag-reorder & right-click context menu
        if let Some(t_idx) = ticket_index {
            let drag = DragSource::new();
            drag.set_actions(gdk::DragAction::MOVE);
            let payload = format!("ticket-tab:{t_idx}");
            drag.connect_prepare(move |_, _, _| {
                Some(gdk::ContentProvider::for_value(&payload.to_value()))
            });
            row.add_controller(drag);

            let drop_target = DropTarget::new(glib::Type::STRING, gdk::DragAction::MOVE);
            let row_for_enter = row.clone();
            drop_target.connect_enter(move |_, _, _| {
                row_for_enter.add_css_class("sidebar-row-drop-target");
                gdk::DragAction::MOVE
            });
            let row_for_leave = row.clone();
            drop_target.connect_leave(move |_| {
                row_for_leave.remove_css_class("sidebar-row-drop-target");
            });
            let row_for_drop = row.clone();
            let on_move = Rc::clone(&self.callbacks.on_move_ticket_tab);
            drop_target.connect_drop(move |_, value, _, _| {
                row_for_drop.remove_css_class("sidebar-row-drop-target");
                if let Ok(text) = value.get::<String>() {
                    if let Some(raw) = text.strip_prefix("ticket-tab:") {
                        if let Ok(from_idx) = raw.parse::<usize>() {
                            if from_idx != t_idx {
                                let dest = if from_idx < t_idx { t_idx + 1 } else { t_idx };
                                on_move(from_idx, dest);
                                return true;
                            }
                        }
                    }
                }
                false
            });
            row.add_controller(drop_target);

            // Right-click context menu
            let rclick = GestureClick::new();
            rclick.set_button(3);
            let tab_id = tab.id.clone();
            let on_close = Rc::clone(&self.callbacks.on_close_tab);
            let on_move_ctx = Rc::clone(&self.callbacks.on_move_ticket_tab);
            let win = self.window.clone();
            let row_for_pop = row.clone();
            let active_pop: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));
            rclick.connect_released(move |_, _, x, y| {
                let menu_box = GtkBox::new(Orientation::Vertical, 2);
                menu_box.set_margin_top(4);
                menu_box.set_margin_bottom(4);
                menu_box.set_margin_start(4);
                menu_box.set_margin_end(4);

                let pop = Popover::new();
                pop.set_parent(&row_for_pop);
                pop.set_has_arrow(false);
                pop.set_pointing_to(Some(&gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
                pop.set_child(Some(&menu_box));

                if ticket_count > 1 {
                    let up_btn = make_menu_btn("Move Up");
                    up_btn.set_sensitive(idx > 0);
                    {
                        let p = pop.clone();
                        let cb = Rc::clone(&on_move_ctx);
                        up_btn.connect_clicked(move |_| {
                            p.popdown();
                            if idx > 0 {
                                cb(idx, idx - 1);
                            }
                        });
                    }
                    menu_box.append(&up_btn);

                    let down_btn = make_menu_btn("Move Down");
                    down_btn.set_sensitive(idx + 1 < ticket_count);
                    {
                        let p = pop.clone();
                        let cb = Rc::clone(&on_move_ctx);
                        down_btn.connect_clicked(move |_| {
                            p.popdown();
                            if idx + 1 < ticket_count {
                                cb(idx, idx + 2);
                            }
                        });
                    }
                    menu_box.append(&down_btn);
                    menu_box.append(&Separator::new(Orientation::Horizontal));
                }

                let close_item = make_menu_btn("Close Tab");
                {
                    let p = pop.clone();
                    let cb = Rc::clone(&on_close);
                    let tid = tab_id.clone();
                    close_item.connect_clicked(move |_| {
                        p.popdown();
                        cb(tid.clone());
                    });
                }
                menu_box.append(&close_item);

                if let Some(url) = browse_url.clone() {
                    let open_item = make_menu_btn("Open in Browser");
                    let p = pop.clone();
                    let w = win.clone();
                    open_item.connect_clicked(move |_| {
                        p.popdown();
                        open_external_url(Some(&w), &url, false);
                    });
                    menu_box.append(&open_item);
                }

                if let Some(old) = active_pop.borrow_mut().replace(pop.clone()) {
                    old.unparent();
                }
                let holder = Rc::clone(&active_pop);
                pop.connect_closed(move |p| {
                    p.unparent();
                    let _ = holder.borrow_mut().take();
                });
                pop.popup();
            });
            row.add_controller(rclick);
        }

        row
    }
}

fn section_header(title: &str, trailing: Option<&Button>) -> GtkBox {
    let row = GtkBox::new(Orientation::Horizontal, 4);
    let lbl = Label::new(Some(title));
    lbl.set_halign(Align::Start);
    lbl.set_hexpand(true);
    lbl.add_css_class("sidebar-section-header");
    row.append(&lbl);
    if let Some(btn) = trailing {
        btn.set_margin_end(6);
        btn.set_valign(Align::Center);
        row.append(btn);
    }
    row
}

fn make_menu_btn(label: &str) -> Button {
    let btn = Button::with_label(label);
    btn.add_css_class("flat");
    if let Some(child) = btn.child() {
        child.set_halign(Align::Start);
    }
    btn
}
