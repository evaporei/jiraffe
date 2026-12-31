use std::cell::RefCell;
use std::rc::Rc;

use chrono::{Local, Timelike};
use gtk4::cairo;
use gtk4::gdk;
use gtk4::glib;
use gtk4::pango;
use gtk4::prelude::*;
use gtk4::{DrawingArea, EventControllerMotion, GestureClick, GestureDrag, Popover};

use jiraffe_core::models::{
    TempoCalendarEntry, TempoDayColumn, TempoDurationFormatter, TempoPositionedEntry,
    TempoSuggestion, TempoWeekMath, TempoWorklog,
};

use crate::state::AppState;
use crate::ui::tempo::entry_popover::{
    show_suggestion_popover, show_worklog_popover, EntryPopoverCallbacks,
};

pub const HOUR_HEIGHT: f64 = 68.0;
pub const TOTAL_GRID_HEIGHT: f64 = HOUR_HEIGHT * 24.0;
const RESIZE_EDGE_PX: f64 = 7.0;
const MIN_CARD_HEIGHT_PX: f64 = 22.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResizeEdge {
    Top,
    Bottom,
}

#[derive(Clone)]
struct RenderedCard {
    day_idx: usize,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    entry: TempoCalendarEntry,
}

#[derive(Clone)]
enum DragMode {
    Create {
        day_idx: usize,
        anchor_y: f64,
        start_secs: i32,
        end_secs: i32,
    },
    Move {
        worklog: TempoWorklog,
        grab_offset_y: f64,
        target_day_idx: usize,
        target_start_secs: i32,
    },
    Resize {
        worklog: TempoWorklog,
        edge: ResizeEdge,
        start_secs: i32,
        end_secs: i32,
    },
}

#[derive(Clone)]
struct GridData {
    days: Vec<TempoDayColumn>,
    positioned_by_day: Vec<Vec<TempoPositionedEntry>>,
    today_key: String,
    can_log_time: bool,
    browse_base_url: Option<String>,
    favorites: Vec<String>,
}

impl Default for GridData {
    fn default() -> Self {
        Self {
            days: Vec::new(),
            positioned_by_day: Vec::new(),
            today_key: TempoWeekMath::date_key(Local::now().date_naive()),
            can_log_time: false,
            browse_base_url: None,
            favorites: Vec::new(),
        }
    }
}

#[derive(Clone)]
pub struct CalendarGridCallbacks {
    pub on_create_range: Rc<dyn Fn(String, i32, i32)>,
    pub on_move_worklog: Rc<dyn Fn(TempoWorklog, String, i32)>,
    pub on_resize_worklog: Rc<dyn Fn(TempoWorklog, i32, i32)>,
    pub popover: EntryPopoverCallbacks,
}

pub struct TempoCalendarGrid {
    pub area: DrawingArea,
    data: Rc<RefCell<GridData>>,
    _drag_mode: Rc<RefCell<Option<DragMode>>>,
    _hover_slot: Rc<RefCell<Option<(usize, i32)>>>,
    _popover_holder: Rc<RefCell<Option<Popover>>>,
}

