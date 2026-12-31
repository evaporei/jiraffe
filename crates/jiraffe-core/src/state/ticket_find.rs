use serde::{Deserialize, Serialize};

use crate::models::{DynamicFieldValue, RichBlock, RichLeafBlock, TicketDetail};
use crate::state::mentions::fold_diacritics_lower;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TicketFindMatch {
    pub id: String,
    pub scroll_target_id: String,
    pub section_label: String,
}

pub struct TicketFindHelper;

impl TicketFindHelper {
    pub fn find_matches(detail: &TicketDetail, query: &str) -> Vec<TicketFindMatch> {
        let needle = fold_diacritics_lower(query.trim());
        if needle.is_empty() {
            return Vec::new();
        }

        let mut matches = Vec::new();
        let mut counter = 0usize;

        let mut push_text = |text: Option<&str>, target: &str, section: &str| {
            let Some(hay) = text.filter(|s| !s.is_empty()) else {
                return;
            };
            let hits = occurrence_count_folded(&needle, hay);
            for _ in 0..hits {
                matches.push(TicketFindMatch {
                    id: format!("m-{counter}"),
                    scroll_target_id: target.to_string(),
                    section_label: section.to_string(),
                });
                counter += 1;
            }
        };

        // 1. Header
        push_text(Some(&detail.key), "ticket-header", "Header");
        push_text(Some(&detail.summary), "ticket-header", "Title");

        // 2. Description blocks
        for block in &detail.description_blocks {
            let target = format!("desc-{}", block.id());
            visit_block_text(block, &mut |t| push_text(Some(t), &target, "Description"));
        }

        // 3. Populated rich-text dynamic fields
        for field in &detail.dynamic_fields {
            if let Some(DynamicFieldValue::RichText { blocks }) = &field.value {
                for block in blocks {
                    let target = format!("rf-{}-{}", field.id, block.id());
                    visit_block_text(block, &mut |t| push_text(Some(t), &target, &field.name));
                }
            }
        }

        // 4. Subtasks
        for sub in &detail.subtasks {
            let target = format!("subtask-{}", sub.id);
            push_text(Some(&sub.key), &target, "Subtasks");
            push_text(Some(&sub.summary), &target, "Subtasks");
            push_text(Some(&sub.status.name), &target, "Subtasks");
        }

        // 5. Linked issues
        for linked in &detail.linked_issues {
            let target = format!("linked-{}", linked.id);
            push_text(Some(&linked.relationship), &target, "Linked work items");
            push_text(Some(&linked.key), &target, "Linked work items");
            push_text(Some(&linked.summary), &target, "Linked work items");
            push_text(linked.priority_name.as_deref(), &target, "Linked work items");
            push_text(
                linked.assignee.as_ref().map(|a| a.display_name.as_str()),
                &target,
                "Linked work items",
            );
            push_text(Some(&linked.status.name), &target, "Linked work items");
        }

        // 6. Comments (visual thread order)
        for item in detail.comment_thread_items() {
            let target = format!("comment-{}", item.comment.id);
            push_text(
                item.comment.author.as_ref().map(|a| a.display_name.as_str()),
                &target,
                "Comments",
            );
            for block in &item.comment.blocks {
                visit_block_text(block, &mut |t| push_text(Some(t), &target, "Comments"));
            }
        }

        // 7. Development Pull Requests
        for pr in &detail.pull_requests {
            push_text(Some(&pr.id), "development-section", "Development");
            push_text(Some(&pr.title), "development-section", "Development");
            push_text(pr.repository_name.as_deref(), "development-section", "Development");
            push_text(pr.source_branch.as_deref(), "development-section", "Development");
            push_text(pr.destination_branch.as_deref(), "development-section", "Development");
            push_text(pr.author_name.as_deref(), "development-section", "Development");
            push_text(Some(pr.status.display_label()), "development-section", "Development");
        }

        matches
    }

    pub fn occurrence_count(needle: &str, haystack: &str) -> usize {
        let folded_needle = fold_diacritics_lower(needle.trim());
        if folded_needle.is_empty() {
            return 0;
        }
        occurrence_count_folded(&folded_needle, haystack)
    }

    pub fn plain_text(block: &RichBlock) -> String {
        let mut parts = Vec::new();
        visit_block_text(block, &mut |t| parts.push(t.to_string()));
        parts.join("\n")
    }
}

fn occurrence_count_folded(folded_needle: &str, haystack: &str) -> usize {
    if folded_needle.is_empty() || haystack.is_empty() {
        return 0;
    }
    let hay = fold_diacritics_lower(haystack);
    hay.matches(folded_needle).count()
}

fn visit_leaf_text<'a>(block: &'a RichLeafBlock, visit: &mut impl FnMut(&'a str)) {
    match block {
        RichLeafBlock::Heading { markdown, .. }
        | RichLeafBlock::Paragraph { markdown, .. }
        | RichLeafBlock::Blockquote { markdown, .. } => visit(markdown),
        RichLeafBlock::BulletList { items, .. } | RichLeafBlock::OrderedList { items, .. } => {
            for i in items {
                visit(i);
            }
        }
        RichLeafBlock::CodeBlock { code, .. } => visit(code),
        RichLeafBlock::Rule { .. } => {}
        RichLeafBlock::Table { rows, .. } => {
            for r in rows {
                for c in r {
                    visit(c);
                }
            }
        }
    }
}

fn visit_block_text<'a>(block: &'a RichBlock, visit: &mut impl FnMut(&'a str)) {
    match block {
        RichBlock::Heading { markdown, .. }
        | RichBlock::Paragraph { markdown, .. }
        | RichBlock::Blockquote { markdown, .. } => visit(markdown),
        RichBlock::BulletList { items, .. } | RichBlock::OrderedList { items, .. } => {
            for i in items {
                visit(i);
            }
        }
        RichBlock::CodeBlock { code, .. } => visit(code),
        RichBlock::Panel { blocks, .. } => {
            for b in blocks {
                visit_leaf_text(b, visit);
            }
        }
        RichBlock::Rule { .. } => {}
        RichBlock::Table { rows, .. } => {
            for r in rows {
                for c in r {
                    visit(c);
                }
            }
        }
    }
}
