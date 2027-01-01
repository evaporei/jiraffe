use chrono::{Datelike as _, Duration, Local, NaiveDate, Timelike as _};
use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::{ActiveTheme as _, Sizable as _, StyledExt as _, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    Context, InteractiveElement as _, IntoElement, MouseButton, ParentElement as _,
    Styled as _, Window, div, px, relative, rgb,
};

use jiraffe_core::models::{
    TempoDayColumn, TempoIssueSummary, TempoSuggestion, TempoWeekMath, TempoWorklog,
};

use crate::app::{JiraffeApp, TempoDragMode};
use crate::theme::{card_colors, tempo_day_status_color};
use crate::utils::{
    compute_overlap_layout, format_duration_compact, format_time_hhmm, open_external_url,
    snap_to_15m,
};

const START_HOUR: i32 = 7;
const END_HOUR: i32 = 20;
const HOUR_HEIGHT: f32 = 64.0;
const TOTAL_HOURS: i32 = END_HOUR - START_HOUR;
const SLOT_COUNT: i32 = TOTAL_HOURS * 4; // 15-minute slots

fn secs_to_y(secs: i32) -> f32 {
    let offset_secs = (secs - START_HOUR * 3600).max(0);
    (offset_secs as f32 / 3600.0) * HOUR_HEIGHT
}

fn slot_index_to_secs(slot_idx: i32) -> i32 {
    (START_HOUR * 3600 + slot_idx * 900).clamp(START_HOUR * 3600, END_HOUR * 3600)
}

