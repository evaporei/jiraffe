use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};

use crate::config::{CredentialSource, JiraConfig, DEFAULT_BASE_URL, DEFAULT_BOARD_ID, DEFAULT_EMAIL};
use crate::error::JiraffeError;

pub const KEYRING_SERVICE: &str = "com.evaporei.jiraffe.jira";
pub const JIRA_TOKEN_ACCOUNT: &str = "atlassian_api_key";
pub const TEMPO_TOKEN_ACCOUNT: &str = "tempo_api_token";

pub trait TokenStore: Send + Sync {
    fn read_token(&self) -> Option<String>;
    fn save_token(&self, token: &str) -> Result<(), JiraffeError>;
    fn delete_token(&self) -> Result<(), JiraffeError>;
}

/// Native OS keychain token store (macOS Keychain, Windows Credential Manager, Linux Secret Service).
pub struct SystemKeyringTokenStore {
    service: String,
    account: String,
}

impl SystemKeyringTokenStore {
    pub fn new(service: impl Into<String>, account: impl Into<String>) -> Self {
        Self {
            service: service.into(),
            account: account.into(),
        }
    }
}

impl TokenStore for SystemKeyringTokenStore {
    fn read_token(&self) -> Option<String> {
        let entry = keyring::Entry::new(&self.service, &self.account).ok()?;
        let secret = entry.get_password().ok()?;
        let trimmed = secret.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.to_string())
        }
    }

    fn save_token(&self, token: &str) -> Result<(), JiraffeError> {
        let entry = keyring::Entry::new(&self.service, &self.account)
            .map_err(|e| JiraffeError::KeyringError { detail: e.to_string() })?;
        entry
            .set_password(token)
            .map_err(|e| JiraffeError::KeyringError { detail: e.to_string() })
    }

    fn delete_token(&self) -> Result<(), JiraffeError> {
        let entry = keyring::Entry::new(&self.service, &self.account)
            .map_err(|e| JiraffeError::KeyringError { detail: e.to_string() })?;
        match entry.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(JiraffeError::KeyringError { detail: e.to_string() }),
        }
    }
}

/// In-memory token store for deterministic unit testing without touching OS Keychain.
#[derive(Default)]
pub struct InMemoryTokenStore {
    token: Mutex<Option<String>>,
}

impl InMemoryTokenStore {
    pub fn new(initial: Option<String>) -> Self {
        Self {
            token: Mutex::new(initial),
        }
    }
}

impl TokenStore for InMemoryTokenStore {
    fn read_token(&self) -> Option<String> {
        self.token
            .lock()
            .ok()?
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
    }

    fn save_token(&self, token: &str) -> Result<(), JiraffeError> {
        let mut guard = self.token.lock().map_err(|e| JiraffeError::KeyringError {
            detail: e.to_string(),
        })?;
        *guard = Some(token.to_string());
        Ok(())
    }

