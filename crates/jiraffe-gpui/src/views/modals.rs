use std::collections::HashMap;

use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::{Input, InputEvent, InputState, Textarea, TextareaState};
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::{
    ActiveTheme as _, Disableable as _, Icon, Sizable as _, StyledExt as _, h_flex, v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    AppContext as _, Context, Focusable as _, InteractiveElement as _, IntoElement, MouseButton,
    ParentElement as _, StatefulInteractiveElement as _, Styled as _, Window, div, px, rgb,
};

use jiraffe_core::models::{
    DynamicFieldEditKind, DynamicFieldUpdatePayload, JiraTransition, TempoIssueSummary,
    TempoWorklog, TicketDetail,
};
use jiraffe_core::state::TicketKeyParser;

use crate::app::{
    ActiveModal, JiraffeApp, LogTimeModalState, SettingsModalState, TransitionModalState,
};
use crate::theme::{ThemePreference, apply_jiraffe_theme, status_pill_colors};
use crate::utils::{format_duration_compact, format_time_hhmm, parse_hhmm_to_seconds};

impl JiraffeApp {
    pub fn render_modal_overlay(
        &self,
        modal: ActiveModal,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        div()
            .id("modal-backdrop")
            .absolute()
            .inset_0()
            .bg(rgb(0x000000).opacity(0.55))
            .flex()
            .items_center()
            .justify_center()
            .p_6()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, _, cx| {
                    this.active_modal = None;
                    this.modal_subscriptions.clear();
                    cx.notify();
                }),
            )
            .child(
                div()
                    .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation())
                    .child(match modal {
                        ActiveModal::QuickOpen => self.render_quick_open_modal(cx).into_any_element(),
                        ActiveModal::Settings(s) => {
                            self.render_settings_modal(s, window, cx).into_any_element()
                        }
                        ActiveModal::Transition(t) => {
                            self.render_transition_modal(t, cx).into_any_element()
                        }
                        ActiveModal::LogTime(lt) => {
                            self.render_log_time_modal(lt, cx).into_any_element()
                        }
                    }),
            )
    }

    // MARK: - Quick Open Modal (Cmd+K)

    fn quick_open_candidates(&self, query: &str) -> Vec<(String, String, String)> {
        let q = query.trim().to_lowercase();
        let mut out: Vec<(String, String, String)> = Vec::new();
        let mut push_unique = |key: String, summary: String, kind: String| {
            if !out.iter().any(|(k, _, _)| k.eq_ignore_ascii_case(&key)) {
                out.push((key, summary, kind));
            }
        };

        // Direct Jira key / URL entry first
        let jira_host = self.config.as_ref().and_then(|c| {
            url::Url::parse(&c.base_url)
                .ok()
                .and_then(|u| u.host_str().map(ToOwned::to_owned))
        });
        if let Some(target) = TicketKeyParser::extract_link_target(query, jira_host.as_deref()) {
            push_unique(
                target.ticket_key,
                "Open ticket directly".into(),
                "Direct".into(),
            );
        }

        // Recents
        for r in &self.nav.recents {
            let sum = r.summary.clone().unwrap_or_default();
            if q.is_empty()
                || r.key.to_lowercase().contains(&q)
                || sum.to_lowercase().contains(&q)
            {
                push_unique(r.key.clone(), sum, "Recent".into());
            }
        }

        // Board tickets
        if let Some(board) = &self.board_snapshot {
            for sec in &board.sections {
                for t in &sec.tickets {
                    if q.is_empty()
                        || t.key.to_lowercase().contains(&q)
                        || t.summary.to_lowercase().contains(&q)
                    {
                        push_unique(t.key.clone(), t.summary.clone(), t.status.name.clone());
                    }
                }
            }
        }

        // Live remote search results
        for t in &self.quick_open_remote {
            push_unique(t.key.clone(), t.summary.clone(), t.status.name.clone());
        }

        out.truncate(12);
        out
    }

    pub fn trigger_quick_open_remote_search(&mut self, query: String, cx: &mut Context<Self>) {
        if query.trim().len() < 2 {
            self.quick_open_remote.clear();
            self.quick_open_searching = false;
            return;
        }
        self.quick_open_gen += 1;
        let gen = self.quick_open_gen;
        self.quick_open_searching = true;
        let rx = self
            .service
            .spawn(move |core| async move { core.search_issues(query, 8, None).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                if this.quick_open_gen != gen {
                    return;
                }
                this.quick_open_searching = false;
                if let Ok(list) = res {
                    this.quick_open_remote = list;
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn confirm_quick_open(&mut self, _window: &mut Window, cx: &mut Context<Self>) {
        let query = self.quick_open_input.read(cx).value().to_string();
        let candidates = self.quick_open_candidates(&query);
        if let Some((key, sum, _)) = candidates
            .get(self.quick_open_selected)
            .or_else(|| candidates.first())
        {
            self.active_modal = None;
            self.open_ticket(key, Some(sum), None, cx);
        }
    }

    fn render_quick_open_modal(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme().clone();
        let query = self.quick_open_input.read(cx).value().to_string();
        let candidates = self.quick_open_candidates(&query);

        v_flex()
            .w(px(580.0))
            .max_h(px(520.0))
            .rounded(px(12.0))
            .bg(theme.popover)
            .border_1()
            .border_color(theme.border)
            .shadow_xl()
            .overflow_hidden()
            .child(
                h_flex()
                    .p_3()
                    .gap_2()
                    .items_center()
                    .border_b_1()
                    .border_color(theme.border)
                    .child(Icon::new(IconName::Search).small())
                    .child(div().flex_1().child(Input::new(&self.quick_open_input)))
                    .when(self.quick_open_searching, |h| {
                        h.child(
                            div()
                                .text_xs()
                                .text_color(theme.muted_foreground)
                                .child("Searching…"),
                        )
                    }),
            )
            .child(
                v_flex()
                    .id("quick-open-list")
                    .max_h(px(400.0))
                    .p_2()
                    .gap(px(2.0))
                    .overflow_y_scrollbar()
                    .when(candidates.is_empty(), |v| {
                        v.child(
                            div()
                                .p_6()
                                .text_center()
                                .text_sm()
                                .text_color(theme.muted_foreground)
                                .child("Type a ticket key (e.g. JRF-404), Jira URL, or search query."),
                        )
                    })
                    .children(candidates.into_iter().enumerate().map(|(i, (key, sum, badge))| {
                        let k = key.clone();
                        let s = sum.clone();
                        let selected = i == self.quick_open_selected;
                        h_flex()
                            .id(("qo-row", i))
                            .px_3()
                            .py_2()
                            .rounded(px(7.0))
                            .items_center()
                            .gap_2p5()
                            .cursor_pointer()
                            .when(selected, |d| d.bg(theme.accent))
                            .hover(|h| h.bg(theme.accent))
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.active_modal = None;
                                this.open_ticket(&k, Some(&s), None, cx);
                            }))
                            .child(
                                div()
                                    .w(px(96.0))
                                    .flex_shrink_0()
                                    .text_xs()
                                    .font_semibold()
                                    .text_color(theme.link)
                                    .child(key),
                            )
                            .child(div().flex_1().min_w_0().text_sm().truncate().child(sum))
                            .child(
                                div()
                                    .px_2()
                                    .py(px(1.0))
                                    .rounded(px(4.0))
                                    .bg(theme.muted)
                                    .text_xs()
                                    .text_color(theme.muted_foreground)
                                    .child(badge),
                            )
                    })),
            )
    }

    // MARK: - Status Transition Modal (Auto-sized, never clips!)

    pub fn open_transition_modal(
        &mut self,
        detail: TicketDetail,
        transition: JiraTransition,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let mut selected_option_ids = HashMap::new();
        let mut selected_child_ids = HashMap::new();
        let mut text_inputs = HashMap::new();

        for field in &transition.fields {
            if !field.default_option_ids.is_empty() {
                selected_option_ids.insert(field.id.clone(), field.default_option_ids.clone());
            } else if let Some(first) = field.allowed_options.first() {
                if field.is_required {
                    selected_option_ids.insert(field.id.clone(), vec![first.id.clone()]);
                }
            }
            if let Some(cid) = &field.default_child_option_id {
                selected_child_ids.insert(field.id.clone(), cid.clone());
            }
            if matches!(
                field.edit_kind,
                DynamicFieldEditKind::Text
                    | DynamicFieldEditKind::Number
                    | DynamicFieldEditKind::Date
            ) {
                let default_txt = field.default_text.clone().unwrap_or_default();
                let placeholder = match field.edit_kind {
                    DynamicFieldEditKind::Date => "YYYY-MM-DD",
                    DynamicFieldEditKind::Number => "Number",
                    _ => "Enter value…",
                };
                let inp = cx.new(|cx| {
                    InputState::new(window, cx)
                        .placeholder(placeholder)
                        .default_value(default_txt)
                });
                text_inputs.insert(field.id.clone(), inp);
            }
        }

        let comment_input = cx.new(|cx| {
            TextareaState::new(window, cx)
                .placeholder("Optional transition comment…")
                .rows(3)
                .auto_grow(2, 6)
        });

        self.active_modal = Some(ActiveModal::Transition(TransitionModalState {
            ticket_key: detail.key,
            ticket_summary: detail.summary,
            from_status_name: detail.status.name,
            transition,
            selected_option_ids,
            selected_child_ids,
            text_inputs,
            comment_input,
            saving: false,
            error: None,
        }));
        cx.notify();
    }

    fn render_transition_modal(
        &self,
        state: TransitionModalState,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();
        let (to_bg, to_fg, to_border) = status_pill_colors(state.transition.to_status.category, dark);

        v_flex()
            .w(px(560.0))
            .max_h(px(720.0))
            .rounded(px(12.0))
            .bg(theme.popover)
            .border_1()
            .border_color(theme.border)
            .shadow_xl()
            .child(
                // Header
                v_flex()
                    .p_4()
                    .gap_2()
                    .border_b_1()
                    .border_color(theme.border)
                    .child(
                        h_flex()
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .text_color(theme.muted_foreground)
                                    .child(state.ticket_key.clone()),
                            )
                            .child(
                                h_flex()
                                    .items_center()
                                    .gap_2()
                                    .child(
                                        div()
                                            .px_2()
                                            .py(px(2.0))
                                            .rounded(px(5.0))
                                            .bg(theme.muted)
                                            .text_xs()
                                            .font_semibold()
                                            .child(state.from_status_name.clone()),
                                    )
                                    .child(div().text_xs().child("→"))
                                    .child(
                                        div()
                                            .px_2()
                                            .py(px(2.0))
                                            .rounded(px(5.0))
                                            .bg(to_bg)
                                            .border_1()
                                            .border_color(to_border)
                                            .text_xs()
                                            .font_semibold()
                                            .text_color(to_fg)
                                            .child(state.transition.to_status.name.clone()),
                                    ),
                            ),
                    )
                    .child(
                        div()
                            .text_base()
                            .font_semibold()
                            .child(state.ticket_summary.clone()),
                    ),
            )
            // Scrollable Fields + Comment
            .child(
                v_flex()
                    .id("transition-fields-scroll")
                    .max_h(px(520.0))
                    .p_4()
                    .gap_4()
                    .overflow_y_scrollbar()
                    .children(state.transition.fields.iter().enumerate().map(|(f_idx, field)| {
                        let fid = field.id.clone();
                        let selected_ids = state
                            .selected_option_ids
                            .get(&field.id)
                            .cloned()
                            .unwrap_or_default();
                        let selected_child = state.selected_child_ids.get(&field.id).cloned();

                        v_flex()
                            .gap_1p5()
                            .child(
                                h_flex()
                                    .gap_1()
                                    .child(
                                        div()
                                            .text_xs()
                                            .font_semibold()
                                            .child(field.name.clone()),
                                    )
                                    .when(field.is_required, |h| {
                                        h.child(div().text_xs().text_color(theme.danger).child("*"))
                                    }),
                            )
                            .child(match field.edit_kind {
                                DynamicFieldEditKind::SingleOption { .. }
                                | DynamicFieldEditKind::MultiOption => {
                                    let is_multi = matches!(
                                        field.edit_kind,
                                        DynamicFieldEditKind::MultiOption
                                    );
                                    h_flex()
                                        .gap_1p5()
                                        .flex_wrap()
                                        .children(field.allowed_options.iter().enumerate().map(
                                            |(o_idx, opt)| {
                                                let active = selected_ids.contains(&opt.id);
                                                let fid_c = fid.clone();
                                                let oid = opt.id.clone();
                                                Button::new(("tr-f-opt", f_idx * 100 + o_idx))
                                                    .small()
                                                    .with_variant(if active {
                                                        gpui_kit::component::button::ButtonVariant::Primary
                                                    } else {
                                                        gpui_kit::component::button::ButtonVariant::Secondary
                                                    })
                                                    .label(opt.label.clone())
                                                    .on_click(cx.listener(move |this, _, _, cx| {
                                                        if let Some(ActiveModal::Transition(
                                                            ref mut m,
                                                        )) = this.active_modal
                                                        {
                                                            let entry = m
                                                                .selected_option_ids
                                                                .entry(fid_c.clone())
                                                                .or_default();
                                                            if is_multi {
                                                                if let Some(p) = entry
                                                                    .iter()
                                                                    .position(|x| x == &oid)
                                                                {
                                                                    entry.remove(p);
                                                                } else {
                                                                    entry.push(oid.clone());
                                                                }
                                                            } else {
                                                                *entry = vec![oid.clone()];
                                                            }
                                                            cx.notify();
                                                        }
                                                    }))
                                            },
                                        ))
                                        .into_any_element()
                                }
                                DynamicFieldEditKind::CascadingOption => {
                                    let active_parent = field
                                        .allowed_options
                                        .iter()
                                        .find(|o| selected_ids.contains(&o.id));
                                    v_flex()
                                        .gap_2()
                                        .child(h_flex().gap_1p5().flex_wrap().children(
                                            field.allowed_options.iter().enumerate().map(
                                                |(o_idx, opt)| {
                                                    let active = selected_ids.contains(&opt.id);
                                                    let fid_c = fid.clone();
                                                    let oid = opt.id.clone();
                                                    let first_child = opt
                                                        .children
                                                        .first()
                                                        .map(|c| c.id.clone());
                                                    Button::new(("tr-cp", f_idx * 100 + o_idx))
                                                        .small()
                                                        .with_variant(if active {
                                                            gpui_kit::component::button::ButtonVariant::Primary
                                                        } else {
                                                            gpui_kit::component::button::ButtonVariant::Secondary
                                                        })
                                                        .label(opt.label.clone())
                                                        .on_click(cx.listener(
                                                            move |this, _, _, cx| {
                                                                if let Some(
                                                                    ActiveModal::Transition(
                                                                        ref mut m,
                                                                    ),
                                                                ) = this.active_modal
                                                                {
                                                                    m.selected_option_ids.insert(
                                                                        fid_c.clone(),
                                                                        vec![oid.clone()],
                                                                    );
                                                                    if let Some(fc) = &first_child {
                                                                        m.selected_child_ids.insert(
                                                                            fid_c.clone(),
                                                                            fc.clone(),
                                                                        );
                                                                    } else {
                                                                        m.selected_child_ids
                                                                            .remove(&fid_c);
                                                                    }
                                                                    cx.notify();
                                                                }
                                                            },
                                                        ))
                                                },
                                            ),
                                        ))
                                        .when_some(active_parent, |v, parent| {
                                            v.when(!parent.children.is_empty(), |v| {
                                                v.child(h_flex().gap_1p5().flex_wrap().children(
                                                    parent.children.iter().enumerate().map(
                                                        |(c_idx, child)| {
                                                            let active = selected_child.as_deref()
                                                                == Some(child.id.as_str());
                                                            let fid_c = fid.clone();
                                                            let cid = child.id.clone();
                                                            Button::new((
                                                                "tr-cc",
                                                                f_idx * 100 + c_idx,
                                                            ))
                                                            .xsmall()
                                                            .with_variant(if active {
                                                                gpui_kit::component::button::ButtonVariant::Primary
                                                            } else {
                                                                gpui_kit::component::button::ButtonVariant::Ghost
                                                            })
                                                            .label(child.label.clone())
                                                            .on_click(cx.listener(
                                                                move |this, _, _, cx| {
                                                                    if let Some(
                                                                        ActiveModal::Transition(
                                                                            ref mut m,
                                                                        ),
                                                                    ) = this.active_modal
                                                                    {
                                                                        m.selected_child_ids
                                                                            .insert(
                                                                                fid_c.clone(),
                                                                                cid.clone(),
                                                                            );
                                                                        cx.notify();
                                                                    }
                                                                },
                                                            ))
                                                        },
                                                    ),
                                                ))
                                            })
                                        })
                                        .into_any_element()
                                }
                                _ => {
                                    if let Some(inp) = state.text_inputs.get(&field.id) {
                                        Input::new(inp).small().into_any_element()
                                    } else {
                                        div()
                                            .text_xs()
                                            .text_color(theme.muted_foreground)
                                            .child("Unsupported field type")
                                            .into_any_element()
                                    }
                                }
                            })
                    }))
                    .child(
                        v_flex()
                            .gap_1p5()
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .child("Comment (optional)"),
                            )
                            .child(Textarea::new(&state.comment_input)),
                    )
                    .when_some(state.error.clone(), |v, err| {
                        v.child(div().text_xs().text_color(theme.danger).child(err))
                    }),
            )
            // Footer
            .child(
                h_flex()
                    .p_4()
                    .justify_end()
                    .gap_2()
                    .border_t_1()
                    .border_color(theme.border)
                    .child(
                        Button::new("tr-cancel")
                            .ghost()
                            .small()
                            .label("Cancel")
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.active_modal = None;
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("tr-submit")
                            .primary()
                            .small()
                            .disabled(state.saving)
                            .label(if state.saving {
                                "Updating…".to_string()
                            } else {
                                format!("Move to {}", state.transition.to_status.name)
                            })
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.submit_transition_modal(cx);
                            })),
                    ),
            )
    }

    fn submit_transition_modal(&mut self, cx: &mut Context<Self>) {
        let Some(ActiveModal::Transition(ref mut m)) = self.active_modal else {
            return;
        };

        let mut payloads = HashMap::new();
        for field in &m.transition.fields {
            match field.edit_kind {
                DynamicFieldEditKind::SingleOption { is_numeric_id } => {
                    let opt = m
                        .selected_option_ids
                        .get(&field.id)
                        .and_then(|ids| ids.first())
                        .and_then(|id| field.allowed_options.iter().find(|o| &o.id == id))
                        .cloned();
                    if field.is_required && opt.is_none() {
                        m.error = Some(format!("{} is required.", field.name));
                        cx.notify();
                        return;
                    }
                    if let Some(o) = opt {
                        payloads.insert(
                            field.id.clone(),
                            DynamicFieldUpdatePayload::SingleOption {
                                option: Some(o),
                                is_numeric_id,
                            },
                        );
                    }
                }
                DynamicFieldEditKind::MultiOption => {
                    let ids = m
                        .selected_option_ids
                        .get(&field.id)
                        .cloned()
                        .unwrap_or_default();
                    let opts: Vec<_> = field
                        .allowed_options
                        .iter()
                        .filter(|o| ids.contains(&o.id))
                        .cloned()
                        .collect();
                    if field.is_required && opts.is_empty() {
                        m.error = Some(format!("{} is required.", field.name));
                        cx.notify();
                        return;
                    }
                    payloads.insert(
                        field.id.clone(),
                        DynamicFieldUpdatePayload::MultiOption { options: opts },
                    );
                }
                DynamicFieldEditKind::CascadingOption => {
                    let parent = m
                        .selected_option_ids
                        .get(&field.id)
                        .and_then(|ids| ids.first())
                        .and_then(|id| field.allowed_options.iter().find(|o| &o.id == id))
                        .cloned();
                    let child = parent.as_ref().and_then(|p| {
                        m.selected_child_ids
                            .get(&field.id)
                            .and_then(|cid| p.children.iter().find(|c| &c.id == cid))
                            .cloned()
                    });
                    if field.is_required && parent.is_none() {
                        m.error = Some(format!("{} is required.", field.name));
                        cx.notify();
                        return;
                    }
                    if parent.is_some() {
                        payloads.insert(
                            field.id.clone(),
                            DynamicFieldUpdatePayload::CascadingOption { parent, child },
                        );
                    }
                }
                DynamicFieldEditKind::Date => {
                    let val = m
                        .text_inputs
                        .get(&field.id)
                        .map(|i| i.read(cx).value().trim().to_string())
                        .unwrap_or_default();
                    if field.is_required && val.is_empty() {
                        m.error = Some(format!("{} is required.", field.name));
                        cx.notify();
                        return;
                    }
                    if !val.is_empty() {
                        payloads.insert(
                            field.id.clone(),
                            DynamicFieldUpdatePayload::Date { iso: Some(val) },
                        );
                    }
                }
                DynamicFieldEditKind::Number => {
                    let val = m
                        .text_inputs
                        .get(&field.id)
                        .map(|i| i.read(cx).value().trim().to_string())
                        .unwrap_or_default();
                    if !val.is_empty() {
                        if let Ok(n) = val.parse::<f64>() {
                            payloads.insert(
                                field.id.clone(),
                                DynamicFieldUpdatePayload::Number { value: Some(n) },
                            );
                        }
                    }
                }
                DynamicFieldEditKind::Text => {
                    let val = m
                        .text_inputs
                        .get(&field.id)
                        .map(|i| i.read(cx).value().trim().to_string())
                        .unwrap_or_default();
                    if field.is_required && val.is_empty() {
                        m.error = Some(format!("{} is required.", field.name));
                        cx.notify();
                        return;
                    }
                    if !val.is_empty() {
                        payloads.insert(
                            field.id.clone(),
                            DynamicFieldUpdatePayload::Text { value: Some(val) },
                        );
                    }
                }
                _ => {}
            }
        }

        let comment = m.comment_input.read(cx).value().trim().to_string();
        let comment_opt = (!comment.is_empty()).then_some(comment);
        let ticket_key = m.ticket_key.clone();
        let transition = m.transition.clone();
        let to_name = transition.to_status.name.clone();
        m.saving = true;
        m.error = None;
        cx.notify();

        let key_c = ticket_key.clone();
        let rx = self.service.spawn(move |core| async move {
            core.transition_issue(key_c, transition, payloads, comment_opt)
                .await
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.active_modal = None;
                    this.show_toast(format!("Moved {ticket_key} to {to_name}"), false, cx);
                    this.load_ticket(&ticket_key, true, cx);
                    this.refresh_board(cx);
                }
                Err(err) => {
                    if let Some(ActiveModal::Transition(ref mut m)) = this.active_modal {
                        m.saving = false;
                        m.error = Some(err.to_string());
                    }
                    cx.notify();
                }
            });
        })
        .detach();
    }

    // MARK: - Log / Edit Time Modal (Full-height issue search list + ticket reassignment!)

    #[allow(clippy::too_many_arguments)]
    pub fn open_log_time_modal(
        &mut self,
        existing: Option<TempoWorklog>,
        initial_issue: Option<TempoIssueSummary>,
        date_key: String,
        start_secs: i32,
        end_secs: i32,
        description: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let search_input = cx.new(|cx| {
            InputState::new(window, cx).placeholder("Search Jira issue by key or title…")
        });
        let date_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("YYYY-MM-DD")
                .default_value(date_key)
        });
        let start_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("09:00")
                .default_value(format_time_hhmm(start_secs))
        });
        let end_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("10:00")
                .default_value(format_time_hhmm(end_secs.max(start_secs + 900)))
        });
        let desc_input = cx.new(|cx| {
            let mut ta = TextareaState::new(window, cx)
                .placeholder("What did you work on? (optional)")
                .rows(3)
                .auto_grow(2, 6);
            if let Some(d) = description {
                ta = ta.default_value(d);
            }
            ta
        });

        let initial_results = self.local_tempo_issue_candidates("");

        self.modal_subscriptions.clear();
        self.modal_subscriptions.push(cx.subscribe(
            &search_input,
            |this, input, event, cx| {
                if matches!(event, InputEvent::Change) {
                    let q = input.read(cx).value().to_string();
                    this.search_log_time_issues(q, cx);
                }
            },
        ));

        self.active_modal = Some(ActiveModal::LogTime(LogTimeModalState {
            existing,
            selected_issue: initial_issue,
            search_input: search_input.clone(),
            search_results: initial_results,
            searching: false,
            search_gen: 0,
            date_input,
            start_input,
            end_input,
            desc_input,
            saving: false,
            error: None,
        }));
        search_input.focus_handle(cx).focus(window, cx);
        cx.notify();
    }

    fn local_tempo_issue_candidates(&self, query: &str) -> Vec<TempoIssueSummary> {
        let q = query.trim().to_lowercase();
        let mut out: Vec<TempoIssueSummary> = Vec::new();
        let mut push_unique = |item: TempoIssueSummary| {
            if !out.iter().any(|x| x.key.eq_ignore_ascii_case(&item.key)) {
                out.push(item);
            }
        };
        for fav in &self.tempo_favorites {
            if q.is_empty()
                || fav.key.to_lowercase().contains(&q)
                || fav.summary.to_lowercase().contains(&q)
            {
                push_unique(fav.clone());
            }
        }
        if let Some(board) = &self.board_snapshot {
            for sec in &board.sections {
                for t in &sec.tickets {
                    if q.is_empty()
                        || t.key.to_lowercase().contains(&q)
                        || t.summary.to_lowercase().contains(&q)
                    {
                        push_unique(TempoIssueSummary {
                            id: t.id.parse().unwrap_or(0),
                            key: t.key.clone(),
                            summary: t.summary.clone(),
                            issue_type_name: t.issue_type_name.clone(),
                            status_name: Some(t.status.name.clone()),
                        });
                    }
                }
            }
        }
        out.truncate(20);
        out
    }

    fn search_log_time_issues(&mut self, query: String, cx: &mut Context<Self>) {
        let local = self.local_tempo_issue_candidates(&query);
        let gen = if let Some(ActiveModal::LogTime(ref mut lt)) = self.active_modal {
            lt.search_results = local;
            lt.search_gen += 1;
            lt.searching = query.trim().len() >= 2;
            lt.search_gen
        } else {
            return;
        };
        cx.notify();

        if query.trim().len() < 2 {
            return;
        }
        let rx = self
            .service
            .spawn(move |core| async move { core.search_issues(query, 12, None).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| {
                if let Some(ActiveModal::LogTime(ref mut lt)) = this.active_modal {
                    if lt.search_gen != gen {
                        return;
                    }
                    lt.searching = false;
                    if let Ok(remote) = res {
                        for t in remote {
                            if !lt
                                .search_results
                                .iter()
                                .any(|x| x.key.eq_ignore_ascii_case(&t.key))
                            {
                                lt.search_results.push(TempoIssueSummary {
                                    id: t.id.parse().unwrap_or(0),
                                    key: t.key,
                                    summary: t.summary,
                                    issue_type_name: t.issue_type_name,
                                    status_name: Some(t.status.name),
                                });
                            }
                        }
                    }
                    cx.notify();
                }
            });
        })
        .detach();
    }

    fn render_log_time_modal(
        &self,
        state: LogTimeModalState,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let is_edit = state.existing.is_some();
        let start_secs = parse_hhmm_to_seconds(&state.start_input.read(cx).value()).unwrap_or(9 * 3600);
        let end_secs = parse_hhmm_to_seconds(&state.end_input.read(cx).value()).unwrap_or(10 * 3600);
        let dur_label = format_duration_compact((end_secs - start_secs).max(0));

        v_flex()
            .w(px(580.0))
            .max_h(px(740.0))
            .rounded(px(12.0))
            .bg(theme.popover)
            .border_1()
            .border_color(theme.border)
            .shadow_xl()
            .child(
                h_flex()
                    .px_5()
                    .py_3p5()
                    .items_center()
                    .justify_between()
                    .border_b_1()
                    .border_color(theme.border)
                    .child(
                        div()
                            .text_base()
                            .font_semibold()
                            .child(if is_edit {
                                "Edit Time Log"
                            } else {
                                "Log Time"
                            }),
                    )
                    .child(
                        div()
                            .text_xs()
                            .font_medium()
                            .text_color(theme.muted_foreground)
                            .child(format!(
                                "{} – {} ({dur_label})",
                                format_time_hhmm(start_secs),
                                format_time_hhmm(end_secs)
                            )),
                    ),
            )
            .child(
                v_flex()
                    .p_5()
                    .gap_4()
                    // Selected issue pill + Full-height Searchable Issue Picker (no cramped dropdown!)
                    .child(
                        v_flex()
                            .gap_2()
                            .child(
                                h_flex()
                                    .items_center()
                                    .justify_between()
                                    .child(div().text_xs().font_semibold().child("Issue"))
                                    .when_some(state.selected_issue.clone(), |h, iss| {
                                        h.child(
                                            div()
                                                .px_2()
                                                .py(px(1.5))
                                                .rounded(px(5.0))
                                                .bg(theme.primary.opacity(0.18))
                                                .text_xs()
                                                .font_semibold()
                                                .text_color(theme.primary)
                                                .child(format!("Selected: {}", iss.key)),
                                        )
                                    }),
                            )
                            .child(Input::new(&state.search_input).small().cleanable(true))
                            .child(
                                v_flex()
                                    .id("log-time-issue-list")
                                    .h(px(200.0))
                                    .p_1()
                                    .gap(px(2.0))
                                    .rounded(px(8.0))
                                    .bg(theme.muted.opacity(0.45))
                                    .border_1()
                                    .border_color(theme.border)
                                    .overflow_y_scrollbar()
                                    .when(state.search_results.is_empty(), |v| {
                                        v.child(
                                            div()
                                                .p_4()
                                                .text_xs()
                                                .text_color(theme.muted_foreground)
                                                .child(if state.searching {
                                                    "Searching Jira…"
                                                } else {
                                                    "No matching issues."
                                                }),
                                        )
                                    })
                                    .children(state.search_results.iter().enumerate().map(
                                        |(i, item)| {
                                            let is_sel = state.selected_issue.as_ref().is_some_and(
                                                |s| s.key.eq_ignore_ascii_case(&item.key),
                                            );
                                            let is_fav = self
                                                .tempo_favorites
                                                .iter()
                                                .any(|f| f.key.eq_ignore_ascii_case(&item.key));
                                            let item_sel = item.clone();
                                            let item_fav = item.clone();

                                            h_flex()
                                                .id(("lt-iss", i))
                                                .px_2p5()
                                                .py_1p5()
                                                .rounded(px(6.0))
                                                .items_center()
                                                .gap_2()
                                                .cursor_pointer()
                                                .when(is_sel, |d| {
                                                    d.bg(theme.primary.opacity(0.2))
                                                        .border_1()
                                                        .border_color(theme.primary.opacity(0.6))
                                                })
                                                .hover(|h| h.bg(theme.accent))
                                                .on_click(cx.listener(move |this, _, _, cx| {
                                                    if let Some(ActiveModal::LogTime(ref mut lt)) =
                                                        this.active_modal
                                                    {
                                                        lt.selected_issue = Some(item_sel.clone());
                                                        lt.error = None;
                                                        cx.notify();
                                                    }
                                                }))
                                                .child(
                                                    div()
                                                        .w(px(86.0))
                                                        .flex_shrink_0()
                                                        .text_xs()
                                                        .font_semibold()
                                                        .text_color(theme.link)
                                                        .child(item.key.clone()),
                                                )
                                                .child(
                                                    div()
                                                        .flex_1()
                                                        .min_w_0()
                                                        .text_xs()
                                                        .truncate()
                                                        .child(item.summary.clone()),
                                                )
                                                .child(
                                                    Button::new(("lt-fav", i))
                                                        .ghost()
                                                        .xsmall()
                                                        .compact()
                                                        .icon(IconName::Star)
                                                        .label(if is_fav { "★" } else { "" })
                                                        .on_click(cx.listener(
                                                            move |this, _, _, cx| {
                                                                cx.stop_propagation();
                                                                this.toggle_tempo_favorite(
                                                                    item_fav.clone(),
                                                                    cx,
                                                                );
                                                            },
                                                        )),
                                                )
                                        },
                                    )),
                            ),
                    )
                    // Date / Start / End / Duration Row
                    .child(
                        h_flex()
                            .gap_2()
                            .child(
                                v_flex()
                                    .flex_1()
                                    .gap_1()
                                    .child(div().text_xs().font_semibold().child("Date"))
                                    .child(Input::new(&state.date_input).small()),
                            )
                            .child(
                                v_flex()
                                    .w(px(108.0))
                                    .gap_1()
                                    .child(div().text_xs().font_semibold().child("Start"))
                                    .child(Input::new(&state.start_input).small()),
                            )
                            .child(
                                v_flex()
                                    .w(px(108.0))
                                    .gap_1()
                                    .child(div().text_xs().font_semibold().child("End"))
                                    .child(Input::new(&state.end_input).small()),
                            )
                            .child(
                                v_flex()
                                    .w(px(90.0))
                                    .gap_1()
                                    .child(div().text_xs().font_semibold().child("Duration"))
                                    .child(
                                        div()
                                            .h(px(30.0))
                                            .px_2p5()
                                            .rounded(px(6.0))
                                            .bg(theme.muted)
                                            .flex()
                                            .items_center()
                                            .text_xs()
                                            .font_semibold()
                                            .child(dur_label),
                                    ),
                            ),
                    )
                    // Quick Duration Chips
                    .child(
                        h_flex().gap_1p5().flex_wrap().children(
                            [
                                ("15m", 900),
                                ("30m", 1800),
                                ("1h", 3600),
                                ("1h 30m", 5400),
                                ("2h", 7200),
                                ("4h", 14400),
                            ]
                            .into_iter()
                            .enumerate()
                            .map(|(i, (lbl, secs))| {
                                let end_inp = state.end_input.clone();
                                let start_inp = state.start_input.clone();
                                Button::new(("dur-chip", i))
                                    .secondary()
                                    .xsmall()
                                    .label(lbl)
                                    .on_click(cx.listener(move |_, _, window, cx| {
                                        let s = parse_hhmm_to_seconds(&start_inp.read(cx).value())
                                            .unwrap_or(9 * 3600);
                                        let e = (s + secs).min(24 * 3600);
                                        end_inp.update(cx, |inp, cx| {
                                            inp.set_value(format_time_hhmm(e), window, cx);
                                        });
                                        cx.notify();
                                    }))
                            }),
                        ),
                    )
                    // Description
                    .child(
                        v_flex()
                            .gap_1()
                            .child(div().text_xs().font_semibold().child("Description"))
                            .child(Textarea::new(&state.desc_input)),
                    )
                    .when_some(state.error.clone(), |v, err| {
                        v.child(div().text_xs().text_color(theme.danger).child(err))
                    }),
            )
            // Footer
            .child(
                h_flex()
                    .px_5()
                    .py_3p5()
                    .justify_end()
                    .gap_2()
                    .border_t_1()
                    .border_color(theme.border)
                    .child(
                        Button::new("lt-cancel")
                            .ghost()
                            .small()
                            .label("Cancel")
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.active_modal = None;
                                this.modal_subscriptions.clear();
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("lt-submit")
                            .primary()
                            .small()
                            .disabled(state.saving)
                            .label(if state.saving {
                                "Saving…"
                            } else if is_edit {
                                "Save Changes"
                            } else {
                                "Log Time"
                            })
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.submit_log_time_modal(cx);
                            })),
                    ),
            )
    }

    fn toggle_tempo_favorite(&mut self, item: TempoIssueSummary, cx: &mut Context<Self>) {
        if let Some(pos) = self
            .tempo_favorites
            .iter()
            .position(|f| f.key.eq_ignore_ascii_case(&item.key))
        {
            self.tempo_favorites.remove(pos);
        } else {
            self.tempo_favorites.insert(0, item);
        }
        let favs = self.tempo_favorites.clone();
        self.service
            .spawn_detached(move |core| async move { core.save_tempo_favorites(favs).await });
        cx.notify();
    }

    fn submit_log_time_modal(&mut self, cx: &mut Context<Self>) {
        let Some(ActiveModal::LogTime(ref mut lt)) = self.active_modal else {
            return;
        };
        let Some(issue) = lt.selected_issue.clone() else {
            lt.error = Some("Select a Jira issue first.".into());
            cx.notify();
            return;
        };
        let date_str = lt.date_input.read(cx).value().trim().to_string();
        if chrono::NaiveDate::parse_from_str(&date_str, "%Y-%m-%d").is_err() {
            lt.error = Some("Date must be YYYY-MM-DD.".into());
            cx.notify();
            return;
        }
        let Some(start_secs) = parse_hhmm_to_seconds(&lt.start_input.read(cx).value()) else {
            lt.error = Some("Start time must be HH:MM.".into());
            cx.notify();
            return;
        };
        let Some(end_secs) = parse_hhmm_to_seconds(&lt.end_input.read(cx).value()) else {
            lt.error = Some("End time must be HH:MM.".into());
            cx.notify();
            return;
        };
        if end_secs <= start_secs {
            lt.error = Some("End time must be after start time.".into());
            cx.notify();
            return;
        }
        let duration = end_secs - start_secs;
        let desc = lt.desc_input.read(cx).value().trim().to_string();
        let desc_opt = (!desc.is_empty()).then_some(desc);
        let existing = lt.existing.clone();

        lt.saving = true;
        lt.error = None;
        cx.notify();

        let rx = self.service.spawn(move |core| async move {
            if let Some(wl) = existing {
                core.update_worklog(wl, Some(issue), date_str, start_secs, duration, desc_opt)
                    .await
            } else {
                core.log_worklog(issue, date_str, start_secs, duration, desc_opt)
                    .await
            }
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(saved) => {
                    this.active_modal = None;
                    this.modal_subscriptions.clear();
                    this.tempo_selected_worklog = Some(saved);
                    this.show_toast("Time logged", false, cx);
                    this.refresh_tempo_week(cx);
                }
                Err(err) => {
                    if let Some(ActiveModal::LogTime(ref mut lt)) = this.active_modal {
                        lt.saving = false;
                        lt.error = Some(err.to_string());
                    }
                    cx.notify();
                }
            });
        })
        .detach();
    }

    // MARK: - Settings Modal (Cmd+,)

    fn render_settings_modal(
        &self,
        state: SettingsModalState,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        v_flex()
            .w(px(540.0))
            .rounded(px(12.0))
            .bg(theme.popover)
            .border_1()
            .border_color(theme.border)
            .shadow_xl()
            .child(
                h_flex()
                    .px_5()
                    .py_3p5()
                    .items_center()
                    .justify_between()
                    .border_b_1()
                    .border_color(theme.border)
                    .child(div().text_base().font_semibold().child("Settings"))
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child(format!("Fallback: {}", state.snapshot.dot_env_path_display)),
                    ),
            )
            .child(
                v_flex()
                    .p_5()
                    .gap_3()
                    .child(
                        v_flex()
                            .gap_1()
                            .child(div().text_xs().font_semibold().child("Jira Base URL"))
                            .child(Input::new(&state.url_input).small()),
                    )
                    .child(
                        h_flex()
                            .gap_2()
                            .child(
                                v_flex()
                                    .flex_1()
                                    .gap_1()
                                    .child(div().text_xs().font_semibold().child("Email"))
                                    .child(Input::new(&state.email_input).small()),
                            )
                            .child(
                                v_flex()
                                    .w(px(110.0))
                                    .gap_1()
                                    .child(div().text_xs().font_semibold().child("Board ID"))
                                    .child(Input::new(&state.board_id_input).small()),
                            ),
                    )
                    .child(
                        v_flex()
                            .gap_1()
                            .child(div().text_xs().font_semibold().child("Jira API Token"))
                            .child(Input::new(&state.api_token_input).small()),
                    )
                    .child(
                        v_flex()
                            .gap_1()
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .child("Tempo API Token (optional)"),
                            )
                            .child(Input::new(&state.tempo_token_input).small()),
                    )
                    .child(
                        h_flex()
                            .items_center()
                            .justify_between()
                            .pt_1()
                            .child(div().text_xs().font_semibold().child("Appearance"))
                            .child(h_flex().gap_1().children(
                                [
                                    ThemePreference::System,
                                    ThemePreference::Dark,
                                    ThemePreference::Light,
                                ]
                                .into_iter()
                                .enumerate()
                                .map(|(i, pref)| {
                                    let active = self.theme_pref == pref;
                                    Button::new(("theme-opt", i))
                                        .xsmall()
                                        .with_variant(if active {
                                            gpui_kit::component::button::ButtonVariant::Primary
                                        } else {
                                            gpui_kit::component::button::ButtonVariant::Secondary
                                        })
                                        .label(pref.label())
                                        .on_click(cx.listener(move |this, _, window, cx| {
                                            this.theme_pref = pref;
                                            apply_jiraffe_theme(pref, Some(window), cx);
                                            cx.notify();
                                        }))
                                }),
                            )),
                    )
                    .when_some(state.status_msg.clone(), |v, (msg, is_err)| {
                        v.child(
                            div()
                                .text_xs()
                                .text_color(if is_err { theme.danger } else { theme.success })
                                .child(msg),
                        )
                    }),
            )
            .child(
                h_flex()
                    .px_5()
                    .py_3p5()
                    .items_center()
                    .justify_between()
                    .border_t_1()
                    .border_color(theme.border)
                    .child(
                        Button::new("settings-clear")
                            .ghost()
                            .small()
                            .label("Clear Overrides")
                            .on_click(cx.listener(|this, _, _, cx| {
                                let rx = this.service.spawn(|core| async move {
                                    core.clear_settings_overrides().await
                                });
                                cx.spawn(async move |this, cx| {
                                    let _ = rx.await;
                                    let _ = this.update(cx, |this, cx| {
                                        this.show_toast("Cleared saved overrides", false, cx);
                                        this.refresh_board(cx);
                                    });
                                })
                                .detach();
                            })),
                    )
                    .child(
                        h_flex()
                            .gap_2()
                            .child(
                                Button::new("settings-close")
                                    .ghost()
                                    .small()
                                    .label("Close")
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.active_modal = None;
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("settings-save")
                                    .primary()
                                    .small()
                                    .disabled(state.saving)
                                    .label(if state.saving {
                                        "Saving…"
                                    } else {
                                        "Save & Reload"
                                    })
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.save_settings_from_modal(cx);
                                    })),
                            ),
                    ),
            )
    }
}
