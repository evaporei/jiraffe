use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::{ActiveTheme as _, Icon, Sizable as _, StyledExt as _, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    Context, InteractiveElement as _, IntoElement, MouseButton, ParentElement as _,
    StatefulInteractiveElement as _, Styled as _, div, px,
};

use crate::app::JiraffeApp;
use crate::state::WorkspaceRoute;
use crate::theme::issue_type_color;
use crate::utils::initials;

impl JiraffeApp {
    pub fn render_sidebar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();
        let current = self.nav.current.clone();
        let board_count = self
            .board_snapshot
            .as_ref()
            .map(|b| b.total_issue_count())
            .unwrap_or(0);

        v_flex()
            .w(px(236.0))
            .flex_shrink_0()
            .h_full()
            .bg(theme.sidebar)
            .border_r_1()
            .border_color(theme.sidebar_border)
            .child(
                // Primary Workspace Navigation
                v_flex()
                    .p_2()
                    .gap(px(2.0))
                    .child(
                        div()
                            .px_2()
                            .py_1()
                            .text_xs()
                            .font_semibold()
                            .text_color(theme.muted_foreground)
                            .child("WORKSPACE"),
                    )
                    .child(self.sidebar_nav_item(
                        "nav-board",
                        IconName::LayoutGrid,
                        "Board",
                        (board_count > 0).then(|| board_count.to_string()),
                        matches!(current, WorkspaceRoute::Board),
                        WorkspaceRoute::Board,
                        cx,
                    ))
                    .child(self.sidebar_nav_item(
                        "nav-backlog",
                        IconName::ListTodo,
                        "Backlog",
                        None,
                        matches!(current, WorkspaceRoute::Backlog),
                        WorkspaceRoute::Backlog,
                        cx,
                    ))
                    .child(self.sidebar_nav_item(
                        "nav-tempo",
                        IconName::CalendarClock,
                        "Tempo",
                        self.tempo_week.as_ref().map(|w| {
                            crate::utils::format_duration_compact(w.total_logged_seconds())
                        }),
                        matches!(current, WorkspaceRoute::Tempo),
                        WorkspaceRoute::Tempo,
                        cx,
                    )),
            )
            .child(div().h(px(1.0)).mx_2().bg(theme.sidebar_border))
            .child(
                // Scrollable Tabs & Recents
                v_flex()
                    .id("sidebar-scroll")
                    .flex_1()
                    .min_h_0()
                    .p_2()
                    .gap_3()
                    .overflow_y_scrollbar()
                    .child(
                        v_flex()
                            .gap(px(2.0))
                            .child(
                                h_flex()
                                    .px_2()
                                    .py_1()
                                    .items_center()
                                    .justify_between()
                                    .child(
                                        div()
                                            .text_xs()
                                            .font_semibold()
                                            .text_color(theme.muted_foreground)
                                            .child(format!("OPEN TABS ({})", self.nav.open_tabs.len())),
                                    ),
                            )
                            .when(self.nav.open_tabs.is_empty(), |el| {
                                el.child(
                                    div()
                                        .px_2()
                                        .py_2()
                                        .text_xs()
                                        .text_color(theme.muted_foreground)
                                        .child("Click any ticket to open a tab."),
                                )
                            })
                            .children(self.nav.open_tabs.iter().enumerate().map(|(idx, tab)| {
                                let is_active = matches!(
                                    &current,
                                    WorkspaceRoute::Ticket(k) if k.eq_ignore_ascii_case(&tab.key)
                                );
                                let key_open = tab.key.clone();
                                let key_close = tab.key.clone();
                                let key_mid = tab.key.clone();
                                let dot_color = issue_type_color(&tab.issue_type_name, dark);

                                h_flex()
                                    .id(("tab-row", idx))
                                    .w_full()
                                    .px_2()
                                    .py_1p5()
                                    .rounded(px(6.0))
                                    .items_center()
                                    .gap_2()
                                    .cursor_pointer()
                                    .when(is_active, |d| {
                                        d.bg(theme.sidebar_accent)
                                            .text_color(theme.sidebar_accent_foreground)
                                    })
                                    .when(!is_active, |d| {
                                        d.text_color(theme.sidebar_foreground)
                                            .hover(|h| h.bg(theme.sidebar_accent.opacity(0.6)))
                                    })
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.navigate_to(
                                            WorkspaceRoute::Ticket(key_open.clone()),
                                            cx,
                                        );
                                    }))
                                    .on_mouse_down(
                                        MouseButton::Middle,
                                        cx.listener(move |this, _, _, cx| {
                                            this.close_ticket_tab(&key_mid, cx);
                                        }),
                                    )
                                    .child(
                                        div()
                                            .w(px(7.0))
                                            .h(px(7.0))
                                            .flex_shrink_0()
                                            .rounded_full()
                                            .bg(dot_color),
                                    )
                                    .child(
                                        v_flex()
                                            .flex_1()
                                            .min_w_0()
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .font_semibold()
                                                    .truncate()
                                                    .child(tab.key.clone()),
                                            )
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(theme.muted_foreground)
                                                    .truncate()
                                                    .child(tab.summary.clone()),
                                            ),
                                    )
                                    .child(
                                        Button::new(("close-tab", idx))
                                            .ghost()
                                            .xsmall()
                                            .compact()
                                            .icon(IconName::X)
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                cx.stop_propagation();
                                                this.close_ticket_tab(&key_close, cx);
                                            })),
                                    )
                            })),
                    )
                    .when(!self.nav.recents.is_empty(), |el| {
                        el.child(
                            v_flex()
                                .gap(px(2.0))
                                .child(
                                    div()
                                        .px_2()
                                        .py_1()
                                        .text_xs()
                                        .font_semibold()
                                        .text_color(theme.muted_foreground)
                                        .child("RECENT"),
                                )
                                .children(self.nav.recents.iter().take(8).enumerate().map(
                                    |(idx, rec)| {
                                        let key = rec.key.clone();
                                        let sum = rec.summary.clone();
                                        let itype = rec.issue_type_name.clone();
                                        let dot = issue_type_color(&rec.issue_type_name, dark);
                                        h_flex()
                                            .id(("recent-row", idx))
                                            .w_full()
                                            .px_2()
                                            .py_1()
                                            .rounded(px(5.0))
                                            .items_center()
                                            .gap_2()
                                            .cursor_pointer()
                                            .hover(|h| h.bg(theme.sidebar_accent.opacity(0.5)))
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                this.open_ticket(
                                                    &key,
                                                    sum.as_deref(),
                                                    Some(&itype),
                                                    cx,
                                                );
                                            }))
                                            .child(
                                                div()
                                                    .w(px(6.0))
                                                    .h(px(6.0))
                                                    .flex_shrink_0()
                                                    .rounded_full()
                                                    .bg(dot),
                                            )
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .font_medium()
                                                    .text_color(theme.sidebar_foreground)
                                                    .child(rec.key.clone()),
                                            )
                                            .when_some(rec.summary.clone(), |row, s| {
                                                row.child(
                                                    div()
                                                        .flex_1()
                                                        .min_w_0()
                                                        .text_xs()
                                                        .text_color(theme.muted_foreground)
                                                        .truncate()
                                                        .child(s),
                                                )
                                            })
                                    },
                                )),
                        )
                    }),
            )
            // User footer
            .when_some(self.current_user.clone(), |el, user| {
                let badge = initials(&user.display_name);
                el.child(
                    h_flex()
                        .px_3()
                        .py_2()
                        .border_t_1()
                        .border_color(theme.sidebar_border)
                        .items_center()
                        .gap_2()
                        .child(
                            div()
                                .w(px(24.0))
                                .h(px(24.0))
                                .rounded_full()
                                .bg(theme.primary.opacity(0.2))
                                .text_color(theme.primary)
                                .text_xs()
                                .font_semibold()
                                .flex()
                                .items_center()
                                .justify_center()
                                .child(badge),
                        )
                        .child(
                            v_flex()
                                .flex_1()
                                .min_w_0()
                                .child(
                                    div()
                                        .text_xs()
                                        .font_medium()
                                        .truncate()
                                        .child(user.display_name),
                                )
                                .when_some(
                                    self.config.as_ref().map(|c| c.email.clone()),
                                    |v, email| {
                                        v.child(
                                            div()
                                                .text_xs()
                                                .text_color(theme.muted_foreground)
                                                .truncate()
                                                .child(email),
                                        )
                                    },
                                ),
                        ),
                )
            })
    }

    #[allow(clippy::too_many_arguments)]
    fn sidebar_nav_item(
        &self,
        id: &'static str,
        icon: IconName,
        label: &'static str,
        badge: Option<String>,
        active: bool,
        route: WorkspaceRoute,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        h_flex()
            .id(id)
            .w_full()
            .px_2p5()
            .py_1p5()
            .rounded(px(6.0))
            .items_center()
            .justify_between()
            .cursor_pointer()
            .when(active, |d| {
                d.bg(theme.sidebar_accent)
                    .text_color(theme.sidebar_accent_foreground)
                    .font_semibold()
            })
            .when(!active, |d| {
                d.text_color(theme.sidebar_foreground)
                    .hover(|h| h.bg(theme.sidebar_accent.opacity(0.55)))
            })
            .on_click(cx.listener(move |this, _, _, cx| {
                this.navigate_to(route.clone(), cx);
            }))
            .child(
                h_flex()
                    .items_center()
                    .gap_2()
                    .child(Icon::new(icon).xsmall())
                    .child(div().text_sm().child(label)),
            )
            .when_some(badge, |el, b| {
                el.child(
                    div()
                        .px_1p5()
                        .py(px(1.0))
                        .rounded(px(999.0))
                        .bg(theme.muted)
                        .text_xs()
                        .text_color(theme.muted_foreground)
                        .child(b),
                )
            })
    }
}
