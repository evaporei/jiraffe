use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

use chrono::{NaiveDate, TimeZone, Utc};
use serde_json::{json, Value};
use tempfile::TempDir;

use jiraffe_core::api::{JiraClient, MockTransport, TempoClient};
use jiraffe_core::config::{
    CredentialProvider, CredentialSource, InMemoryTokenStore, JiraConfig, StoredSettings,
};
use jiraffe_core::demo::make_demo_bundle;
use jiraffe_core::error::JiraffeError;
use jiraffe_core::models::{
    build_comment_thread_items, format_story_points, parse_jira_timestamp_ms,
    sort_comments_newest_first, AdfBuilder, AdfMarkdownSerializer, AdfParser, Assignee,
    BoardSummary, DynamicFieldChildOption, DynamicFieldOption, DynamicFieldUpdatePayload,
    RichBlock, Sprint, SprintState, TempoActivityEvent, TempoActivityEventKind,
    TempoCalendarEntry, TempoDurationFormatter, TempoIssueSummary, TempoSuggestionBuilder,
    TempoWeekMath, TempoWorklog, TicketComment,
};
use jiraffe_core::services::{CompanyCalendarFilter, TempoCalendarSourceEvent};
use jiraffe_core::state::{
    default_expanded_section_ids, filter_board_sections, move_ticket_in_snapshot,
    BoardFilterCriteria, InspectorFieldDescriptor, InspectorLayoutState, MentionHelper,
    SidebarTabKind, TabWorkspaceState, TicketFindHelper, TicketKeyParser, UNASSIGNED_FILTER_ID,
};
use jiraffe_core::storage::{PersistedTicketCacheEntry, PersistenceStore};

#[test]
fn credentials_priority_and_url_security() {
    let tmp = TempDir::new().unwrap();
    let dot_env = tmp.path().join(".env");
    std::fs::write(
        &dot_env,
        r#"
        # Comment line
        export JIRA_BASE_URL="https://envfile.atlassian.net"
        JIRA_EMAIL='file@example.com'
        JIRA_BOARD_ID=77
        ATTLASIAN_API_KEY=dotenv-jira
        TEMPO_API_TOKEN=dotenv-tempo
        "#,
    )
    .unwrap();

    let jira_kc = Arc::new(InMemoryTokenStore::new(None));
    let tempo_kc = Arc::new(InMemoryTokenStore::new(None));
    let provider = CredentialProvider::custom(
        vec![dot_env],
        tmp.path().join("settings.json"),
        jira_kc.clone(),
        tempo_kc.clone(),
    );

    // 1. Falls back to .env when env vars & keychain are empty
    let empty_env = HashMap::new();
    let cfg = provider.resolve(&empty_env).unwrap();
    assert_eq!(cfg.source, CredentialSource::LocalDotEnv);
    assert_eq!(cfg.base_url, "https://envfile.atlassian.net");
    assert_eq!(cfg.email, "file@example.com");
    assert_eq!(cfg.board_id, 77);
    assert_eq!(cfg.api_token, "dotenv-jira");
    assert_eq!(cfg.tempo_api_token.as_deref(), Some("dotenv-tempo"));

    // 2. Keychain takes precedence over .env
    provider
        .save_settings(
            &StoredSettings {
                base_url: "https://kc.atlassian.net".into(),
                email: "kc@example.com".into(),
                board_id: 99,
            },
            Some("kc-jira"),
            Some("kc-tempo"),
        )
        .unwrap();
    let cfg_kc = provider.resolve(&empty_env).unwrap();
    assert_eq!(cfg_kc.source, CredentialSource::Keychain);
    assert_eq!(cfg_kc.api_token, "kc-jira");
    assert_eq!(cfg_kc.tempo_api_token.as_deref(), Some("kc-tempo"));

    // 3. Environment variable wins over keychain
    let mut env = HashMap::new();
    env.insert("ATTLASIAN_API_KEY".into(), "env-jira".into());
    env.insert("TEMPO_API_TOKEN".into(), "env-tempo".into());
    let cfg_env = provider.resolve(&env).unwrap();
    assert_eq!(cfg_env.source, CredentialSource::Environment);
    assert_eq!(cfg_env.api_token, "env-jira");
    assert_eq!(cfg_env.tempo_api_token.as_deref(), Some("env-tempo"));

    // URL security checks
    assert!(JiraConfig::is_secure_base_url("https://iseatz.jira.com"));
    assert!(!JiraConfig::is_secure_base_url("http://iseatz.jira.com"));
    assert!(!JiraConfig::is_secure_base_url("file:///etc/passwd"));
    assert!(JiraConfig::is_allowed_external_url("https://github.com/a/b", false));
    assert!(!JiraConfig::is_allowed_external_url("javascript:alert(1)", false));
    assert!(!JiraConfig::is_allowed_external_url("mailto:a@b.com", false));
    assert!(JiraConfig::is_allowed_external_url("mailto:a@b.com", true));
}

