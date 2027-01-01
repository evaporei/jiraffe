use gpui_kit::assets::IconName;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::{Input, Textarea};
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::text::TextView;
use gpui_kit::component::{ActiveTheme as _, Icon, Sizable as _, StyledExt as _, h_flex, v_flex};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::{
    Context, Focusable as _, InteractiveElement as _, IntoElement, ParentElement as _,
    StatefulInteractiveElement as _, Styled as _, Window, div, px,
};

use jiraffe_core::models::{
    Assignee, DynamicFieldValue, JiraPriorityOption, PullRequestStatus, TicketDetail,
    format_story_points,
};
use jiraffe_core::state::MentionHelper;

use crate::app::{InspectorPicker, JiraffeApp};
use crate::theme::{card_colors, issue_type_color, priority_color, status_pill_colors};
use crate::utils::{
    format_epoch_ms, initials, open_external_url, rich_blocks_to_markdown,
};

impl JiraffeApp {
    pub fn render_ticket_detail_view(
        &self,
        key: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let dark = theme.is_dark();

        let Some(detail) = self.ticket_cache.peek(key).cloned() else {
            return v_flex()
                .size_full()
                .items_center()
                .justify_center()
                .gap_3()
                .child(
                    div()
                        .text_sm()
                        .text_color(theme.muted_foreground)
                        .child(if self.active_ticket_loading {
                            format!("Loading {key}…")
                        } else if let Some(err) = &self.active_ticket_error {
                            format!("Failed to load {key}: {err}")
                        } else {
                            format!("Ticket {key} not loaded.")
                        }),
                )
                .when(!self.active_ticket_loading, |el| {
                    let retry_key = key.to_string();
                    el.child(
                        Button::new("retry-ticket")
                            .primary()
                            .small()
                            .label("Retry")
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.load_ticket(&retry_key, true, cx);
                            })),
                    )
                })
                .into_any_element();
        };

        h_flex()
            .size_full()
            .child(
                // Left/Center Main Scrollable Content
                v_flex()
                    .flex_1()
                    .min_w_0()
                    .h_full()
                    .when(self.show_find_bar, |el| el.child(self.render_find_bar(cx)))
                    .child(
                        v_flex()
                            .id("ticket-main-scroll")
                            .flex_1()
                            .min_h_0()
                            .px_6()
                            .py_5()
                            .gap_5()
                            .overflow_y_scrollbar()
                            .child(self.render_ticket_header(&detail, dark, cx))
                            .child(self.render_ticket_description(&detail, dark, cx))
                            .when(!detail.subtasks.is_empty(), |el| {
                                el.child(self.render_subtasks_section(&detail, dark, cx))
                            })
                            .when(!detail.linked_issues.is_empty(), |el| {
                                el.child(self.render_linked_issues_section(&detail, dark, cx))
                            })
                            .when(!detail.pull_requests.is_empty(), |el| {
                                el.child(self.render_prs_section(&detail, dark))
                            })
                            .child(self.render_comments_section(&detail, dark, window, cx)),
                    ),
            )
            // Right Inspector Panel
            .when(self.inspector_visible, |el| {
                el.child(self.render_ticket_inspector(&detail, dark, cx))
            })
            .into_any_element()
    }

    fn render_find_bar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme().clone();
        let total = self.find_matches.len();
        let status_text = if total == 0 {
            if self.find_input.read(cx).value().is_empty() {
                String::new()
            } else {
                "0 matches".into()
            }
        } else {
            let section = self
                .find_matches
                .get(self.find_index)
                .map(|m| m.section_label.as_str())
                .unwrap_or("");
            format!("{}/{} · {}", self.find_index + 1, total, section)
        };

        h_flex()
            .w_full()
            .px_4()
            .py_2()
            .gap_2()
            .items_center()
            .bg(theme.muted)
            .border_b_1()
            .border_color(theme.border)
            .child(
                div()
                    .w(px(280.0))
                    .child(Input::new(&self.find_input).small().cleanable(true)),
            )
            .child(
                div()
                    .text_xs()
                    .text_color(theme.muted_foreground)
                    .child(status_text),
            )
            .child(
                Button::new("find-prev")
                    .ghost()
                    .xsmall()
                    .icon(IconName::ChevronUp)
                    .on_click(cx.listener(|this, _, _, cx| {
                        if !this.find_matches.is_empty() {
                            this.find_index = if this.find_index == 0 {
                                this.find_matches.len() - 1
                            } else {
                                this.find_index - 1
                            };
                            cx.notify();
                        }
                    })),
            )
            .child(
                Button::new("find-next")
                    .ghost()
                    .xsmall()
                    .icon(IconName::ChevronDown)
                    .on_click(cx.listener(|this, _, _, cx| {
                        if !this.find_matches.is_empty() {
                            this.find_index = (this.find_index + 1) % this.find_matches.len();
                            cx.notify();
                        }
                    })),
            )
            .child(
                Button::new("find-close")
                    .ghost()
                    .xsmall()
                    .icon(IconName::X)
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.show_find_bar = false;
                        cx.notify();
                    })),
            )
    }

    fn render_ticket_header(
        &self,
        detail: &TicketDetail,
        dark: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let type_col = issue_type_color(&detail.issue_type_name, dark);
        let (sbg, sfg, sborder) = status_pill_colors(detail.status.category, dark);

        v_flex()
            .gap_2()
            .child(
                h_flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        h_flex()
                            .items_center()
                            .gap_2()
                            .when_some(detail.parent.clone(), |h, parent| {
                                let pkey = parent.key.clone();
                                let psum = parent.summary.clone();
                                let ptype = parent.issue_type_name.clone();
                                h.child(
                                    Button::new("parent-link")
                                        .ghost()
                                        .xsmall()
                                        .label(parent.key)
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.open_ticket(
                                                &pkey,
                                                psum.as_deref(),
                                                ptype.as_deref(),
                                                cx,
                                            );
                                        })),
                                )
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(theme.muted_foreground)
                                        .child("/"),
                                )
                            })
                            .child(div().w(px(8.0)).h(px(8.0)).rounded_full().bg(type_col))
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .text_color(theme.muted_foreground)
                                    .child(format!("{} · {}", detail.key, detail.issue_type_name)),
                            ),
                    )
                    .child(
                        div()
                            .px_2p5()
                            .py_1()
                            .rounded(px(6.0))
                            .bg(sbg)
                            .border_1()
                            .border_color(sborder)
                            .text_xs()
                            .font_semibold()
                            .text_color(sfg)
                            .child(detail.status.name.clone()),
                    ),
            )
            .child(if self.editing_summary {
                h_flex()
                    .gap_2()
                    .items_center()
                    .child(div().flex_1().child(Input::new(&self.summary_input)))
                    .child(
                        Button::new("save-summary")
                            .primary()
                            .small()
                            .label("Save")
                            .on_click(cx.listener(|this, _, _, cx| this.save_summary(cx))),
                    )
                    .child(
                        Button::new("cancel-summary")
                            .ghost()
                            .small()
                            .label("Cancel")
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.editing_summary = false;
                                cx.notify();
                            })),
                    )
                    .into_any_element()
            } else {
                h_flex()
                    .items_start()
                    .justify_between()
                    .gap_2()
                    .child(
                        div()
                            .flex_1()
                            .text_xl()
                            .font_semibold()
                            .line_height(px(28.0))
                            .text_color(theme.foreground)
                            .child(detail.summary.clone()),
                    )
                    .child(
                        Button::new("edit-summary-btn")
                            .ghost()
                            .xsmall()
                            .icon(IconName::Pencil)
                            .tooltip("Edit Summary")
                            .on_click(cx.listener(|this, _, window, cx| {
                                this.begin_edit_summary(window, cx);
                            })),
                    )
                    .into_any_element()
            })
    }

    fn render_ticket_description(
        &self,
        detail: &TicketDetail,
        dark: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let (card_bg, card_border) = card_colors(dark);
        let md = rich_blocks_to_markdown(&detail.description_blocks);

        v_flex()
            .p_4()
            .gap_3()
            .rounded(px(10.0))
            .bg(card_bg)
            .border_1()
            .border_color(card_border)
            .child(
                h_flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .text_xs()
                            .font_semibold()
                            .text_color(theme.muted_foreground)
                            .child("DESCRIPTION"),
                    )
                    .when(!self.editing_description, |h| {
                        h.child(
                            Button::new("edit-desc-btn")
                                .ghost()
                                .xsmall()
                                .icon(IconName::Pencil)
                                .label("Edit")
                                .on_click(cx.listener(|this, _, window, cx| {
                                    this.begin_edit_description(window, cx);
                                })),
                        )
                    }),
            )
            .child(if self.editing_description {
                v_flex()
                    .gap_2()
                    .child(Textarea::new(&self.description_input))
                    .child(
                        h_flex()
                            .justify_end()
                            .gap_2()
                            .child(
                                Button::new("cancel-desc")
                                    .ghost()
                                    .small()
                                    .label("Cancel")
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.editing_description = false;
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("save-desc")
                                    .primary()
                                    .small()
                                    .label("Save Description")
                                    .on_click(
                                        cx.listener(|this, _, _, cx| this.save_description(cx)),
                                    ),
                            ),
                    )
                    .into_any_element()
            } else if md.trim().is_empty() {
                div()
                    .text_sm()
                    .text_color(theme.muted_foreground)
                    .child("No description provided.")
                    .into_any_element()
            } else {
                TextView::markdown(("desc-md", detail.updated_ms.unwrap_or(0) as usize), md)
                    .selectable(true)
                    .into_any_element()
            })
    }

    fn render_subtasks_section(
        &self,
        detail: &TicketDetail,
        dark: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let (card_bg, card_border) = card_colors(dark);
        v_flex()
            .p_4()
            .gap_2()
            .rounded(px(10.0))
            .bg(card_bg)
            .border_1()
            .border_color(card_border)
            .child(
                div()
                    .text_xs()
                    .font_semibold()
                    .text_color(theme.muted_foreground)
                    .child(format!("SUBTASKS ({})", detail.subtasks.len())),
            )
            .children(detail.subtasks.iter().enumerate().map(|(i, sub)| {
                let (sbg, sfg, sborder) = status_pill_colors(sub.status.category, dark);
                let k = sub.key.clone();
                let s = sub.summary.clone();
                let t = sub.issue_type_name.clone();
                h_flex()
                    .id(("subtask-row", i))
                    .px_2p5()
                    .py_1p5()
                    .rounded(px(6.0))
                    .items_center()
                    .gap_2()
                    .cursor_pointer()
                    .hover(|h| h.bg(theme.accent.opacity(0.5)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.open_ticket(&k, Some(&s), Some(&t), cx);
                    }))
                    .child(
                        div()
                            .text_xs()
                            .font_semibold()
                            .text_color(theme.link)
                            .child(sub.key.clone()),
                    )
                    .child(div().flex_1().min_w_0().text_sm().truncate().child(sub.summary.clone()))
                    .child(
                        div()
                            .px_2()
                            .py(px(1.0))
                            .rounded(px(4.0))
                            .bg(sbg)
                            .border_1()
                            .border_color(sborder)
                            .text_xs()
                            .text_color(sfg)
                            .child(sub.status.name.clone()),
                    )
            }))
    }

    fn render_linked_issues_section(
        &self,
        detail: &TicketDetail,
        dark: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let (card_bg, card_border) = card_colors(dark);
        v_flex()
            .p_4()
            .gap_2()
            .rounded(px(10.0))
            .bg(card_bg)
            .border_1()
            .border_color(card_border)
            .child(
                div()
                    .text_xs()
                    .font_semibold()
                    .text_color(theme.muted_foreground)
                    .child(format!("LINKED ISSUES ({})", detail.linked_issues.len())),
            )
            .children(detail.linked_issues.iter().enumerate().map(|(i, li)| {
                let (sbg, sfg, sborder) = status_pill_colors(li.status.category, dark);
                let k = li.key.clone();
                let s = li.summary.clone();
                let t = li.issue_type_name.clone();
                h_flex()
                    .id(("linked-row", i))
                    .px_2p5()
                    .py_1p5()
                    .rounded(px(6.0))
                    .items_center()
                    .gap_2()
                    .cursor_pointer()
                    .hover(|h| h.bg(theme.accent.opacity(0.5)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.open_ticket(&k, Some(&s), Some(&t), cx);
                    }))
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child(li.relationship.clone()),
                    )
                    .child(
                        div()
                            .text_xs()
                            .font_semibold()
                            .text_color(theme.link)
                            .child(li.key.clone()),
                    )
                    .child(div().flex_1().min_w_0().text_sm().truncate().child(li.summary.clone()))
                    .child(
                        div()
                            .px_2()
                            .py(px(1.0))
                            .rounded(px(4.0))
                            .bg(sbg)
                            .border_1()
                            .border_color(sborder)
                            .text_xs()
                            .text_color(sfg)
                            .child(li.status.name.clone()),
                    )
            }))
    }

    fn render_prs_section(&self, detail: &TicketDetail, dark: bool) -> impl IntoElement {
        let (card_bg, card_border) = card_colors(dark);
        v_flex()
            .p_4()
            .gap_2()
            .rounded(px(10.0))
            .bg(card_bg)
            .border_1()
            .border_color(card_border)
            .child(
                div()
                    .text_xs()
                    .font_semibold()
                    .child(format!("DEVELOPMENT ({} PRs)", detail.pull_requests.len())),
            )
            .children(detail.pull_requests.iter().enumerate().map(|(i, pr)| {
                let url = pr.url.clone();
                let cat = match pr.status {
                    PullRequestStatus::Merged => jiraffe_core::models::StatusCategory::Done,
                    PullRequestStatus::Open => jiraffe_core::models::StatusCategory::InProgress,
                    _ => jiraffe_core::models::StatusCategory::Todo,
                };
                let (sbg, sfg, sborder) = status_pill_colors(cat, dark);
                h_flex()
                    .id(("pr-row", i))
                    .px_2p5()
                    .py_1p5()
                    .rounded(px(6.0))
                    .items_center()
                    .gap_2()
                    .cursor_pointer()
                    .on_click(move |_, _, _| open_external_url(&url))
                    .child(IconName::GitPullRequest)
                    .child(div().flex_1().min_w_0().text_sm().truncate().child(pr.title.clone()))
                    .child(
                        div()
                            .px_2()
                            .py(px(1.0))
                            .rounded(px(4.0))
                            .bg(sbg)
                            .border_1()
                            .border_color(sborder)
                            .text_xs()
                            .text_color(sfg)
                            .child(pr.status.display_label()),
                    )
            }))
    }

    fn render_comments_section(
        &self,
        detail: &TicketDetail,
        dark: bool,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let (card_bg, card_border) = card_colors(dark);
        let thread_items = detail.comment_thread_items();

        v_flex()
            .gap_3()
            .child(
                div()
                    .text_xs()
                    .font_semibold()
                    .text_color(theme.muted_foreground)
                    .child(format!("COMMENTS ({})", detail.comments.len())),
            )
            // Composer card + @mention autocomplete popover
            .child(
                v_flex()
                    .p_3()
                    .gap_2()
                    .rounded(px(10.0))
                    .bg(card_bg)
                    .border_1()
                    .border_color(card_border)
                    .when_some(self.reply_to_comment_id.clone(), |v, rid| {
                        v.child(
                            h_flex()
                                .items_center()
                                .justify_between()
                                .px_2()
                                .py_1()
                                .rounded(px(5.0))
                                .bg(theme.primary.opacity(0.14))
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(theme.primary)
                                        .child(format!("Replying to comment #{rid}")),
                                )
                                .child(
                                    Button::new("cancel-reply")
                                        .ghost()
                                        .xsmall()
                                        .icon(IconName::X)
                                        .on_click(cx.listener(|this, _, _, cx| {
                                            this.reply_to_comment_id = None;
                                            cx.notify();
                                        })),
                                ),
                        )
                    })
                    .when_some(self.editing_comment_id.clone(), |v, eid| {
                        v.child(
                            h_flex()
                                .items_center()
                                .justify_between()
                                .px_2()
                                .py_1()
                                .rounded(px(5.0))
                                .bg(theme.warning.opacity(0.15))
                                .child(
                                    div()
                                        .text_xs()
                                        .text_color(theme.warning)
                                        .child(format!("Editing comment #{eid}")),
                                )
                                .child(
                                    Button::new("cancel-edit-comment")
                                        .ghost()
                                        .xsmall()
                                        .icon(IconName::X)
                                        .on_click(cx.listener(|this, _, window, cx| {
                                            this.editing_comment_id = None;
                                            this.comment_composer
                                                .update(cx, |s, cx| s.set_value("", window, cx));
                                            cx.notify();
                                        })),
                                ),
                        )
                    })
                    .child(Textarea::new(&self.comment_composer))
                    // @mention autocomplete list
                    .when(
                        self.active_mention_query.is_some() && !self.mention_candidates.is_empty(),
                        |v| {
                            v.child(
                                v_flex()
                                    .p_1()
                                    .gap(px(2.0))
                                    .rounded(px(7.0))
                                    .bg(theme.popover)
                                    .border_1()
                                    .border_color(theme.border)
                                    .shadow_md()
                                    .children(self.mention_candidates.iter().enumerate().map(
                                        |(i, user)| {
                                            let u = user.clone();
                                            h_flex()
                                                .id(("mention-cand", i))
                                                .px_2p5()
                                                .py_1p5()
                                                .rounded(px(5.0))
                                                .items_center()
                                                .gap_2()
                                                .cursor_pointer()
                                                .hover(|h| h.bg(theme.accent))
                                                .on_click(cx.listener(
                                                    move |this, _, window, cx| {
                                                        this.apply_mention_candidate(&u, window, cx);
                                                    },
                                                ))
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
                                                        .child(initials(&user.display_name)),
                                                )
                                                .child(
                                                    div()
                                                        .text_sm()
                                                        .child(user.display_name.clone()),
                                                )
                                        },
                                    )),
                            )
                        },
                    )
                    .child(
                        h_flex()
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(theme.muted_foreground)
                                    .child("Type @ to mention · ⌘↵ to post"),
                            )
                            .child(
                                Button::new("post-comment-btn")
                                    .primary()
                                    .small()
                                    .icon(IconName::Send)
                                    .label(if self.editing_comment_id.is_some() {
                                        "Update Comment"
                                    } else if self.reply_to_comment_id.is_some() {
                                        "Post Reply"
                                    } else {
                                        "Comment"
                                    })
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.submit_comment(window, cx);
                                    })),
                            ),
                    ),
            )
            // Threaded comment list
            .children(thread_items.into_iter().enumerate().map(|(idx, item)| {
                let c = item.comment;
                let indent = px((item.depth.min(4) as f32) * 24.0);
                let author_name = c
                    .author
                    .as_ref()
                    .map(|a| a.display_name.clone())
                    .unwrap_or_else(|| "Unknown".into());
                let timestamp = c
                    .created_ms
                    .map(format_epoch_ms)
                    .unwrap_or_default();
                let body_md = rich_blocks_to_markdown(&c.blocks);
                let cid_reply = c.id.clone();
                let cid_edit = c.id.clone();
                let body_for_edit = body_md.clone();
                let reactions = self
                    .comment_reactions
                    .get(&c.id)
                    .cloned()
                    .unwrap_or_default();
                let cid_react_bar = c.id.clone();

                h_flex()
                    .w_full()
                    .pl(indent)
                    .child(
                        v_flex()
                            .flex_1()
                            .p_3()
                            .gap_2()
                            .rounded(px(9.0))
                            .bg(card_bg)
                            .border_1()
                            .border_color(if item.depth > 0 {
                                theme.primary.opacity(0.28)
                            } else {
                                card_border
                            })
                            .child(
                                h_flex()
                                    .items_center()
                                    .justify_between()
                                    .gap_2()
                                    .child(
                                        h_flex()
                                            .items_center()
                                            .gap_2()
                                            .child(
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
                                                    .child(initials(&author_name)),
                                            )
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .font_semibold()
                                                    .child(author_name),
                                            )
                                            .child(
                                                div()
                                                    .text_xs()
                                                    .text_color(theme.muted_foreground)
                                                    .child(timestamp),
                                            ),
                                    )
                                    .child(
                                        h_flex()
                                            .items_center()
                                            .gap_1()
                                            .child(
                                                Button::new(("reply-c", idx))
                                                    .ghost()
                                                    .xsmall()
                                                    .icon(IconName::Reply)
                                                    .label("Reply")
                                                    .on_click(cx.listener(
                                                        move |this, _, window, cx| {
                                                            this.reply_to_comment_id =
                                                                Some(cid_reply.clone());
                                                            this.editing_comment_id = None;
                                                            this.comment_composer
                                                                .focus_handle(cx)
                                                                .focus(window, cx);
                                                            cx.notify();
                                                        },
                                                    )),
                                            )
                                            .child(
                                                Button::new(("edit-c", idx))
                                                    .ghost()
                                                    .xsmall()
                                                    .icon(IconName::Pencil)
                                                    .on_click(cx.listener(
                                                        move |this, _, window, cx| {
                                                            this.editing_comment_id =
                                                                Some(cid_edit.clone());
                                                            this.reply_to_comment_id = None;
                                                            this.comment_composer.update(
                                                                cx,
                                                                |s, cx| {
                                                                    s.set_value(
                                                                        body_for_edit.clone(),
                                                                        window,
                                                                        cx,
                                                                    );
                                                                },
                                                            );
                                                            this.comment_composer
                                                                .focus_handle(cx)
                                                                .focus(window, cx);
                                                            cx.notify();
                                                        },
                                                    )),
                                            ),
                                    ),
                            )
                            .child(
                                TextView::markdown(("comment-md", idx), body_md).selectable(true),
                            )
                            // Reactions bar
                            .child(
                                h_flex()
                                    .items_center()
                                    .gap_1p5()
                                    .flex_wrap()
                                    .children(reactions.into_iter().enumerate().map(
                                        |(r_idx, (emoji, count, mine))| {
                                            let cid = cid_react_bar.clone();
                                            let em = emoji.clone();
                                            Button::new(("react-pill", idx * 32 + r_idx))
                                                .xsmall()
                                                .with_variant(if mine {
                                                    gpui_kit::component::button::ButtonVariant::Primary
                                                } else {
                                                    gpui_kit::component::button::ButtonVariant::Secondary
                                                })
                                                .label(format!("{emoji} {count}"))
                                                .on_click(cx.listener(move |this, _, _, cx| {
                                                    this.toggle_comment_reaction(&cid, &em, cx);
                                                }))
                                        },
                                    ))
                                    .children(["👍", "🚀", "👀"].into_iter().enumerate().map(
                                        |(q_idx, emoji)| {
                                            let cid = cid_react_bar.clone();
                                            Button::new(("quick-react", idx * 8 + q_idx))
                                                .ghost()
                                                .xsmall()
                                                .compact()
                                                .label(emoji)
                                                .on_click(cx.listener(move |this, _, _, cx| {
                                                    this.toggle_comment_reaction(&cid, emoji, cx);
                                                }))
                                        },
                                    )),
                            ),
                    )
            }))
    }

    fn apply_mention_candidate(
        &mut self,
        user: &Assignee,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(active) = self.active_mention_query.clone() else {
            return;
        };
        let current_text = self.comment_composer.read(cx).value().to_string();
        let replaced = MentionHelper::apply_mention(
            user,
            active.start_utf16,
            active.length_utf16,
            &current_text,
        );
        if let Some(acc_id) = &user.account_id {
            self.comment_mentions_map
                .insert(user.display_name.clone(), acc_id.clone());
        }
        self.comment_composer
            .update(cx, |s, cx| s.set_value(replaced.text, window, cx));
        self.active_mention_query = None;
        self.mention_candidates.clear();
        self.comment_composer.focus_handle(cx).focus(window, cx);
        cx.notify();
    }

    fn toggle_comment_reaction(&mut self, comment_id: &str, emoji: &str, cx: &mut Context<Self>) {
        let entry = self
            .comment_reactions
            .entry(comment_id.to_string())
            .or_default();
        if let Some(pos) = entry.iter().position(|(e, _, _)| e == emoji) {
            if entry[pos].2 {
                entry[pos].1 = entry[pos].1.saturating_sub(1);
                entry[pos].2 = false;
                if entry[pos].1 == 0 {
                    entry.remove(pos);
                }
            } else {
                entry[pos].1 += 1;
                entry[pos].2 = true;
            }
        } else {
            entry.push((emoji.to_string(), 1, true));
        }
        cx.notify();
    }

    fn render_ticket_inspector(
        &self,
        detail: &TicketDetail,
        dark: bool,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let theme = cx.theme().clone();
        let (sbg, sfg, sborder) = status_pill_colors(detail.status.category, dark);
        let prio_col = priority_color(detail.priority_name.as_deref(), dark);

        v_flex()
            .id("inspector-scroll")
            .w(px(300.0))
            .flex_shrink_0()
            .h_full()
            .p_4()
            .gap_4()
            .bg(theme.sidebar)
            .border_l_1()
            .border_color(theme.border)
            .overflow_y_scrollbar()
            .child(
                div()
                    .text_xs()
                    .font_semibold()
                    .text_color(theme.muted_foreground)
                    .child("DETAILS"),
            )
            // Status Transition Picker
            .child(
                v_flex()
                    .gap_1p5()
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child("Status"),
                    )
                    .child(
                        h_flex()
                            .id("insp-status-btn")
                            .px_2p5()
                            .py_1p5()
                            .rounded(px(6.0))
                            .bg(sbg)
                            .border_1()
                            .border_color(sborder)
                            .items_center()
                            .justify_between()
                            .cursor_pointer()
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.inspector_picker =
                                    if this.inspector_picker == Some(InspectorPicker::Status) {
                                        None
                                    } else {
                                        Some(InspectorPicker::Status)
                                    };
                                cx.notify();
                            }))
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .text_color(sfg)
                                    .child(detail.status.name.clone()),
                            )
                            .child(Icon::new(IconName::ChevronDown).xsmall()),
                    )
                    .when(self.inspector_picker == Some(InspectorPicker::Status), |v| {
                        v.child(
                            v_flex()
                                .p_1()
                                .gap(px(2.0))
                                .rounded(px(7.0))
                                .bg(theme.popover)
                                .border_1()
                                .border_color(theme.border)
                                .when(self.active_transitions.is_empty(), |l| {
                                    l.child(
                                        div()
                                            .p_2()
                                            .text_xs()
                                            .text_color(theme.muted_foreground)
                                            .child("No transitions available"),
                                    )
                                })
                                .children(self.active_transitions.iter().enumerate().map(
                                    |(i, tr)| {
                                        let tr_c = tr.clone();
                                        let (tbg, tfg, _) =
                                            status_pill_colors(tr.to_status.category, dark);
                                        h_flex()
                                            .id(("tr-opt", i))
                                            .px_2()
                                            .py_1p5()
                                            .rounded(px(5.0))
                                            .items_center()
                                            .justify_between()
                                            .cursor_pointer()
                                            .hover(|h| h.bg(theme.accent))
                                            .on_click(cx.listener(move |this, _, window, cx| {
                                                this.trigger_transition(tr_c.clone(), window, cx);
                                            }))
                                            .child(
                                                div()
                                                    .px_1p5()
                                                    .py(px(1.0))
                                                    .rounded(px(4.0))
                                                    .bg(tbg)
                                                    .text_xs()
                                                    .font_semibold()
                                                    .text_color(tfg)
                                                    .child(tr.name.clone()),
                                            )
                                            .when(tr.has_screen || !tr.fields.is_empty(), |h| {
                                                h.child(
                                                    div()
                                                        .text_xs()
                                                        .text_color(theme.muted_foreground)
                                                        .child("modal…"),
                                                )
                                            })
                                    },
                                )),
                        )
                    }),
            )
            // Assignee Picker
            .child(
                v_flex()
                    .gap_1p5()
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child("Assignee"),
                    )
                    .child(
                        h_flex()
                            .id("insp-assignee-btn")
                            .px_2p5()
                            .py_1p5()
                            .rounded(px(6.0))
                            .bg(theme.muted)
                            .border_1()
                            .border_color(theme.border)
                            .items_center()
                            .justify_between()
                            .cursor_pointer()
                            .on_click(cx.listener(|this, _, window, cx| {
                                if this.inspector_picker == Some(InspectorPicker::Assignee) {
                                    this.inspector_picker = None;
                                } else {
                                    this.inspector_picker = Some(InspectorPicker::Assignee);
                                    this.inspector_user_input
                                        .update(cx, |i, cx| i.set_value("", window, cx));
                                    this.search_inspector_users(String::new(), cx);
                                    this.inspector_user_input.focus_handle(cx).focus(window, cx);
                                }
                                cx.notify();
                            }))
                            .child(
                                div().text_xs().font_medium().child(
                                    detail
                                        .assignee
                                        .as_ref()
                                        .map(|a| a.display_name.clone())
                                        .unwrap_or_else(|| "Unassigned".into()),
                                ),
                            )
                            .child(Icon::new(IconName::ChevronDown).xsmall()),
                    )
                    .when(self.inspector_picker == Some(InspectorPicker::Assignee), |v| {
                        let key_u = detail.key.clone();
                        v.child(
                            v_flex()
                                .p_2()
                                .gap_1p5()
                                .rounded(px(7.0))
                                .bg(theme.popover)
                                .border_1()
                                .border_color(theme.border)
                                .child(Input::new(&self.inspector_user_input).small())
                                .child(
                                    Button::new("unassign-btn")
                                        .ghost()
                                        .xsmall()
                                        .label("Unassigned")
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.update_assignee(key_u.clone(), None, cx);
                                        })),
                                )
                                .children(self.inspector_user_results.iter().enumerate().map(
                                    |(i, u)| {
                                        let user = u.clone();
                                        let k = detail.key.clone();
                                        h_flex()
                                            .id(("ass-opt", i))
                                            .px_2()
                                            .py_1()
                                            .rounded(px(5.0))
                                            .cursor_pointer()
                                            .hover(|h| h.bg(theme.accent))
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                this.update_assignee(
                                                    k.clone(),
                                                    Some(user.clone()),
                                                    cx,
                                                );
                                            }))
                                            .child(div().text_xs().child(u.display_name.clone()))
                                    },
                                )),
                        )
                    }),
            )
            // Priority Picker
            .child(
                v_flex()
                    .gap_1p5()
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child("Priority"),
                    )
                    .child(
                        h_flex()
                            .id("insp-prio-btn")
                            .px_2p5()
                            .py_1p5()
                            .rounded(px(6.0))
                            .bg(theme.muted)
                            .border_1()
                            .border_color(theme.border)
                            .items_center()
                            .justify_between()
                            .cursor_pointer()
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.inspector_picker =
                                    if this.inspector_picker == Some(InspectorPicker::Priority) {
                                        None
                                    } else {
                                        Some(InspectorPicker::Priority)
                                    };
                                cx.notify();
                            }))
                            .child(
                                div()
                                    .text_xs()
                                    .font_semibold()
                                    .text_color(prio_col)
                                    .child(
                                        detail
                                            .priority_name
                                            .clone()
                                            .unwrap_or_else(|| "None".into()),
                                    ),
                            )
                            .child(Icon::new(IconName::ChevronDown).xsmall()),
                    )
                    .when(self.inspector_picker == Some(InspectorPicker::Priority), |v| {
                        v.child(
                            v_flex()
                                .p_1()
                                .gap(px(2.0))
                                .rounded(px(7.0))
                                .bg(theme.popover)
                                .border_1()
                                .border_color(theme.border)
                                .children(self.priorities.iter().enumerate().map(|(i, p)| {
                                    let opt = p.clone();
                                    let k = detail.key.clone();
                                    let pc = priority_color(Some(&p.name), dark);
                                    h_flex()
                                        .id(("prio-opt", i))
                                        .px_2()
                                        .py_1()
                                        .rounded(px(5.0))
                                        .cursor_pointer()
                                        .hover(|h| h.bg(theme.accent))
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.update_priority(k.clone(), opt.clone(), cx);
                                        }))
                                        .child(
                                            div()
                                                .text_xs()
                                                .font_medium()
                                                .text_color(pc)
                                                .child(p.name.clone()),
                                        )
                                })),
                        )
                    }),
            )
            // Story Points
            .child(
                v_flex()
                    .gap_1p5()
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child("Story Points"),
                    )
                    .child(if self.inspector_picker == Some(InspectorPicker::StoryPoints) {
                        let k = detail.key.clone();
                        h_flex()
                            .gap_1()
                            .child(div().flex_1().child(Input::new(&self.inspector_points_input).small()))
                            .child(
                                Button::new("save-pts")
                                    .primary()
                                    .xsmall()
                                    .label("Save")
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        this.save_story_points(k.clone(), cx);
                                    })),
                            )
                            .into_any_element()
                    } else {
                        let cur = detail
                            .story_points
                            .map(format_story_points)
                            .unwrap_or_else(|| "—".into());
                        let init_val = detail
                            .story_points
                            .map(format_story_points)
                            .unwrap_or_default();
                        h_flex()
                            .id("insp-pts-btn")
                            .px_2p5()
                            .py_1p5()
                            .rounded(px(6.0))
                            .bg(theme.muted)
                            .border_1()
                            .border_color(theme.border)
                            .cursor_pointer()
                            .on_click(cx.listener(move |this, _, window, cx| {
                                this.inspector_picker = Some(InspectorPicker::StoryPoints);
                                this.inspector_points_input
                                    .update(cx, |i, cx| i.set_value(init_val.clone(), window, cx));
                                this.inspector_points_input
                                    .focus_handle(cx)
                                    .focus(window, cx);
                                cx.notify();
                            }))
                            .child(div().text_xs().font_medium().child(cur))
                            .into_any_element()
                    }),
            )
            // Labels
            .child(
                v_flex()
                    .gap_1p5()
                    .child(
                        h_flex()
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(theme.muted_foreground)
                                    .child("Labels"),
                            )
                            .child({
                                let joined = detail.labels.join(", ");
                                Button::new("edit-labels-btn")
                                    .ghost()
                                    .xsmall()
                                    .icon(IconName::Pencil)
                                    .on_click(cx.listener(move |this, _, window, cx| {
                                        if this.inspector_picker == Some(InspectorPicker::Labels) {
                                            this.inspector_picker = None;
                                        } else {
                                            this.inspector_picker = Some(InspectorPicker::Labels);
                                            this.inspector_labels_input.update(cx, |i, cx| {
                                                i.set_value(joined.clone(), window, cx);
                                            });
                                            this.inspector_labels_input
                                                .focus_handle(cx)
                                                .focus(window, cx);
                                        }
                                        cx.notify();
                                    }))
                            }),
                    )
                    .when(self.inspector_picker == Some(InspectorPicker::Labels), |v| {
                        let k = detail.key.clone();
                        v.child(
                            h_flex()
                                .gap_1()
                                .child(
                                    div()
                                        .flex_1()
                                        .child(Input::new(&self.inspector_labels_input).small()),
                                )
                                .child(
                                    Button::new("save-labels")
                                        .primary()
                                        .xsmall()
                                        .label("Save")
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            this.save_labels(k.clone(), cx);
                                        })),
                                ),
                        )
                    })
                    .child(
                        h_flex()
                            .gap_1()
                            .flex_wrap()
                            .when(detail.labels.is_empty(), |h| {
                                h.child(
                                    div()
                                        .text_xs()
                                        .text_color(theme.muted_foreground)
                                        .child("None"),
                                )
                            })
                            .children(detail.labels.iter().map(|lbl| {
                                div()
                                    .px_2()
                                    .py(px(1.5))
                                    .rounded(px(999.0))
                                    .bg(theme.accent)
                                    .text_xs()
                                    .text_color(theme.accent_foreground)
                                    .child(lbl.clone())
                            })),
                    ),
            )
            // Reporter & Timestamps
            .when_some(detail.reporter.clone(), |v, rep| {
                v.child(
                    v_flex()
                        .gap_1()
                        .child(
                            div()
                                .text_xs()
                                .text_color(theme.muted_foreground)
                                .child("Reporter"),
                        )
                        .child(div().text_xs().font_medium().child(rep.display_name)),
                )
            })
            // Dynamic Custom Fields
            .when(!detail.dynamic_fields.is_empty(), |v| {
                v.child(div().h(px(1.0)).bg(theme.border)).children(
                    detail
                        .dynamic_fields
                        .iter()
                        .filter_map(|df| {
                            let val_str = match df.value.as_ref()? {
                                DynamicFieldValue::Text { value } => value.clone(),
                                DynamicFieldValue::Date { iso } => iso.clone(),
                                DynamicFieldValue::User { user } => user.display_name.clone(),
                                DynamicFieldValue::Tags { values } => values.join(", "),
                                DynamicFieldValue::RichText { blocks } => {
                                    rich_blocks_to_markdown(blocks)
                                }
                            };
                            if val_str.trim().is_empty() {
                                return None;
                            }
                            Some(
                                v_flex()
                                    .gap(px(2.0))
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(theme.muted_foreground)
                                            .child(df.name.clone()),
                                    )
                                    .child(div().text_xs().child(val_str)),
                            )
                        }),
                )
            })
            // Log Time Shortcut
            .child(div().h(px(1.0)).bg(theme.border))
            .child({
                let d_clone = detail.clone();
                Button::new("insp-log-time")
                    .secondary()
                    .small()
                    .icon(IconName::Clock)
                    .label("Log Time on Ticket")
                    .on_click(cx.listener(move |this, _, window, cx| {
                        let summary = jiraffe_core::models::TempoIssueSummary {
                            id: d_clone.id.parse().unwrap_or(0),
                            key: d_clone.key.clone(),
                            summary: d_clone.summary.clone(),
                            issue_type_name: d_clone.issue_type_name.clone(),
                            status_name: Some(d_clone.status.name.clone()),
                        };
                        let today = jiraffe_core::models::TempoWeekMath::date_key(
                            chrono::Local::now().date_naive(),
                        );
                        this.open_log_time_modal(
                            None,
                            Some(summary),
                            today,
                            9 * 3600,
                            10 * 3600,
                            None,
                            window,
                            cx,
                        );
                    }))
            })
    }

    fn update_assignee(&mut self, key: String, assignee: Option<Assignee>, cx: &mut Context<Self>) {
        self.inspector_picker = None;
        let k = key.clone();
        let rx = self
            .service
            .spawn(move |core| async move { core.update_issue_assignee(k, assignee).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Assignee updated", false, cx);
                    this.load_ticket(&key, true, cx);
                    this.refresh_board(cx);
                }
                Err(e) => this.show_toast(format!("Assignee update failed: {e}"), true, cx),
            });
        })
        .detach();
        cx.notify();
    }

    fn update_priority(
        &mut self,
        key: String,
        priority: JiraPriorityOption,
        cx: &mut Context<Self>,
    ) {
        self.inspector_picker = None;
        let k = key.clone();
        let rx = self
            .service
            .spawn(move |core| async move { core.update_issue_priority(k, priority).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Priority updated", false, cx);
                    this.load_ticket(&key, true, cx);
                    this.refresh_board(cx);
                }
                Err(e) => this.show_toast(format!("Priority update failed: {e}"), true, cx),
            });
        })
        .detach();
        cx.notify();
    }

    fn save_story_points(&mut self, key: String, cx: &mut Context<Self>) {
        let raw = self.inspector_points_input.read(cx).value().trim().to_string();
        let points = if raw.is_empty() {
            None
        } else {
            match raw.parse::<f64>() {
                Ok(v) if v >= 0.0 => Some(v),
                _ => {
                    self.show_toast("Enter a valid non-negative number", true, cx);
                    return;
                }
            }
        };
        self.inspector_picker = None;
        let est_field = self
            .board_snapshot
            .as_ref()
            .map(|b| b.estimation_field_id.clone())
            .unwrap_or_else(|| "customfield_10016".into());
        let k = key.clone();
        let rx = self.service.spawn(move |core| async move {
            core.update_issue_story_points(k, points, est_field).await
        });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Story points updated", false, cx);
                    this.load_ticket(&key, true, cx);
                    this.refresh_board(cx);
                }
                Err(e) => this.show_toast(format!("Story points update failed: {e}"), true, cx),
            });
        })
        .detach();
        cx.notify();
    }

    fn save_labels(&mut self, key: String, cx: &mut Context<Self>) {
        let raw = self.inspector_labels_input.read(cx).value().to_string();
        let labels: Vec<String> = raw
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .collect();
        self.inspector_picker = None;
        let k = key.clone();
        let rx = self
            .service
            .spawn(move |core| async move { core.update_issue_labels(k, labels).await });
        cx.spawn(async move |this, cx| {
            let Ok(res) = rx.await else { return };
            let _ = this.update(cx, |this, cx| match res {
                Ok(()) => {
                    this.show_toast("Labels updated", false, cx);
                    this.load_ticket(&key, true, cx);
                }
                Err(e) => this.show_toast(format!("Labels update failed: {e}"), true, cx),
            });
        })
        .detach();
        cx.notify();
    }
}
