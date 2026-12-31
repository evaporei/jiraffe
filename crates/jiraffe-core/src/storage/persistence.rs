use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::error::JiraffeError;
use crate::models::{BoardSnapshot, TempoActivityEvent, TempoIssueSummary, Ticket, TicketDetail};
use crate::state::navigation::SidebarTab;
use crate::state::quick_open::RecentTicket;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PersistedTabsState {
    pub tabs: Vec<SidebarTab>,
    pub selected_tab_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PersistedBacklogState {
    pub expanded_section_ids: Option<Vec<String>>,
    pub hide_empty_sprints: bool,
    pub selected_assignee_ids: Option<Vec<String>>,
    pub selected_status_names: Option<Vec<String>>,
    pub excluded_status_names: Option<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PersistedInspectorLayout {
    pub pinned_field_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PersistedTicketCacheEntry {
    pub key: String,
    pub preview: Option<Ticket>,
    pub detail: Option<TicketDetail>,
}

#[derive(Debug, Clone)]
pub struct PersistenceStore {
    base_dir: Option<PathBuf>,
}

impl PersistenceStore {
    pub fn disabled() -> Self {
        Self { base_dir: None }
    }

    pub fn system_default() -> Self {
        let dir = dirs::data_local_dir()
            .or_else(dirs::config_dir)
            .unwrap_or_else(|| PathBuf::from("."))
            .join("Jiraffe");
        Self { base_dir: Some(dir) }
    }

    pub fn at_directory(dir: impl Into<PathBuf>) -> Self {
        Self {
            base_dir: Some(dir.into()),
        }
    }

    pub fn base_directory(&self) -> Option<&Path> {
        self.base_dir.as_deref()
    }

    // MARK: - Tabs

    pub fn load_tabs_state(&self) -> Option<PersistedTabsState> {
        self.load_json("tabs-state.json")
    }

    pub fn save_tabs_state(&self, state: &PersistedTabsState) -> Result<(), JiraffeError> {
        self.save_json("tabs-state.json", state)
    }

    // MARK: - Backlog UI State

    pub fn load_backlog_state(&self) -> Option<PersistedBacklogState> {
        self.load_json("backlog-state.json")
    }

    pub fn save_backlog_state(&self, state: &PersistedBacklogState) -> Result<(), JiraffeError> {
        self.save_json("backlog-state.json", state)
    }

    // MARK: - Board Cache

    pub fn load_board_snapshot(&self) -> Option<BoardSnapshot> {
        self.load_json("board-cache.json")
    }

    pub fn save_board_snapshot(&self, snapshot: &BoardSnapshot) -> Result<(), JiraffeError> {
        self.save_json("board-cache.json", snapshot)
    }

    // MARK: - Per-Ticket Cache + Legacy Migration

    fn tickets_dir(&self) -> Option<PathBuf> {
        self.base_dir.as_ref().map(|d| d.join("tickets"))
    }

    pub fn safe_ticket_filename(key: &str) -> String {
        let sanitized: String = key
            .trim()
            .to_ascii_uppercase()
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                    c
                } else {
                    '_'
                }
            })
            .collect();
        let stem = if sanitized.is_empty() {
            "UNKNOWN".to_string()
        } else {
            sanitized
        };
        format!("{stem}.json")
    }

    pub fn save_ticket_entry(&self, entry: &PersistedTicketCacheEntry) -> Result<(), JiraffeError> {
        let Some(dir) = self.tickets_dir() else {
            return Ok(());
        };
        let path = dir.join(Self::safe_ticket_filename(&entry.key));
        self.save_json_at(&path, entry)
    }

    pub fn delete_ticket_entry(&self, key: &str) {
        let Some(dir) = self.tickets_dir() else {
            return;
        };
        let _ = fs::remove_file(dir.join(Self::safe_ticket_filename(key)));
    }

    pub fn load_ticket_entry(&self, key: &str) -> Option<PersistedTicketCacheEntry> {
        let dir = self.tickets_dir()?;
        self.load_json_at(&dir.join(Self::safe_ticket_filename(key)))
    }

    pub fn load_ticket_cache(&self) -> HashMap<String, PersistedTicketCacheEntry> {
        let (Some(base), Some(tickets_dir)) = (self.base_dir.as_ref(), self.tickets_dir()) else {
            return HashMap::new();
        };

        let mut result: HashMap<String, PersistedTicketCacheEntry> =
            self.load_json_at(&base.join("tickets-cache.json")).unwrap_or_default();

        if let Ok(entries) = fs::read_dir(&tickets_dir) {
            for item in entries.flatten() {
                let path = item.path();
                if path.extension().and_then(|e| e.to_str()) != Some("json") {
                    continue;
                }
                if let Some(entry) = self.load_json_at::<PersistedTicketCacheEntry>(&path) {
                    result.insert(entry.key.clone(), entry);
                }
            }
        }
        result
    }

    pub fn save_ticket_cache(
        &self,
        cache: &HashMap<String, PersistedTicketCacheEntry>,
    ) -> Result<(), JiraffeError> {
        let (Some(base), Some(tickets_dir)) = (self.base_dir.as_ref(), self.tickets_dir()) else {
            return Ok(());
        };

        let _ = fs::remove_file(base.join("tickets-cache.json"));

        let expected: HashSet<String> = cache
            .keys()
            .map(|k| Self::safe_ticket_filename(k))
            .collect();

        if let Ok(entries) = fs::read_dir(&tickets_dir) {
            for item in entries.flatten() {
                let path = item.path();
                if path.extension().and_then(|e| e.to_str()) != Some("json") {
                    continue;
                }
                if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
                    if !expected.contains(name) {
                        let _ = fs::remove_file(&path);
                    }
                }
            }
        }

        for entry in cache.values() {
            self.save_ticket_entry(entry)?;
        }
        Ok(())
    }

    // MARK: - Inspector Layout

    pub fn load_inspector_layout(&self) -> Option<PersistedInspectorLayout> {
        self.load_json("inspector-layout.json")
    }

    pub fn save_inspector_layout(&self, layout: &PersistedInspectorLayout) -> Result<(), JiraffeError> {
        self.save_json("inspector-layout.json", layout)
    }

    pub fn clear_inspector_layout(&self) {
        if let Some(base) = &self.base_dir {
            let _ = fs::remove_file(base.join("inspector-layout.json"));
        }
    }

    // MARK: - Recent Tickets

    pub fn load_recent_tickets(&self) -> Vec<RecentTicket> {
        self.load_json("recent-tickets.json").unwrap_or_default()
    }

    pub fn save_recent_tickets(&self, recents: &[RecentTicket]) -> Result<(), JiraffeError> {
        self.save_json("recent-tickets.json", &recents)
    }

    // MARK: - Ticket Activity (Tempo Suggestions)

    pub fn load_ticket_activity(&self) -> Vec<TempoActivityEvent> {
        self.load_json("ticket-activity.json").unwrap_or_default()
    }

    pub fn save_ticket_activity(&self, events: &[TempoActivityEvent]) -> Result<(), JiraffeError> {
        self.save_json("ticket-activity.json", &events)
    }

    // MARK: - Tempo Favorites

    pub fn load_tempo_favorites(&self) -> Vec<TempoIssueSummary> {
        self.load_json("tempo-favorites.json").unwrap_or_default()
    }

    pub fn save_tempo_favorites(&self, favorites: &[TempoIssueSummary]) -> Result<(), JiraffeError> {
        self.save_json("tempo-favorites.json", &favorites)
    }

    // MARK: - Helpers

    fn load_json<T: DeserializeOwned>(&self, filename: &str) -> Option<T> {
        let base = self.base_dir.as_ref()?;
        self.load_json_at(&base.join(filename))
    }

    fn load_json_at<T: DeserializeOwned>(&self, path: &Path) -> Option<T> {
        let data = fs::read(path).ok()?;
        serde_json::from_slice(&data).ok()
    }

    fn save_json<T: Serialize>(&self, filename: &str, value: &T) -> Result<(), JiraffeError> {
        let Some(base) = self.base_dir.as_ref() else {
            return Ok(());
        };
        self.save_json_at(&base.join(filename), value)
    }

    fn save_json_at<T: Serialize>(&self, path: &Path, value: &T) -> Result<(), JiraffeError> {
        let bytes = serde_json::to_vec(value).map_err(|e| JiraffeError::StorageError {
            detail: e.to_string(),
        })?;
        write_atomic_secure(path, &bytes)
    }
}

/// Writes `bytes` atomically via a temporary sibling file and restricts permissions to `0700` dir / `0600` file on Unix.
pub fn write_atomic_secure(path: &Path, bytes: &[u8]) -> Result<(), JiraffeError> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| JiraffeError::StorageError {
            detail: e.to_string(),
        })?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(parent, fs::Permissions::from_mode(0o700));
        }
    }

    let tmp_name = format!(
        ".{}.{}.tmp",
        path.file_name().and_then(|n| n.to_str()).unwrap_or("jiraffe"),
        uuid::Uuid::new_v4()
    );
    let tmp_path = path.with_file_name(tmp_name);
    fs::write(&tmp_path, bytes).map_err(|e| JiraffeError::StorageError {
        detail: e.to_string(),
    })?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o600));
    }
    fs::rename(&tmp_path, path).map_err(|e| {
        let _ = fs::remove_file(&tmp_path);
        JiraffeError::StorageError {
            detail: e.to_string(),
        }
    })?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
    }
    Ok(())
}