impl TempoCalendarGrid {
    pub fn new(window: adw::ApplicationWindow, callbacks: CalendarGridCallbacks) -> Rc<Self> {
        let area = DrawingArea::new();
        area.set_content_height(TOTAL_GRID_HEIGHT as i32);
        area.set_hexpand(true);
        area.set_vexpand(false);

        let data = Rc::new(RefCell::new(GridData::default()));
        let drag_mode: Rc<RefCell<Option<DragMode>>> = Rc::new(RefCell::new(None));
        let hover_slot: Rc<RefCell<Option<(usize, i32)>>> = Rc::new(RefCell::new(None));
        let popover_holder: Rc<RefCell<Option<Popover>>> = Rc::new(RefCell::new(None));

        // Cairo Draw Function
        {
            let data = Rc::clone(&data);
            let drag_mode = Rc::clone(&drag_mode);
            let hover_slot = Rc::clone(&hover_slot);
            area.set_draw_func(move |widget, cr, width, height| {
                let d = data.borrow();
                let dm = drag_mode.borrow();
                let hs = *hover_slot.borrow();
                draw_calendar_grid(widget, cr, width as f64, height as f64, &d, dm.as_ref(), hs);
            });
        }

        // Hover cursor & empty-slot preview
        {
            let area_ref = area.clone();
            let data = Rc::clone(&data);
            let drag_mode = Rc::clone(&drag_mode);
            let hs_motion = Rc::clone(&hover_slot);
            let motion = EventControllerMotion::new();
            motion.connect_motion(move |_, x, y| {
                if drag_mode.borrow().is_some() {
                    return;
                }
                let w = area_ref.width() as f64;
                let d = data.borrow();
                let cards = compute_cards(&d, w);
                if let Some((card, edge)) = hit_test_card(&cards, x, y, d.can_log_time) {
                    *hs_motion.borrow_mut() = None;
                    let cursor = match (edge, &card.entry) {
                        (Some(_), TempoCalendarEntry::Worklog { .. }) => "ns-resize",
                        _ => "pointer",
                    };
                    area_ref.set_cursor_from_name(Some(cursor));
                } else if d.can_log_time && !d.days.is_empty() && w > 0.0 {
                    area_ref.set_cursor_from_name(Some("crosshair"));
                    let col_w = w / d.days.len() as f64;
                    let day_idx = ((x / col_w).floor() as usize).min(d.days.len() - 1);
                    let slot = floor_quarter_hour_seconds(y, HOUR_HEIGHT);
                    let next = Some((day_idx, slot));
                    if *hs_motion.borrow() != next {
                        *hs_motion.borrow_mut() = next;
                        area_ref.queue_draw();
                    }
                } else {
                    area_ref.set_cursor_from_name(Some("default"));
                }
            });
            let area_leave = area.clone();
            let hs_leave = Rc::clone(&hover_slot);
            motion.connect_leave(move |_| {
                if hs_leave.borrow_mut().take().is_some() {
                    area_leave.queue_draw();
                }
            });
            area.add_controller(motion);
        }

        // Drag gesture: Create / Move across days / Top-Bottom Resize
        let drag_start_xy: Rc<RefCell<(f64, f64)>> = Rc::new(RefCell::new((0.0, 0.0)));
        let drag_moved_enough: Rc<RefCell<bool>> = Rc::new(RefCell::new(false));
        {
            let drag = GestureDrag::new();
            drag.set_button(1);

            {
                let area_ref = area.clone();
                let data = Rc::clone(&data);
                let drag_mode = Rc::clone(&drag_mode);
                let start_xy = Rc::clone(&drag_start_xy);
                let moved = Rc::clone(&drag_moved_enough);
                drag.connect_drag_begin(move |_, start_x, start_y| {
                    *start_xy.borrow_mut() = (start_x, start_y);
                    *moved.borrow_mut() = false;
                    let d = data.borrow();
                    if !d.can_log_time || d.days.is_empty() {
                        *drag_mode.borrow_mut() = None;
                        return;
                    }
                    let w = area_ref.width() as f64;
                    let cards = compute_cards(&d, w);
                    if let Some((card, edge)) = hit_test_card(&cards, start_x, start_y, true) {
                        if let TempoCalendarEntry::Worklog { worklog } = card.entry {
                            if let Some(edge) = edge {
                                *drag_mode.borrow_mut() = Some(DragMode::Resize {
                                    start_secs: worklog.start_time_seconds,
                                    end_secs: worklog.end_time_seconds(),
                                    worklog,
                                    edge,
                                });
                            } else {
                                let card_top_y =
                                    (worklog.start_time_seconds as f64 / 3600.0) * HOUR_HEIGHT;
                                *drag_mode.borrow_mut() = Some(DragMode::Move {
                                    grab_offset_y: start_y - card_top_y,
                                    target_day_idx: card.day_idx,
                                    target_start_secs: worklog.start_time_seconds,
                                    worklog,
                                });
                            }
                            return;
                        }
                        // Clicking a suggestion does not start a drag
                        *drag_mode.borrow_mut() = None;
                        return;
                    }

                    let col_w = (w / d.days.len() as f64).max(1.0);
                    let day_idx = ((start_x / col_w).floor() as usize).min(d.days.len() - 1);
                    let (s, e) = snapped_drag_create_range(start_y, start_y, HOUR_HEIGHT);
                    *drag_mode.borrow_mut() = Some(DragMode::Create {
                        day_idx,
                        anchor_y: start_y,
                        start_secs: s,
                        end_secs: e,
                    });
                });
            }

            {
                let area_ref = area.clone();
                let data = Rc::clone(&data);
                let drag_mode = Rc::clone(&drag_mode);
                let start_xy = Rc::clone(&drag_start_xy);
                let moved = Rc::clone(&drag_moved_enough);
                drag.connect_drag_update(move |_, off_x, off_y| {
                    if off_x.abs() >= 5.0 || off_y.abs() >= 5.0 {
                        *moved.borrow_mut() = true;
                    }
                    if !*moved.borrow() {
                        return;
                    }
                    let (sx, sy) = *start_xy.borrow();
                    let cur_x = sx + off_x;
                    let cur_y = sy + off_y;
                    let w = area_ref.width() as f64;
                    let day_count = data.borrow().days.len().max(1);
                    let mut changed = false;

                    if let Some(mode) = drag_mode.borrow_mut().as_mut() {
                        match mode {
                            DragMode::Create {
                                anchor_y,
                                start_secs,
                                end_secs,
                                ..
                            } => {
                                let (ns, ne) =
                                    snapped_drag_create_range(*anchor_y, cur_y, HOUR_HEIGHT);
                                if ns != *start_secs || ne != *end_secs {
                                    *start_secs = ns;
                                    *end_secs = ne;
                                    changed = true;
                                }
                            }
                            DragMode::Move {
                                worklog,
                                grab_offset_y,
                                target_day_idx,
                                target_start_secs,
                                ..
                            } => {
                                let snap = TempoWeekMath::snap_moved_worklog(
                                    cur_x,
                                    cur_y,
                                    *grab_offset_y,
                                    worklog.time_spent_seconds,
                                    HOUR_HEIGHT,
                                    w,
                                    day_count as i32,
                                );
                                let td = snap.day_index.max(0) as usize;
                                if td != *target_day_idx
                                    || snap.start_time_seconds != *target_start_secs
                                {
                                    *target_day_idx = td;
                                    *target_start_secs = snap.start_time_seconds;
                                    changed = true;
                                }
                            }
                            DragMode::Resize {
                                worklog,
                                edge,
                                start_secs,
                                end_secs,
                                ..
                            } => {
                                let (ns, ne) = snapped_resize_bounds(
                                    *edge,
                                    worklog.start_time_seconds,
                                    worklog.end_time_seconds(),
                                    cur_y,
                                    HOUR_HEIGHT,
                                );
                                if ns != *start_secs || ne != *end_secs {
                                    *start_secs = ns;
                                    *end_secs = ne;
                                    changed = true;
                                }
                            }
                        }
                    }
                    if changed {
                        area_ref.queue_draw();
                    }
                });
            }

            {
                let area_ref = area.clone();
                let data = Rc::clone(&data);
                let drag_mode = Rc::clone(&drag_mode);
                let moved = Rc::clone(&drag_moved_enough);
                let cbs = callbacks.clone();
                drag.connect_drag_end(move |_, _, _| {
                    let was_drag = *moved.borrow();
                    let finished = drag_mode.borrow_mut().take();
                    area_ref.queue_draw();
                    if !was_drag {
                        return;
                    }
                    let Some(mode) = finished else { return };
                    let d = data.borrow();
                    match mode {
                        DragMode::Create {
                            day_idx,
                            start_secs,
                            end_secs,
                            ..
                        } => {
                            if let Some(day) = d.days.get(day_idx) {
                                let dk = day.date_key.clone();
                                drop(d);
                                (cbs.on_create_range)(
                                    dk,
                                    start_secs,
                                    (end_secs - start_secs).max(900),
                                );
                            }
                        }
                        DragMode::Move {
                            worklog,
                            target_day_idx,
                            target_start_secs,
                            ..
                        } => {
                            if let Some(dest) = d.days.get(target_day_idx) {
                                let dest_key = dest.date_key.clone();
                                let did_change = dest_key != worklog.start_date
                                    || target_start_secs != worklog.start_time_seconds;
                                drop(d);
                                if did_change {
                                    (cbs.on_move_worklog)(worklog, dest_key, target_start_secs);
                                }
                            }
                        }
                        DragMode::Resize {
                            worklog,
                            start_secs,
                            end_secs,
                            ..
                        } => {
                            let new_dur = (end_secs - start_secs).max(900);
                            if start_secs != worklog.start_time_seconds
                                || new_dur != worklog.time_spent_seconds
                            {
                                drop(d);
                                (cbs.on_resize_worklog)(worklog, start_secs, new_dur);
                            }
                        }
                    }
                });
            }

            area.add_controller(drag);
        }

        // Click gesture: open Entry Popover on card click, or quick-log 1h on empty space click
        {
            let click = GestureClick::new();
            click.set_button(1);
            let area_ref = area.clone();
            let data = Rc::clone(&data);
            let moved = Rc::clone(&drag_moved_enough);
            let holder = Rc::clone(&popover_holder);
            let cbs = callbacks.clone();
            let win = window.clone();
            click.connect_released(move |_, _, x, y| {
                if *moved.borrow() {
                    return;
                }
                let w = area_ref.width() as f64;
                let d = data.borrow();
                if d.days.is_empty() || w <= 0.0 {
                    return;
                }
                let cards = compute_cards(&d, w);
                if let Some((card, _)) = hit_test_card(&cards, x, y, d.can_log_time) {
                    let rect = gdk::Rectangle::new(
                        card.x as i32,
                        card.y as i32,
                        card.w.max(12.0) as i32,
                        card.h.max(12.0) as i32,
                    );
                    match card.entry {
                        TempoCalendarEntry::Worklog { worklog } => {
                            let key = worklog.display_key();
                            let is_fav = d
                                .favorites
                                .iter()
                                .any(|f| f.eq_ignore_ascii_case(&key));
                            let browse = d
                                .browse_base_url
                                .as_ref()
                                .map(|b| format!("{}/browse/{key}", b.trim_end_matches('/')));
                            let can_edit = d.can_log_time;
                            drop(d);
                            show_worklog_popover(
                                &area_ref,
                                rect,
                                &win,
                                &worklog,
                                browse,
                                is_fav,
                                can_edit,
                                &cbs.popover,
                                &holder,
                            );
                        }
                        TempoCalendarEntry::Suggestion { suggestion } => {
                            let can_log = d.can_log_time;
                            drop(d);
                            show_suggestion_popover(
                                &area_ref,
                                rect,
                                &suggestion,
                                can_log,
                                &cbs.popover,
                                &holder,
                            );
                        }
                    }
                    return;
                }

                // Empty space single click -> open Log Time dialog for 1 hour at clicked slot
                if d.can_log_time {
                    let col_w = (w / d.days.len() as f64).max(1.0);
                    let day_idx = ((x / col_w).floor() as usize).min(d.days.len() - 1);
                    let start = floor_quarter_hour_seconds(y, HOUR_HEIGHT);
                    let dur = (86_400 - start).clamp(900, 3600);
                    if let Some(day) = d.days.get(day_idx) {
                        let dk = day.date_key.clone();
                        drop(d);
                        (cbs.on_create_range)(dk, start, dur);
                    }
                }
            });
            area.add_controller(click);
        }

        // Periodic 60-second tick to keep the current-time red indicator accurate
        {
            let area_weak = area.downgrade();
            glib::timeout_add_seconds_local(60, move || {
                if let Some(a) = area_weak.upgrade() {
                    a.queue_draw();
                    glib::ControlFlow::Continue
                } else {
                    glib::ControlFlow::Break
                }
            });
        }

        Rc::new(Self {
            area,
            data,
            _drag_mode: drag_mode,
            _hover_slot: hover_slot,
            _popover_holder: popover_holder,
        })
    }

