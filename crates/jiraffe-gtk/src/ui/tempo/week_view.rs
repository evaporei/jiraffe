use std::cell::RefCell;
use std::rc::Rc;

use adw::prelude::*;
use chrono::{Datelike, Local, NaiveDate};
use gtk4::glib;
use gtk4::{
    Align, Box as GtkBox, Button, Label, Orientation, PolicyType, ProgressBar, ScrolledWindow,
    ToggleButton,
};

use jiraffe_core::models::{
    TempoDurationFormatter, TempoIssueSummary, TempoSuggestion, TempoWeekMath, TempoWorklog,
};

use crate::runtime::AppRuntime;
use crate::state::AppState;
use crate::ui::icons::{build_avatar_widget, open_external_url, AvatarCache};
use crate::ui::tempo::calendar_grid::{
    CalendarGridCallbacks, TempoCalendarGrid, HOUR_HEIGHT, TOTAL_GRID_HEIGHT,
};
use crate::ui::tempo::entry_popover::EntryPopoverCallbacks;

const TIME_GUTTER_WIDTH: i32 = 56;

#[derive(Clone)]
pub struct TempoWeekCallbacks {
    pub on_refresh: Rc<dyn Fn()>,
    pub on_prev_week: Rc<dyn Fn()>,
    pub on_next_week: Rc<dyn Fn()>,
    pub on_today: Rc<dyn Fn()>,
    pub on_toggle_suggestions: Rc<dyn Fn(bool)>,
    pub on_open_settings: Rc<dyn Fn()>,
    pub on_log_time_for_day: Rc<dyn Fn(String, i32, i32)>,
    pub on_open_ticket: Rc<dyn Fn(TempoIssueSummary)>,
    pub on_toggle_favorite: Rc<dyn Fn(TempoIssueSummary)>,
    pub on_copy_worklog: Rc<dyn Fn(TempoWorklog)>,
    pub on_edit_worklog: Rc<dyn Fn(TempoWorklog)>,
    pub on_delete_worklog: Rc<dyn Fn(TempoWorklog)>,
    pub on_log_suggestion: Rc<dyn Fn(TempoSuggestion)>,
    pub on_move_worklog: Rc<dyn Fn(TempoWorklog, String, i32)>,
    pub on_resize_worklog: Rc<dyn Fn(TempoWorklog, i32, i32)>,
}

pub struct TempoWeekView {
    pub root: adw::ToolbarView,
    title_widget: adw::WindowTitle,
    refresh_btn: Button,
    open_web_btn: Button,
    user_slot: GtkBox,
    week_range_lbl: Label,
    today_btn: Button,
    suggestions_btn: ToggleButton,
    log_time_btn: Button,
    loading_spinner: adw::Spinner,
    week_summary_lbl: Label,
    week_progress: ProgressBar,
    missing_token_banner: adw::Banner,
    error_banner: adw::Banner,
    day_header_strip: GtkBox,
    scroller: ScrolledWindow,
    grid: Rc<TempoCalendarGrid>,
    runtime: AppRuntime,
    avatars: Rc<RefCell<AvatarCache>>,
    callbacks: TempoWeekCallbacks,
    tempo_web_url: Rc<RefCell<Option<String>>>,
    current_default_day: Rc<RefCell<String>>,
    suppress_suggestions_signal: Rc<RefCell<bool>>,
    has_auto_scrolled: Rc<RefCell<bool>>,
}

