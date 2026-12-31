use std::collections::HashMap;

use chrono::{Duration, Local, NaiveDate};
use serde::{Deserialize, Serialize};

use crate::config::{CredentialSource, JiraConfig};
use crate::models::{
    now_epoch_ms, Assignee, BacklogSection, BacklogSectionKind, BoardSnapshot, BoardSummary,
    DevelopmentPullRequest, DynamicFieldChildOption, DynamicFieldEditKind, DynamicFieldOption,
    DynamicFieldValue, DynamicIssueField, LinkedIssue, LinkedSubtask, ParentReference,
    PullRequestStatus, RichBlock, RichLeafBlock, Sprint, SprintState, StatusCategory,
    TempoDayColumn, TempoIssueSummary, TempoSuggestion, TempoSuggestionSource, TempoWeekMath,
    TempoWeekSnapshot, TempoWorklog, Ticket, TicketComment, TicketDetail, TicketStatus,
};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct DemoBundle {
    pub config: JiraConfig,
    pub current_user: Assignee,
    pub board_snapshot: BoardSnapshot,
    pub ticket_details: HashMap<String, TicketDetail>,
    pub tempo_week: TempoWeekSnapshot,
}

pub fn make_demo_bundle(reference_date: Option<NaiveDate>) -> DemoBundle {
    let today = reference_date.unwrap_or_else(|| Local::now().date_naive());
    let monday = TempoWeekMath::monday_of(today);
    let now = now_epoch_ms();

    let ada = Assignee::new(Some("acc-ada".into()), "Ada Leafelace", None);
    let grace = Assignee::new(Some("acc-grace".into()), "Grace Hopper", None);
    let linus = Assignee::new(Some("acc-linus".into()), "Linus Canopy", None);

    let active_sprint = Sprint {
        id: 101,
        name: "Savanna Sprint 24".into(),
        state: SprintState::Active,
        start_date_ms: Some(now - 7 * 86_400_000),
        end_date_ms: Some(now + 7 * 86_400_000),
        origin_board_id: Some(4242),
        goal: Some("Ship Rust core, GTK4 desktop, and instant Tempo editing".into()),
    };
    let future_sprint = Sprint {
        id: 102,
        name: "Savanna Sprint 25".into(),
        state: SprintState::Future,
        start_date_ms: Some(now + 7 * 86_400_000),
        end_date_ms: Some(now + 21 * 86_400_000),
        origin_board_id: Some(4242),
        goal: Some("Cross-platform Windows WinUI 3 shell".into()),
    };

    let t404 = Ticket {
        id: "10404".into(),
        key: "JRF-404".into(),
        summary: "Connector | Retry Orderbahn 404 lookups without blocking UI thread".into(),
        issue_type_name: "Bug".into(),
        is_subtask: false,
        status: TicketStatus::new("In Progress", StatusCategory::InProgress),
        priority_name: Some("High".into()),
        story_points: Some(5.0),
        assignee: Some(ada.clone()),
        parent_key: Some("JRF-400".into()),
    };
    let t405 = Ticket {
        id: "10405".into(),
        key: "JRF-405".into(),
        summary: "Tempo | Reassign worklog ticket via POST + DELETE safely".into(),
        issue_type_name: "Story".into(),
        is_subtask: false,
        status: TicketStatus::new("Code Review", StatusCategory::InProgress),
        priority_name: Some("High".into()),
        story_points: Some(3.0),
        assignee: Some(grace.clone()),
        parent_key: Some("JRF-400".into()),
    };
    let t406 = Ticket {
        id: "10406".into(),
        key: "JRF-406".into(),
        summary: "Comments | Support threaded parentId replies and @mention ADF nodes".into(),
        issue_type_name: "Story".into(),
        is_subtask: false,
        status: TicketStatus::new("Done", StatusCategory::Done),
        priority_name: Some("Medium".into()),
        story_points: Some(3.0),
        assignee: Some(linus.clone()),
        parent_key: Some("JRF-400".into()),
    };
    let t407 = Ticket {
        id: "10407".into(),
        key: "JRF-407".into(),
        summary: "GTK4 | Port Savanna board and Tempo calendar to Rust + libadwaita".into(),
        issue_type_name: "Task".into(),
        is_subtask: false,
        status: TicketStatus::new("To Do", StatusCategory::Todo),
        priority_name: Some("Medium".into()),
        story_points: Some(8.0),
        assignee: Some(ada.clone()),
        parent_key: None,
    };
    let t408 = Ticket {
        id: "10408".into(),
        key: "JRF-408".into(),
        summary: "Inspector | Persist pinned custom fields per workspace".into(),
        issue_type_name: "Task".into(),
        is_subtask: false,
        status: TicketStatus::new("To Do", StatusCategory::Todo),
        priority_name: Some("Low".into()),
        story_points: Some(2.0),
        assignee: None,
        parent_key: None,
    };

    let board = BoardSummary {
        id: 4242,
        name: "Savanna Core".into(),
        project_key: Some("JRF".into()),
        project_name: Some("Jiraffe".into()),
    };

    let board_snapshot = BoardSnapshot {
        board: board.clone(),
        estimation_field_id: "customfield_10033".into(),
        sections: vec![
            BacklogSection::new(
                BacklogSectionKind::Sprint { sprint: active_sprint },
                vec![t404.clone(), t405.clone(), t406.clone()],
                4242,
            ),
            BacklogSection::new(
                BacklogSectionKind::Sprint { sprint: future_sprint },
                vec![t407.clone()],
                4242,
            ),
            BacklogSection::new(BacklogSectionKind::Backlog, vec![t408.clone()], 4242),
        ],
        fetched_at_ms: now,
    };

    let detail_404 = TicketDetail {
        id: "10404".into(),
        key: "JRF-404".into(),
        summary: t404.summary.clone(),
        issue_type_name: "Bug".into(),
        status: t404.status.clone(),
        priority_name: Some("High".into()),
        story_points: Some(5.0),
        assignee: Some(ada.clone()),
        reporter: Some(grace.clone()),
        labels: vec!["rust-core".into(), "performance".into()],
        created_ms: Some(now - 3 * 86_400_000),
        updated_ms: Some(now - 3_600_000),
        parent: Some(ParentReference {
            key: "JRF-400".into(),
            summary: Some("Platform Reliability Q4".into()),
            issue_type_name: Some("Epic".into()),
        }),
        subtasks: vec![LinkedSubtask {
            id: "10410".into(),
            key: "JRF-410".into(),
            summary: "Add unit test for retry backoff".into(),
            issue_type_name: "Sub-task".into(),
            status: TicketStatus::new("Done", StatusCategory::Done),
        }],
        linked_issues: vec![LinkedIssue {
            id: "link-1".into(),
            relationship: "relates to".into(),
            key: "JRF-405".into(),
            summary: t405.summary.clone(),
            issue_type_name: "Story".into(),
            status: t405.status.clone(),
            priority_name: Some("High".into()),
            assignee: Some(grace.clone()),
        }],
        pull_requests: vec![DevelopmentPullRequest {
            id: "#412".into(),
            title: "feat(core): non-blocking reqwest transport & retry policy".into(),
            status: PullRequestStatus::Open,
            url: "https://github.com/example/jiraffe/pull/412".into(),
            author_name: Some("Ada Leafelace".into()),
            author_avatar_url: None,
            repository_name: Some("jiraffe".into()),
            source_branch: Some("fix/jrf-404-retry".into()),
            destination_branch: Some("main".into()),
            last_updated_ms: Some(now - 1_800_000),
            approved_reviewer_count: 1,
            total_reviewer_count: 2,
        }],
        description_blocks: vec![
            RichBlock::Heading {
                id: "desc-0".into(),
                level: 2,
                markdown: "Problem".into(),
            },
            RichBlock::Paragraph {
                id: "desc-1".into(),
                markdown: "Transient 404 responses should retry on a background Tokio worker without stalling the UI.".into(),
            },
            RichBlock::Panel {
                id: "desc-2".into(),
                panel_type: "info".into(),
                blocks: vec![RichLeafBlock::Paragraph {
                    id: "desc-2-0".into(),
                    markdown: "See [JRF-405](https://demo.atlassian.net/browse/JRF-405) for Tempo coordination.".into(),
                }],
            },
            RichBlock::CodeBlock {
                id: "desc-3".into(),
                language: Some("rust".into()),
                code: "tokio::spawn(async move { client.fetch_ticket_detail(\"JRF-404\", None).await });".into(),
            },
        ],
        comments: vec![
            TicketComment {
                id: "c-100".into(),
                parent_id: None,
                author: Some(grace.clone()),
                created_ms: Some(now - 7_200_000),
                updated_ms: None,
                blocks: vec![RichBlock::Paragraph {
                    id: "c-100-0".into(),
                    markdown: "**@Ada Leafelace** Verified the retry path in staging.".into(),
                }],
            },
            TicketComment {
                id: "c-101".into(),
                parent_id: Some("c-100".into()),
                author: Some(ada.clone()),
                created_ms: Some(now - 3_600_000),
                updated_ms: None,
                blocks: vec![RichBlock::Paragraph {
                    id: "c-101-0".into(),
                    markdown: "Awesome — merging once CI is green!".into(),
                }],
            },
        ],
        dynamic_fields: vec![DynamicIssueField {
            id: "customfield_10120".into(),
            name: "Partner".into(),
            value: Some(DynamicFieldValue::Text {
                value: "Savanna › Core".into(),
            }),
            is_rich_text_field: false,
            is_sprint_field: false,
            edit_kind: DynamicFieldEditKind::CascadingOption,
            allowed_options: vec![DynamicFieldOption {
                id: "1".into(),
                label: "Savanna".into(),
                children: vec![DynamicFieldChildOption {
                    id: "10".into(),
                    label: "Core".into(),
                }],
            }],
            selected_option_ids: vec!["1".into()],
            selected_child_option_id: Some("10".into()),
        }],
    };

    let mut ticket_details = HashMap::new();
    ticket_details.insert("JRF-404".to_string(), detail_404);

    let dates = TempoWeekMath::week_dates(monday);
    let issue_404 = TempoIssueSummary {
        id: 10404,
        key: "JRF-404".into(),
        summary: t404.summary.clone(),
        issue_type_name: "Bug".into(),
        status_name: Some("In Progress".into()),
    };
    let issue_405 = TempoIssueSummary {
        id: 10405,
        key: "JRF-405".into(),
        summary: t405.summary.clone(),
        issue_type_name: "Story".into(),
        status_name: Some("Code Review".into()),
    };

    let days: Vec<TempoDayColumn> = dates
        .iter()
        .enumerate()
        .map(|(idx, &d)| {
            let dk = TempoWeekMath::date_key(d);
            let required = TempoWeekMath::default_required_seconds(d);
            let mut worklogs = Vec::new();
            let mut suggestions = Vec::new();
            if idx == 0 {
                worklogs.push(TempoWorklog {
                    id: 9001,
                    issue_id: 10404,
                    issue: Some(issue_404.clone()),
                    start_date: dk.clone(),
                    start_time_seconds: 9 * 3600,
                    time_spent_seconds: 7200,
                    billable_seconds: Some(7200),
                    description: Some("Implemented Tokio transport".into()),
                });
            } else if idx == 1 {
                worklogs.push(TempoWorklog {
                    id: 9002,
                    issue_id: 10405,
                    issue: Some(issue_405.clone()),
                    start_date: dk.clone(),
                    start_time_seconds: 10 * 3600,
                    time_spent_seconds: 5400,
                    billable_seconds: Some(5400),
                    description: Some("Tempo POST+DELETE reassignment".into()),
                });
                suggestions.push(TempoSuggestion {
                    id: format!("cal-{dk}-sync"),
                    issue: issue_404.clone(),
                    start_date: dk.clone(),
                    start_time_seconds: 14 * 3600,
                    duration_seconds: 3600,
                    events: Vec::new(),
                    source: TempoSuggestionSource::Calendar,
                    calendar_title: Some("ada@savanna.dev".into()),
                    event_title: Some("[Tech Sync] Rust Core | JRF-404".into()),
                });
            }
            TempoDayColumn {
                date_key: dk,
                required_seconds: required,
                day_type: if required == 0 {
                    "NON_WORKING_DAY".into()
                } else {
                    "WORKING_DAY".into()
                },
                worklogs,
                suggestions,
            }
        })
        .collect();

    let tempo_week = TempoWeekSnapshot {
        week_start: TempoWeekMath::date_key(monday),
        week_end: TempoWeekMath::date_key(monday + Duration::days(6)),
        user: ada.clone(),
        days,
        fetched_at_ms: now,
    };

    let config = JiraConfig::new(
        "https://demo.atlassian.net",
        "ada@savanna.dev",
        4242,
        "demo-token",
        Some("demo-tempo-token".into()),
        CredentialSource::Environment,
    );

    DemoBundle {
        config,
        current_user: ada,
        board_snapshot,
        ticket_details,
        tempo_week,
    }
}
