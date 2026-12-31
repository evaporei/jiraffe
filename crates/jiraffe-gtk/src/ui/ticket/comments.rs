use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use chrono::{DateTime, Local};
use gtk4::gdk;
use gtk4::prelude::*;
use gtk4::{
    Align, Box as GtkBox, Button, EventControllerKey, Label, Orientation, ScrolledWindow,
    TextBuffer, TextView, WrapMode,
};

use jiraffe_core::models::{AdfMarkdownSerializer, Assignee, CommentThreadItem, TicketComment};
use jiraffe_core::state::MentionHelper;

use crate::runtime::AppRuntime;
use crate::service::CoreService;
use crate::ui::icons::{build_avatar_widget, open_external_url, AvatarCache};
use crate::ui::ticket::adf_view::build_rich_blocks_widget;
use crate::ui::ticket::mention_popover::attach_mention_autocomplete;

pub type MentionsMap = HashMap<String, String>;
pub type CommentWithTargetCb = Rc<dyn Fn(String, String, MentionsMap)>;

#[derive(Clone)]
pub struct CommentsCallbacks {
    pub on_add_comment: Rc<dyn Fn(String, MentionsMap)>,
    pub on_reply_comment: CommentWithTargetCb,
    pub on_update_comment: CommentWithTargetCb,
    pub on_open_url: Rc<dyn Fn(String)>,
}