#[test]
fn adf_round_trip_mentions_and_linkify() {
    let adf_json = json!({
        "type": "doc",
        "version": 1,
        "content": [
            { "type": "heading", "attrs": { "level": 2 }, "content": [{ "type": "text", "text": "Summary" }] },
            { "type": "paragraph", "content": [
                { "type": "text", "text": "Check " },
                { "type": "inlineCard", "attrs": { "url": "https://iseatz.jira.com/browse/CORELXP-8154?focusedCommentId=630140" } },
                { "type": "text", "text": " and " },
                { "type": "mention", "attrs": { "id": "acc-1", "text": "@Juan Vargas" } }
            ]},
            { "type": "panel", "attrs": { "panelType": "warning" }, "content": [
                { "type": "paragraph", "content": [{ "type": "text", "text": "Heads up", "marks": [{ "type": "strong" }] }] }
            ]},
            { "type": "codeBlock", "attrs": { "language": "rust" }, "content": [{ "type": "text", "text": "let x = 1;" }] },
            { "type": "rule" }
        ]
    });

    let blocks = AdfParser::parse_blocks(&adf_json, "b");
    assert_eq!(blocks.len(), 5);
    let md = AdfMarkdownSerializer::markdown(&blocks);
    assert!(md.contains("## Summary"));
    assert!(md.contains("[CORELXP-8154 (comment)](https://iseatz.jira.com/browse/CORELXP-8154?focusedCommentId=630140)"));
    assert!(md.contains("**@Juan Vargas**"));
    assert!(md.contains("```rust\nlet x = 1;\n```"));

    // Linkify bare URLs while preserving inline code
    let linked = AdfParser::linkify_bare_urls(
        "See https://iseatz.jira.com/browse/CORELXP-9406. Ignore `https://example.com/raw`.",
    );
    assert!(linked.contains("[CORELXP-9406](https://iseatz.jira.com/browse/CORELXP-9406)."));
    assert!(linked.contains("`https://example.com/raw`"));

    // ADFBuilder emits real mention nodes for @Name and edited **@Name**
    let mut mentions = HashMap::new();
    mentions.insert("Juan Vargas".to_string(), "acc-juan".to_string());
    let built = AdfBuilder::document_value("Hey @Juan Vargas and **@Juan Vargas** check `code`", &mentions);
    let para_content = built.pointer("/content/0/content").unwrap().as_array().unwrap();
    let mention_nodes: Vec<&Value> = para_content
        .iter()
        .filter(|n| n.get("type").and_then(Value::as_str) == Some("mention"))
        .collect();
    assert_eq!(mention_nodes.len(), 2);
    assert_eq!(mention_nodes[0].pointer("/attrs/id").unwrap(), "acc-juan");
}

