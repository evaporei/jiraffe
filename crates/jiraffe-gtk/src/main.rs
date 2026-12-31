mod app;
mod runtime;
mod service;
mod state;
mod ui;

use std::cell::RefCell;
use std::rc::Rc;

use adw::prelude::*;
use gtk4::gdk::Display;
use gtk4::gio::ApplicationFlags;
use gtk4::{CssProvider, STYLE_PROVIDER_PRIORITY_APPLICATION};

use crate::app::MainWindow;

const APP_ID: &str = "com.evaporei.jiraffe.gtk";
const APP_CSS: &str = include_str!("style.css");

fn main() {
    let raw_args: Vec<String> = std::env::args().collect();
    let is_smoke = raw_args.iter().any(|a| a == "--demo-smoke");
    let is_demo = is_smoke || raw_args.iter().any(|a| a == "--demo");
    let gtk_args: Vec<String> = raw_args
        .into_iter()
        .filter(|a| a != "--demo" && a != "--demo-smoke")
        .collect();

    let app = adw::Application::builder()
        .application_id(APP_ID)
        .flags(ApplicationFlags::NON_UNIQUE)
        .build();

    let window_holder: Rc<RefCell<Option<Rc<MainWindow>>>> = Rc::new(RefCell::new(None));

    app.connect_startup(|_| {
        let provider = CssProvider::new();
        provider.load_from_string(APP_CSS);
        if let Some(display) = Display::default() {
            gtk4::style_context_add_provider_for_display(
                &display,
                &provider,
                STYLE_PROVIDER_PRIORITY_APPLICATION,
            );
        }
    });

    app.connect_activate(move |app| {
        if let Some(existing) = window_holder.borrow().as_ref() {
            existing.window.present();
            return;
        }
        let main_win = MainWindow::build(app, is_demo);
        main_win.window.present();
        if is_smoke {
            main_win.run_demo_smoke(app.clone());
        }
        *window_holder.borrow_mut() = Some(main_win);
    });

    app.run_with_args(&gtk_args);
}