    pub fn update(&self, state: &AppState) {
        let days = state
            .tempo_week
            .as_ref()
            .map(|w| w.days.clone())
            .unwrap_or_default();
        let positioned_by_day: Vec<Vec<TempoPositionedEntry>> = days
            .iter()
            .map(|d| state.positioned_tempo_entries(&d.date_key))
            .collect();
        *self.data.borrow_mut() = GridData {
            days,
            positioned_by_day,
            today_key: TempoWeekMath::date_key(Local::now().date_naive()),
            can_log_time: !state.tempo_missing_token || state.is_demo,
            browse_base_url: state.active_config.as_ref().map(|c| c.base_url.clone()),
            favorites: state
                .tempo_favorites
                .iter()
                .map(|f| f.key.clone())
                .collect(),
        };
        self.area.queue_draw();
    }
}

pub fn floor_quarter_hour_seconds(y: f64, hour_height: f64) -> i32 {
    let raw = ((y / hour_height.max(1.0)) * 3600.0).floor() as i32;
    ((raw.max(0) / 900) * 900).clamp(0, 85_500)
}

pub fn ceil_quarter_hour_seconds(y: f64, hour_height: f64) -> i32 {
    let raw = ((y / hour_height.max(1.0)) * 3600.0).ceil() as i32;
    (((raw.max(0) + 899) / 900) * 900).clamp(900, 86_400)
}