impl TempoWeekView {
    pub fn new(
        window: adw::ApplicationWindow,
        runtime: AppRuntime,
        avatars: Rc<RefCell<AvatarCache>>,
        callbacks: TempoWeekCallbacks,
    ) -> Rc<Self> {
        let header = adw::HeaderBar::new();
        let title_widget = adw::WindowTitle::new("Tempo", "");
        header.set_title_widget(Some(&title_widget));

        let tempo_web_url: Rc<RefCell<Option<String>>> = Rc::new(RefCell::new(None));

        let open_web_btn = Button::from_icon_name("adw-external-link-symbolic");
        open_web_btn.set_tooltip_text(Some("Open Tempo My Work in browser"));
        {
            let url_ref = Rc::clone(&tempo_web_url);
            let win = window.clone();
            open_web_btn.connect_clicked(move |_| {
                if let Some(url) = url_ref.borrow().clone() {
                    open_external_url(Some(&win), &url, false);
                }
            });
        }

        let refresh_btn = Button::from_icon_name("view-refresh-symbolic");
        refresh_btn.set_tooltip_text(Some("Refresh Tempo week (Ctrl+R)"));
        {
            let cb = Rc::clone(&callbacks.on_refresh);
            refresh_btn.connect_clicked(move |_| cb());
        }

        header.pack_end(&refresh_btn);
        header.pack_end(&open_web_btn);

        // Top control bar
        let controls = GtkBox::new(Orientation::Horizontal, 10);
        controls.add_css_class("tempo-header-bar");

        let user_slot = GtkBox::new(Orientation::Horizontal, 8);
        controls.append(&user_slot);

        let nav_box = GtkBox::new(Orientation::Horizontal, 4);
        let prev_btn = Button::from_icon_name("go-previous-symbolic");
        prev_btn.set_tooltip_text(Some("Previous week"));
        {
            let cb = Rc::clone(&callbacks.on_prev_week);
            prev_btn.connect_clicked(move |_| cb());
        }

        let week_range_lbl = Label::new(None);
        week_range_lbl.add_css_class("heading");
        week_range_lbl.set_margin_start(4);
        week_range_lbl.set_margin_end(4);

        let next_btn = Button::from_icon_name("go-next-symbolic");
        next_btn.set_tooltip_text(Some("Next week"));
        {
            let cb = Rc::clone(&callbacks.on_next_week);
            next_btn.connect_clicked(move |_| cb());
        }

        let today_btn = Button::with_label("Today");
        {
            let cb = Rc::clone(&callbacks.on_today);
            today_btn.connect_clicked(move |_| cb());
        }

        nav_box.append(&prev_btn);
        nav_box.append(&week_range_lbl);
        nav_box.append(&next_btn);
        nav_box.append(&today_btn);
        controls.append(&nav_box);

        let suggestions_btn = ToggleButton::with_label("◆ Suggestions");
        suggestions_btn.set_active(true);
        suggestions_btn.set_tooltip_text(Some("Toggle Jira Activity & Calendar suggestions"));
        controls.append(&suggestions_btn);

        let log_time_btn = Button::with_label("+ Log Time");
        log_time_btn.add_css_class("suggested-action");
        log_time_btn.set_tooltip_text(Some("Log time (or click & drag on any day column)"));
        controls.append(&log_time_btn);

        let spacer = GtkBox::new(Orientation::Horizontal, 0);
        spacer.set_hexpand(true);
        controls.append(&spacer);

        let loading_spinner = adw::Spinner::new();
        loading_spinner.set_visible(false);
        controls.append(&loading_spinner);

        let summary_box = GtkBox::new(Orientation::Vertical, 3);
        let week_summary_lbl = Label::new(Some("Week: 0h of 40h"));
        week_summary_lbl.add_css_class("dim-subtitle");
        week_summary_lbl.set_halign(Align::End);
        let week_progress = ProgressBar::new();
        week_progress.set_size_request(120, 4);
        summary_box.append(&week_summary_lbl);
        summary_box.append(&week_progress);
        controls.append(&summary_box);

        // Banners
        let missing_token_banner = adw::Banner::new(
            "Tempo API token required — configure TEMPO_API_TOKEN in Settings or .env.",
        );
        missing_token_banner.set_button_label(Some("Open Settings…"));
        missing_token_banner.set_revealed(false);
        {
            let cb = Rc::clone(&callbacks.on_open_settings);
            missing_token_banner.connect_button_clicked(move |_| cb());
        }

        let error_banner = adw::Banner::new("");
        error_banner.set_button_label(Some("Retry"));
        error_banner.set_revealed(false);
        {
            let cb = Rc::clone(&callbacks.on_refresh);
            error_banner.connect_button_clicked(move |_| cb());
        }

        // Sticky 7-day header strip
        let day_header_strip = GtkBox::new(Orientation::Horizontal, 0);
        day_header_strip.add_css_class("tempo-day-strip");

        // Scrollable 24-hour calendar (left time gutter + DrawingArea grid)
        let scroll_content = GtkBox::new(Orientation::Horizontal, 0);

        let gutter = GtkBox::new(Orientation::Vertical, 0);
        gutter.set_size_request(TIME_GUTTER_WIDTH, TOTAL_GRID_HEIGHT as i32);
        for hour in 0..24 {
            let slot = GtkBox::new(Orientation::Vertical, 0);
            slot.set_size_request(TIME_GUTTER_WIDTH, HOUR_HEIGHT as i32);
            let lbl = Label::new(Some(&format!("{hour:02}:00")));
            lbl.add_css_class("dim-subtitle");
            lbl.set_halign(Align::End);
            lbl.set_margin_end(8);
            lbl.set_margin_top(2);
            slot.append(&lbl);
            gutter.append(&slot);
        }
        scroll_content.append(&gutter);

        let grid_cbs = CalendarGridCallbacks {
            on_create_range: Rc::clone(&callbacks.on_log_time_for_day),
            on_move_worklog: Rc::clone(&callbacks.on_move_worklog),
            on_resize_worklog: Rc::clone(&callbacks.on_resize_worklog),
            popover: EntryPopoverCallbacks {
                on_open_ticket: Rc::clone(&callbacks.on_open_ticket),
                on_toggle_favorite: Rc::clone(&callbacks.on_toggle_favorite),
                on_copy_worklog: Rc::clone(&callbacks.on_copy_worklog),
                on_edit_worklog: Rc::clone(&callbacks.on_edit_worklog),
                on_delete_worklog: Rc::clone(&callbacks.on_delete_worklog),
                on_log_suggestion: Rc::clone(&callbacks.on_log_suggestion),
            },
        };
        let grid = TempoCalendarGrid::new(window, grid_cbs);
        scroll_content.append(&grid.area);

        let scroller = ScrolledWindow::builder()
            .hscrollbar_policy(PolicyType::Never)
            .vscrollbar_policy(PolicyType::Automatic)
            .vexpand(true)
            .child(&scroll_content)
            .build();

        let main_box = GtkBox::new(Orientation::Vertical, 0);
        main_box.append(&controls);
        main_box.append(&missing_token_banner);
        main_box.append(&error_banner);
        main_box.append(&day_header_strip);
        main_box.append(&scroller);

        let root = adw::ToolbarView::new();
        root.add_top_bar(&header);
        root.set_content(Some(&main_box));

        let suppress_suggestions_signal = Rc::new(RefCell::new(false));
        {
            let sup = Rc::clone(&suppress_suggestions_signal);
            let cb = Rc::clone(&callbacks.on_toggle_suggestions);
            suggestions_btn.connect_toggled(move |b| {
                if *sup.borrow() {
                    return;
                }
                cb(b.is_active());
            });
        }

        let current_default_day: Rc<RefCell<String>> =
            Rc::new(RefCell::new(TempoWeekMath::date_key(Local::now().date_naive())));
        {
            let cb = Rc::clone(&callbacks.on_log_time_for_day);
            let def_day = Rc::clone(&current_default_day);
            log_time_btn.connect_clicked(move |_| {
                cb(def_day.borrow().clone(), 9 * 3600, 3600);
            });
        }

        Rc::new(Self {
            root,
            title_widget,
            refresh_btn,
            open_web_btn,
            user_slot,
            week_range_lbl,
            today_btn,
            suggestions_btn,
            log_time_btn,
            loading_spinner,
            week_summary_lbl,
            week_progress,
            missing_token_banner,
            error_banner,
            day_header_strip,
            scroller,
            grid,
            runtime,
            avatars,
            callbacks,
            tempo_web_url,
            current_default_day,
            suppress_suggestions_signal,
            has_auto_scrolled: Rc::new(RefCell::new(false)),
        })
    }

