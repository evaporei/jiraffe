use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use gtk4::gdk;
use gtk4::glib;
use gtk4::prelude::*;
use gtk4::{Align, Box as GtkBox, Label, Orientation, Picture, Widget};

use jiraffe_core::config::JiraConfig;
use jiraffe_core::models::{Assignee, StatusCategory, TicketStatus};

use crate::runtime::AppRuntime;

const AVATAR_PALETTE: &[&str] = &[
    "#3584e4", "#26a269", "#9141ac", "#e66100", "#1c71d8", "#2ec27e", "#c061cb", "#c64600",
];

#[derive(Default)]
pub struct AvatarCache {
    textures: HashMap<String, gdk::Texture>,
    in_flight: HashSet<String>,
    waiters: HashMap<String, Vec<Picture>>,
}

impl AvatarCache {
    pub fn new() -> Rc<RefCell<Self>> {
        Rc::new(RefCell::new(Self::default()))
    }
}

/// Builds a crisp circular initials badge and upgrades it asynchronously to a `gdk::Texture`
/// when `assignee.avatar_url` is present.
pub fn build_avatar_widget(
    assignee: Option<&Assignee>,
    size: i32,
    runtime: &AppRuntime,
    cache: &Rc<RefCell<AvatarCache>>,
) -> Widget {
    let Some(user) = assignee else {
        let lbl = Label::new(Some("?"));
        lbl.set_size_request(size, size);
        lbl.set_halign(Align::Center);
        lbl.set_valign(Align::Center);
        lbl.add_css_class("avatar-unassigned");
        lbl.set_tooltip_text(Some("Unassigned"));
        return lbl.upcast();
    };

    if let Some(url) = user
        .avatar_url
        .as_deref()
        .filter(|u| JiraConfig::is_allowed_external_url(u, false))
    {
        if let Some(tex) = cache.borrow().textures.get(url).cloned() {
            return make_avatar_picture(&tex, size, &user.display_name);
        }

        let container = GtkBox::new(Orientation::Horizontal, 0);
        container.set_size_request(size, size);
        container.set_halign(Align::Center);
        container.set_valign(Align::Center);
        container.set_tooltip_text(Some(&user.display_name));

        let fallback = make_initials_label(user, size);
        container.append(&fallback);

        let pic = Picture::new();
        pic.set_size_request(size, size);
        pic.set_can_shrink(true);
        pic.set_visible(false);
        container.append(&pic);

        let should_fetch = {
            let mut guard = cache.borrow_mut();
            guard
                .waiters
                .entry(url.to_string())
                .or_default()
                .push(pic.clone());
            guard.in_flight.insert(url.to_string())
        };

        let container_weak = container.downgrade();
        let fallback_weak = fallback.downgrade();
        let pic_weak = pic.downgrade();
        let url_owned = url.to_string();
        let cache_clone = Rc::clone(cache);

        if should_fetch {
            runtime.spawn_ui(
                async move {
                    let resp = reqwest::get(&url_owned).await.ok()?;
                    if !resp.status().is_success() {
                        return None;
                    }
                    let bytes = resp.bytes().await.ok()?;
                    Some((url_owned, bytes.to_vec()))
                },
                move |result| {
                    if let Some((fetched_url, bytes)) = result {
                        let gbytes = glib::Bytes::from_owned(bytes);
                        if let Ok(texture) = gdk::Texture::from_bytes(&gbytes) {
                            let waiters = {
                                let mut guard = cache_clone.borrow_mut();
                                guard.in_flight.remove(&fetched_url);
                                guard.textures.insert(fetched_url.clone(), texture.clone());
                                guard.waiters.remove(&fetched_url).unwrap_or_default()
                            };
                            for w in waiters {
                                w.set_paintable(Some(&texture));
                                w.set_visible(true);
                                if let Some(parent) = w.parent() {
                                    if let Some(first) = parent.first_child() {
                                        if first != w {
                                            first.set_visible(false);
                                        }
                                    }
                                }
                            }
                            return;
                        }
                    }
                    let _ = (container_weak, fallback_weak, pic_weak);
                },
            );
        }

        return container.upcast();
    }

    make_initials_label(user, size).upcast()
}