#[allow(clippy::too_many_arguments)]
pub fn build_comments_section(
    window: &adw::ApplicationWindow,
    thread_items: &[CommentThreadItem],
    has_loaded_detail: bool,
    is_posting: bool,
    replying_ids: &HashSet<String>,
    updating_ids: &HashSet<String>,
    highlighted_comment_id: Option<&str>,
    highlight_query: &str,
    active_scroll_target_id: Option<&str>,
    current_user: Option<&Assignee>,
    local_mention_candidates: Vec<Assignee>,
    comment_browse_url: &dyn Fn(&str) -> Option<String>,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    callbacks: &CommentsCallbacks,
    scroll_targets: &mut HashMap<String, gtk4::Widget>,
) -> GtkBox {
    let card = GtkBox::new(Orientation::Vertical, 12);
    card.add_css_class("detail-card");
    scroll_targets.insert("comments-section".to_string(), card.clone().upcast());

    let title = Label::new(Some(&format!("Comments ({})", thread_items.len())));
    title.add_css_class("detail-card-title");
    title.set_halign(Align::Start);
    card.append(&title);

    // Top-level composer
    if has_loaded_detail {
        let composer = build_comment_composer(
            "Add a comment… (type @ to mention)",
            "",
            "Comment",
            is_posting,
            local_mention_candidates.clone(),
            runtime,
            service,
            avatars,
            Rc::clone(&callbacks.on_add_comment),
            None,
        );
        card.append(&composer);
    }

    if thread_items.is_empty() {
        let empty = Label::new(Some("No comments yet."));
        empty.add_css_class("dim-subtitle");
        empty.set_halign(Align::Start);
        card.append(&empty);
        return card;
    }

    for item in thread_items {
        let comment = &item.comment;
        let target_id = format!("comment-{}", comment.id);
        let is_highlighted = highlighted_comment_id == Some(comment.id.as_str());
        let is_find_active = active_scroll_target_id == Some(target_id.as_str());
        let is_replying = replying_ids.contains(&comment.id);
        let is_updating = updating_ids.contains(&comment.id);
        let can_edit = can_edit_comment(comment, current_user);

        let outer_row = GtkBox::new(Orientation::Vertical, 6);
        let indent = (item.depth.min(5) as i32) * 20;
        outer_row.set_margin_start(indent);
        if item.depth > 0 {
            outer_row.add_css_class("comment-reply-connector");
        }

        let comment_card = GtkBox::new(Orientation::Vertical, 8);
        comment_card.add_css_class("comment-card");
        if is_highlighted {
            comment_card.add_css_class("comment-card-highlighted");
        } else if is_find_active {
            comment_card.add_css_class("find-match-card");
        }

        // Comment header
        let hdr = GtkBox::new(Orientation::Horizontal, 8);
        hdr.append(&build_avatar_widget(
            comment.author.as_ref(),
            22,
            runtime,
            avatars,
        ));
        let author_name = comment
            .author
            .as_ref()
            .map(|a| a.display_name.as_str())
            .unwrap_or("Unknown");
        let author_lbl = Label::new(Some(author_name));
        author_lbl.add_css_class("heading");
        hdr.append(&author_lbl);

        if let Some(ts_str) = format_comment_timestamp(comment.created_ms, comment.updated_ms) {
            let ts_lbl = Label::new(Some(&ts_str));
            ts_lbl.add_css_class("dim-subtitle");
            hdr.append(&ts_lbl);
        }

        if item.direct_reply_count > 0 {
            let rc_lbl = Label::new(Some(&format!(
                "· {} {}",
                item.direct_reply_count,
                if item.direct_reply_count == 1 {
                    "reply"
                } else {
                    "replies"
                }
            )));
            rc_lbl.add_css_class("dim-subtitle");
            hdr.append(&rc_lbl);
        }

        let spacer = GtkBox::new(Orientation::Horizontal, 0);
        spacer.set_hexpand(true);
        hdr.append(&spacer);

        if is_updating || is_replying {
            hdr.append(&adw::Spinner::new());
        }

        let reply_btn = Button::with_label("Reply");
        reply_btn.add_css_class("flat");
        hdr.append(&reply_btn);

        let edit_btn = Button::with_label("Edit");
        edit_btn.add_css_class("flat");
        edit_btn.set_visible(can_edit);
        hdr.append(&edit_btn);

        if let Some(url) = comment_browse_url(&comment.id) {
            let link_btn = Button::from_icon_name("adw-external-link-symbolic");
            link_btn.add_css_class("flat");
            link_btn.set_tooltip_text(Some("Open comment in Jira browser"));
            let win = window.clone();
            link_btn.connect_clicked(move |_| open_external_url(Some(&win), &url, false));
            hdr.append(&link_btn);
        }
        comment_card.append(&hdr);

        // Comment body
        let body_box = build_rich_blocks_widget(
            &comment.blocks,
            &format!("comment-{}", comment.id),
            highlight_query,
            if is_find_active {
                Some(target_id.as_str())
            } else {
                None
            },
            Rc::clone(&callbacks.on_open_url),
            scroll_targets,
        );
        comment_card.append(&body_box);

        // Inline Edit composer (hidden until Edit clicked)
        let edit_holder = GtkBox::new(Orientation::Vertical, 4);
        edit_holder.set_visible(false);
        if can_edit {
            let initial_md = AdfMarkdownSerializer::markdown(&comment.blocks);
            let cid = comment.id.clone();
            let on_upd = Rc::clone(&callbacks.on_update_comment);
            let eh_hide = edit_holder.clone();
            let bb_show = body_box.clone();
            let edit_composer = build_comment_composer(
                "Edit comment…",
                &initial_md,
                "Save",
                is_updating,
                local_mention_candidates.clone(),
                runtime,
                service,
                avatars,
                Rc::new(move |text, mentions| {
                    eh_hide.set_visible(false);
                    bb_show.set_visible(true);
                    on_upd(cid.clone(), text, mentions);
                }),
                Some({
                    let eh = edit_holder.clone();
                    let bb = body_box.clone();
                    Rc::new(move || {
                        eh.set_visible(false);
                        bb.set_visible(true);
                    })
                }),
            );
            edit_holder.append(&edit_composer);
            comment_card.append(&edit_holder);

            let eh = edit_holder.clone();
            let bb = body_box.clone();
            edit_btn.connect_clicked(move |_| {
                bb.set_visible(false);
                eh.set_visible(true);
            });
        }

        // Inline Reply composer (hidden until Reply clicked)
        let reply_holder = GtkBox::new(Orientation::Vertical, 4);
        reply_holder.set_visible(false);
        {
            let pid = comment.id.clone();
            let on_reply = Rc::clone(&callbacks.on_reply_comment);
            let rh_hide = reply_holder.clone();
            let reply_composer = build_comment_composer(
                "Write a reply… (type @ to mention)",
                "",
                "Reply",
                is_replying,
                local_mention_candidates.clone(),
                runtime,
                service,
                avatars,
                Rc::new(move |text, mentions| {
                    rh_hide.set_visible(false);
                    on_reply(pid.clone(), text, mentions);
                }),
                Some({
                    let rh = reply_holder.clone();
                    Rc::new(move || rh.set_visible(false))
                }),
            );
            reply_holder.append(&reply_composer);
            comment_card.append(&reply_holder);

            let rh = reply_holder.clone();
            reply_btn.connect_clicked(move |_| {
                rh.set_visible(!rh.is_visible());
            });
        }

        outer_row.append(&comment_card);
        scroll_targets.insert(target_id, comment_card.upcast());
        card.append(&outer_row);
    }

    card
}