#[test]
fn comment_trees_ordering_orphans_and_cycles() {
    let c = |id: &str, parent: Option<&str>, ts: i64| TicketComment {
        id: id.into(),
        parent_id: parent.map(ToOwned::to_owned),
        author: None,
        created_ms: Some(ts),
        updated_ms: None,
        blocks: vec![RichBlock::Paragraph {
            id: format!("p-{id}"),
            markdown: id.into(),
        }],
    };

    let comments = vec![
        c("root-old", None, 1000),
        c("reply-2", Some("root-old"), 3000),
        c("reply-1", Some("root-old"), 2000),
        c("root-new", None, 5000),
        c("orphan", Some("missing-parent"), 4000),
        c("cyc-a", Some("cyc-b"), 100),
        c("cyc-b", Some("cyc-a"), 200),
    ];

    let newest = sort_comments_newest_first(&comments);
    assert_eq!(newest[0].id, "root-new");

    let items = build_comment_thread_items(&comments);
    assert_eq!(items.len(), comments.len());
    // Roots newest-first: root-new (5000), orphan (4000), root-old (1000) -> reply-1 (2000), reply-2 (3000)
    assert_eq!(items[0].comment.id, "root-new");
    assert_eq!(items[0].depth, 0);
    assert_eq!(items[1].comment.id, "orphan");
    assert_eq!(items[2].comment.id, "root-old");
    assert_eq!(items[2].direct_reply_count, 2);
    assert_eq!(items[3].comment.id, "reply-1");
    assert_eq!(items[3].depth, 1);
    assert_eq!(items[4].comment.id, "reply-2");
    assert_eq!(items[4].depth, 1);
}

