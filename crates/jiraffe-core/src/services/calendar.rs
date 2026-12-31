use serde::{Deserialize, Serialize};

/// Platform-agnostic timed calendar event snapshot (populated by EventKit on macOS,
/// Evolution/ICS/CalDAV on Linux, or Windows Calendar APIs).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct TempoCalendarSourceEvent {
    pub id: String,
    pub title: String,
    pub notes: Option<String>,
    pub location: Option<String>,
    pub start_date_ms: i64,
    pub end_date_ms: i64,
    pub calendar_title: String,
    pub source_title: String,
    pub organizer_email: Option<String>,
    #[serde(default)]
    pub attendee_emails: Vec<String>,
    #[serde(default)]
    pub is_all_day: bool,
    #[serde(default)]
    pub is_declined: bool,
    #[serde(default)]
    pub is_canceled: bool,
    #[serde(default)]
    pub is_free: bool,
}

pub struct CompanyCalendarFilter;

impl CompanyCalendarFilter {
    pub fn domain_from_email(email: &str) -> Option<String> {
        let trimmed = email.trim().to_ascii_lowercase();
        let (_, domain) = trimmed.rsplit_once('@')?;
        let domain = domain.trim();
        if domain.is_empty() || !domain.contains('.') {
            return None;
        }
        Some(domain.to_string())
    }

    pub fn calendar_matches_company(
        calendar_title: &str,
        source_title: &str,
        user_email: &str,
        company_domain: &str,
    ) -> bool {
        let email = user_email.trim().to_ascii_lowercase();
        let domain = company_domain.to_ascii_lowercase();
        let cal = calendar_title.to_ascii_lowercase();
        let src = source_title.to_ascii_lowercase();
        (!email.is_empty() && (cal.contains(&email) || src.contains(&email)))
            || cal.contains(&domain)
            || src.contains(&domain)
    }

    /// Filters raw calendar events to timed, non-declined `@company` events.
    /// When any calendar matches the user's email or `@company` domain, only events from
    /// those company calendars are kept so personal calendars are excluded completely.
    pub fn filter_company_events(
        events: &[TempoCalendarSourceEvent],
        user_email: &str,
    ) -> Vec<TempoCalendarSourceEvent> {
        let Some(company_domain) = Self::domain_from_email(user_email) else {
            return Vec::new();
        };
        let domain_suffix = format!("@{company_domain}");

        let eligible: Vec<&TempoCalendarSourceEvent> = events
            .iter()
            .filter(|ev| {
                !ev.is_all_day
                    && !ev.is_declined
                    && !ev.is_canceled
                    && !ev.is_free
                    && ev.end_date_ms > ev.start_date_ms
                    && !ev.title.trim().is_empty()
            })
            .collect();

        let from_company: Vec<TempoCalendarSourceEvent> = eligible
            .iter()
            .filter(|ev| {
                Self::calendar_matches_company(
                    &ev.calendar_title,
                    &ev.source_title,
                    user_email,
                    &company_domain,
                )
            })
            .map(|&ev| ev.clone())
            .collect();

        if !from_company.is_empty() {
            return from_company;
        }

        // Fallback when user renamed their Calendar account/calendar (e.g. "Work")
        eligible
            .into_iter()
            .filter(|ev| {
                if ev
                    .organizer_email
                    .as_deref()
                    .map(|o| o.to_ascii_lowercase().ends_with(&domain_suffix))
                    .unwrap_or(false)
                {
                    return true;
                }
                ev.attendee_emails
                    .iter()
                    .any(|a| a.to_ascii_lowercase().ends_with(&domain_suffix))
            })
            .cloned()
            .collect()
    }
}