    fn delete_token(&self) -> Result<(), JiraffeError> {
        let mut guard = self.token.lock().map_err(|e| JiraffeError::KeyringError {
            detail: e.to_string(),
        })?;
        *guard = None;
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct StoredSettings {
    pub base_url: String,
    pub email: String,
    pub board_id: i64,
}

impl Default for StoredSettings {
    fn default() -> Self {
        Self {
            base_url: DEFAULT_BASE_URL.to_string(),
            email: DEFAULT_EMAIL.to_string(),
            board_id: DEFAULT_BOARD_ID,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct SettingsSnapshot {
    pub settings: StoredSettings,
    pub has_keychain_token: bool,
    pub has_tempo_keychain_token: bool,
    pub dot_env_path_display: String,
}

#[derive(Clone)]
pub struct CredentialProvider {
    pub dot_env_search_paths: Vec<PathBuf>,
    settings_file_path: PathBuf,
    jira_store: Arc<dyn TokenStore>,
    tempo_store: Arc<dyn TokenStore>,
}

impl CredentialProvider {
    pub fn system_default() -> Self {
        let config_dir = default_settings_dir();
        Self {
            dot_env_search_paths: Self::default_dot_env_search_paths(),
            settings_file_path: config_dir.join("settings.json"),
            jira_store: Arc::new(SystemKeyringTokenStore::new(KEYRING_SERVICE, JIRA_TOKEN_ACCOUNT)),
            tempo_store: Arc::new(SystemKeyringTokenStore::new(KEYRING_SERVICE, TEMPO_TOKEN_ACCOUNT)),
        }
    }

    pub fn custom(
        dot_env_search_paths: Vec<PathBuf>,
        settings_file_path: PathBuf,
        jira_store: Arc<dyn TokenStore>,
        tempo_store: Arc<dyn TokenStore>,
    ) -> Self {
        Self {
            dot_env_search_paths,
            settings_file_path,
            jira_store,
            tempo_store,
        }
    }

    pub fn default_dot_env_search_paths() -> Vec<PathBuf> {
        let mut candidates = Vec::new();
        let mut seen = HashSet::new();
        let mut push_unique = |p: PathBuf| {
            let normalized = p.canonicalize().unwrap_or(p);
            if seen.insert(normalized.clone()) {
                candidates.push(normalized);
            }
        };

        if let Ok(cwd) = std::env::current_dir() {
            push_unique(cwd.join(".env"));
        }

        if let Ok(exe) = std::env::current_exe() {
            let exe_str = exe.to_string_lossy();
            if exe_str.contains("/build/")
                || exe_str.contains("/.build/")
                || exe_str.contains("/target/")
                || exe_str.contains("\\target\\")
            {
                let mut dir = exe.parent().map(Path::to_path_buf);
                for _ in 0..6 {
                    let Some(current) = dir else { break };
                    push_unique(current.join(".env"));
                    if current.join("Package.swift").exists() || current.join("Cargo.toml").exists() {
                        break;
                    }
                    dir = current.parent().map(Path::to_path_buf);
                }
            }
        }

        if let Some(home) = dirs::home_dir() {
            push_unique(home.join(".config").join("jiraffe").join(".env"));
        }

        candidates
    }

    pub fn active_dot_env_path_display(&self) -> String {
        if let Some(existing) = self.dot_env_search_paths.iter().find(|p| p.exists()) {
            return existing.to_string_lossy().into_owned();
        }
        self.dot_env_search_paths
            .first()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|| ".env".to_string())
    }

    pub fn load_settings(&self) -> StoredSettings {
        let Ok(raw) = std::fs::read_to_string(&self.settings_file_path) else {
            return StoredSettings::default();
        };
        let Ok(parsed) = serde_json::from_str::<StoredSettings>(&raw) else {
            return StoredSettings::default();
        };
        StoredSettings {
            base_url: non_empty(Some(&parsed.base_url))
                .unwrap_or_else(|| DEFAULT_BASE_URL.to_string()),
            email: non_empty(Some(&parsed.email)).unwrap_or_else(|| DEFAULT_EMAIL.to_string()),
            board_id: if parsed.board_id > 0 {
                parsed.board_id
            } else {
                DEFAULT_BOARD_ID
            },
        }
    }

    pub fn save_settings(
        &self,
        settings: &StoredSettings,
        api_token_override: Option<&str>,
        tempo_token_override: Option<&str>,
    ) -> Result<(), JiraffeError> {
        let normalized = StoredSettings {
            base_url: settings.base_url.trim().to_string(),
            email: settings.email.trim().to_string(),
            board_id: settings.board_id,
        };
        if let Some(parent) = self.settings_file_path.parent() {
            std::fs::create_dir_all(parent).map_err(|e| JiraffeError::StorageError {
                detail: e.to_string(),
            })?;
        }
        let json = serde_json::to_vec_pretty(&normalized).map_err(|e| JiraffeError::StorageError {
            detail: e.to_string(),
        })?;
        crate::storage::write_atomic_secure(&self.settings_file_path, &json)?;

        if let Some(token) = api_token_override {
            let trimmed = token.trim();
            if trimmed.is_empty() {
                self.jira_store.delete_token()?;
            } else {
                self.jira_store.save_token(trimmed)?;
            }
        }

        if let Some(token) = tempo_token_override {
            let trimmed = token.trim();
            if trimmed.is_empty() {
                self.tempo_store.delete_token()?;
            } else {
                self.tempo_store.save_token(trimmed)?;
            }
        }
        Ok(())
    }

    pub fn clear_overrides(&self) -> Result<(), JiraffeError> {
        let _ = std::fs::remove_file(&self.settings_file_path);
        self.jira_store.delete_token()?;
        self.tempo_store.delete_token()?;
        Ok(())
    }

    pub fn has_keychain_token(&self) -> bool {
        self.jira_store.read_token().is_some()
    }

    pub fn has_tempo_keychain_token(&self) -> bool {
        self.tempo_store.read_token().is_some()
    }

    pub fn settings_snapshot(&self) -> SettingsSnapshot {
        SettingsSnapshot {
            settings: self.load_settings(),
            has_keychain_token: self.has_keychain_token(),
            has_tempo_keychain_token: self.has_tempo_keychain_token(),
            dot_env_path_display: self.active_dot_env_path_display(),
        }
    }

    pub fn resolve_process_env(&self) -> Result<JiraConfig, JiraffeError> {
        let env: HashMap<String, String> = std::env::vars().collect();
        self.resolve(&env)
    }

    pub fn resolve(&self, environment: &HashMap<String, String>) -> Result<JiraConfig, JiraffeError> {
        let settings = self.load_settings();
        let base_url = non_empty(environment.get("JIRA_BASE_URL").map(String::as_str))
            .unwrap_or(settings.base_url);
        if !JiraConfig::is_secure_base_url(&base_url) {
            return Err(JiraffeError::InvalidConfiguration {
                message: format!("Invalid Jira base URL (must use https://): {base_url}"),
            });
        }

        let email = non_empty(environment.get("JIRA_EMAIL").map(String::as_str))
            .unwrap_or(settings.email);
        let board_id = environment
            .get("JIRA_BOARD_ID")
            .and_then(|v| v.trim().parse::<i64>().ok())
            .unwrap_or(settings.board_id);
        let resolved_tempo = self.resolve_tempo_token(environment);

        // 1. Environment variables
        if let Some(env_token) = non_empty(environment.get("ATTLASIAN_API_KEY").map(String::as_str))
            .or_else(|| non_empty(environment.get("JIRA_API_TOKEN").map(String::as_str)))
        {
            return Ok(JiraConfig::new(
                base_url,
                email,
                board_id,
                env_token,
                resolved_tempo,
                CredentialSource::Environment,
            ));
        }

        // 2. OS Keychain / Credential Manager / Secret Service override
        if let Some(keychain_token) = self.jira_store.read_token() {
            return Ok(JiraConfig::new(
                base_url,
                email,
                board_id,
                keychain_token,
                resolved_tempo,
                CredentialSource::Keychain,
            ));
        }

        // 3. Fallback to local .env
        for path in &self.dot_env_search_paths {
            let Ok(content) = std::fs::read_to_string(path) else {
                continue;
            };
            let parsed = Self::parse_dot_env(&content);
            if let Some(token) = non_empty(parsed.get("ATTLASIAN_API_KEY").map(String::as_str))
                .or_else(|| non_empty(parsed.get("JIRA_API_TOKEN").map(String::as_str)))
            {
                let resolved_email = non_empty(parsed.get("JIRA_EMAIL").map(String::as_str))
                    .unwrap_or(email);
                let resolved_base_url =
                    if let Some(url_str) = non_empty(parsed.get("JIRA_BASE_URL").map(String::as_str))
                    {
                        if !JiraConfig::is_secure_base_url(&url_str) {
                            return Err(JiraffeError::InvalidConfiguration {
                                message: format!(
                                    "Invalid JIRA_BASE_URL in .env (must use https://): {url_str}"
                                ),
                            });
                        }
                        url_str
                    } else {
                        base_url
                    };
                let resolved_board_id = parsed
                    .get("JIRA_BOARD_ID")
                    .and_then(|v| v.trim().parse::<i64>().ok())
                    .unwrap_or(board_id);
                let dot_env_tempo = resolved_tempo
                    .or_else(|| non_empty(parsed.get("TEMPO_API_TOKEN").map(String::as_str)));

                return Ok(JiraConfig::new(
                    resolved_base_url,
                    resolved_email,
                    resolved_board_id,
                    token,
                    dot_env_tempo,
                    CredentialSource::LocalDotEnv,
                ));
            }
        }

        Err(JiraffeError::MissingCredentials {
            message: format!(
                "No Atlassian API key found in environment, Keychain, or local .env ({}).",
                self.active_dot_env_path_display()
            ),
        })
    }

    fn resolve_tempo_token(&self, environment: &HashMap<String, String>) -> Option<String> {
        if let Some(env_tempo) = non_empty(environment.get("TEMPO_API_TOKEN").map(String::as_str)) {
            return Some(env_tempo);
        }
        if let Some(kc) = self.tempo_store.read_token() {
            return Some(kc);
        }
        for path in &self.dot_env_search_paths {
            let Ok(content) = std::fs::read_to_string(path) else {
                continue;
            };
            let parsed = Self::parse_dot_env(&content);
            if let Some(tok) = non_empty(parsed.get("TEMPO_API_TOKEN").map(String::as_str)) {
                return Some(tok);
            }
        }
        None
    }

    pub fn parse_dot_env(content: &str) -> HashMap<String, String> {
        let mut values = HashMap::new();
        for raw_line in content.lines() {
            let line = raw_line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let cleaned = line.strip_prefix("export ").unwrap_or(line);
            let Some((raw_key, raw_val)) = cleaned.split_once('=') else {
                continue;
            };
            let key = raw_key.trim();
            let mut value = raw_val.trim();
            if ((value.starts_with('"') && value.ends_with('"'))
                || (value.starts_with('\'') && value.ends_with('\'')))
                && value.len() >= 2
            {
                value = &value[1..value.len() - 1];
            }
            if !key.is_empty() {
                values.insert(key.to_string(), value.to_string());
            }
        }
        values
    }
}

fn non_empty(value: Option<&str>) -> Option<String> {
    let trimmed = value?.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

pub fn default_settings_dir() -> PathBuf {
    dirs::config_dir()
        .or_else(dirs::data_local_dir)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("Jiraffe")
}