#[tokio::test]
async fn jira_client_board_detail_comments_and_transitions() {
    let config = JiraConfig::new(
        "https://demo.atlassian.net",
        "dev@example.com",
        42,
        "secret",
        None,
        CredentialSource::Environment,
    );

    let transport = Arc::new(MockTransport::new(|req| {
        let u = url::Url::parse(&req.url).unwrap();
        let path = u.path();
        let q = u.query().unwrap_or("");
        match (req.method.as_str(), path) {
            ("GET", "/rest/agile/1.0/board/42") => Ok((
                200,
                r#"{"id":42,"name":"Core Board","location":{"projectKey":"CORE","projectName":"Core"}}"#.into(),
            )),
            ("GET", "/rest/agile/1.0/board/42/configuration") => Ok((
                200,
                r#"{"estimation":{"field":{"fieldId":"customfield_10028"}}}"#.into(),
            )),
            ("GET", "/rest/agile/1.0/board/42/sprint") => Ok((
                200,
                r#"{"isLast":true,"values":[{"id":10,"name":"Sprint 10","state":"active","originBoardId":42}]}"#.into(),
            )),
            ("GET", "/rest/agile/1.0/board/42/sprint/10/issue") => Ok((
                200,
                r#"{"total":2,"issues":[
                    {"id":"1","key":"CORE-1","fields":{"summary":"Story 1","issuetype":{"name":"Story","subtask":false},"status":{"name":"In Progress","statusCategory":{"key":"indeterminate"}},"customfield_10028":5}},
                    {"id":"2","key":"CORE-2","fields":{"summary":"Sub 1","issuetype":{"name":"Sub-task","subtask":true},"status":{"name":"To Do","statusCategory":{"key":"new"}}}}
                ]}"#.into(),
            )),
            ("GET", "/rest/agile/1.0/board/42/backlog") => {
                if q.contains("startAt=0") {
                    Ok((
                        200,
                        r#"{"total":2,"issues":[{"id":"3","key":"CORE-3","fields":{"summary":"Backlog 1","issuetype":{"name":"Task","subtask":false},"status":{"name":"To Do","statusCategory":{"key":"new"}},"customfield_10028":2}}]}"#.into(),
                    ))
                } else {
                    Ok((
                        200,
                        r#"{"total":2,"issues":[{"id":"4","key":"CORE-4","fields":{"summary":"Backlog 2","issuetype":{"name":"Bug","subtask":false},"status":{"name":"To Do","statusCategory":{"key":"new"}},"customfield_10028":3}}]}"#.into(),
                    ))
                }
            }
            ("GET", "/rest/api/3/issue/CORE-1") => Ok((
                200,
                r#"{
                    "id":"1","key":"CORE-1",
                    "fields":{
                        "summary":"Story 1",
                        "issuetype":{"name":"Story"},
                        "status":{"name":"In Progress","statusCategory":{"key":"indeterminate"}},
                        "created":"2026-12-20T10:00:00.000-0600",
                        "labels":["backend"],
                        "customfield_10028":5,
                        "customfield_20001":{"id":"10","value":"iSeatz","child":{"id":"20","value":"Hotel"}}
                    },
                    "editmeta":{
                        "fields":{
                            "customfield_20001":{
                                "name":"Partner",
                                "operations":["set"],
                                "schema":{"type":"option-with-child"},
                                "allowedValues":[{"id":"10","value":"iSeatz","children":[{"id":"20","value":"Hotel"}]}]
                            }
                        }
                    }
                }"#.into(),
            )),
            ("GET", "/rest/api/3/issue/CORE-1/comment") => Ok((
                200,
                r#"{"total":2,"comments":[
                    {"id":"500","created":"2026-12-21T10:00:00.000+0000","body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"Root"}]}]}},
                    {"id":"501","parentId":500,"created":"2026-12-21T11:00:00.000+0000","body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"Reply"}]}]}}
                ]}"#.into(),
            )),
            ("GET", "/rest/dev-status/latest/issue/summary") => Ok((
                200,
                r#"{"summary":{"pullrequest":{"byInstanceType":{"GitHub":{"count":1}}}}}"#.into(),
            )),
            ("GET", "/rest/dev-status/latest/issue/detail") => Ok((
                200,
                r##"{"detail":[{"pullRequests":[{"id":"#99","name":"Fix retry","status":"OPEN","url":"https://github.com/org/repo/pull/99","reviewers":[{"approved":true}]}]}]}"##.into(),
            )),
            ("GET", "/rest/api/3/issue/CORE-1/transitions") => Ok((
                200,
                r#"{"transitions":[
                    {"id":"11","name":"Finish","to":{"name":"Done","statusCategory":{"key":"done"}},"hasScreen":true,"fields":{"resolution":{"name":"Resolution","required":true,"schema":{"type":"resolution"},"allowedValues":[{"id":"1","name":"Fixed"}]}}},
                    {"id":"12","name":"Done","to":{"name":"Done","statusCategory":{"key":"done"}},"hasScreen":true,"fields":{"resolution":{"name":"Resolution","required":true,"schema":{"type":"resolution"},"allowedValues":[{"id":"1","name":"Fixed"}]}}}
                ]}"#.into(),
            )),
            ("POST", "/rest/api/3/issue/CORE-1/comment") => {
                let body: Value = serde_json::from_slice(req.body.as_ref().unwrap()).unwrap();
                assert_eq!(body.get("parentId").unwrap(), 500);
                Ok((
                    200,
                    r#"{"id":"502","parentId":500,"created":"2026-12-21T12:00:00.000+0000","body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"New reply"}]}]}}"#.into(),
                ))
            }
            _ => Ok((404, "{}".into())),
        }
    }));

    let client = JiraClient::new(config, transport);
    let snap = client.fetch_board_snapshot().await.unwrap();
    assert_eq!(snap.estimation_field_id, "customfield_10028");
    assert_eq!(snap.sections.len(), 2);
    // Subtasks filtered out of sprint
    assert_eq!(snap.sections[0].tickets.len(), 1);
    assert_eq!(snap.sections[0].points_summary.in_progress, 5.0);
    // Paginated backlog fetched both pages
    assert_eq!(snap.sections[1].tickets.len(), 2);
    assert_eq!(snap.sections[1].points_summary.todo, 5.0);

    let detail = client
        .fetch_ticket_detail("CORE-1", Some("customfield_10028"))
        .await
        .unwrap();
    assert!(detail.created_ms.is_some());
    assert_eq!(detail.pull_requests.len(), 1);
    assert_eq!(detail.pull_requests[0].approved_reviewer_count, 1);
    assert_eq!(detail.dynamic_fields.len(), 1);
    assert_eq!(detail.dynamic_fields[0].name, "Partner");
    let threads = detail.comment_thread_items();
    assert_eq!(threads.len(), 2);
    assert_eq!(threads[1].depth, 1);
    assert_eq!(threads[1].comment.parent_id.as_deref(), Some("500"));

    // Transitions deduplicated preferring exact match ("Done" -> id 12)
    let transitions = client.fetch_transitions("CORE-1").await.unwrap();
    assert_eq!(transitions.len(), 1);
    assert_eq!(transitions[0].id, "12");
    assert!(transitions[0].requires_prompt());

    // Post threaded reply
    let reply = client
        .add_comment("CORE-1", "New reply", Some("500"), &HashMap::new())
        .await
        .unwrap();
    assert_eq!(reply.id, "502");
    assert_eq!(reply.parent_id.as_deref(), Some("500"));
}

