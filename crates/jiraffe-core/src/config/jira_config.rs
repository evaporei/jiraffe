use base64::Engine;
use serde::{Deserialize, Serialize};
use url::Url;

pub const DEFAULT_BASE_URL: &str = "https://your-domain.atlassian.net";
pub const DEFAULT_EMAIL: &str = "you@example.com";
pub const DEFAULT_BOARD_ID: i64 = 42;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum CredentialSource {
    Environment,
    Keychain,
    LocalDotEnv,
    Missing,
}

impl CredentialSource {
    pub fn display_label(self) -> &'static str {
        match self {
            Self::Environment => "Environment Variables",
            Self::Keychain => "Keychain / Settings",
            Self::LocalDotEnv => "Local .env",
            Self::Missing => "Not Configured",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct JiraConfig {
    pub base_url: String,
    pub email: String,
    pub board_id: i64,
    pub api_token: String,
    pub tempo_api_token: Option<String>,
    pub source: CredentialSource,
}

impl JiraConfig {
    pub fn new(
        base_url: impl Into<String>,
        email: impl Into<String>,
        board_id: i64,
        api_token: impl Into<String>,
        tempo_api_token: Option<String>,
        source: CredentialSource,
    ) -> Self {
        Self {
            base_url: base_url.into(),
            email: email.into(),
            board_id,
            api_token: api_token.into(),
            tempo_api_token,
            source,
        }
    }

    pub fn basic_auth_header(&self) -> String {
        let raw = format!("{}:{}", self.email, self.api_token);
        let encoded = base64::engine::general_purpose::STANDARD.encode(raw.as_bytes());
        format!("Basic {encoded}")
    }

    pub fn browse_url(&self, issue_key: &str) -> Option<String> {
        let mut url = Url::parse(&self.base_url).ok()?;
        url.path_segments_mut()
            .ok()?
            .pop_if_empty()
            .push("browse")
            .push(issue_key);
        Some(url.to_string())
    }

    pub fn backlog_web_url(&self, project_key: Option<&str>) -> Option<String> {
        let base = self.base_url.trim_end_matches('/');
        let candidate = match project_key {
            Some(pk) if !pk.is_empty() => {
                format!("{base}/jira/software/c/projects/{pk}/boards/{}/backlog", self.board_id)
            }
            _ => format!("{base}/jira/software/boards/{}/backlog", self.board_id),
        };
        Url::parse(&candidate).ok().map(|u| u.to_string())
    }

    pub fn tempo_web_url(&self) -> Option<String> {
        let base = self.base_url.trim_end_matches('/');
        let candidate = format!("{base}/plugins/servlet/ac/io.tempo.jira/tempo-app#!/my-work/week");
        Url::parse(&candidate).ok().map(|u| u.to_string())
    }

    /// Requires `https://` with a non-empty host so Basic Auth credentials are never sent in cleartext.
    pub fn is_secure_base_url(raw: &str) -> bool {
        let Ok(url) = Url::parse(raw) else {
            return false;
        };
        url.scheme().eq_ignore_ascii_case("https")
            && url.host_str().map(|h| !h.is_empty()).unwrap_or(false)
    }

    /// Restricts externally opened URLs to safe web schemes (`https`, `http`, and optionally `mailto`).
    pub fn is_allowed_external_url(raw: &str, allow_mailto: bool) -> bool {
        let Ok(url) = Url::parse(raw) else {
            return false;
        };
        match url.scheme().to_ascii_lowercase().as_str() {
            "https" | "http" => url.host_str().map(|h| !h.is_empty()).unwrap_or(false),
            "mailto" => allow_mailto,
            _ => false,
        }
    }
}
