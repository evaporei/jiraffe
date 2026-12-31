use thiserror::Error;

#[derive(Debug, Error, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
pub enum JiraffeError {
    #[error("{message}")]
    MissingCredentials { message: String },

    #[error("No Tempo API token configured. Add TEMPO_API_TOKEN to your local .env or enter it in Settings.")]
    MissingTempoToken,

    #[error("{message}")]
    InvalidConfiguration { message: String },

    #[error("{service} rejected the credentials (HTTP 401/403). Check your settings or .env.")]
    Unauthorized { service: String },

    #[error("{service} returned HTTP {status_code}: {message}")]
    HttpError {
        service: String,
        status_code: u16,
        message: String,
    },

    #[error("Failed to parse {service} response: {detail}")]
    DecodingError { service: String, detail: String },

    #[error("Network error contacting {service}: {detail}")]
    NetworkError { service: String, detail: String },

    #[error("Keyring operation failed: {detail}")]
    KeyringError { detail: String },

    #[error("Storage error: {detail}")]
    StorageError { detail: String },
}

impl JiraffeError {
    pub fn jira_http(status_code: u16, message: impl Into<String>) -> Self {
        Self::HttpError {
            service: "Jira".to_string(),
            status_code,
            message: message.into(),
        }
    }

    pub fn tempo_http(status_code: u16, message: impl Into<String>) -> Self {
        Self::HttpError {
            service: "Tempo".to_string(),
            status_code,
            message: message.into(),
        }
    }
}