#[tokio::test]
async fn tempo_client_reassign_uses_post_then_delete_and_rolls_back_on_delete_error() {
    let ops = Arc::new(Mutex::new(Vec::<String>::new()));
    let ops_clone = ops.clone();
    let fail_delete_811 = Arc::new(Mutex::new(false));
    let fail_flag = fail_delete_811.clone();

    let transport = Arc::new(MockTransport::new(move |req| {
        let u = url::Url::parse(&req.url).unwrap();
        let op = format!("{} {}", req.method, u.path());
        ops_clone.lock().unwrap().push(op.clone());

        match (req.method.as_str(), u.path()) {
            ("POST", "/4/worklogs") => {
                let body: Value = serde_json::from_slice(req.body.as_ref().unwrap()).unwrap();
                assert_eq!(body["issueId"], 2002);
                Ok((
                    200,
                    r#"{"tempoWorklogId":899,"issue":{"id":2002},"timeSpentSeconds":5400,"billableSeconds":5400,"startDate":"2026-12-28","startTime":"10:00:00","description":"Moved"}"#.into(),
                ))
            }
            ("DELETE", "/4/worklogs/811") => {
                if *fail_flag.lock().unwrap() {
                    Ok((500, "Tempo delete failed".into()))
                } else {
                    Ok((204, String::new()))
                }
            }
            ("DELETE", "/4/worklogs/899") => Ok((204, String::new())),
            ("PUT", "/4/worklogs/811") => Ok((
                200,
                r#"{"tempoWorklogId":811,"issue":{"id":1001},"timeSpentSeconds":7200,"billableSeconds":7200,"startDate":"2026-12-28","startTime":"09:00:00","description":"Same issue"}"#.into(),
            )),
            _ => Ok((404, "{}".into())),
        }
    }));

    let client = TempoClient::new("tempo-token", transport);

    // 1. Same issue -> PUT in-place
    let same = client
        .update_or_reassign_worklog(811, 1001, "acc-1", 1001, "2026-12-28", 9 * 3600, 7200, Some("Same issue"))
        .await
        .unwrap();
    assert_eq!(same.id, 811);
    assert_eq!(*ops.lock().unwrap(), vec!["PUT /4/worklogs/811"]);

    // 2. Changed issue -> POST then DELETE old
    ops.lock().unwrap().clear();
    let moved = client
        .update_or_reassign_worklog(811, 1001, "acc-1", 2002, "2026-12-28", 10 * 3600, 5400, Some("Moved"))
        .await
        .unwrap();
    assert_eq!(moved.id, 899);
    assert_eq!(moved.issue_id, 2002);
    assert_eq!(
        *ops.lock().unwrap(),
        vec!["POST /4/worklogs", "DELETE /4/worklogs/811"]
    );

    // 3. Delete failure -> cleans up newly created worklog 899
    ops.lock().unwrap().clear();
    *fail_delete_811.lock().unwrap() = true;
    let err = client
        .update_or_reassign_worklog(811, 1001, "acc-1", 2002, "2026-12-28", 10 * 3600, 5400, Some("Moved"))
        .await
        .unwrap_err();
    assert!(matches!(err, JiraffeError::HttpError { status_code: 500, .. }));
    assert_eq!(
        *ops.lock().unwrap(),
        vec!["POST /4/worklogs", "DELETE /4/worklogs/811", "DELETE /4/worklogs/899"]
    );
}

