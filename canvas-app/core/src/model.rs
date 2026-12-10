use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "ffi", derive(uniffi::Enum))]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum TaskStatus {
    Open,
    Done,
    Cancelled,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct TaskItem {
    pub id: String,
    pub title: String,
    pub notes: String,
    pub status: TaskStatus,
    /// 0 none, 1 low, 2 medium, 3 high.
    pub priority: u8,
    /// Local ISO-8601 date ("2026-12-05") or date-time ("2026-12-05T23:59").
    pub due: Option<String>,
    /// Course code or life area, e.g. "BIO 201", "Home".
    pub list: String,
    pub tags: Vec<String>,
    /// Linked reference id from a connected source, e.g. "canvas:assignment:123".
    #[serde(alias = "canvas_ref")]
    pub ref_id: Option<String>,
    /// Copies of this task pushed to other apps, e.g. "reminders:<id>", "gtasks:<list>/<id>".
    #[serde(default)]
    pub external_ids: Vec<String>,
    /// "daily", "weekdays", "weekly", "biweekly" or "monthly"; None = one-off.
    #[serde(default)]
    pub recurrence: Option<String>,
    /// How many separate times this obligation was mentioned.
    pub mentions: u32,
    pub created_at: i64,
    pub updated_at: i64,
    pub completed_at: Option<i64>,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Enum))]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    User,
    Assistant,
    System,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Message {
    pub id: String,
    pub role: Role,
    pub text: String,
    pub created_at: i64,
    pub change_set_id: Option<String>,
    /// Exactly what left the device for this turn (already de-identified),
    /// or None when nothing was sent (on-device model, typed edit).
    pub sent_payload: Option<String>,
    pub model: Option<String>,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Enum))]
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ChangeKind {
    Added,
    Updated,
    Merged,
    Completed,
    Reopened,
    Cancelled,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Change {
    pub kind: ChangeKind,
    pub task_id: String,
    pub title: String,
    pub detail: String,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct ChangeSet {
    pub id: String,
    pub created_at: i64,
    pub changes: Vec<Change>,
    pub undone: bool,
}

/// Item from a connected app (Canvas, Reminders, Calendar, Notion, Google
/// Tasks, MCP) that spoken tasks are cross-referenced against.
#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Reference {
    pub id: String,
    pub source: String,
    /// "assignment", "event", "reminder", "task", ...
    pub kind: String,
    pub title: String,
    pub course: String,
    pub due: Option<String>,
    pub url: Option<String>,
    pub points: Option<f64>,
    pub submitted: bool,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ApplyResult {
    pub change_set: ChangeSet,
    /// One-sentence reply the model wrote for the chat thread.
    pub reply: String,
    /// Ops that could not be applied (unreadable, or about a task that doesn't exist).
    pub skipped: u32,
}

/// Operations a model may emit. Unknown ids are ignored, never invented.
#[derive(Deserialize, Debug, Clone)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Op {
    #[serde(alias = "create", alias = "new")]
    Add {
        title: String,
        #[serde(default)]
        notes: Option<String>,
        #[serde(default)]
        due: Option<String>,
        #[serde(default, deserialize_with = "lenient_priority")]
        priority: Option<u8>,
        #[serde(default)]
        list: Option<String>,
        #[serde(default)]
        tags: Option<Vec<String>>,
        #[serde(default, alias = "canvas_ref", alias = "ref")]
        ref_id: Option<String>,
        #[serde(default, alias = "repeat")]
        recurrence: Option<String>,
    },
    #[serde(alias = "edit")]
    Update {
        id: String,
        #[serde(default)]
        title: Option<String>,
        #[serde(default)]
        notes: Option<String>,
        #[serde(default)]
        due: Option<String>,
        #[serde(default, deserialize_with = "lenient_priority")]
        priority: Option<u8>,
        #[serde(default)]
        list: Option<String>,
        #[serde(default, alias = "canvas_ref", alias = "ref")]
        ref_id: Option<String>,
        #[serde(default, alias = "repeat")]
        recurrence: Option<String>,
    },
    Mention {
        id: String,
    },
    #[serde(alias = "done", alias = "finish")]
    Complete {
        id: String,
    },
    Reopen {
        id: String,
    },
    #[serde(alias = "delete", alias = "remove")]
    Cancel {
        id: String,
    },
}

/// Ops stay raw here so one malformed op is skipped instead of losing the whole reply.
#[derive(Deserialize, Debug, Default)]
pub struct OpsEnvelope {
    #[serde(default)]
    pub reply: String,
    #[serde(default)]
    pub ops: Vec<serde_json::Value>,
}

/// Small models write priority as 2, 2.0, "2" or "high".
fn lenient_priority<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<u8>, D::Error> {
    use serde_json::Value;
    let level = |f: f64| Some(f.clamp(0.0, 3.0).round() as u8);
    Ok(match Option::<Value>::deserialize(d)? {
        Some(Value::Number(n)) => n.as_f64().and_then(level),
        Some(Value::String(s)) => match s.trim().to_lowercase().as_str() {
            "urgent" | "high" => Some(3),
            "medium" => Some(2),
            "low" => Some(1),
            other => other.parse().ok().and_then(level),
        },
        _ => None,
    })
}

/// Time spent studying a task.
#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct StudySession {
    pub id: String,
    pub task_id: String,
    pub minutes: u32,
    pub at: i64,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Estimate {
    pub total_minutes: u32,
    pub logged_minutes: u32,
    pub remaining_minutes: u32,
    /// Finished tasks the model has learned from so far.
    pub learned_from: u32,
}
