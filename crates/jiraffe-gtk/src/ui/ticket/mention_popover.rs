use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;

use gtk4::gdk;
use gtk4::prelude::*;
use gtk4::{
    Align, Box as GtkBox, EventControllerKey, Label, ListBox, ListBoxRow, Orientation, Popover,
    PropagationPhase, SelectionMode, TextView, TextWindowType,
};

use jiraffe_core::models::Assignee;
use jiraffe_core::state::{ActiveMentionQuery, MentionHelper};

use crate::runtime::{AppRuntime, TaskHandle};
use crate::service::CoreService;
use crate::ui::icons::{build_avatar_widget, AvatarCache};

/// Converts a GTK `TextIter::offset()` (Unicode scalar index) into a UTF-16 code-unit offset
/// expected by `jiraffe_core::state::MentionHelper`.
pub fn char_offset_to_utf16(text: &str, char_offset: i32) -> u32 {
    let target = char_offset.max(0) as usize;
    text.chars()
        .take(target)
        .map(char::len_utf16)
        .sum::<usize>() as u32
}

/// Converts a UTF-16 code-unit offset returned by `MentionHelper::apply_mention` back to a GTK
/// `TextIter::offset()` Unicode scalar index.
pub fn utf16_offset_to_char(text: &str, utf16_offset: u32) -> i32 {
    let mut u16_acc = 0u32;
    let mut char_idx = 0i32;
    for ch in text.chars() {
        if u16_acc >= utf16_offset {
            break;
        }
        u16_acc += ch.len_utf16() as u32;
        char_idx += 1;
    }
    char_idx
}