#[test]
fn tempo_math_layout_suggestions_and_company_calendar_filter() {
    assert_eq!(TempoDurationFormatter::format(0), "0h");
    assert_eq!(TempoDurationFormatter::format(900), "15m");
    assert_eq!(TempoDurationFormatter::format(5400), "1h 30m");
    assert_eq!(TempoDurationFormatter::parse_duration_seconds("1h 30m"), Some(5400));
    assert_eq!(TempoDurationFormatter::parse_duration_seconds("1:15"), Some(4500));
    assert_eq!(TempoDurationFormatter::parse_duration_seconds("0h"), None);

    let wed = NaiveDate::from_ymd_opt(2026, 12, 30).unwrap();
    let mon = TempoWeekMath::monday_of(wed);
    assert_eq!(TempoWeekMath::date_key(mon), "2026-12-28");
    assert_eq!(TempoWeekMath::week_range_label(mon), "28 Dec – 03 Jan, 2027");

    // Overlap columns
    let w1 = TempoWorklog {
        id: 1,
        issue_id: 10,
        issue: None,
        start_date: "2026-12-28".into(),
        start_time_seconds: 9 * 3600,
        time_spent_seconds: 3600,
        billable_seconds: None,
        description: None,
    };
    let w2 = TempoWorklog {
        id: 2,
        start_time_seconds: 9 * 3600 + 1800,
        ..w1.clone()
    };
    let w3 = TempoWorklog {
        id: 3,
        start_time_seconds: 14 * 3600,
        ..w1.clone()
    };
    let layout = TempoWeekMath::layout_entries(
        &[
            TempoCalendarEntry::Worklog { worklog: w3 },
            TempoCalendarEntry::Worklog { worklog: w2 },
            TempoCalendarEntry::Worklog { worklog: w1 },
        ],
        900,
    );
    let by_id: HashMap<String, (u32, u32)> = layout
        .into_iter()
        .map(|p| (p.entry.id(), (p.column_index, p.column_count)))
        .collect();
    assert_eq!(by_id["w-1"].1, 2);
    assert_eq!(by_id["w-2"].1, 2);
    assert_ne!(by_id["w-1"].0, by_id["w-2"].0);
    assert_eq!(by_id["w-3"], (0, 1));

    // Drag snapping
    let drop = TempoWeekMath::snap_moved_worklog(350.0, 620.0, 20.0, 3600, 60.0, 700.0, 7);
    assert_eq!(drop.day_index, 3);
    assert_eq!(drop.start_time_seconds, 10 * 3600);

    // Company calendar filter & Jira key linking
    let tue10 = Utc.with_ymd_and_hms(2026, 12, 29, 10, 0, 0).unwrap().timestamp_millis();
    let tue11 = Utc.with_ymd_and_hms(2026, 12, 29, 11, 0, 0).unwrap().timestamp_millis();
    let raw = vec![
        TempoCalendarSourceEvent {
            id: "ev-sync".into(),
            title: "[Tech Sync] Rustaceans | CORELXP-895".into(),
            notes: None,
            location: None,
            start_date_ms: tue10,
            end_date_ms: tue11,
            calendar_title: "eva.pace@iseatz.com".into(),
            source_title: "Google".into(),
            organizer_email: None,
            attendee_emails: vec![],
            is_all_day: false,
            is_declined: false,
            is_canceled: false,
            is_free: false,
        },
        TempoCalendarSourceEvent {
            id: "ev-personal".into(),
            title: "Dentist".into(),
            notes: None,
            location: None,
            start_date_ms: tue10,
            end_date_ms: tue11,
            calendar_title: "Personal".into(),
            source_title: "iCloud".into(),
            organizer_email: None,
            attendee_emails: vec![],
            is_all_day: false,
            is_declined: false,
            is_canceled: false,
            is_free: false,
        },
    ];
    let filtered = CompanyCalendarFilter::filter_company_events(&raw, "eva.pace@iseatz.com");
    assert_eq!(filtered.len(), 1);
    assert_eq!(filtered[0].id, "ev-sync");

    let week_keys: HashSet<String> = ["2026-12-28", "2026-12-29", "2026-12-30"]
        .into_iter()
        .map(ToOwned::to_owned)
        .collect();
    let mut known = HashMap::new();
    known.insert(
        "CORELXP-895".into(),
        TempoIssueSummary {
            id: 895,
            key: "CORELXP-895".into(),
            summary: "Rustaceans".into(),
            issue_type_name: "Task".into(),
            status_name: None,
        },
    );
    let cal_sugg = TempoSuggestionBuilder::build_calendar_suggestions_in_tz(
        &filtered,
        &[],
        &week_keys,
        &known,
        &Utc,
    );
    let items = &cal_sugg["2026-12-29"];
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].issue.id, 895);
    assert_eq!(items[0].duration_seconds, 3600);

    // Jira activity clustering
    let e1 = TempoActivityEvent {
        id: "e1".into(),
        issue_key: "DEMO-101".into(),
        issue_id: Some(101),
        summary: "Fix retry".into(),
        issue_type_name: "Bug".into(),
        timestamp_ms: Utc.with_ymd_and_hms(2026, 12, 29, 12, 18, 0).unwrap().timestamp_millis(),
        kind: TempoActivityEventKind::Edited,
        detail: Some("Updated Status".into()),
    };
    let e2 = TempoActivityEvent {
        id: "e2".into(),
        timestamp_ms: Utc.with_ymd_and_hms(2026, 12, 29, 12, 56, 0).unwrap().timestamp_millis(),
        ..e1.clone()
    };
    let jira_sugg = TempoSuggestionBuilder::build_suggestions_utc(&[e1, e2], &[], &week_keys, 3_600_000, 4 * 3600);
    assert_eq!(jira_sugg["2026-12-29"][0].start_time_seconds, 12 * 3600 + 15 * 60);
    assert_eq!(jira_sugg["2026-12-29"][0].duration_seconds, 45 * 60);
}