impl JiraffeApp {
    pub fn render_tempo_view(
        &self,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();

        let monday = self.tempo_monday;
        let dates = TempoWeekMath::week_dates(monday);
        let today_key = TempoWeekMath::date_key(Local::now().date_naive());
        let range_label = format!(
            "{} – {}",
            dates[0].format("%d %b"),
            dates[6].format("%d %b, %Y")
        );

        let total_logged = self
            .tempo_week
            .as_ref()
            .map(|w| w.total_logged_seconds())
            .unwrap_or(0);
        let total_required = self
            .tempo_week
            .as_ref()
            .map(|w| w.total_required_seconds())
            .unwrap_or(40 * 3600);
        let total_suggested: i32 = self
            .tempo_week
            .as_ref()
            .map(|w| {
                w.days
                    .iter()
                    .flat_map(|d| d.suggestions.iter())
                    .map(|s| s.duration_seconds)
                    .sum()
            })
            .unwrap_or(0);

        let week_progress_ratio = if total_required > 0 {
            (total_logged as f32 / total_required as f32).clamp(0.0, 1.0)
        } else {
            0.0
        };
        let week_color = tempo_day_status_color(total_logged, total_required, dark);

        let now = Local::now();
        let now_secs = (now.hour() as i32) * 3600 + (now.minute() as i32) * 60;
        let show_now_line = (START_HOUR * 3600..=END_HOUR * 3600).contains(&now_secs);
        let now_y = secs_to_y(now_secs);

        v_flex()
            .size_full()
            // Tempo Toolbar
            .child(
                h_flex()
                    .w_full()
                    .px_4()
                    .py_2p5()
                    .gap_3()
                    .items_center()
                    .justify_between()
                    .border_b_1()
                    .border_color(theme.border)
                    .child(
                        h_flex()
                            .items_center()
                            .gap_2()
                            .child(
                                Button::new("tempo-prev-week")
                                    .secondary()
                                    .xsmall()
                                    .icon(IconName::ChevronLeft)
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.tempo_monday -= Duration::days(7);
                                        this.tempo_selected_worklog = None;
                                        this.refresh_tempo_week(cx);
                                    })),
                            )
                            .child(
                                div()
                                    .px_2()
                                    .text_sm()
                                    .font_semibold()
                                    .child(range_label),
                            )
                            .child(
                                Button::new("tempo-next-week")
                                    .secondary()
                                    .xsmall()
                                    .icon(IconName::ChevronRight)
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.tempo_monday += Duration::days(7);
                                        this.tempo_selected_worklog = None;
                                        this.refresh_tempo_week(cx);
                                    })),
                            )
                            .child(
                                Button::new("tempo-today")
                                    .ghost()
                                    .xsmall()
                                    .label("Today")
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.tempo_monday =
                                            TempoWeekMath::monday_of(Local::now().date_naive());
                                        this.tempo_selected_worklog = None;
                                        this.refresh_tempo_week(cx);
                                    })),
                            )
                            .child(
                                Button::new("tempo-toggle-suggestions")
                                    .xsmall()
                                    .with_variant(if self.tempo_show_suggestions {
                                        gpui_kit::component::button::ButtonVariant::Primary
                                    } else {
                                        gpui_kit::component::button::ButtonVariant::Secondary
                                    })
                                    .icon(IconName::Sparkles)
                                    .label(format!(
                                        "Suggestions ({})",
                                        format_duration_compact(total_suggested)
                                    ))
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.tempo_show_suggestions = !this.tempo_show_suggestions;
                                        cx.notify();
                                    })),
                            ),
                    )
                    .child(
                        h_flex()
                            .items_center()
                            .gap_3()
                            .child(
                                v_flex()
                                    .w(px(160.0))
                                    .gap_1()
                                    .child(
                                        h_flex()
                                            .justify_between()
                                            .text_xs()
                                            .child(
                                                div()
                                                    .text_color(theme.muted_foreground)
                                                    .child("Week"),
                                            )
                                            .child(
                                                div().font_semibold().child(format!(
                                                    "{} / {}",
                                                    format_duration_compact(total_logged),
                                                    format_duration_compact(total_required)
                                                )),
                                            ),
                                    )
                                    .child(
                                        div()
                                            .w_full()
                                            .h(px(5.0))
                                            .rounded_full()
                                            .bg(theme.muted)
                                            .overflow_hidden()
                                            .child(
                                                div()
                                                    .h_full()
                                                    .w(relative(week_progress_ratio))
                                                    .bg(week_color),
                                            ),
                                    ),
                            )
                            .child(
                                Button::new("tempo-log-time-btn")
                                    .primary()
                                    .small()
                                    .icon(IconName::Plus)
                                    .label("Log Time")
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        let today =
                                            TempoWeekMath::date_key(Local::now().date_naive());
                                        this.open_log_time_modal(
                                            None,
                                            None,
                                            today,
                                            9 * 3600,
                                            10 * 3600,
                                            None,
                                            window,
                                            cx,
                                        );
                                    })),
                            ),
                    ),
            )
            // Selected worklog action bar (Edit, Copy, Nudge, Open Ticket, Browser, Delete)
            .when_some(self.tempo_selected_worklog.clone(), |el, wl| {
                el.child(self.render_selected_worklog_bar(wl, cx))
            })
            // Error banner if Tempo token missing / API error
            .when_some(self.tempo_error.clone(), |el, err| {
                el.child(
                    h_flex()
                        .px_4()
                        .py_2()
                        .bg(rgb(0x450a0a))
                        .border_b_1()
                        .border_color(rgb(0xef4444))
                        .items_center()
                        .justify_between()
                        .child(div().text_xs().text_color(rgb(0xfecaca)).child(err))
                        .child(
                            Button::new("tempo-err-settings")
                                .secondary()
                                .xsmall()
                                .label("Settings")
                                .on_click(cx.listener(|this, _, window, cx| {
                                    this.open_settings_modal(window, cx);
                                })),
                        ),
                )
            })
            // Day Headers Row
            .child(
                h_flex()
                    .w_full()
                    .border_b_1()
                    .border_color(theme.border)
                    .bg(theme.sidebar)
                    .child(
                        div()
                            .w(px(56.0))
                            .flex_shrink_0()
                            .px_2()
                            .py_2()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child(if self.tempo_loading { "Sync…" } else { "Time" }),
                    )
                    .children(dates.iter().enumerate().map(|(d_idx, &date)| {
                        let dk = TempoWeekMath::date_key(date);
                        let is_today = dk == today_key;
                        let day_col = self
                            .tempo_week
                            .as_ref()
                            .and_then(|w| w.days.iter().find(|d| d.date_key == dk));
                        let logged = day_col.map(|d| d.logged_seconds()).unwrap_or(0);
                        let required = day_col
                            .map(|d| d.required_seconds)
                            .unwrap_or_else(|| TempoWeekMath::default_required_seconds(date));
                        let status_col = tempo_day_status_color(logged, required, dark);
                        let ratio = if required > 0 {
                            (logged as f32 / required as f32).clamp(0.0, 1.0)
                        } else if logged > 0 {
                            1.0
                        } else {
                            0.0
                        };
                        let dk_plus = dk.clone();

                        v_flex()
                            .flex_1()
                            .min_w_0()
                            .px_2()
                            .py_2()
                            .gap_1()
                            .border_l_1()
                            .border_color(theme.border)
                            .when(is_today, |d| d.bg(theme.primary.opacity(0.08)))
                            .child(
                                h_flex()
                                    .items_center()
                                    .justify_between()
                                    .child(
                                        h_flex()
                                            .items_center()
                                            .gap_1p5()
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .font_semibold()
                                                    .text_color(if is_today {
                                                        theme.primary
                                                    } else {
                                                        theme.foreground
                                                    })
                                                    .child(format!(
                                                        "{} {:02}",
                                                        date.weekday(),
                                                        date.day()
                                                    )),
                                            ),
                                    )
                                    .child(
                                        h_flex()
                                            .items_center()
                                            .gap_1()
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(theme.muted_foreground)
                                                    .child(format!(
                                                        "{}/{}",
                                                        format_duration_compact(logged),
                                                        format_duration_compact(required)
                                                    )),
                                            )
                                            .child(
                                                Button::new(("day-plus", d_idx))
                                                    .ghost()
                                                    .xsmall()
                                                    .compact()
                                                    .icon(IconName::Plus)
                                                    .on_click(cx.listener(
                                                        move |this, _, window, cx| {
                                                            this.open_log_time_modal(
                                                                None,
                                                                None,
                                                                dk_plus.clone(),
                                                                9 * 3600,
                                                                10 * 3600,
                                                                None,
                                                                window,
                                                                cx,
                                                            );
                                                        },
                                                    )),
                                            ),
                                    ),
                            )
                            .child(
                                div()
                                    .w_full()
                                    .h(px(3.0))
                                    .rounded_full()
                                    .bg(theme.muted)
                                    .overflow_hidden()
                                    .child(div().h_full().w(relative(ratio)).bg(status_col)),
                            )
                    })),
            )
            // Scrollable 7-Day Time Grid
            .child(
                div()
                    .id("tempo-grid-scroll")
                    .flex_1()
                    .min_h_0()
                    .w_full()
                    .overflow_y_scrollbar()
                    .on_mouse_up(
                        MouseButton::Left,
                        cx.listener(|this, _, window, cx| {
                            this.finish_tempo_drag(window, cx);
                        }),
                    )
                    .child(
                        h_flex()
                            .w_full()
                            .h(px(TOTAL_HOURS as f32 * HOUR_HEIGHT))
                            .relative()
                            // Hour Labels Gutter
                            .child(
                                v_flex()
                                    .w(px(56.0))
                                    .flex_shrink_0()
                                    .h_full()
                                    .children((START_HOUR..END_HOUR).map(|hour| {
                                        div()
                                            .h(px(HOUR_HEIGHT))
                                            .px_2()
                                            .pt(px(2.0))
                                            .text_xs()
                                            .text_color(theme.muted_foreground)
                                            .child(format!("{hour:02}:00"))
                                    })),
                            )
                            // 7 Day Columns
                            .children(dates.iter().enumerate().map(|(d_idx, &date)| {
                                let dk = TempoWeekMath::date_key(date);
                                let is_today = dk == today_key;
                                let day_col = self
                                    .tempo_week
                                    .as_ref()
                                    .and_then(|w| w.days.iter().find(|d| d.date_key == dk))
                                    .cloned();
                                self.render_tempo_day_column(
                                    d_idx,
                                    date,
                                    dk,
                                    is_today,
                                    day_col,
                                    show_now_line.then_some(now_y),
                                    dark,
                                    cx,
                                )
                            })),
                    ),
            )
    }

    #[allow(clippy::too_many_arguments)]
    fn render_tempo_day_column(
        &self,
        d_idx: usize,
        _date: NaiveDate,
        date_key: String,
        is_today: bool,
        day_col: Option<TempoDayColumn>,
        now_y: Option<f32>,
        dark: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let (card_bg, _) = card_colors(dark);
        let worklogs = day_col
            .as_ref()
            .map(|d| d.worklogs.clone())
            .unwrap_or_default();
        let suggestions = if self.tempo_show_suggestions {
            day_col
                .as_ref()
                .map(|d| d.suggestions.clone())
                .unwrap_or_default()
        } else {
            Vec::new()
        };

        // Compute side-by-side layout for overlapping worklogs
        let intervals: Vec<(i32, i32)> = worklogs
            .iter()
            .map(|w| (w.start_time_seconds, w.end_time_seconds()))
            .collect();
        let overlap_slots = compute_overlap_layout(&intervals);

        // Live drag preview block for this column (Create / Move / Resize)
        let preview_block: Option<(i32, i32, String)> = match &self.tempo_drag {
            Some(TempoDragMode::Create {
                date_key: dk,
                anchor_secs,
                current_secs,
            }) if dk == &date_key => {
                let s = (*anchor_secs).min(*current_secs);
                let e = ((*anchor_secs).max(*current_secs) + 900).max(s + 900);
                Some((
                    s,
                    e,
                    format!(
                        "{} – {} ({})",
                        format_time_hhmm(s),
                        format_time_hhmm(e),
                        format_duration_compact(e - s)
                    ),
                ))
            }
            Some(TempoDragMode::Move {
                worklog,
                target_date_key,
                target_start_secs,
            }) if target_date_key == &date_key => {
                let s = *target_start_secs;
                let e = s + worklog.time_spent_seconds.max(900);
                let label = format!(
                    "{} · {} – {}",
                    worklog.display_key(),
                    format_time_hhmm(s),
                    format_time_hhmm(e)
                );
                Some((s, e, label))
            }
            Some(TempoDragMode::Resize {
                worklog,
                target_end_secs,
            }) if worklog.start_date == date_key => {
                let s = worklog.start_time_seconds;
                let e = (*target_end_secs).max(s + 900);
                Some((
                    s,
                    e,
                    format!(
                        "{} · {}",
                        worklog.display_key(),
                        format_duration_compact(e - s)
                    ),
                ))
            }
            _ => None,
        };

        div()
            .id(("tempo-day-col", d_idx))
            .flex_1()
            .min_w_0()
            .h_full()
            .relative()
            .border_l_1()
            .border_color(theme.border)
            .when(is_today, |d| d.bg(theme.primary.opacity(0.04)))
            // Interactive 15-minute hit slots (drives drag-create, drag-move, and drag-resize cleanly!)
            .child(
                v_flex()
                    .size_full()
                    .children((0..SLOT_COUNT).map(|slot_idx| {
                        let slot_secs = slot_index_to_secs(slot_idx);
                        let is_hour_boundary = slot_idx % 4 == 0;
                        let is_half_boundary = slot_idx % 4 == 2;
                        let dk_down = date_key.clone();
                        let dk_move = date_key.clone();
                        div()
                            .id(("slot", d_idx * 100 + slot_idx as usize))
                            .w_full()
                            .h(px(HOUR_HEIGHT / 4.0))
                            .when(is_hour_boundary && slot_idx > 0, |d| {
                                d.border_t_1().border_color(theme.border.opacity(0.65))
                            })
                            .when(is_half_boundary, |d| {
                                d.border_t_1().border_color(theme.border.opacity(0.25))
                            })
                            .hover(|h| h.bg(theme.primary.opacity(0.06)))
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, _, _, cx| {
                                    this.tempo_selected_worklog = None;
                                    this.tempo_drag = Some(TempoDragMode::Create {
                                        date_key: dk_down.clone(),
                                        anchor_secs: slot_secs,
                                        current_secs: slot_secs,
                                    });
                                    cx.notify();
                                }),
                            )
                            .on_mouse_move(cx.listener(move |this, _, _, cx| {
                                let Some(drag) = &mut this.tempo_drag else {
                                    return;
                                };
                                match drag {
                                    TempoDragMode::Create {
                                        date_key: dk,
                                        current_secs,
                                        ..
                                    } if dk == &dk_move => {
                                        if *current_secs != slot_secs {
                                            *current_secs = slot_secs;
                                            cx.notify();
                                        }
                                    }
                                    TempoDragMode::Move {
                                        target_date_key,
                                        target_start_secs,
                                        ..
                                    } => {
                                        if target_date_key != &dk_move
                                            || *target_start_secs != slot_secs
                                        {
                                            *target_date_key = dk_move.clone();
                                            *target_start_secs = slot_secs;
                                            cx.notify();
                                        }
                                    }
                                    TempoDragMode::Resize {
                                        worklog,
                                        target_end_secs,
                                    } => {
                                        let next_end = (slot_secs + 900)
                                            .max(worklog.start_time_seconds + 900);
                                        if *target_end_secs != next_end {
                                            *target_end_secs = next_end;
                                            cx.notify();
                                        }
                                    }
                                    _ => {}
                                }
                            }))
                    })),
            )
            // Current-time indicator line
            .when(is_today, |el| {
                el.when_some(now_y, |el, y| {
                    el.child(
                        div()
                            .absolute()
                            .left_0()
                            .right_0()
                            .top(px(y))
                            .h(px(2.0))
                            .bg(theme.primary),
                    )
                })
            })
            // Suggested activities (dashed blue cards)
            .children(suggestions.into_iter().enumerate().map(|(s_idx, sug)| {
                let top = secs_to_y(sug.start_time_seconds);
                let height =
                    ((sug.duration_seconds.max(900) as f32 / 3600.0) * HOUR_HEIGHT).max(24.0);
                let sug_click = sug.clone();
                let dk_click = date_key.clone();
                div()
                    .id(("tempo-sug", d_idx * 100 + s_idx))
                    .absolute()
                    .left(px(4.0))
                    .right(px(4.0))
                    .top(px(top))
                    .h(px(height))
                    .px_2()
                    .py_1()
                    .rounded(px(6.0))
                    .bg(rgb(0x1d4ed8).opacity(if dark { 0.22 } else { 0.12 }))
                    .border_1()
                    .border_color(rgb(0x3b82f6).opacity(0.65))
                    .cursor_pointer()
                    .overflow_hidden()
                    .hover(|h| h.bg(rgb(0x2563eb).opacity(if dark { 0.34 } else { 0.2 })))
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(move |this, _, window, cx| {
                            cx.stop_propagation();
                            this.open_log_from_suggestion(&sug_click, &dk_click, window, cx);
                        }),
                    )
                    .child(
                        h_flex()
                            .items_center()
                            .justify_between()
                            .gap_1()
                            .child(
                                div()
                                    .flex_1()
                                    .min_w_0()
                                    .text_xs()
                                    .font_medium()
                                    .text_color(if dark {
                                        rgb(0x93c5fd)
                                    } else {
                                        rgb(0x1d4ed8)
                                    })
                                    .truncate()
                                    .child(sug.display_title().to_string()),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(theme.muted_foreground)
                                    .child(format_duration_compact(sug.duration_seconds)),
                            ),
                    )
            }))
            // Logged Worklog Blocks
            .children(worklogs.into_iter().enumerate().map(|(w_idx, wl)| {
                let slot = overlap_slots
                    .get(w_idx)
                    .copied()
                    .unwrap_or(crate::utils::OverlapSlot {
                        col: 0,
                        total_cols: 1,
                    });
                let top = secs_to_y(wl.start_time_seconds);
                let height =
                    ((wl.time_spent_seconds.max(900) as f32 / 3600.0) * HOUR_HEIGHT).max(28.0);
                let left_pct = slot.col as f32 / slot.total_cols as f32;
                let width_pct = 1.0 / slot.total_cols as f32;
                let is_selected = self
                    .tempo_selected_worklog
                    .as_ref()
                    .is_some_and(|s| s.id == wl.id);

                let wl_select = wl.clone();
                let wl_drag = wl.clone();
                let wl_resize = wl.clone();

                v_flex()
                    .id(("tempo-wl", d_idx * 1000 + w_idx))
                    .absolute()
                    .top(px(top))
                    .left(relative(left_pct))
                    .w(relative(width_pct))
                    .h(px(height))
                    .px(px(2.0))
                    .child(
                        h_flex()
                            .size_full()
                            .rounded(px(6.0))
                            .bg(if is_selected {
                                theme.primary.opacity(if dark { 0.28 } else { 0.16 })
                            } else {
                                card_bg
                            })
                            .border_1()
                            .border_color(if is_selected {
                                theme.primary
                            } else {
                                theme.border
                            })
                            .overflow_hidden()
                            .cursor_grab()
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, _, _, cx| {
                                    cx.stop_propagation();
                                    this.tempo_selected_worklog = Some(wl_select.clone());
                                    this.tempo_drag = Some(TempoDragMode::Move {
                                        worklog: wl_drag.clone(),
                                        target_date_key: wl_drag.start_date.clone(),
                                        target_start_secs: wl_drag.start_time_seconds,
                                    });
                                    cx.notify();
                                }),
                            )
                            // Crisp 3px left accent strip
                            .child(
                                div()
                                    .w(px(3.0))
                                    .h_full()
                                    .flex_shrink_0()
                                    .bg(if is_selected {
                                        theme.primary
                                    } else {
                                        rgb(0x22c55e).into()
                                    }),
                            )
                            .child(
                                v_flex()
                                    .flex_1()
                                    .min_w_0()
                                    .h_full()
                                    .child(
                                        v_flex()
                                            .flex_1()
                                            .min_h_0()
                                            .px_2()
                                            .py_1()
                                            .gap(px(1.0))
                                            .child(
                                                h_flex()
                                                    .items_center()
                                                    .justify_between()
                                                    .gap_1()
                                                    .child(
                                                        div()
                                                            .text_xs()
                                                            .font_semibold()
                                                            .truncate()
                                                            .child(wl.display_key()),
                                                    )
                                                    .child(
                                                        div()
                                                            .text_xs()
                                                            .text_color(theme.muted_foreground)
                                                            .child(format_duration_compact(
                                                                wl.time_spent_seconds,
                                                            )),
                                                    ),
                                            )
                                            .when(height >= 44.0, |v| {
                                                v.child(
                                                    div()
                                                        .text_xs()
                                                        .text_color(theme.muted_foreground)
                                                        .truncate()
                                                        .child(wl.display_title()),
                                                )
                                            })
                                            .when(height >= 64.0, |v| {
                                                v.when_some(wl.description.clone(), |v, desc| {
                                                    v.child(
                                                        div()
                                                            .text_xs()
                                                            .text_color(
                                                                theme.muted_foreground.opacity(0.8),
                                                            )
                                                            .truncate()
                                                            .child(desc),
                                                    )
                                                })
                                            }),
                                    )
                                    // Bottom resize handle (15m snap)
                                    .child(
                                        div()
                                            .id(("tempo-wl-resize", d_idx * 1000 + w_idx))
                                            .w_full()
                                            .h(px(7.0))
                                            .cursor_ns_resize()
                                            .hover(|h| h.bg(theme.primary.opacity(0.35)))
                                            .on_mouse_down(
                                                MouseButton::Left,
                                                cx.listener(move |this, _, _, cx| {
                                                    cx.stop_propagation();
                                                    this.tempo_drag = Some(TempoDragMode::Resize {
                                                        target_end_secs: wl_resize
                                                            .end_time_seconds(),
                                                        worklog: wl_resize.clone(),
                                                    });
                                                    cx.notify();
                                                }),
                                            ),
                                    ),
                            ),
                    )
            }))
            // Live Ghost Drag Preview Overlay
            .when_some(preview_block, |el, (s, e, label)| {
                let top = secs_to_y(s);
                let height = (((e - s).max(900) as f32 / 3600.0) * HOUR_HEIGHT).max(20.0);
                el.child(
                    div()
                        .absolute()
                        .left(px(3.0))
                        .right(px(3.0))
                        .top(px(top))
                        .h(px(height))
                        .px_2()
                        .py_1()
                        .rounded(px(6.0))
                        .bg(theme.primary.opacity(0.28))
                        .border_1()
                        .border_color(theme.primary)
                        .text_xs()
                        .font_semibold()
                        .text_color(theme.foreground)
                        .child(label),
                )
            })
    }

    fn render_selected_worklog_bar(
        &self,
        wl: TempoWorklog,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let wl_edit = wl.clone();
        let wl_copy = wl.clone();
        let wl_del = wl.id;
        let issue_key = wl.issue.as_ref().map(|i| i.key.clone());
        let issue_sum = wl.issue.as_ref().map(|i| i.summary.clone());
        let issue_type = wl.issue.as_ref().map(|i| i.issue_type_name.clone());
        let browser_url = issue_key.as_ref().and_then(|k| {
            self.config
                .as_ref()
                .map(|c| format!("{}/browse/{k}", c.base_url.trim_end_matches('/')))
        });

        h_flex()
            .w_full()
            .px_4()
            .py_2()
            .gap_2()
            .items_center()
            .justify_between()
            .bg(theme.accent)
            .border_b_1()
            .border_color(theme.border)
            .child(
                h_flex()
                    .items_center()
                    .gap_2()
                    .min_w_0()
                    .child(
                        div()
                            .text_xs()
                            .font_semibold()
                            .child(format!(
                                "{} · {} {}–{} ({})",
                                wl.display_key(),
                                wl.start_date,
                                format_time_hhmm(wl.start_time_seconds),
                                format_time_hhmm(wl.end_time_seconds()),
                                format_duration_compact(wl.time_spent_seconds)
                            )),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .truncate()
                            .child(wl.display_title()),
                    ),
            )
            .child(
                h_flex()
                    .items_center()
                    .gap_1()
                    .child(
                        Button::new("wl-edit-btn")
                            .secondary()
                            .xsmall()
                            .icon(IconName::Pencil)
                            .label("Edit")
                            .on_click(cx.listener(move |this, _, window, cx| {
                                this.open_log_time_modal(
                                    Some(wl_edit.clone()),
                                    wl_edit.issue.clone(),
                                    wl_edit.start_date.clone(),
                                    wl_edit.start_time_seconds,
                                    wl_edit.end_time_seconds(),
                                    wl_edit.description.clone(),
                                    window,
                                    cx,
                                );
                            })),
                    )
                    .child(
                        Button::new("wl-copy-btn")
                            .secondary()
                            .xsmall()
                            .icon(IconName::Copy)
                            .label("Copy")
                            .tooltip("Clone worklog so you can drag it elsewhere")
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.duplicate_worklog(wl_copy.clone(), cx);
                            })),
                    )
                    .when_some(issue_key, |h, k| {
                        h.child(
                            Button::new("wl-open-ticket")
                                .ghost()
                                .xsmall()
                                .icon(IconName::FileText)
                                .label("Ticket")
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.open_ticket(
                                        &k,
                                        issue_sum.as_deref(),
                                        issue_type.as_deref(),
                                        cx,
                                    );
                                })),
                        )
                    })
                    .when_some(browser_url, |h, url| {
                        h.child(
                            Button::new("wl-open-browser")
                                .ghost()
                                .xsmall()
                                .icon(IconName::ExternalLink)
                                .label("Browse")
                                .on_click(move |_, _, _| open_external_url(&url)),
                        )
                    })
                    .child(
                        Button::new("wl-delete-btn")
                            .danger()
                            .xsmall()
                            .icon(IconName::Trash)
                            .label("Delete")
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.delete_worklog(wl_del, cx);
                            })),
                    )
                    .child(
                        Button::new("wl-deselect")
                            .ghost()
                            .xsmall()
                            .icon(IconName::X)
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.tempo_selected_worklog = None;
                                cx.notify();
                            })),
                    ),
            )
    }

    fn finish_tempo_drag(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(drag) = self.tempo_drag.take() else {
            return;
        };
        match drag {
            TempoDragMode::Create {
                date_key,
                anchor_secs,
                current_secs,
            } => {
                let start = snap_to_15m(anchor_secs.min(current_secs));
                let end = snap_to_15m(anchor_secs.max(current_secs) + 900).max(start + 900);
                self.open_log_time_modal(None, None, date_key, start, end, None, window, cx);
            }
            TempoDragMode::Move {
                worklog,
                target_date_key,
                target_start_secs,
            } => {
                let new_start = snap_to_15m(target_start_secs);
                if target_date_key != worklog.start_date || new_start != worklog.start_time_seconds
                {
                    let duration = worklog.time_spent_seconds;
                    let desc = worklog.description.clone();
                    self.commit_worklog_update(
                        worklog,
                        None,
                        target_date_key,
                        new_start,
                        duration,
                        desc,
                        cx,
                    );
                }
            }
            TempoDragMode::Resize {
                worklog,
                target_end_secs,
            } => {
                let new_duration =
                    (snap_to_15m(target_end_secs) - worklog.start_time_seconds).max(900);
                if new_duration != worklog.time_spent_seconds {
                    let date = worklog.start_date.clone();
                    let start = worklog.start_time_seconds;
                    let desc = worklog.description.clone();
                    self.commit_worklog_update(worklog, None, date, start, new_duration, desc, cx);
                }
            }
        }
        cx.notify();
    }

    fn open_log_from_suggestion(
        &mut self,
        sug: &TempoSuggestion,
        date_key: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let issue = sug.has_linked_issue().then(|| sug.issue.clone());
        let start = snap_to_15m(sug.start_time_seconds);
        let end = snap_to_15m(start + sug.duration_seconds.max(900));
        self.open_log_time_modal(
            None,
            issue,
            date_key.to_string(),
            start,
            end,
            Some(sug.display_title().to_string()),
            window,
            cx,
        );
    }

    #[allow(clippy::too_many_arguments)]
    pub fn commit_worklog_update(
        &mut self,
        existing: TempoWorklog,
        new_issue: Option<TempoIssueSummary>,
        date_key: String,
        start_secs: i32,
        duration_secs: i32,
        description: Option<String>,
        cx: &mut Context<Self>,
    ) {
        let rx = self.service.spawn(move |core| async move {
            core.update_worklog(
                existing,
                new_issue,
                date_key,
                start_secs,
                duration_secs,
                description,
            )
            .await
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(saved) => {
                    this.tempo_selected_worklog = Some(saved);
                    this.show_toast("Worklog updated", false, cx);
                    this.refresh_tempo_week(cx);
                }
                Err(e) => this.show_toast(format!("Update failed: {e}"), true, cx),
            });
        })
        .detach();
    }

    fn duplicate_worklog(&mut self, wl: TempoWorklog, cx: &mut Context<Self>) {
        let rx = self
            .service
            .spawn(move |core| async move { core.duplicate_worklog(wl).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(copy) => {
                    this.tempo_selected_worklog = Some(copy);
                    this.show_toast("Worklog cloned — drag it to another slot!", false, cx);
                    this.refresh_tempo_week(cx);
                }
                Err(e) => this.show_toast(format!("Copy failed: {e}"), true, cx),
            });
        })
        .detach();
    }

    fn delete_worklog(&mut self, worklog_id: i64, cx: &mut Context<Self>) {
        self.tempo_selected_worklog = None;
        cx.notify();
        let rx = self
            .service
            .spawn(move |core| async move { core.delete_worklog(worklog_id).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Worklog deleted", false, cx);
                    this.refresh_tempo_week(cx);
                }
                Err(e) => this.show_toast(format!("Delete failed: {e}"), true, cx),
            });
        })
        .detach();
    }
}
