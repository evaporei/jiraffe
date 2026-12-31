use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use chrono::{DateTime, Datelike, Duration, Local, NaiveDate, TimeZone, Timelike, Utc, Weekday};
use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::models::Assignee;
use crate::services::TempoCalendarSourceEvent;

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoIssueSummary {
    pub id: i64,
    pub key: String,
    pub summary: String,
    pub issue_type_name: String,
    pub status_name: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoWorklog {
    pub id: i64,
    pub issue_id: i64,
    pub issue: Option<TempoIssueSummary>,
    pub start_date: String,
    pub start_time_seconds: i32,
    pub time_spent_seconds: i32,
    pub billable_seconds: Option<i32>,
    pub description: Option<String>,
}

impl TempoWorklog {
    pub fn end_time_seconds(&self) -> i32 {
        (self.start_time_seconds + self.time_spent_seconds).min(86_400)
    }

    pub fn display_key(&self) -> String {
        self.issue
            .as_ref()
            .map(|i| i.key.clone())
            .unwrap_or_else(|| format!("#{}", self.issue_id))
    }

    pub fn display_title(&self) -> String {
        if let Some(summary) = self.issue.as_ref().map(|i| i.summary.as_str()).filter(|s| !s.is_empty()) {
            return summary.to_string();
        }
        if let Some(desc) = self.description.as_deref().filter(|s| !s.is_empty()) {
            return desc.to_string();
        }
        self.display_key()
    }

    pub fn with_issue(&self, issue: Option<TempoIssueSummary>) -> Self {
        let mut copy = self.clone();
        copy.issue = issue;
        copy
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoDaySchedule {
    pub date: String,
    pub required_seconds: i32,
    pub day_type: String,
}

impl TempoDaySchedule {
    pub fn is_holiday(&self) -> bool {
        self.day_type.to_ascii_uppercase().contains("HOLIDAY")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(rename_all = "camelCase")]
pub enum TempoActivityEventKind {
    Viewed,
    Edited,
    Commented,
    Created,
}

impl TempoActivityEventKind {
    pub fn display_verb(self) -> &'static str {
        match self {
            Self::Viewed => "Viewed in Jiraffe",
            Self::Edited => "Edited in Jira",
            Self::Commented => "Commented",
            Self::Created => "Created",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoActivityEvent {
    pub id: String,
    pub issue_key: String,
    pub issue_id: Option<i64>,
    pub summary: String,
    pub issue_type_name: String,
    pub timestamp_ms: i64,
    pub kind: TempoActivityEventKind,
    pub detail: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(rename_all = "camelCase")]
pub enum TempoSuggestionSource {
    JiraActivity,
    Calendar,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoSuggestion {
    pub id: String,
    pub issue: TempoIssueSummary,
    pub start_date: String,
    pub start_time_seconds: i32,
    pub duration_seconds: i32,
    #[serde(default)]
    pub events: Vec<TempoActivityEvent>,
    pub source: TempoSuggestionSource,
    pub calendar_title: Option<String>,
    pub event_title: Option<String>,
}

impl TempoSuggestion {
    pub fn is_calendar_event(&self) -> bool {
        self.source == TempoSuggestionSource::Calendar
    }

    pub fn has_linked_issue(&self) -> bool {
        !self.issue.key.trim().is_empty()
    }

    pub fn end_time_seconds(&self) -> i32 {
        (self.start_time_seconds + self.duration_seconds).min(86_400)
    }

    pub fn display_title(&self) -> &str {
        if let Some(t) = self.event_title.as_deref().filter(|s| !s.is_empty()) {
            return t;
        }
        if !self.issue.summary.is_empty() {
            &self.issue.summary
        } else {
            &self.issue.key
        }
    }

    pub fn reason_summary(&self) -> String {
        if self.source == TempoSuggestionSource::Calendar {
            return self
                .calendar_title
                .as_deref()
                .filter(|s| !s.is_empty())
                .unwrap_or("Calendar event")
                .to_string();
        }
        let mut seen = Vec::new();
        for ev in &self.events {
            let label = ev
                .detail
                .as_deref()
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| ev.kind.display_verb());
            if !seen.iter().any(|s: &String| s == label) {
                seen.push(label.to_string());
            }
        }
        if seen.is_empty() {
            "Jira activity".to_string()
        } else {
            seen.into_iter().take(3).collect::<Vec<_>>().join(" · ")
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoDayColumn {
    pub date_key: String,
    pub required_seconds: i32,
    pub day_type: String,
    pub worklogs: Vec<TempoWorklog>,
    #[serde(default)]
    pub suggestions: Vec<TempoSuggestion>,
}

impl TempoDayColumn {
    pub fn logged_seconds(&self) -> i32 {
        self.worklogs.iter().map(|w| w.time_spent_seconds).sum()
    }

    pub fn suggested_seconds(&self) -> i32 {
        self.suggestions.iter().map(|s| s.duration_seconds).sum()
    }

    pub fn is_non_working_day(&self) -> bool {
        self.required_seconds == 0
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoWeekSnapshot {
    pub week_start: String,
    pub week_end: String,
    pub user: Assignee,
    pub days: Vec<TempoDayColumn>,
    pub fetched_at_ms: i64,
}

impl TempoWeekSnapshot {
    pub fn total_logged_seconds(&self) -> i32 {
        self.days.iter().map(TempoDayColumn::logged_seconds).sum()
    }

    pub fn total_required_seconds(&self) -> i32 {
        self.days.iter().map(|d| d.required_seconds).sum()
    }

    pub fn sidebar_badge_text(&self) -> String {
        format!(
            "{}/{}",
            TempoDurationFormatter::format(self.total_logged_seconds()),
            TempoDurationFormatter::format(self.total_required_seconds())
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum TempoCalendarEntry {
    Worklog { worklog: TempoWorklog },
    Suggestion { suggestion: TempoSuggestion },
}

impl TempoCalendarEntry {
    pub fn id(&self) -> String {
        match self {
            Self::Worklog { worklog } => format!("w-{}", worklog.id),
            Self::Suggestion { suggestion } => format!("s-{}", suggestion.id),
        }
    }

    pub fn start_time_seconds(&self) -> i32 {
        match self {
            Self::Worklog { worklog } => worklog.start_time_seconds,
            Self::Suggestion { suggestion } => suggestion.start_time_seconds,
        }
    }

    pub fn duration_seconds(&self) -> i32 {
        match self {
            Self::Worklog { worklog } => worklog.time_spent_seconds,
            Self::Suggestion { suggestion } => suggestion.duration_seconds,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoPositionedEntry {
    pub entry: TempoCalendarEntry,
    pub column_index: u32,
    pub column_count: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SnappedWorklogDrop {
    pub day_index: i32,
    pub start_time_seconds: i32,
}

static DURATION_TOKEN_REGEX: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(\d+(?:[.,]\d+)?)\s*([hm])").expect("valid duration regex"));

static EMBEDDED_TICKET_KEY_REGEX: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\b([A-Z][A-Z0-9]{1,14}-[1-9][0-9]*)\b").expect("valid key regex"));

pub struct TempoDurationFormatter;

impl TempoDurationFormatter {
    pub fn format(seconds: i32) -> String {
        let clamped = seconds.max(0);
        if clamped == 0 {
            return "0h".to_string();
        }
        let total_minutes = ((clamped as f64) / 60.0).round() as i32;
        if total_minutes == 0 {
            return "<1m".to_string();
        }
        let hours = total_minutes / 60;
        let minutes = total_minutes % 60;
        match (hours > 0, minutes > 0) {
            (true, true) => format!("{hours}h {minutes}m"),
            (true, false) => format!("{hours}h"),
            (false, _) => format!("{minutes}m"),
        }
    }

    pub fn format_clock(seconds_from_midnight: i32) -> String {
        let clamped = seconds_from_midnight.clamp(0, 86_400);
        let total_minutes = clamped / 60;
        let hours = total_minutes / 60;
        let minutes = total_minutes % 60;
        format!("{hours:02}:{minutes:02}")
    }

    pub fn format_clock_for_api(seconds_from_midnight: i32) -> String {
        format!("{}:00", Self::format_clock(seconds_from_midnight.min(86_340)))
    }

    pub fn parse_duration_seconds(input: &str) -> Option<i32> {
        let trimmed = input.trim().to_ascii_lowercase();
        if trimmed.is_empty() {
            return None;
        }
        if let Some((h_str, m_str)) = trimmed.split_once(':') {
            if m_str.contains(':') {
                return None;
            }
            let h: i32 = h_str.trim().parse().ok()?;
            let m: i32 = m_str.trim().parse().ok()?;
            if h < 0 || m < 0 || m >= 60 {
                return None;
            }
            let total = h * 3600 + m * 60;
            return (total > 0).then_some(total);
        }

        if let Ok(plain_hours) = trimmed.replace(',', ".").parse::<f64>() {
            let secs = (plain_hours * 3600.0).round() as i32;
            return (secs > 0).then_some(secs);
        }

        let mut total_secs = 0.0_f64;
        let mut matched_non_ws = 0usize;
        let mut count = 0usize;
        for caps in DURATION_TOKEN_REGEX.captures_iter(&trimmed) {
            count += 1;
            let full = caps.get(0)?.as_str();
            matched_non_ws += full.chars().filter(|c| !c.is_whitespace()).count();
            let val: f64 = caps.get(1)?.as_str().replace(',', ".").parse().ok()?;
            match caps.get(2)?.as_str() {
                "h" => total_secs += val * 3600.0,
                "m" => total_secs += val * 60.0,
                _ => return None,
            }
        }
        let non_ws = trimmed.chars().filter(|c| !c.is_whitespace()).count();
        if count == 0 || matched_non_ws != non_ws {
            return None;
        }
        let rounded = total_secs.round() as i32;
        (rounded > 0).then_some(rounded)
    }

    pub fn parse_start_time_seconds(value: Option<&str>) -> i32 {
        let Some(trimmed) = value.map(str::trim).filter(|s| !s.is_empty()) else {
            return 9 * 3600;
        };
        let parts: Vec<i32> = trimmed.split(':').filter_map(|p| p.parse().ok()).collect();
        if parts.len() < 2 {
            return 9 * 3600;
        }
        let hours = parts[0].clamp(0, 23);
        let minutes = parts[1].clamp(0, 59);
        let seconds = parts.get(2).copied().unwrap_or(0).clamp(0, 59);
        hours * 3600 + minutes * 60 + seconds
    }
}

pub struct TempoWeekMath;

impl TempoWeekMath {
    pub fn monday_of(date: NaiveDate) -> NaiveDate {
        let offset = date.weekday().num_days_from_monday() as i64;
        date - Duration::days(offset)
    }

    pub fn shift_week(monday: NaiveDate, delta_weeks: i32) -> NaiveDate {
        Self::monday_of(monday) + Duration::days(delta_weeks as i64 * 7)
    }

    pub fn week_dates(monday: NaiveDate) -> Vec<NaiveDate> {
        let start = Self::monday_of(monday);
        (0..7).map(|d| start + Duration::days(d)).collect()
    }

    pub fn date_key(date: NaiveDate) -> String {
        date.format("%Y-%m-%d").to_string()
    }

    pub fn parse_date_key(key: &str) -> Option<NaiveDate> {
        NaiveDate::parse_from_str(key.trim(), "%Y-%m-%d").ok()
    }

    pub fn week_range_label(monday: NaiveDate) -> String {
        let start = Self::monday_of(monday);
        let end = start + Duration::days(6);
        format!("{} – {}", start.format("%d %b"), end.format("%d %b, %Y"))
    }

    pub fn default_required_seconds(date: NaiveDate) -> i32 {
        match date.weekday() {
            Weekday::Sat | Weekday::Sun => 0,
            _ => 8 * 3600,
        }
    }

    pub fn snap_moved_worklog(
        pointer_x: f64,
        pointer_y: f64,
        grab_offset_y: f64,
        duration_seconds: i32,
        hour_height: f64,
        grid_width: f64,
        day_count: i32,
    ) -> SnappedWorklogDrop {
        let safe_days = day_count.max(1);
        let col_width = (grid_width / safe_days as f64).max(1.0);
        let raw_day = (pointer_x / col_width).floor() as i32;
        let day_index = raw_day.clamp(0, safe_days - 1);

        let safe_hour = hour_height.max(1.0);
        let top_y = pointer_y - grab_offset_y;
        let raw_secs = (top_y / safe_hour) * 3600.0;
        let snapped = ((raw_secs / 900.0).round() as i32) * 900;
        let max_start = (86_400 - duration_seconds.max(900)).max(0);
        let start_time_seconds = snapped.clamp(0, max_start);

        SnappedWorklogDrop {
            day_index,
            start_time_seconds,
        }
    }

    pub fn layout_entries(
        entries: &[TempoCalendarEntry],
        minimum_visual_seconds: i32,
    ) -> Vec<TempoPositionedEntry> {
        if entries.is_empty() {
            return Vec::new();
        }
        let mut sorted: Vec<TempoCalendarEntry> = entries.to_vec();
        sorted.sort_by(|lhs, rhs| {
            lhs.start_time_seconds()
                .cmp(&rhs.start_time_seconds())
                .then_with(|| rhs.duration_seconds().cmp(&lhs.duration_seconds()))
                .then_with(|| lhs.id().cmp(&rhs.id()))
        });

        let mut clusters: Vec<Vec<TempoCalendarEntry>> = Vec::new();
        let mut current: Vec<TempoCalendarEntry> = Vec::new();
        let mut cluster_max_end = 0;

        for item in sorted {
            let visual_end = item.start_time_seconds() + item.duration_seconds().max(minimum_visual_seconds);
            if current.is_empty() {
                current.push(item);
                cluster_max_end = visual_end;
            } else if item.start_time_seconds() < cluster_max_end {
                current.push(item);
                cluster_max_end = cluster_max_end.max(visual_end);
            } else {
                clusters.push(current);
                current = vec![item];
                cluster_max_end = visual_end;
            }
        }
        if !current.is_empty() {
            clusters.push(current);
        }

        let mut positioned = Vec::with_capacity(entries.len());
        for cluster in clusters {
            let mut col_ends: Vec<i32> = Vec::new();
            let mut assigned: Vec<(TempoCalendarEntry, usize)> = Vec::with_capacity(cluster.len());
            for item in cluster {
                let visual_end =
                    item.start_time_seconds() + item.duration_seconds().max(minimum_visual_seconds);
                if let Some(col_idx) = col_ends.iter().position(|&end| end <= item.start_time_seconds()) {
                    col_ends[col_idx] = visual_end;
                    assigned.push((item, col_idx));
                } else {
                    let col_idx = col_ends.len();
                    col_ends.push(visual_end);
                    assigned.push((item, col_idx));
                }
            }
            let total_cols = col_ends.len().max(1) as u32;
            for (entry, col_idx) in assigned {
                positioned.push(TempoPositionedEntry {
                    entry,
                    column_index: col_idx as u32,
                    column_count: total_cols,
                });
            }
        }
        positioned
    }
}

pub struct TempoSuggestionBuilder;

impl TempoSuggestionBuilder {
    pub fn build_suggestions_utc(
        events: &[TempoActivityEvent],
        logged_worklogs: &[TempoWorklog],
        week_date_keys: &HashSet<String>,
        cluster_gap_ms: i64,
        max_session_seconds: i32,
    ) -> HashMap<String, Vec<TempoSuggestion>> {
        Self::build_suggestions_in_tz(
            events,
            logged_worklogs,
            week_date_keys,
            &Utc,
            cluster_gap_ms,
            max_session_seconds,
        )
    }

    pub fn build_suggestions_local(
        events: &[TempoActivityEvent],
        logged_worklogs: &[TempoWorklog],
        week_date_keys: &HashSet<String>,
    ) -> HashMap<String, Vec<TempoSuggestion>> {
        Self::build_suggestions_in_tz(
            events,
            logged_worklogs,
            week_date_keys,
            &Local,
            3_600_000,
            4 * 3600,
        )
    }

    pub fn build_suggestions_in_tz<Tz: TimeZone>(
        events: &[TempoActivityEvent],
        logged_worklogs: &[TempoWorklog],
        week_date_keys: &HashSet<String>,
        tz: &Tz,
        cluster_gap_ms: i64,
        max_session_seconds: i32,
    ) -> HashMap<String, Vec<TempoSuggestion>> {
        let mut grouped: HashMap<(String, String), Vec<TempoActivityEvent>> = HashMap::new();
        for ev in events {
            let Some(utc_dt) = DateTime::<Utc>::from_timestamp_millis(ev.timestamp_ms) else {
                continue;
            };
            let local_dt = utc_dt.with_timezone(tz);
            let date_key = TempoWeekMath::date_key(local_dt.date_naive());
            if !week_date_keys.contains(&date_key) {
                continue;
            }
            let normalized_key = ev.issue_key.trim().to_ascii_uppercase();
            if normalized_key.is_empty() {
                continue;
            }
            grouped.entry((date_key, normalized_key)).or_default().push(ev.clone());
        }

        let mut worklogs_by_date: HashMap<&str, Vec<&TempoWorklog>> = HashMap::new();
        for wl in logged_worklogs {
            worklogs_by_date.entry(wl.start_date.as_str()).or_default().push(wl);
        }

        let mut result: HashMap<String, Vec<TempoSuggestion>> = HashMap::new();

        for ((date_key, issue_key), mut group_events) in grouped {
            group_events.sort_by_key(|e| e.timestamp_ms);
            let mut clusters: Vec<Vec<TempoActivityEvent>> = Vec::new();
            for ev in group_events {
                if let Some(last_cluster) = clusters.last_mut() {
                    if let Some(last_ev) = last_cluster.last() {
                        if ev.timestamp_ms - last_ev.timestamp_ms <= cluster_gap_ms {
                            last_cluster.push(ev);
                            continue;
                        }
                    }
                }
                clusters.push(vec![ev]);
            }

            let day_worklogs = worklogs_by_date
                .get(date_key.as_str())
                .map(Vec::as_slice)
                .unwrap_or(&[]);

            for cluster in clusters {
                let (Some(first), Some(last)) = (cluster.first(), cluster.last()) else {
                    continue;
                };
                let (Some(f_utc), Some(l_utc)) = (
                    DateTime::<Utc>::from_timestamp_millis(first.timestamp_ms),
                    DateTime::<Utc>::from_timestamp_millis(last.timestamp_ms),
                ) else {
                    continue;
                };
                let first_secs = seconds_since_midnight(&f_utc.with_timezone(tz));
                let last_secs = seconds_since_midnight(&l_utc.with_timezone(tz));

                let snapped_start = (first_secs / 900) * 900;
                let raw_span = (last_secs - snapped_start).max(0);
                let snapped_duration = if raw_span <= 900 {
                    900
                } else {
                    let blocks = (raw_span + 899) / 900;
                    (blocks * 900).clamp(900, max_session_seconds)
                };
                let bounded_duration = snapped_duration.min((86_400 - snapped_start).max(900)).max(900);
                let end_secs = (snapped_start + bounded_duration).min(86_400);

                let best_issue_id = cluster.iter().filter_map(|e| e.issue_id).next().unwrap_or(0);
                let best_summary = cluster
                    .iter()
                    .rev()
                    .find(|e| !e.summary.is_empty() && e.summary != e.issue_key)
                    .map(|e| e.summary.clone())
                    .unwrap_or_else(|| first.summary.clone());
                let best_type = cluster
                    .iter()
                    .rev()
                    .find(|e| e.issue_type_name != "Task")
                    .map(|e| e.issue_type_name.clone())
                    .unwrap_or_else(|| first.issue_type_name.clone());

                let already_logged = day_worklogs.iter().any(|wl| {
                    let same_issue = wl
                        .issue
                        .as_ref()
                        .map(|i| i.key.eq_ignore_ascii_case(&issue_key))
                        .unwrap_or(false)
                        || (best_issue_id > 0 && wl.issue_id == best_issue_id);
                    if !same_issue {
                        return false;
                    }
                    let wl_start = wl.start_time_seconds - 1800;
                    let wl_end = wl.end_time_seconds() + 1800;
                    snapped_start < wl_end && end_secs > wl_start
                });
                if already_logged {
                    continue;
                }

                result.entry(date_key.clone()).or_default().push(TempoSuggestion {
                    id: format!("{date_key}-{issue_key}-{snapped_start}"),
                    issue: TempoIssueSummary {
                        id: best_issue_id,
                        key: issue_key.clone(),
                        summary: best_summary,
                        issue_type_name: best_type,
                        status_name: None,
                    },
                    start_date: date_key.clone(),
                    start_time_seconds: snapped_start,
                    duration_seconds: bounded_duration,
                    events: cluster,
                    source: TempoSuggestionSource::JiraActivity,
                    calendar_title: None,
                    event_title: None,
                });
            }
        }

        for list in result.values_mut() {
            list.sort_by(|lhs, rhs| {
                lhs.start_time_seconds
                    .cmp(&rhs.start_time_seconds)
                    .then_with(|| lhs.issue.key.cmp(&rhs.issue.key))
            });
        }

        result
    }

    pub fn build_calendar_suggestions_in_tz<Tz: TimeZone>(
        calendar_events: &[TempoCalendarSourceEvent],
        logged_worklogs: &[TempoWorklog],
        week_date_keys: &HashSet<String>,
        known_issues_by_key: &HashMap<String, TempoIssueSummary>,
        tz: &Tz,
    ) -> HashMap<String, Vec<TempoSuggestion>> {
        if calendar_events.is_empty() {
            return HashMap::new();
        }
        let mut worklogs_by_date: HashMap<&str, Vec<&TempoWorklog>> = HashMap::new();
        for wl in logged_worklogs {
            worklogs_by_date.entry(wl.start_date.as_str()).or_default().push(wl);
        }

        let mut result: HashMap<String, Vec<TempoSuggestion>> = HashMap::new();

        for ev in calendar_events {
            let title = ev.title.trim();
            if title.is_empty() || ev.end_date_ms <= ev.start_date_ms {
                continue;
            }
            let Some(start_utc) = DateTime::<Utc>::from_timestamp_millis(ev.start_date_ms) else {
                continue;
            };
            let local_start = start_utc.with_timezone(tz);
            let date_key = TempoWeekMath::date_key(local_start.date_naive());
            if !week_date_keys.contains(&date_key) {
                continue;
            }

            let raw_start = seconds_since_midnight(&local_start);
            let snapped_start = (raw_start / 900) * 900;
            let raw_dur = ((ev.end_date_ms - ev.start_date_ms) / 1000) as i32;
            let rounded_dur = (((raw_dur + 450) / 900) * 900).max(900);
            let bounded_dur = rounded_dur.min((86_400 - snapped_start).max(900)).max(900);
            let end_secs = (snapped_start + bounded_dur).min(86_400);

            let detected_key = extract_jira_key(title)
                .or_else(|| ev.notes.as_deref().and_then(extract_jira_key))
                .or_else(|| ev.location.as_deref().and_then(extract_jira_key));

            let linked_issue = match detected_key.as_deref() {
                Some(key) => known_issues_by_key.get(key).cloned().unwrap_or_else(|| TempoIssueSummary {
                    id: 0,
                    key: key.to_string(),
                    summary: title.to_string(),
                    issue_type_name: "Task".to_string(),
                    status_name: None,
                }),
                None => TempoIssueSummary {
                    id: 0,
                    key: String::new(),
                    summary: title.to_string(),
                    issue_type_name: "Task".to_string(),
                    status_name: None,
                },
            };

            let day_worklogs = worklogs_by_date
                .get(date_key.as_str())
                .map(Vec::as_slice)
                .unwrap_or(&[]);
            let already_logged = day_worklogs.iter().any(|wl| {
                let overlaps = snapped_start < wl.end_time_seconds() && end_secs > wl.start_time_seconds;
                if !overlaps {
                    return false;
                }
                if let Some(key) = detected_key.as_deref() {
                    if wl
                        .issue
                        .as_ref()
                        .map(|i| i.key.eq_ignore_ascii_case(key))
                        .unwrap_or(false)
                    {
                        return true;
                    }
                }
                if let Some(desc) = wl.description.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                    if desc.eq_ignore_ascii_case(title) {
                        return true;
                    }
                }
                false
            });
            if already_logged {
                continue;
            }

            result.entry(date_key.clone()).or_default().push(TempoSuggestion {
                id: format!("cal-{date_key}-{}", ev.id),
                issue: linked_issue,
                start_date: date_key,
                start_time_seconds: snapped_start,
                duration_seconds: bounded_dur,
                events: Vec::new(),
                source: TempoSuggestionSource::Calendar,
                calendar_title: Some(if ev.calendar_title.is_empty() {
                    ev.source_title.clone()
                } else {
                    ev.calendar_title.clone()
                }),
                event_title: Some(title.to_string()),
            });
        }

        for list in result.values_mut() {
            list.sort_by(|lhs, rhs| {
                lhs.start_time_seconds
                    .cmp(&rhs.start_time_seconds)
                    .then_with(|| {
                        lhs.display_title()
                            .to_lowercase()
                            .cmp(&rhs.display_title().to_lowercase())
                    })
            });
        }

        result
    }

    pub fn merge_suggestions(
        jira: HashMap<String, Vec<TempoSuggestion>>,
        calendar: HashMap<String, Vec<TempoSuggestion>>,
    ) -> HashMap<String, Vec<TempoSuggestion>> {
        if calendar.is_empty() {
            return jira;
        }
        let mut merged = jira;
        for (date_key, cal_items) in calendar {
            let entry = merged.entry(date_key).or_default();
            entry.extend(cal_items);
            entry.sort_by(|lhs, rhs| {
                lhs.start_time_seconds
                    .cmp(&rhs.start_time_seconds)
                    .then_with(|| rhs.duration_seconds.cmp(&lhs.duration_seconds))
                    .then_with(|| {
                        lhs.display_title()
                            .to_lowercase()
                            .cmp(&rhs.display_title().to_lowercase())
                    })
            });
        }
        merged
    }
}

fn extract_jira_key(text: &str) -> Option<String> {
    EMBEDDED_TICKET_KEY_REGEX
        .captures(text)
        .and_then(|c| c.get(1))
        .map(|m| m.as_str().to_string())
}

fn seconds_since_midnight<Tz: TimeZone>(dt: &DateTime<Tz>) -> i32 {
    (dt.hour() * 3600 + dt.minute() * 60 + dt.second()) as i32
}