/// Attaches a cursor-anchored `@mention` autocomplete popover to `text_view`.
/// Populates `selected_mentions` (`display_name -> account_id`) whenever the user picks a candidate.
pub fn attach_mention_autocomplete(
    text_view: &TextView,
    local_candidates: Vec<Assignee>,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    avatars: Rc<RefCell<AvatarCache>>,
    selected_mentions: Rc<RefCell<HashMap<String, String>>>,
) {
    let list = ListBox::new();
    list.set_selection_mode(SelectionMode::Single);
    list.add_css_class("navigation-sidebar");
    list.set_size_request(240, -1);

    let popover = Popover::new();
    popover.set_parent(text_view);
    popover.set_autohide(false);
    popover.set_has_arrow(true);
    popover.set_child(Some(&list));

    let active_query: Rc<RefCell<Option<ActiveMentionQuery>>> = Rc::new(RefCell::new(None));
    let displayed_users: Rc<RefCell<Vec<Assignee>>> = Rc::new(RefCell::new(Vec::new()));
    let remote_task: Rc<RefCell<Option<TaskHandle>>> = Rc::new(RefCell::new(None));
    let suppress_reentry = Rc::new(RefCell::new(false));
    let local_rc = Rc::new(local_candidates);

    let apply_user: Rc<dyn Fn(Assignee)> = {
        let tv = text_view.clone();
        let active_query = Rc::clone(&active_query);
        let popover = popover.clone();
        let selected_mentions = Rc::clone(&selected_mentions);
        let suppress = Rc::clone(&suppress_reentry);
        Rc::new(move |user: Assignee| {
            let Some(q) = active_query.borrow_mut().take() else {
                popover.popdown();
                return;
            };
            let buf = tv.buffer();
            let full = buf
                .text(&buf.start_iter(), &buf.end_iter(), false)
                .to_string();
            let res = MentionHelper::apply_mention(&user, q.start_utf16, q.length_utf16, &full);
            if let Some(acc_id) = user
                .account_id
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                selected_mentions
                    .borrow_mut()
                    .insert(user.display_name.trim().to_string(), acc_id.to_string());
            }

            *suppress.borrow_mut() = true;
            buf.set_text(&res.text);
            let next_char = utf16_offset_to_char(&res.text, res.new_cursor_utf16);
            let iter = buf.iter_at_offset(next_char);
            buf.place_cursor(&iter);
            *suppress.borrow_mut() = false;

            popover.popdown();
            tv.grab_focus();
        })
    };

    let render_candidates: Rc<dyn Fn(Vec<Assignee>)> = {
        let list = list.clone();
        let popover = popover.clone();
        let displayed_users = Rc::clone(&displayed_users);
        let tv = text_view.clone();
        let rt = runtime.clone();
        let av = Rc::clone(&avatars);
        Rc::new(move |users: Vec<Assignee>| {
            while let Some(c) = list.first_child() {
                list.remove(&c);
            }
            *displayed_users.borrow_mut() = users.clone();
            if users.is_empty() {
                popover.popdown();
                return;
            }
            for u in &users {
                let row = ListBoxRow::new();
                let hbox = GtkBox::new(Orientation::Horizontal, 8);
                hbox.set_margin_top(4);
                hbox.set_margin_bottom(4);
                hbox.set_margin_start(6);
                hbox.set_margin_end(6);
                hbox.append(&build_avatar_widget(Some(u), 20, &rt, &av));
                let lbl = Label::new(Some(&u.display_name));
                lbl.set_halign(Align::Start);
                lbl.set_hexpand(true);
                lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
                hbox.append(&lbl);
                row.set_child(Some(&hbox));
                list.append(&row);
            }
            if let Some(first) = list.row_at_index(0) {
                list.select_row(Some(&first));
            }

            let buf = tv.buffer();
            let cursor_iter = buf.iter_at_mark(&buf.get_insert());
            let loc = tv.iter_location(&cursor_iter);
            let (wx, wy) =
                tv.buffer_to_window_coords(TextWindowType::Widget, loc.x(), loc.y() + loc.height());
            popover.set_pointing_to(Some(&gdk::Rectangle::new(wx, wy, 2, 2)));
            if !popover.is_visible() {
                popover.popup();
            }
        })
    };

    // Row click activates mention
    {
        let displayed = Rc::clone(&displayed_users);
        let apply = Rc::clone(&apply_user);
        list.connect_row_activated(move |_, row| {
            let idx = row.index();
            if idx >= 0 {
                if let Some(u) = displayed.borrow().get(idx as usize).cloned() {
                    apply(u);
                }
            }
        });
    }

    // Re-evaluate @mention query on buffer change
    let evaluate: Rc<dyn Fn()> = {
        let tv = text_view.clone();
        let active_query = Rc::clone(&active_query);
        let remote_task = Rc::clone(&remote_task);
        let popover = popover.clone();
        let local_rc = Rc::clone(&local_rc);
        let render = Rc::clone(&render_candidates);
        let rt = runtime.clone();
        let svc = Arc::clone(&service);
        let suppress = Rc::clone(&suppress_reentry);

        Rc::new(move || {
            if *suppress.borrow() {
                return;
            }
            if let Some(prev) = remote_task.borrow_mut().take() {
                prev.cancel();
            }

            let buf = tv.buffer();
            let full = buf
                .text(&buf.start_iter(), &buf.end_iter(), false)
                .to_string();
            let cursor_char = buf.iter_at_mark(&buf.get_insert()).offset();
            let cursor_u16 = char_offset_to_utf16(&full, cursor_char);

            let Some(query) = MentionHelper::active_mention_query(&full, cursor_u16) else {
                *active_query.borrow_mut() = None;
                popover.popdown();
                return;
            };

            *active_query.borrow_mut() = Some(query.clone());
            let ranked_local = MentionHelper::rank_candidates(&local_rc, &[], &query.query, 6);
            render(ranked_local);

            let q_text = query.query.trim().to_string();
            if !q_text.is_empty() {
                let svc = Arc::clone(&svc);
                let local_bg = Rc::clone(&local_rc);
                let render_done = Rc::clone(&render);
                let q_for_rank = q_text.clone();
                let active_check = Rc::clone(&active_query);
                let handle = rt.spawn_debounced_ui(
                    180,
                    move || async move { svc.search_users(q_text, 8).await },
                    move |res| {
                        if active_check.borrow().is_none() {
                            return;
                        }
                        if let Ok(remote) = res {
                            let merged = MentionHelper::rank_candidates(
                                &local_bg,
                                &remote,
                                &q_for_rank,
                                6,
                            );
                            render_done(merged);
                        }
                    },
                );
                *remote_task.borrow_mut() = Some(handle);
            }
        })
    };

    {
        let eval = Rc::clone(&evaluate);
        text_view.buffer().connect_changed(move |_| eval());
    }

    // Intercept Up/Down/Tab/Return/Esc when the mention popover is visible
    let key_ctrl = EventControllerKey::new();
    key_ctrl.set_propagation_phase(PropagationPhase::Capture);
    {
        let popover_k = popover.clone();
        let list_k = list.clone();
        let displayed_k = Rc::clone(&displayed_users);
        let apply_k = Rc::clone(&apply_user);
        let active_k = Rc::clone(&active_query);
        key_ctrl.connect_key_pressed(move |_, key, _, mods| {
            if !popover_k.is_visible() {
                return gtk4::glib::Propagation::Proceed;
            }
            if mods.contains(gdk::ModifierType::CONTROL_MASK) {
                return gtk4::glib::Propagation::Proceed;
            }
            match key {
                gdk::Key::Down => {
                    let next = list_k
                        .selected_row()
                        .map(|r| r.index() + 1)
                        .unwrap_or(0);
                    if let Some(row) = list_k.row_at_index(next) {
                        list_k.select_row(Some(&row));
                    }
                    gtk4::glib::Propagation::Stop
                }
                gdk::Key::Up => {
                    let prev = list_k
                        .selected_row()
                        .map(|r| (r.index() - 1).max(0))
                        .unwrap_or(0);
                    if let Some(row) = list_k.row_at_index(prev) {
                        list_k.select_row(Some(&row));
                    }
                    gtk4::glib::Propagation::Stop
                }
                gdk::Key::Return | gdk::Key::KP_Enter | gdk::Key::Tab => {
                    let idx = list_k
                        .selected_row()
                        .map(|r| r.index().max(0) as usize)
                        .unwrap_or(0);
                    if let Some(u) = displayed_k.borrow().get(idx).cloned() {
                        apply_k(u);
                        return gtk4::glib::Propagation::Stop;
                    }
                    gtk4::glib::Propagation::Proceed
                }
                gdk::Key::Escape => {
                    *active_k.borrow_mut() = None;
                    popover_k.popdown();
                    gtk4::glib::Propagation::Stop
                }
                _ => gtk4::glib::Propagation::Proceed,
            }
        });
    }
    text_view.add_controller(key_ctrl);

    // Ensure popover is unparented when text_view is destroyed
    let pop_cleanup = popover.clone();
    let task_cleanup = Rc::clone(&remote_task);
    text_view.connect_destroy(move |_| {
        if let Some(t) = task_cleanup.borrow_mut().take() {
            t.cancel();
        }
        pop_cleanup.unparent();
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utf16_char_offset_bridge_handles_emoji_and_accents() {
        let text = "Hi 🚀 @Grac";
        // 'H'(0) 'i'(1) ' '(2) '🚀'(3, 2 utf16) ' '(4) '@'(5) 'G'(6) 'r'(7) 'a'(8) 'c'(9) -> len 10 chars
        let cursor_char = 10;
        let u16_off = char_offset_to_utf16(text, cursor_char);
        assert_eq!(u16_off, 11);

        let q = MentionHelper::active_mention_query(text, u16_off).expect("mention detected");
        assert_eq!(q.query, "Grac");

        let grace = Assignee::new(Some("acc-grace".into()), "Grace Hopper", None);
        let applied = MentionHelper::apply_mention(&grace, q.start_utf16, q.length_utf16, text);
        assert_eq!(applied.text, "Hi 🚀 @Grace Hopper ");
        let back_char = utf16_offset_to_char(&applied.text, applied.new_cursor_utf16);
        assert_eq!(back_char as usize, applied.text.chars().count());
    }
}