    pub fn refresh(&self, state: &AppState) {
        let today_key_now = TempoWeekMath::date_key(Local::now().date_naive());
        let dates_now = TempoWeekMath::week_dates(state.tempo_monday);
        let default_dk = if dates_now
            .iter()
            .any(|&d| TempoWeekMath::date_key(d) == today_key_now)
        {
            today_key_now
        } else {
            TempoWeekMath::date_key(dates_now[0])
        };
        *self.current_default_day.borrow_mut() = default_dk;
        let range = TempoWeekMath::week_range_label(state.tempo_monday);
        self.title_widget.set_subtitle(&range);
        self.week_range_lbl.set_text(&range);

        let web_url = state.active_config.as_ref().and_then(|c| c.tempo_web_url());
        self.open_web_btn.set_sensitive(web_url.is_some());
        *self.tempo_web_url.borrow_mut() = web_url;

        let current_monday = TempoWeekMath::monday_of(Local::now().date_naive());
        self.today_btn
            .set_sensitive(state.tempo_monday != current_monday || state.tempo_week.is_none());

        self.refresh_btn.set_sensitive(!state.tempo_loading);
        self.loading_spinner.set_visible(state.tempo_loading);

        let can_log = !state.tempo_missing_token || state.is_demo;
        self.log_time_btn.set_sensitive(can_log);
        self.missing_token_banner.set_revealed(!can_log);
        if let Some(err) = &state.tempo_error {
            self.error_banner.set_title(err);
            self.error_banner.set_revealed(can_log);
        } else {
            self.error_banner.set_revealed(false);
        }

        // Suggestions toggle chip
        let total_suggested: i32 = state
            .tempo_week
            .as_ref()
            .map(|w| w.days.iter().map(|d| d.suggested_seconds()).sum())
            .unwrap_or(0);
        let sug_label = if total_suggested > 0 {
            format!(
                "◆ Suggestions ({})",
                TempoDurationFormatter::format(total_suggested)
            )
        } else {
            "◆ Suggestions".into()
        };
        if self.suggestions_btn.is_active() != state.tempo_show_suggestions {
            *self.suppress_suggestions_signal.borrow_mut() = true;
            self.suggestions_btn.set_active(state.tempo_show_suggestions);
            *self.suppress_suggestions_signal.borrow_mut() = false;
        }
        self.suggestions_btn.set_label(&sug_label);

        // User chip
        while let Some(c) = self.user_slot.first_child() {
            self.user_slot.remove(&c);
        }
        if let Some(user) = state
            .tempo_week
            .as_ref()
            .map(|w| &w.user)
            .or(state.current_user.as_ref())
        {
            self.user_slot.append(&build_avatar_widget(
                Some(user),
                24,
                &self.runtime,
                &self.avatars,
            ));
            let u_lbl = Label::new(Some(&user.display_name));
            u_lbl.add_css_class("heading");
            self.user_slot.append(&u_lbl);
        }

        // Week summary pill
        let logged = state
            .tempo_week
            .as_ref()
            .map(|w| w.total_logged_seconds())
            .unwrap_or(0);
        let required = state
            .tempo_week
            .as_ref()
            .map(|w| w.total_required_seconds())
            .unwrap_or(40 * 3600);
        self.week_summary_lbl.set_text(&format!(
            "Week: {} of {}",
            TempoDurationFormatter::format(logged),
            TempoDurationFormatter::format(required)
        ));
        let frac = if required > 0 {
            (logged as f64 / required as f64).clamp(0.0, 1.0)
        } else if logged > 0 {
            1.0
        } else {
            0.0
        };
        self.week_progress.set_fraction(frac);

        // Sticky 7-day header strip
        while let Some(c) = self.day_header_strip.first_child() {
            self.day_header_strip.remove(&c);
        }
        let gutter_spacer = GtkBox::new(Orientation::Horizontal, 0);
        gutter_spacer.set_size_request(TIME_GUTTER_WIDTH, 1);
        self.day_header_strip.append(&gutter_spacer);

        let days_row = GtkBox::new(Orientation::Horizontal, 0);
        days_row.set_homogeneous(true);
        days_row.set_hexpand(true);

        let today_key = TempoWeekMath::date_key(Local::now().date_naive());
        let dates = TempoWeekMath::week_dates(state.tempo_monday);
        let any_suggestions = state.tempo_show_suggestions && total_suggested > 0;

        for date in dates {
            let dk = TempoWeekMath::date_key(date);
            let col_data = state
                .tempo_week
                .as_ref()
                .and_then(|w| w.days.iter().find(|d| d.date_key == dk));
            let day_logged = col_data.map(|d| d.logged_seconds()).unwrap_or(0);
            let day_req = col_data
                .map(|d| d.required_seconds)
                .unwrap_or_else(|| TempoWeekMath::default_required_seconds(date));
            let day_sug = col_data.map(|d| d.suggested_seconds()).unwrap_or(0);
            let is_today = dk == today_key;

            let cell = GtkBox::new(Orientation::Vertical, 4);
            cell.set_margin_top(6);
            cell.set_margin_bottom(4);
            cell.set_margin_start(6);
            cell.set_margin_end(6);

            let top = GtkBox::new(Orientation::Horizontal, 4);
            let wd = Label::new(Some(&weekday_short(date)));
            wd.add_css_class("heading");
            let dn = Label::new(Some(&date.day().to_string()));
            if is_today {
                dn.add_css_class("tempo-day-today-pill");
            } else {
                dn.add_css_class("dim-subtitle");
            }
            top.append(&wd);
            top.append(&dn);

            let sp = GtkBox::new(Orientation::Horizontal, 0);
            sp.set_hexpand(true);
            top.append(&sp);

            let tot = Label::new(Some(&format!(
                "{}/{}",
                TempoDurationFormatter::format(day_logged),
                TempoDurationFormatter::format(day_req)
            )));
            tot.add_css_class("dim-subtitle");
            top.append(&tot);

            let add_btn = Button::from_icon_name("list-add-symbolic");
            add_btn.add_css_class("flat");
            add_btn.set_sensitive(can_log);
            add_btn.set_tooltip_text(Some(&format!("Log time on {dk}")));
            {
                let cb = Rc::clone(&self.callbacks.on_log_time_for_day);
                let dk_c = dk.clone();
                let next_start = col_data
                    .and_then(|d| d.worklogs.iter().map(|w| w.end_time_seconds()).max())
                    .filter(|&e| e < 23 * 3600)
                    .map(|e| (e / 900) * 900)
                    .unwrap_or(9 * 3600);
                add_btn.connect_clicked(move |_| cb(dk_c.clone(), next_start, 3600));
            }
            top.append(&add_btn);
            cell.append(&top);

            let pb = ProgressBar::new();
            let day_frac = if day_req > 0 {
                (day_logged as f64 / day_req as f64).clamp(0.0, 1.0)
            } else if day_logged > 0 {
                1.0
            } else {
                0.0
            };
            pb.set_fraction(day_frac);
            cell.append(&pb);

            if any_suggestions {
                let s_lbl = Label::new(Some(&if day_sug > 0 {
                    format!("◆ {}", TempoDurationFormatter::format(day_sug))
                } else {
                    " ".into()
                }));
                s_lbl.add_css_class("dim-subtitle");
                cell.append(&s_lbl);
            }

            days_row.append(&cell);
        }
        self.day_header_strip.append(&days_row);

        // Update Cairo calendar grid
        self.grid.update(state);

        // Auto-scroll to 07:00 (or earliest entry) once
        if !*self.has_auto_scrolled.borrow() && state.tempo_week.is_some() {
            *self.has_auto_scrolled.borrow_mut() = true;
            let earliest_hour = state
                .tempo_week
                .as_ref()
                .and_then(|w| {
                    w.days
                        .iter()
                        .flat_map(|d| d.worklogs.iter().map(|wl| wl.start_time_seconds / 3600))
                        .min()
                })
                .filter(|&h| h < 7)
                .unwrap_or(7);
            let sc = self.scroller.clone();
            glib::idle_add_local_once(move || {
                sc.vadjustment()
                    .set_value(earliest_hour as f64 * HOUR_HEIGHT);
            });
        }
    }
}

fn weekday_short(date: NaiveDate) -> String {
    date.format("%a").to_string()
}
