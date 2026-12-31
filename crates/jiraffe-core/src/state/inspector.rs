use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::storage::{PersistedInspectorLayout, PersistenceStore};

pub const INSPECTOR_PRIORITY: &str = "priority";
pub const INSPECTOR_LABELS: &str = "labels";
pub const INSPECTOR_ASSIGNEE: &str = "assignee";
pub const INSPECTOR_REPORTER: &str = "reporter";
pub const INSPECTOR_STORY_POINTS: &str = "storyPoints";
pub const INSPECTOR_DUE_DATE: &str = "duedate";
pub const INSPECTOR_FIX_VERSIONS: &str = "fixVersions";
pub const INSPECTOR_TIME_TRACKING: &str = "timetracking";
pub const INSPECTOR_SPRINT_PLACEHOLDER: &str = "__jira_sprint__";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct InspectorFieldDescriptor {
    pub id: String,
    pub name: String,
    pub has_value: bool,
    pub is_sprint_field: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct PartitionedInspectorFields {
    pub pinned: Vec<InspectorFieldDescriptor>,
    pub other_populated: Vec<InspectorFieldDescriptor>,
    pub more_empty: Vec<InspectorFieldDescriptor>,
}

#[derive(Debug, Clone)]
pub struct InspectorLayoutState {
    pub pinned_field_ids: Vec<String>,
    pub has_customized_layout: bool,
    persistence: PersistenceStore,
}

impl InspectorLayoutState {
    pub fn default_pinned_field_ids() -> Vec<String> {
        vec![
            INSPECTOR_PRIORITY.to_string(),
            INSPECTOR_LABELS.to_string(),
            INSPECTOR_ASSIGNEE.to_string(),
            INSPECTOR_REPORTER.to_string(),
            INSPECTOR_SPRINT_PLACEHOLDER.to_string(),
            INSPECTOR_DUE_DATE.to_string(),
            INSPECTOR_FIX_VERSIONS.to_string(),
            INSPECTOR_STORY_POINTS.to_string(),
            INSPECTOR_TIME_TRACKING.to_string(),
        ]
    }

    pub fn load(persistence: PersistenceStore) -> Self {
        if let Some(saved) = persistence.load_inspector_layout() {
            Self {
                pinned_field_ids: saved.pinned_field_ids,
                has_customized_layout: true,
                persistence,
            }
        } else {
            Self {
                pinned_field_ids: Self::default_pinned_field_ids(),
                has_customized_layout: false,
                persistence,
            }
        }
    }

    pub fn is_pinned(&self, field_id: &str, is_sprint_field: bool) -> bool {
        if self.pinned_field_ids.iter().any(|id| id == field_id) {
            return true;
        }
        is_sprint_field
            && self
                .pinned_field_ids
                .iter()
                .any(|id| id == INSPECTOR_SPRINT_PLACEHOLDER)
    }

    pub fn partition(&self, fields: &[InspectorFieldDescriptor]) -> PartitionedInspectorFields {
        let by_id: HashMap<&str, &InspectorFieldDescriptor> =
            fields.iter().map(|f| (f.id.as_str(), f)).collect();
        let sprint_field = fields.iter().find(|f| f.is_sprint_field);

        let mut pinned = Vec::new();
        let mut pinned_set = HashSet::new();

        for entry_id in &self.pinned_field_ids {
            if entry_id == INSPECTOR_SPRINT_PLACEHOLDER {
                if let Some(sf) = sprint_field {
                    if pinned_set.insert(sf.id.as_str()) {
                        pinned.push(sf.clone());
                    }
                }
            } else if let Some(&f) = by_id.get(entry_id.as_str()) {
                if pinned_set.insert(f.id.as_str()) {
                    pinned.push(f.clone());
                }
            }
        }

        let mut remaining: Vec<InspectorFieldDescriptor> = fields
            .iter()
            .filter(|f| !pinned_set.contains(f.id.as_str()))
            .cloned()
            .collect();
        remaining.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));

        let mut other_populated = Vec::new();
        let mut more_empty = Vec::new();
        for f in remaining {
            if f.has_value {
                other_populated.push(f);
            } else {
                more_empty.push(f);
            }
        }

        PartitionedInspectorFields {
            pinned,
            other_populated,
            more_empty,
        }
    }

    pub fn pin(&mut self, field_id: &str, available_fields: &[InspectorFieldDescriptor]) {
        self.materialize_sprint_placeholder(available_fields);
        if self.pinned_field_ids.iter().any(|id| id == field_id) {
            return;
        }
        self.pinned_field_ids.push(field_id.to_string());
        self.has_customized_layout = true;
        self.persist();
    }

    pub fn unpin(&mut self, field_id: &str, available_fields: &[InspectorFieldDescriptor]) {
        self.materialize_sprint_placeholder(available_fields);
        if let Some(idx) = self.pinned_field_ids.iter().position(|id| id == field_id) {
            self.pinned_field_ids.remove(idx);
            self.has_customized_layout = true;
            self.persist();
        }
    }

    pub fn move_field(
        &mut self,
        source_id: &str,
        target_id: &str,
        available_fields: &[InspectorFieldDescriptor],
    ) {
        if source_id == target_id {
            return;
        }
        self.materialize_sprint_placeholder(available_fields);
        let (Some(from_idx), Some(to_idx)) = (
            self.pinned_field_ids.iter().position(|id| id == source_id),
            self.pinned_field_ids.iter().position(|id| id == target_id),
        ) else {
            return;
        };
        let item = self.pinned_field_ids.remove(from_idx);
        let dest = to_idx.min(self.pinned_field_ids.len());
        self.pinned_field_ids.insert(dest, item);
        self.has_customized_layout = true;
        self.persist();
    }

    pub fn move_to_top(&mut self, field_id: &str, available_fields: &[InspectorFieldDescriptor]) {
        self.materialize_sprint_placeholder(available_fields);
        if let Some(idx) = self.pinned_field_ids.iter().position(|id| id == field_id) {
            if idx > 0 {
                let item = self.pinned_field_ids.remove(idx);
                self.pinned_field_ids.insert(0, item);
                self.has_customized_layout = true;
                self.persist();
            }
        }
    }

    pub fn reset_to_defaults(&mut self) {
        self.pinned_field_ids = Self::default_pinned_field_ids();
        self.has_customized_layout = false;
        self.persistence.clear_inspector_layout();
    }

    fn materialize_sprint_placeholder(&mut self, fields: &[InspectorFieldDescriptor]) {
        let Some(p_idx) = self
            .pinned_field_ids
            .iter()
            .position(|id| id == INSPECTOR_SPRINT_PLACEHOLDER)
        else {
            return;
        };
        let Some(sf) = fields.iter().find(|f| f.is_sprint_field) else {
            return;
        };
        if self.pinned_field_ids.iter().any(|id| id == &sf.id) {
            self.pinned_field_ids.remove(p_idx);
        } else {
            self.pinned_field_ids[p_idx] = sf.id.clone();
        }
    }

    fn persist(&self) {
        let _ = self.persistence.save_inspector_layout(&PersistedInspectorLayout {
            pinned_field_ids: self.pinned_field_ids.clone(),
        });
    }
}
