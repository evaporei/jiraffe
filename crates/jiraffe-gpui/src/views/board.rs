use std::collections::BTreeMap;

use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::Input;
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::{ActiveTheme as _, Icon, Sizable as _, StyledExt as _, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    Context, InteractiveElement as _, IntoElement, ParentElement as _,
    StatefulInteractiveElement as _, Styled as _, Window, div, px,
};

use jiraffe_core::models::{
    BacklogSection, BoardSnapshot, StatusCategory, Ticket, format_story_points,
};
use jiraffe_core::state::{BoardFilterCriteria, filter_board_sections};

use crate::app::JiraffeApp;
use crate::theme::{card_colors, issue_type_color, priority_color, status_pill_colors};
use crate::utils::initials;

impl JiraffeApp {
    fn effective_board_criteria(&self) -> BoardFilterCriteria {
        let mut criteria = self.board_filter.clone();
        if self.my_issues_only {
            if let Some(u) = &self.current_user {
                criteria.selected_assignee_ids = vec![u.filter_id().to_string()];
            }
        }
        criteria
    }

    fn render_board_filter_bar(
        &self,
        snapshot: &BoardSnapshot,
        is_backlog: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let has_filters = !self.board_filter.search_text.is_empty()
            || self.my_issues_only
            || !self.board_filter.selected_status_names.is_empty();

        // Collect unique statuses for quick filter pills
        let mut statuses: Vec<String> = Vec::new();
        for s in &snapshot.sections {
            for t in &s.tickets {
                if !statuses.iter().any(|x| x.eq_ignore_ascii_case(&t.status.name)) {
                    statuses.push(t.status.name.clone());
                }
            }
        }

        h_flex()
            .w_full()
            .px_4()
            .py_2()
            .gap_2()
            .items_center()
            .flex_wrap()
            .border_b_1()
            .border_color(theme.border)
            .bg(theme.background)
            .child(
                div()
                    .w(px(260.0))
                    .child(Input::new(&self.board_search_input).small().cleanable(true)),
            )
            .child(
                Button::new("filter-my-issues")
                    .xsmall()
                    .with_variant(if self.my_issues_only {
                        gpui_kit::component::button::ButtonVariant::Primary
                    } else {
                        gpui_kit::component::button::ButtonVariant::Secondary
                    })
                    .icon(IconName::User)
                    .label("My Issues")
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.my_issues_only = !this.my_issues_only;
                        cx.notify();
                    })),
            )
            .when(is_backlog, |el| {
                el.child(
                    Button::new("filter-hide-empty")
                        .xsmall()
                        .with_variant(if self.board_filter.hide_empty_sprints {
                            gpui_kit::component::button::ButtonVariant::Primary
                        } else {
                            gpui_kit::component::button::ButtonVariant::Secondary
                        })
                        .label("Hide Empty")
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.board_filter.hide_empty_sprints =
                                !this.board_filter.hide_empty_sprints;
                            cx.notify();
                        })),
                )
            })
            .children(statuses.into_iter().take(5).enumerate().map(|(i, st)| {
                let active = self
                    .board_filter
                    .selected_status_names
                    .iter()
                    .any(|s| s.eq_ignore_ascii_case(&st));
                let st_click = st.clone();
                Button::new(("status-filter", i))
                    .xsmall()
                    .with_variant(if active {
                        gpui_kit::component::button::ButtonVariant::Primary
                    } else {
                        gpui_kit::component::button::ButtonVariant::Ghost
                    })
                    .label(st)
                    .on_click(cx.listener(move |this, _, _, cx| {
                        if let Some(pos) = this
                            .board_filter
                            .selected_status_names
                            .iter()
                            .position(|s| s.eq_ignore_ascii_case(&st_click))
                        {
                            this.board_filter.selected_status_names.remove(pos);
                        } else {
                            this.board_filter
                                .selected_status_names
                                .push(st_click.clone());
                        }
                        cx.notify();
                    }))
            }))
            .when(has_filters, |el| {
                el.child(
                    Button::new("clear-board-filters")
                        .ghost()
                        .xsmall()
                        .icon(IconName::X)
                        .label("Clear")
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.board_filter.search_text.clear();
                            this.board_filter.selected_status_names.clear();
                            this.board_filter.selected_assignee_ids.clear();
                            this.my_issues_only = false;
                            this.board_search_input
                                .update(cx, |i, cx| i.set_value("", window, cx));
                            cx.notify();
                        })),
                )
            })
    }

    pub fn render_board_view(
        &self,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();

        let Some(snapshot) = self.board_snapshot.clone() else {
            return v_flex()
                .size_full()
                .items_center()
                .justify_center()
                .gap_3()
                .child(
                    div()
                        .text_sm()
                        .text_color(theme.muted_foreground)
                        .child(if self.board_loading {
                            "Loading Jira board…".to_string()
                        } else if let Some(err) = &self.board_error {
                            format!("Could not load board: {err}")
                        } else {
                            "Configure Jira credentials in Settings (⌘,) or launch with --demo."
                                .to_string()
                        }),
                )
                .when(!self.board_loading, |el| {
                    el.child(
                        h_flex()
                            .gap_2()
                            .child(
                                Button::new("board-retry")
                                    .primary()
                                    .small()
                                    .label("Retry")
                                    .on_click(cx.listener(|this, _, _, cx| this.refresh_board(cx))),
                            )
                            .child(
                                Button::new("board-open-settings")
                                    .secondary()
                                    .small()
                                    .label("Open Settings")
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.open_settings_modal(window, cx);
                                    })),
                            ),
                    )
                })
                .into_any_element();
        };

        let criteria = self.effective_board_criteria();
        let filtered_sections = filter_board_sections(&snapshot, &criteria);

        // Sprint switcher options (all non-backlog sections, fallback to all)
        let sprint_sections: Vec<&BacklogSection> = snapshot
            .sections
            .iter()
            .filter(|s| !s.is_backlog())
            .collect();

        let active_section_id = self
            .selected_board_sprint_id
            .clone()
            .filter(|id| snapshot.sections.iter().any(|s| &s.id == id))
            .or_else(|| {
                snapshot
                    .sections
                    .iter()
                    .find(|s| s.is_active_sprint())
                    .map(|s| s.id.clone())
            })
            .or_else(|| snapshot.sections.first().map(|s| s.id.clone()));

        let displayed_tickets: Vec<Ticket> = active_section_id
            .as_deref()
            .and_then(|sid| filtered_sections.iter().find(|s| s.id == sid))
            .map(|s| s.tickets.clone())
            .unwrap_or_default();

        // Group into Kanban columns ordered by StatusCategory (Todo -> InProgress -> Done)
        let mut columns: BTreeMap<(u8, String), (StatusCategory, Vec<Ticket>)> = BTreeMap::new();
        // Always show baseline columns if board has few tickets
        for ticket in displayed_tickets {
            let order = match ticket.status.category {
                StatusCategory::Todo => 0,
                StatusCategory::InProgress => 1,
                StatusCategory::Done => 2,
            };
            let entry = columns
                .entry((order, ticket.status.name.clone()))
                .or_insert_with(|| (ticket.status.category, Vec::new()));
            entry.1.push(ticket);
        }

        v_flex()
            .size_full()
            .child(self.render_board_filter_bar(&snapshot, false, cx))
            // Sprint selector strip
            .when(!sprint_sections.is_empty(), |el| {
                el.child(
                    h_flex()
                        .w_full()
                        .px_4()
                        .py_2()
                        .gap_1p5()
                        .items_center()
                        .border_b_1()
                        .border_color(theme.border)
                        .child(
                            div()
                                .text_xs()
                                .font_semibold()
                                .text_color(theme.muted_foreground)
                                .mr_1()
                                .child("SPRINT:"),
                        )
                        .children(sprint_sections.iter().enumerate().map(|(idx, sec)| {
                            let is_sel = active_section_id.as_deref() == Some(sec.id.as_str());
                            let sid = sec.id.clone();
                            let label = format!("{} ({})", sec.title(), sec.tickets.len());
                            Button::new(("sprint-pill", idx))
                                .xsmall()
                                .with_variant(if is_sel {
                                    gpui_kit::component::button::ButtonVariant::Primary
                                } else {
                                    gpui_kit::component::button::ButtonVariant::Ghost
                                })
                                .label(label)
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.selected_board_sprint_id = Some(sid.clone());
                                    cx.notify();
                                }))
                        })),
                )
            })
            // Kanban columns horizontal scroll
            .child(
                h_flex()
                    .id("kanban-scroll")
                    .flex_1()
                    .min_h_0()
                    .w_full()
                    .p_4()
                    .gap_3()
                    .items_start()
                    .overflow_x_scrollbar()
                    .when(columns.is_empty(), |el| {
                        el.child(
                            div()
                                .p_6()
                                .text_sm()
                                .text_color(theme.muted_foreground)
                                .child("No matching issues in this sprint."),
                        )
                    })
                    .children(columns.into_iter().enumerate().map(
                        |(col_idx, ((_, status_name), (category, tickets)))| {
                            let (pill_bg, pill_fg, pill_border) = status_pill_colors(category, dark);
                            let total_pts: f64 =
                                tickets.iter().filter_map(|t| t.story_points).sum();

                            v_flex()
                                .w(px(304.0))
                                .flex_shrink_0()
                                .max_h_full()
                                .rounded(px(10.0))
                                .bg(theme.muted.opacity(if dark { 0.55 } else { 0.7 }))
                                .border_1()
                                .border_color(theme.border)
                                .child(
                                    h_flex()
                                        .px_3()
                                        .py_2p5()
                                        .items_center()
                                        .justify_between()
                                        .border_b_1()
                                        .border_color(theme.border.opacity(0.6))
                                        .child(
                                            h_flex()
                                                .items_center()
                                                .gap_2()
                                                .child(
                                                    div()
                                                        .px_2()
                                                        .py(px(2.0))
                                                        .rounded(px(5.0))
                                                        .bg(pill_bg)
                                                        .border_1()
                                                        .border_color(pill_border)
                                                        .text_xs()
                                                        .font_semibold()
                                                        .text_color(pill_fg)
                                                        .child(status_name),
                                                )
                                                .child(
                                                    div()
                                                        .text_xs()
                                                        .font_medium()
                                                        .text_color(theme.muted_foreground)
                                                        .child(tickets.len().to_string()),
                                                ),
                                        )
                                        .when(total_pts > 0.0, |h| {
                                            h.child(
                                                div()
                                                    .text_xs()
                                                    .text_color(theme.muted_foreground)
                                                    .child(format!(
                                                        "{} pts",
                                                        format_story_points(total_pts)
                                                    )),
                                            )
                                        }),
                                )
                                .child(
                                    v_flex()
                                        .id(("kanban-col-scroll", col_idx))
                                        .flex_1()
                                        .min_h_0()
                                        .p_2()
                                        .gap_2()
                                        .overflow_y_scrollbar()
                                        .children(tickets.into_iter().enumerate().map(
                                            |(card_idx, ticket)| {
                                                self.render_kanban_card(
                                                    col_idx * 1000 + card_idx,
                                                    ticket,
                                                    cx,
                                                )
                                            },
                                        )),
                                )
                        },
                    )),
            )
            .into_any_element()
    }

    fn render_kanban_card(
        &self,
        id: usize,
        ticket: Ticket,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();
        let (card_bg, card_border) = card_colors(dark);
        let type_col = issue_type_color(&ticket.issue_type_name, dark);
        let prio_col = priority_color(ticket.priority_name.as_deref(), dark);

        let open_key = ticket.key.clone();
        let open_sum = ticket.summary.clone();
        let open_type = ticket.issue_type_name.clone();

        v_flex()
            .id(("board-card", id))
            .w_full()
            .p_3()
            .gap_2()
            .rounded(px(8.0))
            .bg(card_bg)
            .border_1()
            .border_color(card_border)
            .cursor_pointer()
            .hover(|h| h.border_color(theme.primary.opacity(0.7)))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.open_ticket(&open_key, Some(&open_sum), Some(&open_type), cx);
            }))
            .child(
                h_flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        h_flex()
                            .items_center()
                            .gap_1p5()
                            .child(div().w(px(7.0)).h(px(7.0)).rounded_full().bg(type_col))
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .text_color(theme.muted_foreground)
                                    .child(ticket.key.clone()),
                            ),
                    )
                    .when_some(ticket.priority_name.clone(), |h, prio| {
                        h.child(
                            div()
                                .text_xs()
                                .font_medium()
                                .text_color(prio_col)
                                .child(prio),
                        )
                    }),
            )
            .child(
                div()
                    .text_sm()
                    .font_medium()
                    .text_color(theme.foreground)
                    .line_height(px(18.0))
                    .child(ticket.summary.clone()),
            )
            .child(
                h_flex()
                    .items_center()
                    .justify_between()
                    .pt_1()
                    .child(
                        h_flex()
                            .items_center()
                            .gap_1p5()
                            .child(
                                div()
                                    .px_1p5()
                                    .py(px(1.0))
                                    .rounded(px(4.0))
                                    .bg(theme.muted)
                                    .text_xs()
                                    .text_color(theme.muted_foreground)
                                    .child(ticket.issue_type_name.clone()),
                            )
                            .when_some(ticket.story_points, |h, pts| {
                                h.child(
                                    div()
                                        .px_1p5()
                                        .py(px(1.0))
                                        .rounded(px(999.0))
                                        .bg(theme.accent)
                                        .text_xs()
                                        .font_semibold()
                                        .text_color(theme.accent_foreground)
                                        .child(format_story_points(pts)),
                                )
                            }),
                    )
                    .when_some(ticket.assignee.clone(), |h, assignee| {
                        h.child(
                            h_flex()
                                .items_center()
                                .gap_1()
                                .child(
                                    div()
                                        .w(px(20.0))
                                        .h(px(20.0))
                                        .rounded_full()
                                        .bg(theme.primary.opacity(0.2))
                                        .text_color(theme.primary)
                                        .text_xs()
                                        .font_semibold()
                                        .flex()
                                        .items_center()
                                        .justify_center()
                                        .child(initials(&assignee.display_name)),
                                ),
                        )
                    }),
            )
    }

    pub fn render_backlog_view(
        &self,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();

        let Some(snapshot) = self.board_snapshot.clone() else {
            return v_flex()
                .size_full()
                .items_center()
                .justify_center()
                .child(
                    div()
                        .text_sm()
                        .text_color(theme.muted_foreground)
                        .child(if self.board_loading {
                            "Loading backlog…"
                        } else {
                            "No backlog loaded yet."
                        }),
                )
                .into_any_element();
        };

        let criteria = self.effective_board_criteria();
        let sections = filter_board_sections(&snapshot, &criteria);
        let active_sprint = snapshot
            .sections
            .iter()
            .find(|s| s.is_active_sprint())
            .and_then(|s| s.sprint().map(|sp| (s.id.clone(), sp.id, sp.name.clone())));

        v_flex()
            .size_full()
            .child(self.render_board_filter_bar(&snapshot, true, cx))
            .child(
                v_flex()
                    .id("backlog-scroll")
                    .flex_1()
                    .min_h_0()
                    .p_4()
                    .gap_3()
                    .overflow_y_scrollbar()
                    .children(sections.into_iter().enumerate().map(|(s_idx, section)| {
                        let expanded = self.expanded_backlog_sections.contains(&section.id);
                        let toggle_id = section.id.clone();
                        let (card_bg, card_border) = card_colors(dark);
                        let is_backlog = section.is_backlog();

                        v_flex()
                            .w_full()
                            .rounded(px(9.0))
                            .bg(card_bg)
                            .border_1()
                            .border_color(card_border)
                            .child(
                                h_flex()
                                    .id(("backlog-sec-hdr", s_idx))
                                    .px_3()
                                    .py_2p5()
                                    .items_center()
                                    .justify_between()
                                    .cursor_pointer()
                                    .hover(|h| h.bg(theme.accent.opacity(0.4)))
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        if this.expanded_backlog_sections.contains(&toggle_id) {
                                            this.expanded_backlog_sections.remove(&toggle_id);
                                        } else {
                                            this.expanded_backlog_sections
                                                .insert(toggle_id.clone());
                                        }
                                        cx.notify();
                                    }))
                                    .child(
                                        h_flex()
                                            .items_center()
                                            .gap_2()
                                            .child(
                                                Icon::new(if expanded {
                                                    IconName::ChevronDown
                                                } else {
                                                    IconName::ChevronRight
                                                })
                                                .xsmall(),
                                            )
                                            .child(
                                                div()
                                                    .text_sm()
                                                    .font_semibold()
                                                    .child(section.title().to_string()),
                                            )
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(theme.muted_foreground)
                                                    .child(format!("{} issues", section.tickets.len())),
                                            ),
                                    )
                                    .child(
                                        h_flex()
                                            .items_center()
                                            .gap_2()
                                            .child(self.points_chip(
                                                "To Do",
                                                section.points_summary.todo,
                                                StatusCategory::Todo,
                                                dark,
                                            ))
                                            .child(self.points_chip(
                                                "In Prog",
                                                section.points_summary.in_progress,
                                                StatusCategory::InProgress,
                                                dark,
                                            ))
                                            .child(self.points_chip(
                                                "Done",
                                                section.points_summary.done,
                                                StatusCategory::Done,
                                                dark,
                                            )),
                                    ),
                            )
                            .when(expanded, |el| {
                                el.child(
                                    v_flex()
                                        .border_t_1()
                                        .border_color(theme.border.opacity(0.6))
                                        .when(section.tickets.is_empty(), |v| {
                                            v.child(
                                                div()
                                                    .px_4()
                                                    .py_3()
                                                    .text_xs()
                                                    .text_color(theme.muted_foreground)
                                                    .child("No tickets in this section."),
                                            )
                                        })
                                        .children(section.tickets.into_iter().enumerate().map(
                                            |(t_idx, ticket)| {
                                                let (sbg, sfg, sborder) =
                                                    status_pill_colors(ticket.status.category, dark);
                                                let t_dot =
                                                    issue_type_color(&ticket.issue_type_name, dark);
                                                let open_k = ticket.key.clone();
                                                let open_s = ticket.summary.clone();
                                                let open_t = ticket.issue_type_name.clone();
                                                let move_key = ticket.key.clone();
                                                let target_sprint = active_sprint.clone();

                                                h_flex()
                                                    .id(("bl-row", s_idx * 1000 + t_idx))
                                                    .w_full()
                                                    .px_3()
                                                    .py_2()
                                                    .gap_2p5()
                                                    .items_center()
                                                    .border_b_1()
                                                    .border_color(theme.border.opacity(0.35))
                                                    .cursor_pointer()
                                                    .hover(|h| h.bg(theme.accent.opacity(0.45)))
                                                    .on_click(cx.listener(move |this, _, _, cx| {
                                                        this.open_ticket(
                                                            &open_k,
                                                            Some(&open_s),
                                                            Some(&open_t),
                                                            cx,
                                                        );
                                                    }))
                                                    .child(
                                                        div()
                                                            .w(px(7.0))
                                                            .h(px(7.0))
                                                            .rounded_full()
                                                            .flex_shrink_0()
                                                            .bg(t_dot),
                                                    )
                                                    .child(
                                                        div()
                                                            .w(px(92.0))
                                                            .flex_shrink_0()
                                                            .text_xs()
                                                            .font_semibold()
                                                            .text_color(theme.muted_foreground)
                                                            .child(ticket.key.clone()),
                                                    )
                                                    .child(
                                                        div()
                                                            .flex_1()
                                                            .min_w_0()
                                                            .text_sm()
                                                            .truncate()
                                                            .child(ticket.summary.clone()),
                                                    )
                                                    .child(
                                                        div()
                                                            .px_2()
                                                            .py(px(1.5))
                                                            .rounded(px(4.0))
                                                            .bg(sbg)
                                                            .border_1()
                                                            .border_color(sborder)
                                                            .text_xs()
                                                            .font_medium()
                                                            .text_color(sfg)
                                                            .child(ticket.status.name.clone()),
                                                    )
                                                    .when_some(ticket.story_points, |r, pts| {
                                                        r.child(
                                                            div()
                                                                .w(px(28.0))
                                                                .text_center()
                                                                .rounded(px(999.0))
                                                                .bg(theme.muted)
                                                                .text_xs()
                                                                .font_semibold()
                                                                .child(format_story_points(pts)),
                                                        )
                                                    })
                                                    .when_some(ticket.assignee.clone(), |r, a| {
                                                        r.child(
                                                            div()
                                                                .w(px(22.0))
                                                                .h(px(22.0))
                                                                .rounded_full()
                                                                .bg(theme.primary.opacity(0.2))
                                                                .text_color(theme.primary)
                                                                .text_xs()
                                                                .font_semibold()
                                                                .flex()
                                                                .items_center()
                                                                .justify_center()
                                                                .child(initials(&a.display_name)),
                                                        )
                                                    })
                                                    .when(is_backlog, |r| {
                                                        r.when_some(
                                                            target_sprint,
                                                            |r, (dest_id, sid, _)| {
                                                                let mk = move_key.clone();
                                                                r.child(
                                                                    Button::new((
                                                                        "move-sprint",
                                                                        s_idx * 1000 + t_idx,
                                                                    ))
                                                                    .ghost()
                                                                    .xsmall()
                                                                    .label("→ Sprint")
                                                                    .on_click(cx.listener(
                                                                        move |this, _, _, cx| {
                                                                            cx.stop_propagation();
                                                                            this.move_backlog_issue(
                                                                                mk.clone(),
                                                                                dest_id.clone(),
                                                                                Some(sid),
                                                                                cx,
                                                                            );
                                                                        },
                                                                    )),
                                                                )
                                                            },
                                                        )
                                                    })
                                            },
                                        )),
                                )
                            })
                    })),
            )
            .into_any_element()
    }

    fn points_chip(
        &self,
        label: &str,
        points: f64,
        category: StatusCategory,
        dark: bool,
    ) -> impl IntoElement {
        let (bg, fg, border) = status_pill_colors(category, dark);
        div()
            .px_2()
            .py(px(1.0))
            .rounded(px(999.0))
            .bg(bg)
            .border_1()
            .border_color(border)
            .text_xs()
            .text_color(fg)
            .child(format!("{label}: {}", format_story_points(points)))
    }

    fn move_backlog_issue(
        &mut self,
        key: String,
        dest_section_id: String,
        sprint_id: Option<i64>,
        cx: &mut Context<Self>,
    ) {
        let key_c = key.clone();
        let rx = self.service.spawn(move |core| async move {
            core.move_issue_to_section(key_c, dest_section_id, sprint_id, None)
                .await
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast(format!("Moved {key}"), false, cx);
                    this.refresh_board(cx);
                }
                Err(e) => this.show_toast(format!("Move failed: {e}"), true, cx),
            });
        })
        .detach();
    }
}