pub fn snapped_drag_create_range(start_y: f64, current_y: f64, hour_height: f64) -> (i32, i32) {
    if (current_y - start_y).abs() < 5.0 {
        let start = floor_quarter_hour_seconds(start_y, hour_height);
        let end = (start + 3600).min(86_400).max(start + 900);
        return (start, end);
    }
    let top = start_y.min(current_y);
    let bot = start_y.max(current_y);
    let start = floor_quarter_hour_seconds(top, hour_height);
    let end = ceil_quarter_hour_seconds(bot, hour_height)
        .max(start + 900)
        .min(86_400);
    (start, end)
}

pub fn snapped_resize_bounds(
    edge: ResizeEdge,
    orig_start: i32,
    orig_end: i32,
    pointer_y: f64,
    hour_height: f64,
) -> (i32, i32) {
    match edge {
        ResizeEdge::Bottom => {
            let new_end = ceil_quarter_hour_seconds(pointer_y, hour_height)
                .clamp(orig_start + 900, 86_400);
            (orig_start, new_end)
        }
        ResizeEdge::Top => {
            let new_start = floor_quarter_hour_seconds(pointer_y, hour_height)
                .clamp(0, (orig_end - 900).max(0));
            (new_start, orig_end)
        }
    }
}

fn compute_cards(data: &GridData, width: f64) -> Vec<RenderedCard> {
    let day_count = data.days.len();
    if day_count == 0 || width <= 0.0 {
        return Vec::new();
    }
    let col_w = width / day_count as f64;
    let mut out = Vec::new();
    for (day_idx, items) in data.positioned_by_day.iter().enumerate() {
        let col_x = day_idx as f64 * col_w;
        let pad = 3.0;
        let gap = 3.0;
        let usable = (col_w - pad * 2.0).max(20.0);
        for item in items {
            let cols = item.column_count.max(1) as f64;
            let cw = ((usable - gap * (cols - 1.0)) / cols).max(16.0);
            let x = col_x + pad + item.column_index as f64 * (cw + gap);
            let y = (item.entry.start_time_seconds() as f64 / 3600.0) * HOUR_HEIGHT + 1.0;
            let h = ((item.entry.duration_seconds() as f64 / 3600.0) * HOUR_HEIGHT - 2.0)
                .max(MIN_CARD_HEIGHT_PX);
            out.push(RenderedCard {
                day_idx,
                x,
                y,
                w: cw,
                h,
                entry: item.entry.clone(),
            });
        }
    }
    out
}

