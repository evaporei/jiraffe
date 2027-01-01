use gpui_kit::component::theme::{Theme, ThemeMode};
use gpui_kit::{App, Hsla, Window, px, rgb};
use jiraffe_core::models::StatusCategory;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ThemePreference {
    System,
    Dark,
    Light,
}

impl ThemePreference {
    pub fn label(self) -> &'static str {
        match self {
            Self::System => "System",
            Self::Dark => "Dark",
            Self::Light => "Light",
        }
    }

    pub fn next(self) -> Self {
        match self {
            Self::System => Self::Dark,
            Self::Dark => Self::Light,
            Self::Light => Self::System,
        }
    }
}

/// Applies Jiraffe's tailored dark/light theme onto `gpui-component`'s global `Theme`.
pub fn apply_jiraffe_theme(
    pref: ThemePreference,
    window: Option<&mut Window>,
    cx: &mut App,
) {
    let dark = match pref {
        ThemePreference::Dark => true,
        ThemePreference::Light => false,
        ThemePreference::System => window
            .as_ref()
            .map(|w| matches!(w.appearance(), gpui_kit::WindowAppearance::Dark | gpui_kit::WindowAppearance::VibrantDark))
            .unwrap_or(true),
    };

    let mode = if dark {
        ThemeMode::Dark
    } else {
        ThemeMode::Light
    };
    Theme::change(mode, window, cx);

    Theme::update(cx, |theme| {
        theme.radius = px(6.0);
        theme.radius_lg = px(10.0);
        theme.font_size = px(13.0);

        if dark {
            theme.background = rgb(0x16171b).into();
            theme.foreground = rgb(0xe8eaf0).into();
            theme.title_bar = rgb(0x1b1c22).into();
            theme.title_bar_border = rgb(0x2a2c35).into();
            theme.sidebar = rgb(0x1a1b20).into();
            theme.sidebar_foreground = rgb(0xd4d7e0).into();
            theme.sidebar_border = rgb(0x272932).into();
            theme.sidebar_accent = rgb(0x262934).into();
            theme.sidebar_accent_foreground = rgb(0xf4f6fb).into();
            theme.popover = rgb(0x1e2027).into();
            theme.popover_foreground = rgb(0xe8eaf0).into();
            theme.muted = rgb(0x21232b).into();
            theme.muted_foreground = rgb(0x8e93a4).into();
            theme.secondary = rgb(0x252731).into();
            theme.secondary_foreground = rgb(0xe2e5ef).into();
            theme.accent = rgb(0x2a2d3a).into();
            theme.accent_foreground = rgb(0xf4f6fb).into();
            theme.border = rgb(0x2b2e39).into();
            theme.input = rgb(0x262833).into();
            theme.primary = rgb(0x3b82f6).into();
            theme.primary_foreground = rgb(0xffffff).into();
            theme.primary_hover = rgb(0x2563eb).into();
            theme.ring = rgb(0x3b82f6).into();
            theme.link = rgb(0x60a5fa).into();
            theme.link_hover = rgb(0x93c5fd).into();
            theme.danger = rgb(0xef4444).into();
            theme.danger_foreground = rgb(0xffffff).into();
            theme.success = rgb(0x22c55e).into();
            theme.warning = rgb(0xf59e0b).into();
            theme.info = rgb(0x3b82f6).into();
        } else {
            theme.background = rgb(0xf8f9fb).into();
            theme.foreground = rgb(0x171923).into();
            theme.title_bar = rgb(0xf1f3f7).into();
            theme.title_bar_border = rgb(0xdfe3ec).into();
            theme.sidebar = rgb(0xf2f4f8).into();
            theme.sidebar_foreground = rgb(0x2d3240).into();
            theme.sidebar_border = rgb(0xe2e6ef).into();
            theme.sidebar_accent = rgb(0xe4e9f5).into();
            theme.sidebar_accent_foreground = rgb(0x111827).into();
            theme.popover = rgb(0xffffff).into();
            theme.popover_foreground = rgb(0x171923).into();
            theme.muted = rgb(0xedf0f6).into();
            theme.muted_foreground = rgb(0x5f667a).into();
            theme.secondary = rgb(0xe8ecf4).into();
            theme.secondary_foreground = rgb(0x1f2433).into();
            theme.accent = rgb(0xe5eaf4).into();
            theme.accent_foreground = rgb(0x111827).into();
            theme.border = rgb(0xdce1ec).into();
            theme.input = rgb(0xd6dce8).into();
            theme.primary = rgb(0x2563eb).into();
            theme.primary_foreground = rgb(0xffffff).into();
            theme.primary_hover = rgb(0x1d4ed8).into();
            theme.ring = rgb(0x2563eb).into();
            theme.link = rgb(0x2563eb).into();
            theme.link_hover = rgb(0x1d4ed8).into();
            theme.danger = rgb(0xdc2626).into();
            theme.danger_foreground = rgb(0xffffff).into();
            theme.success = rgb(0x16a34a).into();
            theme.warning = rgb(0xd97706).into();
            theme.info = rgb(0x2563eb).into();
        }
    });
}