#[allow(clippy::too_many_arguments)]
fn build_comment_composer(
    placeholder: &str,
    initial_text: &str,
    submit_label: &str,
    is_busy: bool,
    local_mention_candidates: Vec<Assignee>,
    runtime: &AppRuntime,
    service: &Arc<CoreService>,
    avatars: &Rc<RefCell<AvatarCache>>,
    on_submit: Rc<dyn Fn(String, HashMap<String, String>)>,
    on_cancel: Option<Rc<dyn Fn()>>,
) -> GtkBox {
    let box_comp = GtkBox::new(Orientation::Vertical, 6);
    let buf = TextBuffer::new(None);
    buf.set_text(initial_text);

    let tv = TextView::with_buffer(&buf);
    tv.set_wrap_mode(WrapMode::WordChar);
    tv.set_top_margin(6);
    tv.set_bottom_margin(6);
    tv.set_left_margin(8);
    tv.set_right_margin(8);
    tv.set_tooltip_text(Some(placeholder));

    let selected_mentions: Rc<RefCell<HashMap<String, String>>> =
        Rc::new(RefCell::new(MentionHelper::mention_map(&local_mention_candidates)));
    attach_mention_autocomplete(
        &tv,
        local_mention_candidates,
        runtime.clone(),
        Arc::clone(service),
        Rc::clone(avatars),
        Rc::clone(&selected_mentions),
    );

    let sc = ScrolledWindow::builder()
        .min_content_height(64)
        .max_content_height(180)
        .child(&tv)
        .build();
    sc.add_css_class("card");
    box_comp.append(&sc);

    let bar = GtkBox::new(Orientation::Horizontal, 8);
    let hint = Label::new(Some(placeholder));
    hint.add_css_class("dim-subtitle");
    hint.set_hexpand(true);
    hint.set_halign(Align::Start);
    bar.append(&hint);

    if let Some(cancel) = on_cancel.clone() {
        let cancel_btn = Button::with_label("Cancel");
        cancel_btn.connect_clicked(move |_| cancel());
        bar.append(&cancel_btn);
    }

    let submit_btn = Button::with_label(submit_label);
    submit_btn.add_css_class("suggested-action");
    submit_btn.set_sensitive(!is_busy);
    bar.append(&submit_btn);
    box_comp.append(&bar);

    let do_send: Rc<dyn Fn()> = {
        let buf = buf.clone();
        let mentions = Rc::clone(&selected_mentions);
        let on_submit = Rc::clone(&on_submit);
        Rc::new(move || {
            let text = buf
                .text(&buf.start_iter(), &buf.end_iter(), false)
                .trim()
                .to_string();
            if text.is_empty() {
                return;
            }
            let map = mentions.borrow().clone();
            buf.set_text("");
            on_submit(text, map);
        })
    };

    {
        let send = Rc::clone(&do_send);
        submit_btn.connect_clicked(move |_| send());
    }
    {
        let send = Rc::clone(&do_send);
        let kc = EventControllerKey::new();
        kc.connect_key_pressed(move |_, key, _, mods| {
            if (key == gdk::Key::Return || key == gdk::Key::KP_Enter)
                && mods.contains(gdk::ModifierType::CONTROL_MASK)
            {
                send();
                return gtk4::glib::Propagation::Stop;
            }
            if key == gdk::Key::Escape {
                if let Some(cancel) = &on_cancel {
                    cancel();
                    return gtk4::glib::Propagation::Stop;
                }
            }
            gtk4::glib::Propagation::Proceed
        });
        tv.add_controller(kc);
    }

    box_comp
}

fn can_edit_comment(comment: &TicketComment, current_user: Option<&Assignee>) -> bool {
    let (Some(me), Some(author)) = (current_user, comment.author.as_ref()) else {
        return false;
    };
    if let (Some(a), Some(b)) = (me.account_id.as_deref(), author.account_id.as_deref()) {
        if !a.is_empty() && !b.is_empty() {
            return a == b;
        }
    }
    me.display_name.eq_ignore_ascii_case(&author.display_name)
}

fn format_comment_timestamp(created_ms: Option<i64>, updated_ms: Option<i64>) -> Option<String> {
    let ms = created_ms?;
    let dt = DateTime::from_timestamp_millis(ms)?.with_timezone(&Local);
    let mut s = dt.format("%b %-d, %H:%M").to_string();
    if let Some(upd) = updated_ms {
        if upd > ms + 60_000 {
            s.push_str(" (edited)");
        }
    }
    Some(s)
}