fn hit_test_card(
    cards: &[RenderedCard],
    x: f64,
    y: f64,
    can_resize: bool,
) -> Option<(RenderedCard, Option<ResizeEdge>)> {
    for card in cards.iter().rev() {
        if x >= card.x && x <= card.x + card.w && y >= card.y && y <= card.y + card.h {
            let edge = if can_resize && matches!(card.entry, TempoCalendarEntry::Worklog { .. }) {
                if (y - card.y) <= RESIZE_EDGE_PX {
                    Some(ResizeEdge::Top)
                } else if (card.y + card.h - y) <= RESIZE_EDGE_PX {
                    Some(ResizeEdge::Bottom)
                } else {
                    None
                }
            } else {
                None
            };
            return Some((card.clone(), edge));
        }
    }
    None
}

fn draw_calendar_grid(
    widget: &DrawingArea,
    cr: &cairo::Context,
    width: f64,
    height: f64,
    data: &GridData,
    drag_mode: Option<&DragMode>,
    hover_slot: Option<(usize, i32)>,
) {
    let day_count = data.days.len().max(1);
    let col_w = width / day_count as f64;
    let fg = widget.color();
    let (fr, fg_c, fb) = (fg.red() as f64, fg.green() as f64, fg.blue() as f64);

    // 1. Day background tints
    for (idx, day) in data.days.iter().enumerate() {
        let x = idx as f64 * col_w;
        let is_drop_target = matches!(
            drag_mode,
            Some(DragMode::Move { target_day_idx, .. }) if *target_day_idx == idx
        );
        if is_drop_target {
            cr.set_source_rgba(0.21, 0.52, 0.89, 0.11);
            cr.rectangle(x, 0.0, col_w, height);
            let _ = cr.fill();
        } else if day.date_key == data.today_key {
            cr.set_source_rgba(0.21, 0.52, 0.89, 0.045);
            cr.rectangle(x, 0.0, col_w, height);
            let _ = cr.fill();
        } else if day.is_non_working_day() {
            cr.set_source_rgba(fr, fg_c, fb, 0.03);
            cr.rectangle(x, 0.0, col_w, height);
            let _ = cr.fill();
        }
    }

    // 2. Hour & half-hour gridlines
    cr.set_line_width(1.0);
    for h in 0..24 {
        let y = h as f64 * HOUR_HEIGHT + 0.5;
        cr.set_source_rgba(fr, fg_c, fb, 0.11);
        cr.move_to(0.0, y);
        cr.line_to(width, y);
        let _ = cr.stroke();

        let half_y = y + HOUR_HEIGHT * 0.5;
        cr.set_source_rgba(fr, fg_c, fb, 0.05);
        cr.set_dash(&[3.0, 3.0], 0.0);
        cr.move_to(0.0, half_y);
        cr.line_to(width, half_y);
        let _ = cr.stroke();
        cr.set_dash(&[], 0.0);
    }

    // Vertical day dividers
    cr.set_source_rgba(fr, fg_c, fb, 0.12);
    for idx in 0..day_count {
        let x = (idx as f64 * col_w).round() + 0.5;
        cr.move_to(x, 0.0);
        cr.line_to(x, height);
    }
    let _ = cr.stroke();

    // 3. Hover empty-slot highlight
    if drag_mode.is_none() {
        if let Some((day_idx, start_secs)) = hover_slot {
            let x = day_idx as f64 * col_w + 3.0;
            let y = (start_secs as f64 / 3600.0) * HOUR_HEIGHT;
            let h = HOUR_HEIGHT * 0.25;
            cr.set_source_rgba(0.21, 0.52, 0.89, 0.10);
            rounded_rect(cr, x, y, (col_w - 6.0).max(10.0), h, 4.0);
            let _ = cr.fill();
        }
    }

    // 4. Worklog & Suggestion cards
    let moving_id = match drag_mode {
        Some(DragMode::Move { worklog, .. }) => Some(worklog.id),
        _ => None,
    };
    let resizing_state = match drag_mode {
        Some(DragMode::Resize {
            worklog,
            start_secs,
            end_secs,
            ..
        }) => Some((worklog.id, *start_secs, *end_secs)),
        _ => None,
    };

    let cards = compute_cards(data, width);
    let pango_ctx = widget.pango_context();

    for card in &cards {
        let (mut y, mut h) = (card.y, card.h);
        let mut live_range: Option<String> = None;
        let mut dimmed = false;

        if let TempoCalendarEntry::Worklog { worklog } = &card.entry {
            if moving_id == Some(worklog.id) {
                dimmed = true;
            }
            if let Some((rid, rs, re)) = resizing_state {
                if rid == worklog.id {
                    y = (rs as f64 / 3600.0) * HOUR_HEIGHT + 1.0;
                    h = (((re - rs) as f64 / 3600.0) * HOUR_HEIGHT - 2.0).max(MIN_CARD_HEIGHT_PX);
                    live_range = Some(format!(
                        "{} – {} ({})",
                        TempoDurationFormatter::format_clock(rs),
                        TempoDurationFormatter::format_clock(re),
                        TempoDurationFormatter::format(re - rs)
                    ));
                }
            }
        }

        match &card.entry {
            TempoCalendarEntry::Worklog { worklog } => {
                draw_worklog_card(
                    cr,
                    &pango_ctx,
                    card.x,
                    y,
                    card.w,
                    h,
                    worklog,
                    live_range.as_deref(),
                    dimmed,
                    (fr, fg_c, fb),
                );
            }
            TempoCalendarEntry::Suggestion { suggestion } => {
                draw_suggestion_card(
                    cr,
                    &pango_ctx,
                    card.x,
                    y,
                    card.w,
                    h,
                    suggestion,
                    (fr, fg_c, fb),
                );
            }
        }
    }

    // 5. Current-time red line on today's column
    if let Some(today_idx) = data.days.iter().position(|d| d.date_key == data.today_key) {
        let now = Local::now();
        let secs = now.num_seconds_from_midnight() as f64;
        let y = (secs / 3600.0) * HOUR_HEIGHT;
        let x0 = today_idx as f64 * col_w;
        cr.set_source_rgba(0.90, 0.25, 0.25, 0.95);
        cr.arc(x0 + 4.0, y, 3.5, 0.0, std::f64::consts::TAU);
        let _ = cr.fill();
        cr.set_line_width(1.5);
        cr.move_to(x0 + 4.0, y);
        cr.line_to(x0 + col_w, y);
        let _ = cr.stroke();
    }

    // 6. Drag-Create selection box or Cross-Day Move ghost card
    if let Some(mode) = drag_mode {
        match mode {
            DragMode::Create {
                day_idx,
                start_secs,
                end_secs,
                ..
            } => {
                let x = *day_idx as f64 * col_w + 3.0;
                let w = (col_w - 6.0).max(16.0);
                let y = (*start_secs as f64 / 3600.0) * HOUR_HEIGHT;
                let h = (((*end_secs - *start_secs) as f64 / 3600.0) * HOUR_HEIGHT)
                    .max(MIN_CARD_HEIGHT_PX);
                cr.set_source_rgba(0.21, 0.52, 0.89, 0.20);
                rounded_rect(cr, x, y, w, h, 5.0);
                let _ = cr.fill_preserve();
                cr.set_source_rgba(0.21, 0.52, 0.89, 0.95);
                cr.set_line_width(1.5);
                let _ = cr.stroke();

                let label = format!(
                    "{} – {} ({})",
                    TempoDurationFormatter::format_clock(*start_secs),
                    TempoDurationFormatter::format_clock(*end_secs),
                    TempoDurationFormatter::format(*end_secs - *start_secs)
                );
                draw_pango_text(
                    cr,
                    &pango_ctx,
                    &label,
                    x + 6.0,
                    y + 4.0,
                    (w - 12.0).max(10.0),
                    9.5,
                    true,
                    (0.21, 0.52, 0.89, 1.0),
                );
            }
            DragMode::Move {
                worklog,
                target_day_idx,
                target_start_secs,
                ..
            } => {
                let x = *target_day_idx as f64 * col_w + 3.0;
                let w = (col_w - 6.0).max(16.0);
                let y = (*target_start_secs as f64 / 3600.0) * HOUR_HEIGHT + 1.0;
                let h = ((worklog.time_spent_seconds as f64 / 3600.0) * HOUR_HEIGHT - 2.0)
                    .max(MIN_CARD_HEIGHT_PX);
                let end = (*target_start_secs + worklog.time_spent_seconds).min(86_400);
                let badge = format!(
                    "{} – {} ({})",
                    TempoDurationFormatter::format_clock(*target_start_secs),
                    TempoDurationFormatter::format_clock(end),
                    TempoDurationFormatter::format(worklog.time_spent_seconds)
                );

                cr.set_source_rgba(0.21, 0.52, 0.89, 0.25);
                rounded_rect(cr, x, y, w, h, 5.0);
                let _ = cr.fill_preserve();
                cr.set_source_rgba(0.21, 0.52, 0.89, 1.0);
                cr.set_line_width(2.0);
                let _ = cr.stroke();

                draw_pango_text(
                    cr,
                    &pango_ctx,
                    &badge,
                    x + 6.0,
                    y + 3.0,
                    (w - 12.0).max(10.0),
                    9.0,
                    true,
                    (fr, fg_c, fb, 1.0),
                );
                if h >= 36.0 {
                    draw_pango_text(
                        cr,
                        &pango_ctx,
                        &worklog.display_title(),
                        x + 6.0,
                        y + 18.0,
                        (w - 12.0).max(10.0),
                        9.5,
                        false,
                        (fr, fg_c, fb, 0.9),
                    );
                }
            }
            DragMode::Resize { .. } => {}
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_worklog_card(
    cr: &cairo::Context,
    pango_ctx: &pango::Context,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    worklog: &TempoWorklog,
    live_range: Option<&str>,
    dimmed: bool,
    fg: (f64, f64, f64),
) {
    let alpha = if dimmed { 0.32 } else { 1.0 };

    // Card fill
    cr.set_source_rgba(0.21, 0.52, 0.89, 0.16 * alpha);
    rounded_rect(cr, x, y, w, h, 5.0);
    let _ = cr.fill_preserve();

    // Border
    cr.set_source_rgba(0.21, 0.52, 0.89, 0.65 * alpha);
    cr.set_line_width(if live_range.is_some() { 1.8 } else { 1.0 });
    let _ = cr.stroke();

    // Left accent strip
    cr.set_source_rgba(0.21, 0.52, 0.89, 0.95 * alpha);
    rounded_rect(cr, x, y, 3.5, h, 2.0);
    let _ = cr.fill();

    let header = match live_range {
        Some(r) => r.to_string(),
        None => format!(
            "{} · {}",
            worklog.display_key(),
            TempoDurationFormatter::format(worklog.time_spent_seconds)
        ),
    };
    draw_pango_text(
        cr,
        pango_ctx,
        &header,
        x + 7.0,
        y + 3.0,
        (w - 11.0).max(8.0),
        9.0,
        true,
        (fg.0, fg.1, fg.2, 0.95 * alpha),
    );

    if h >= 36.0 {
        draw_pango_text(
            cr,
            pango_ctx,
            &worklog.display_title(),
            x + 7.0,
            y + 18.0,
            (w - 11.0).max(8.0),
            9.5,
            false,
            (fg.0, fg.1, fg.2, 0.85 * alpha),
        );
    }

    if h >= 54.0 {
        if let Some(desc) = worklog.description.as_deref().filter(|s| !s.is_empty()) {
            draw_pango_text(
                cr,
                pango_ctx,
                desc,
                x + 7.0,
                y + 34.0,
                (w - 11.0).max(8.0),
                8.5,
                false,
                (fg.0, fg.1, fg.2, 0.65 * alpha),
            );
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_suggestion_card(
    cr: &cairo::Context,
    pango_ctx: &pango::Context,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    suggestion: &TempoSuggestion,
    fg: (f64, f64, f64),
) {
    let (r, g, b) = if suggestion.is_calendar_event() {
        (0.88, 0.25, 0.24) // Calendar red
    } else {
        (0.22, 0.56, 0.96) // Jira blue
    };

    cr.set_source_rgba(r, g, b, 0.09);
    rounded_rect(cr, x, y, w, h, 5.0);
    let _ = cr.fill_preserve();

    cr.set_source_rgba(r, g, b, 0.68);
    cr.set_line_width(1.1);
    cr.set_dash(&[4.0, 3.0], 0.0);
    let _ = cr.stroke();
    cr.set_dash(&[], 0.0);

    let prefix = if suggestion.is_calendar_event() {
        "📅"
    } else {
        "◆"
    };
    let head = if suggestion.has_linked_issue() {
        format!(
            "{prefix} {} · {}",
            suggestion.issue.key,
            TempoDurationFormatter::format(suggestion.duration_seconds)
        )
    } else {
        format!(
            "{prefix} {}",
            TempoDurationFormatter::format(suggestion.duration_seconds)
        )
    };
    draw_pango_text(
        cr,
        pango_ctx,
        &head,
        x + 6.0,
        y + 3.0,
        (w - 10.0).max(8.0),
        8.8,
        true,
        (r, g, b, 0.95),
    );
    if h >= 36.0 {
        draw_pango_text(
            cr,
            pango_ctx,
            suggestion.display_title(),
            x + 6.0,
            y + 18.0,
            (w - 10.0).max(8.0),
            9.0,
            false,
            (fg.0, fg.1, fg.2, 0.85),
        );
    }
}

fn rounded_rect(cr: &cairo::Context, x: f64, y: f64, w: f64, h: f64, radius: f64) {
    let r = radius.min(w * 0.5).min(h * 0.5);
    let pi = std::f64::consts::PI;
    cr.new_sub_path();
    cr.arc(x + w - r, y + r, r, -pi / 2.0, 0.0);
    cr.arc(x + w - r, y + h - r, r, 0.0, pi / 2.0);
    cr.arc(x + r, y + h - r, r, pi / 2.0, pi);
    cr.arc(x + r, y + r, r, pi, 3.0 * pi / 2.0);
    cr.close_path();
}

#[allow(clippy::too_many_arguments)]
fn draw_pango_text(
    cr: &cairo::Context,
    ctx: &pango::Context,
    text: &str,
    x: f64,
    y: f64,
    max_width: f64,
    pt_size: f64,
    bold: bool,
    rgba: (f64, f64, f64, f64),
) {
    let layout = pango::Layout::new(ctx);
    let mut font = pango::FontDescription::new();
    font.set_size((pt_size * pango::SCALE as f64) as i32);
    font.set_weight(if bold {
        pango::Weight::Semibold
    } else {
        pango::Weight::Normal
    });
    layout.set_font_description(Some(&font));
    layout.set_width((max_width * pango::SCALE as f64) as i32);
    layout.set_ellipsize(pango::EllipsizeMode::End);
    layout.set_single_paragraph_mode(true);
    layout.set_text(text);

    cr.save().ok();
    cr.set_source_rgba(rgba.0, rgba.1, rgba.2, rgba.3);
    cr.move_to(x, y);
    pangocairo::functions::show_layout(cr, &layout);
    cr.restore().ok();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quarter_hour_snapping_drag_create_and_resize() {
        // Click at 09:05 -> defaults to 09:00..10:00
        let y_905 = (9.0 + 5.0 / 60.0) * HOUR_HEIGHT;
        assert_eq!(
            snapped_drag_create_range(y_905, y_905 + 2.0, HOUR_HEIGHT),
            (9 * 3600, 10 * 3600)
        );

        // Drag from 09:10 to 10:35 -> 09:00..10:45
        let y_910 = (9.0 + 10.0 / 60.0) * HOUR_HEIGHT;
        let y_1035 = (10.0 + 35.0 / 60.0) * HOUR_HEIGHT;
        assert_eq!(
            snapped_drag_create_range(y_910, y_1035, HOUR_HEIGHT),
            (9 * 3600, 10 * 3600 + 2700)
        );

        // Resize bottom from 09:00..10:00 up to 09:05 -> clamped to min 15m (09:00..09:15)
        assert_eq!(
            snapped_resize_bounds(ResizeEdge::Bottom, 9 * 3600, 10 * 3600, y_905, HOUR_HEIGHT),
            (9 * 3600, 9 * 3600 + 900)
        );

        // Resize top from 09:00..10:00 down to 10:15 -> clamped to 09:45..10:00
        let y_1015 = 10.25 * HOUR_HEIGHT;
        assert_eq!(
            snapped_resize_bounds(ResizeEdge::Top, 9 * 3600, 10 * 3600, y_1015, HOUR_HEIGHT),
            (9 * 3600 + 2700, 10 * 3600)
        );
    }
}
