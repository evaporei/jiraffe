mod app;
mod service;
mod state;
mod theme;
mod utils;
mod views;

use gpui_kit::component::TitleBar;
use gpui_kit::{
    AppContext as _, Bounds, KeyBinding, TaskExt as _, WindowBounds, WindowOptions, px, size,
};

use crate::app::{
    CloseActiveTab, CopyActiveLink, DismissOverlay, JiraffeApp, NavigateBack, NavigateForward,
    OpenQuickOpen, OpenSettings, RefreshActive, ToggleFind, ToggleSidebar,
};
use crate::service::AppService;

fn run_demo_smoke() -> Result<(), String> {
    let svc = AppService::new(true).map_err(|e| e.to_string())?;
    svc.block_on(|core| async move {
        let board = core
            .fetch_board_snapshot()
            .await
            .map_err(|e| e.to_string())?;
        if board.sections.is_empty() {
            return Err("Demo board had no sections".into());
        }
        let detail = core
            .fetch_ticket_detail("JRF-404".into(), None)
            .await
            .map_err(|e| e.to_string())?;
        if detail.key != "JRF-404" {
            return Err(format!("Unexpected ticket key {}", detail.key));
        }
        let transitions = core
            .fetch_transitions("JRF-404".into())
            .await
            .map_err(|e| e.to_string())?;
        if transitions.is_empty() {
            return Err("Expected demo transitions".into());
        }
        let monday = jiraffe_core::models::TempoWeekMath::monday_of(
            chrono::Local::now().date_naive(),
        );
        let week = core
            .fetch_tempo_week(monday, Vec::new(), Vec::new(), Vec::new())
            .await
            .map_err(|e| e.to_string())?;
        if week.days.len() != 7 {
            return Err(format!("Expected 7 Tempo days, got {}", week.days.len()));
        }
        println!(
            "jiraffe-gpui --demo-smoke OK: board='{}' ({} issues), detail={}, transitions={}, tempo_days={}",
            board.board.name,
            board.total_issue_count(),
            detail.key,
            transitions.len(),
            week.days.len()
        );
        Ok(())
    })
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--demo-smoke") {
        match run_demo_smoke() {
            Ok(()) => std::process::exit(0),
            Err(err) => {
                eprintln!("--demo-smoke failed: {err}");
                std::process::exit(1);
            }
        }
    }

    let is_demo = args.iter().any(|a| a == "--demo");
    let service = AppService::new(is_demo).expect("failed to initialize Jiraffe service");

    gpui_kit::application()
        .with_assets(gpui_kit::assets::AllAssets)
        .run(move |cx| {
            gpui_kit::init(cx);

            cx.bind_keys([
                KeyBinding::new("cmd-left", NavigateBack, None),
                KeyBinding::new("cmd-[", NavigateBack, None),
                KeyBinding::new("alt-left", NavigateBack, None),
                KeyBinding::new("cmd-right", NavigateForward, None),
                KeyBinding::new("cmd-]", NavigateForward, None),
                KeyBinding::new("alt-right", NavigateForward, None),
                KeyBinding::new("cmd-k", OpenQuickOpen, None),
                KeyBinding::new("ctrl-k", OpenQuickOpen, None),
                KeyBinding::new("cmd-,", OpenSettings, None),
                KeyBinding::new("ctrl-,", OpenSettings, None),
                KeyBinding::new("cmd-r", RefreshActive, None),
                KeyBinding::new("ctrl-r", RefreshActive, None),
                KeyBinding::new("cmd-l", CopyActiveLink, None),
                KeyBinding::new("ctrl-l", CopyActiveLink, None),
                KeyBinding::new("cmd-w", CloseActiveTab, None),
                KeyBinding::new("cmd-b", ToggleSidebar, None),
                KeyBinding::new("ctrl-b", ToggleSidebar, None),
                KeyBinding::new("cmd-f", ToggleFind, None),
                KeyBinding::new("ctrl-f", ToggleFind, None),
                KeyBinding::new("escape", DismissOverlay, None),
            ]);

            let bounds = Bounds::centered(None, size(px(1380.0), px(880.0)), cx);
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                window_min_size: Some(size(px(900.0), px(600.0))),
                ..TitleBar::window_options()
            };

            let svc_clone = service.clone();
            gpui_kit::open_window(options, cx, move |window, cx| {
                theme::apply_jiraffe_theme(theme::ThemePreference::System, Some(window), cx);
                cx.new(|cx| JiraffeApp::new(svc_clone, window, cx))
            })
            .detach_and_log_err(cx);
        });
}