fn make_avatar_picture(tex: &gdk::Texture, size: i32, tooltip: &str) -> Widget {
    let pic = Picture::for_paintable(tex);
    pic.set_size_request(size, size);
    pic.set_can_shrink(true);
    pic.set_tooltip_text(Some(tooltip));
    pic.add_css_class("avatar-circle");
    pic.upcast()
}

fn make_initials_label(user: &Assignee, size: i32) -> Label {
    let initials = user.initials();
    let lbl = Label::new(Some(&initials));
    lbl.set_size_request(size, size);
    lbl.set_halign(Align::Center);
    lbl.set_valign(Align::Center);
    lbl.add_css_class("avatar-circle");
    lbl.set_tooltip_text(Some(&user.display_name));

    let hash = user
        .display_name
        .bytes()
        .fold(0usize, |acc, b| acc.wrapping_mul(31).wrapping_add(b as usize));
    let color = AVATAR_PALETTE[hash % AVATAR_PALETTE.len()];
    let font_px = ((size as f32) * 0.42).clamp(9.0, 14.0).round() as i32;
    let css = format!(
        "label {{ background-color: {color}; font-size: {font_px}px; min-width: {size}px; min-height: {size}px; }}"
    );
    let provider = gtk4::CssProvider::new();
    provider.load_from_string(&css);
    #[allow(deprecated)]
    lbl.style_context()
        .add_provider(&provider, gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
    lbl
}

pub fn build_issue_type_badge(issue_type_name: &str) -> Label {
    let lower = issue_type_name.to_ascii_lowercase();
    let (glyph, class) = if lower.contains("bug") || lower.contains("defect") {
        ("●", "issue-type-bug")
    } else if lower.contains("story") {
        ("■", "issue-type-story")
    } else if lower.contains("epic") {
        ("◆", "issue-type-epic")
    } else if lower.contains("spike") || lower.contains("research") {
        ("⚡", "issue-type-spike")
    } else if lower.contains("sub") {
        ("↳", "issue-type-task")
    } else {
        ("☑", "issue-type-task")
    };

    let lbl = Label::new(Some(glyph));
    lbl.add_css_class(class);
    lbl.set_tooltip_text(Some(issue_type_name));
    lbl.set_width_chars(2);
    lbl
}

pub fn build_priority_badge(priority_name: Option<&str>) -> Label {
    let name = priority_name.unwrap_or("None");
    let lower = name.to_ascii_lowercase();
    let (glyph, class) = if lower.contains("critical") || lower.contains("highest") {
        ("▲▲", "priority-critical")
    } else if lower.contains("high") {
        ("▲", "priority-high")
    } else if lower.contains("medium") || lower.contains("normal") {
        ("=", "priority-medium")
    } else if lower.contains("low") {
        ("▼", "priority-low")
    } else {
        ("–", "priority-none")
    };

    let lbl = Label::new(Some(glyph));
    lbl.add_css_class(class);
    lbl.set_tooltip_text(Some(&format!("Priority: {name}")));
    lbl
}

pub fn build_status_badge(status: &TicketStatus) -> Label {
    let lbl = Label::new(Some(&status.name));
    lbl.add_css_class("status-badge");
    if status.is_blocked() {
        lbl.add_css_class("status-badge-blocked");
    } else {
        match status.category {
            StatusCategory::Todo => lbl.add_css_class("status-badge-todo"),
            StatusCategory::InProgress => lbl.add_css_class("status-badge-progress"),
            StatusCategory::Done => lbl.add_css_class("status-badge-done"),
        }
    }
    lbl.set_ellipsize(gtk4::pango::EllipsizeMode::End);
    lbl
}

/// Launches safe external URLs (`https://`, `http://`, and optionally `mailto:`) via `gtk::UriLauncher`.
pub fn open_external_url(parent: Option<&impl IsA<gtk4::Window>>, url: &str, allow_mailto: bool) {
    if !JiraConfig::is_allowed_external_url(url, allow_mailto) {
        return;
    }
    let launcher = gtk4::UriLauncher::new(url);
    launcher.launch(parent, gtk4::gio::Cancellable::NONE, |_| {});
}
