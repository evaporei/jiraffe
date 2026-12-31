use std::rc::Rc;
use std::sync::Arc;

use adw::prelude::*;
use gtk4::{Align, Box as GtkBox, Button, Label, Orientation};

use jiraffe_core::config::{CredentialSource, JiraConfig, StoredSettings};

use crate::runtime::AppRuntime;
use crate::service::CoreService;

pub fn present_settings_dialog(
    window: &adw::ApplicationWindow,
    runtime: AppRuntime,
    service: Arc<CoreService>,
    active_source: CredentialSource,
    on_saved: Rc<dyn Fn()>,
) {
    let dialog = adw::PreferencesDialog::builder()
        .title("Jira Connection Settings")
        .content_width(540)
        .content_height(600)
        .build();

    let page = adw::PreferencesPage::new();

    // Section 1: Active Source
    let source_group = adw::PreferencesGroup::builder()
        .title("Active Source")
        .build();
    let source_row = adw::ActionRow::builder()
        .title("Credential Source")
        .subtitle(active_source.display_label())
        .build();
    let dotenv_row = adw::ActionRow::builder()
        .title("Local .env")
        .subtitle("Loading…")
        .build();
    source_group.add(&source_row);
    source_group.add(&dotenv_row);
    page.add(&source_group);

    // Section 2: Board & Account
    let account_group = adw::PreferencesGroup::builder()
        .title("Board & Account")
        .build();
    let base_url_row = adw::EntryRow::builder().title("Jira Base URL").build();
    let email_row = adw::EntryRow::builder().title("Jira Email").build();
    let board_id_row = adw::EntryRow::builder().title("Board ID").build();
    account_group.add(&base_url_row);
    account_group.add(&email_row);
    account_group.add(&board_id_row);
    page.add(&account_group);

    // Section 3: Jira API Key Override
    let jira_group = adw::PreferencesGroup::builder()
        .title("API Key Override (Optional)")
        .description("Leave blank to use your local .env or environment variables.")
        .build();
    let jira_token_row = adw::PasswordEntryRow::builder()
        .title("Atlassian API Key")
        .build();
    let clear_jira_row = adw::SwitchRow::builder()
        .title("Remove Keychain override and fall back to .env")
        .visible(false)
        .build();
    jira_group.add(&jira_token_row);
    jira_group.add(&clear_jira_row);
    page.add(&jira_group);

    // Section 4: Tempo API Token
    let tempo_group = adw::PreferencesGroup::builder()
        .title("Tempo API Token (Optional)")
        .description("Leave blank to use TEMPO_API_TOKEN from .env.")
        .build();
    let tempo_token_row = adw::PasswordEntryRow::builder()
        .title("Tempo API Token")
        .build();
    let clear_tempo_row = adw::SwitchRow::builder()
        .title("Remove Tempo Keychain override")
        .visible(false)
        .build();
    tempo_group.add(&tempo_token_row);
    tempo_group.add(&clear_tempo_row);
    page.add(&tempo_group);

    // Section 5: Validation / Actions
    let actions_group = adw::PreferencesGroup::new();
    let error_label = Label::new(None);
    error_label.add_css_class("error");
    error_label.set_halign(Align::Start);
    error_label.set_wrap(true);
    error_label.set_visible(false);
    error_label.set_margin_bottom(8);
    actions_group.add(&error_label);

    let btn_row = GtkBox::new(Orientation::Horizontal, 8);
    let reset_btn = Button::with_label("Reset Defaults");
    let spacer = GtkBox::new(Orientation::Horizontal, 0);
    spacer.set_hexpand(true);
    let cancel_btn = Button::with_label("Cancel");
    let save_btn = Button::with_label("Save & Reload");
    save_btn.add_css_class("suggested-action");

    btn_row.append(&reset_btn);
    btn_row.append(&spacer);
    btn_row.append(&cancel_btn);
    btn_row.append(&save_btn);
    actions_group.add(&btn_row);
    page.add(&actions_group);

    dialog.add(&page);

    // Load current settings asynchronously off the GLib thread
    {
        let svc = Arc::clone(&service);
        let dotenv_row = dotenv_row.clone();
        let base_url_row = base_url_row.clone();
        let email_row = email_row.clone();
        let board_id_row = board_id_row.clone();
        let clear_jira_row = clear_jira_row.clone();
        let clear_tempo_row = clear_tempo_row.clone();
        runtime.spawn_ui(
            async move { svc.load_settings_snapshot().await },
            move |snap| {
                dotenv_row.set_subtitle(&snap.dot_env_path_display);
                base_url_row.set_text(&snap.settings.base_url);
                email_row.set_text(&snap.settings.email);
                board_id_row.set_text(&snap.settings.board_id.to_string());
                clear_jira_row.set_visible(snap.has_keychain_token);
                clear_tempo_row.set_visible(snap.has_tempo_keychain_token);
            },
        );
    }

    {
        let dlg = dialog.clone();
        cancel_btn.connect_clicked(move |_| {
            dlg.close();
        });
    }

    {
        let runtime = runtime.clone();
        let svc = Arc::clone(&service);
        let dlg = dialog.clone();
        let on_saved = Rc::clone(&on_saved);
        let error_label = error_label.clone();
        let reset_btn_ref = reset_btn.clone();
        reset_btn.connect_clicked(move |_| {
            reset_btn_ref.set_sensitive(false);
            let svc = Arc::clone(&svc);
            let dlg = dlg.clone();
            let on_saved = Rc::clone(&on_saved);
            let error_label = error_label.clone();
            let reset_btn_done = reset_btn_ref.clone();
            runtime.spawn_ui(
                async move { svc.clear_settings_overrides().await },
                move |res| {
                    reset_btn_done.set_sensitive(true);
                    match res {
                        Ok(()) => {
                            on_saved();
                            dlg.close();
                        }
                        Err(e) => {
                            error_label.set_text(&e.to_string());
                            error_label.set_visible(true);
                        }
                    }
                },
            );
        });
    }

    {
        let runtime = runtime.clone();
        let svc = Arc::clone(&service);
        let dlg = dialog.clone();
        let on_saved = Rc::clone(&on_saved);
        let base_url_row = base_url_row.clone();
        let email_row = email_row.clone();
        let board_id_row = board_id_row.clone();
        let jira_token_row = jira_token_row.clone();
        let clear_jira_row = clear_jira_row.clone();
        let tempo_token_row = tempo_token_row.clone();
        let clear_tempo_row = clear_tempo_row.clone();
        let error_label = error_label.clone();
        let save_btn_ref = save_btn.clone();

        save_btn.connect_clicked(move |_| {
            error_label.set_visible(false);
            let base_url = base_url_row.text().trim().to_string();
            if !JiraConfig::is_secure_base_url(&base_url) {
                error_label.set_text(
                    "Please enter a valid https:// Jira Base URL (e.g. https://your-domain.atlassian.net).",
                );
                error_label.set_visible(true);
                return;
            }
            let Ok(board_id) = board_id_row.text().trim().parse::<i64>() else {
                error_label.set_text("Board ID must be a positive integer.");
                error_label.set_visible(true);
                return;
            };
            if board_id <= 0 {
                error_label.set_text("Board ID must be a positive integer.");
                error_label.set_visible(true);
                return;
            }

            let jira_override = resolve_token_override(
                &jira_token_row.text(),
                clear_jira_row.is_active(),
            );
            let tempo_override = resolve_token_override(
                &tempo_token_row.text(),
                clear_tempo_row.is_active(),
            );
            let settings = StoredSettings {
                base_url,
                email: email_row.text().trim().to_string(),
                board_id,
            };

            save_btn_ref.set_sensitive(false);
            let svc = Arc::clone(&svc);
            let dlg = dlg.clone();
            let on_saved = Rc::clone(&on_saved);
            let error_label = error_label.clone();
            let save_done = save_btn_ref.clone();

            runtime.spawn_ui(
                async move {
                    svc.save_settings(settings, jira_override, tempo_override)
                        .await
                },
                move |res| {
                    save_done.set_sensitive(true);
                    match res {
                        Ok(()) => {
                            on_saved();
                            dlg.close();
                        }
                        Err(e) => {
                            error_label.set_text(&e.to_string());
                            error_label.set_visible(true);
                        }
                    }
                },
            );
        });
    }

    dialog.present(Some(window));
}

fn resolve_token_override(input: &str, clear: bool) -> Option<String> {
    if clear {
        return Some(String::new());
    }
    let trimmed = input.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}