/// Returns `(background, foreground, border)` for a Jira status category pill.
pub fn status_pill_colors(category: StatusCategory, dark: bool) -> (Hsla, Hsla, Hsla) {
    match (category, dark) {
        (StatusCategory::Done, true) => (
            rgb(0x163223).into(),
            rgb(0x4ade80).into(),
            rgb(0x22543d).into(),
        ),
        (StatusCategory::Done, false) => (
            rgb(0xdcfce7).into(),
            rgb(0x15803d).into(),
            rgb(0x86efac).into(),
        ),
        (StatusCategory::InProgress, true) => (
            rgb(0x172a4a).into(),
            rgb(0x60a5fa).into(),
            rgb(0x1e40af).into(),
        ),
        (StatusCategory::InProgress, false) => (
            rgb(0xdbeafe).into(),
            rgb(0x1d4ed8).into(),
            rgb(0x93c5fd).into(),
        ),
        (StatusCategory::Todo, true) => (
            rgb(0x272a34).into(),
            rgb(0xb0b6c6).into(),
            rgb(0x3a3f4f).into(),
        ),
        (StatusCategory::Todo, false) => (
            rgb(0xeaeef5).into(),
            rgb(0x475569).into(),
            rgb(0xcbd5e1).into(),
        ),
    }
}

/// Returns an accent dot/text color for a Jira priority name.
pub fn priority_color(priority: Option<&str>, dark: bool) -> Hsla {
    match priority.unwrap_or("").to_ascii_lowercase().as_str() {
        "highest" | "blocker" | "critical" => {
            if dark { rgb(0xf87171).into() } else { rgb(0xdc2626).into() }
        }
        "high" => {
            if dark { rgb(0xfb923c).into() } else { rgb(0xea580c).into() }
        }
        "medium" | "normal" => {
            if dark { rgb(0xfbbf24).into() } else { rgb(0xd97706).into() }
        }
        "low" | "lowest" => {
            if dark { rgb(0x38bdf8).into() } else { rgb(0x0284c7).into() }
        }
        _ => {
            if dark { rgb(0x8e93a4).into() } else { rgb(0x64748b).into() }
        }
    }
}

/// Returns an accent color for a Jira issue type badge.
pub fn issue_type_color(issue_type: &str, dark: bool) -> Hsla {
    match issue_type.to_ascii_lowercase().as_str() {
        "bug" | "defect" => {
            if dark { rgb(0xf87171).into() } else { rgb(0xdc2626).into() }
        }
        "story" => {
            if dark { rgb(0x4ade80).into() } else { rgb(0x16a34a).into() }
        }
        "epic" => {
            if dark { rgb(0xc084fc).into() } else { rgb(0x9333ea).into() }
        }
        "sub-task" | "subtask" => {
            if dark { rgb(0x38bdf8).into() } else { rgb(0x0284c7).into() }
        }
        _ => {
            if dark { rgb(0x60a5fa).into() } else { rgb(0x2563eb).into() }
        }
    }
}

/// Returns `(card_bg, card_border)` for elevated surface cards.
pub fn card_colors(dark: bool) -> (Hsla, Hsla) {
    if dark {
        (rgb(0x1e2027).into(), rgb(0x2e313d).into())
    } else {
        (rgb(0xffffff).into(), rgb(0xdce1ec).into())
    }
}

/// Returns Tempo progress indicator color (green when met, red when under target, muted on weekend).
pub fn tempo_day_status_color(logged_secs: i32, required_secs: i32, dark: bool) -> Hsla {
    if required_secs <= 0 {
        if logged_secs > 0 {
            if dark { rgb(0x4ade80).into() } else { rgb(0x16a34a).into() }
        } else if dark {
            rgb(0x4b5060).into()
        } else {
            rgb(0xcbd5e1).into()
        }
    } else if logged_secs >= required_secs {
        if dark { rgb(0x22c55e).into() } else { rgb(0x16a34a).into() }
    } else {
        if dark { rgb(0xef4444).into() } else { rgb(0xdc2626).into() }
    }
}