#[test]
fn navigation_history_mentions_quick_open_find_inspector_filters_and_persistence() {
    let tmp = TempDir::new().unwrap();
    let store = PersistenceStore::at_directory(tmp.path());

    // 1. Navigation back/forward + board migration + tab close pruning
    let mut nav = TabWorkspaceState::load(store.clone());
    assert!(!nav.can_go_back());
    nav.sync_primary_board_tab(&BoardSummary {
        id: 99,
        name: "Core".into(),
        project_key: Some("CORE".into()),
        project_name: None,
    });
    assert!(!nav.can_go_back());
    let tempo_id = nav.tempo_tabs()[0].id.clone();
    nav.select(&tempo_id);
    nav.open_ticket_by_key("CORE-1", Some("First"), "Story", Some("c-5"));
    assert_eq!(nav.pending_comment_focus.as_ref().unwrap().comment_id, "c-5");
    nav.open_ticket_by_key("CORE-2", Some("Second"), "Bug", None);
    nav.go_back();
    assert_eq!(nav.selected_tab_id.as_deref(), Some("ticket-CORE-1"));
    nav.go_back();
    assert_eq!(nav.selected_tab_id.as_deref(), Some(tempo_id.as_str()));
    nav.go_forward();
    assert_eq!(nav.selected_tab_id.as_deref(), Some("ticket-CORE-1"));
    nav.close_tab("ticket-CORE-1");
    assert_ne!(nav.back_tab().map(|t| t.id.as_str()), Some("ticket-CORE-1"));

    // 2. Quick Open URL & key parsing
    assert_eq!(TicketKeyParser::extract_key("corelxp-10207").as_deref(), Some("CORELXP-10207"));
    assert_eq!(TicketKeyParser::extract_key("10207"), None);
    let target = TicketKeyParser::extract_link_target(
        "https://iseatz.jira.com/browse/CORELXP-8154?focusedCommentId=630140",
        Some("iseatz.jira.com"),
    )
    .unwrap();
    assert_eq!(target.ticket_key, "CORELXP-8154");
    assert_eq!(target.comment_id.as_deref(), Some("630140"));
    assert!(TicketKeyParser::extract_link_target(
        "https://iseatz.jira.com/wiki/spaces/ENG/pages/12345/CORELXP-1",
        Some("iseatz.jira.com"),
    )
    .is_none());

    // 3. Mentions detection, ranking, replacement
    assert!(MentionHelper::active_mention_query("mail user@iseatz.com", 16).is_none());
    let q = MentionHelper::active_mention_query("Hi @jv", 6).unwrap();
    assert_eq!(q.query, "jv");
    let juan = Assignee::new(Some("acc-j".into()), "Juan Vargas", None);
    let ranked = MentionHelper::rank_candidates(&[juan.clone()], &[], "jv", 5);
    assert_eq!(ranked[0].display_name, "Juan Vargas");
    let rep = MentionHelper::apply_mention(&juan, q.start_utf16, q.length_utf16, "Hi @jv");
    assert_eq!(rep.text, "Hi @Juan Vargas ");

    // 4. Demo bundle + TicketFind + Board filters + optimistic sprint move
    let demo = make_demo_bundle(NaiveDate::from_ymd_opt(2026, 12, 30));
    let d404 = &demo.ticket_details["JRF-404"];
    let find_hits = TicketFindHelper::find_matches(d404, "retry");
    assert!(find_hits.len() >= 3);

    let expanded = default_expanded_section_ids(&demo.board_snapshot);
    assert_eq!(expanded.len(), 2); // active + populated future sprint, not backlog
    let unassigned_sections = filter_board_sections(
        &demo.board_snapshot,
        &BoardFilterCriteria {
            selected_assignee_ids: vec![UNASSIGNED_FILTER_ID.into()],
            ..Default::default()
        },
    );
    assert_eq!(unassigned_sections.last().unwrap().tickets.len(), 1);
    assert_eq!(unassigned_sections.last().unwrap().tickets[0].key, "JRF-408");

    let moved_snap = move_ticket_in_snapshot(&demo.board_snapshot, "JRF-408", "sprint-101", None).unwrap();
    assert_eq!(moved_snap.sections[0].tickets.len(), 4);
    assert_eq!(moved_snap.sections[2].tickets.len(), 0);

    // 5. Inspector layout partitioning + persistence
    let mut inspector = InspectorLayoutState::load(store.clone());
    let part = inspector.partition(&[
        InspectorFieldDescriptor { id: "priority".into(), name: "Priority".into(), has_value: true, is_sprint_field: false },
        InspectorFieldDescriptor { id: "customfield_10020".into(), name: "Sprint".into(), has_value: true, is_sprint_field: true },
        InspectorFieldDescriptor { id: "customfield_999".into(), name: "Partner".into(), has_value: true, is_sprint_field: false },
        InspectorFieldDescriptor { id: "customfield_998".into(), name: "Empty".into(), has_value: false, is_sprint_field: false },
    ]);
    assert_eq!(part.pinned.len(), 2);
    assert_eq!(part.other_populated[0].id, "customfield_999");
    assert_eq!(part.more_empty[0].id, "customfield_998");
    inspector.pin("customfield_999", &[]);
    let reloaded_inspector = InspectorLayoutState::load(store.clone());
    assert!(reloaded_inspector.is_pinned("customfield_999", false));

    // 6. Per-ticket persistence + 0600 permissions + legacy migration
    store
        .save_ticket_entry(&PersistedTicketCacheEntry {
            key: "JRF-404".into(),
            preview: None,
            detail: Some(d404.clone()),
        })
        .unwrap();
    let loaded_entry = store.load_ticket_entry("JRF-404").unwrap();
    assert_eq!(loaded_entry.detail.unwrap().key, "JRF-404");

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(tmp.path().join("tickets/JRF-404.json"))
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600);
    }

    // Dynamic payload JSON encoding + Jira date/points helpers
    let cascade_json = JiraClient::json_value_for_payload(&DynamicFieldUpdatePayload::CascadingOption {
        parent: Some(DynamicFieldOption { id: "10".into(), label: "A".into(), children: vec![] }),
        child: Some(DynamicFieldChildOption { id: "20".into(), label: "B".into() }),
    });
    assert_eq!(cascade_json, json!({"id": "10", "child": {"id": "20"}}));
    assert_eq!(format_story_points(3.5), "3.5");
    assert_eq!(format_story_points(5.0), "5");
    assert!(parse_jira_timestamp_ms("2026-12-20T10:00:00.000-0600").is_some());
    assert!(matches!(
        Sprint { id: 1, name: "S".into(), state: SprintState::Active, start_date_ms: None, end_date_ms: None, origin_board_id: None, goal: None }.state,
        SprintState::Active
    ));
    assert!(SidebarTabKind::Tempo == SidebarTabKind::Tempo);
}
