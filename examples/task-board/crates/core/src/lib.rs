//! Platform-independent task board domain. Builds for native and `wasm32-unknown-unknown`.
//! No filesystem, clock, threads or UI: persistence is a [`Store`] trait implemented elsewhere.

use serde::{Deserialize, Serialize};

/// Maximum title length in characters.
pub const MAX_TITLE_LEN: usize = 120;

/// Domain errors.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum BoardError {
    #[error("title must not be empty")]
    EmptyTitle,
    #[error("title must not contain control characters")]
    InvalidTitle,
    #[error("title exceeds {MAX_TITLE_LEN} characters")]
    TitleTooLong,
    #[error("no task with id {0}")]
    NotFound(u64),
    #[error("task {0} is already done")]
    AlreadyDone(u64),
    #[error("task id space exhausted")]
    IdExhausted,
    #[error("invalid board data: {0}")]
    Corrupt(String),
}

/// A single task.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Task {
    pub id: u64,
    pub title: String,
    pub done: bool,
}

/// An ordered collection of tasks with a monotonically increasing id counter.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "RawBoard")]
pub struct Board {
    tasks: Vec<Task>,
    next_id: u64,
}

impl Board {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Add a task, returning its id. The title is trimmed and validated.
    pub fn add(&mut self, title: &str) -> Result<u64, BoardError> {
        let title = validate_title(title)?;
        let id = self.next_id;
        self.next_id = id.checked_add(1).ok_or(BoardError::IdExhausted)?;
        self.tasks.push(Task {
            id,
            title,
            done: false,
        });
        Ok(id)
    }

    /// Mark a task done. Completing a finished task is an error so callers notice double actions.
    pub fn complete(&mut self, id: u64) -> Result<(), BoardError> {
        let task = self
            .tasks
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or(BoardError::NotFound(id))?;
        if task.done {
            return Err(BoardError::AlreadyDone(id));
        }
        task.done = true;
        Ok(())
    }

    /// Remove a task, returning it.
    pub fn remove(&mut self, id: u64) -> Result<Task, BoardError> {
        let pos = self
            .tasks
            .iter()
            .position(|t| t.id == id)
            .ok_or(BoardError::NotFound(id))?;
        Ok(self.tasks.remove(pos))
    }

    #[must_use]
    pub fn tasks(&self) -> &[Task] {
        &self.tasks
    }

    /// Number of tasks not yet done.
    #[must_use]
    pub fn open_count(&self) -> usize {
        self.tasks.iter().filter(|t| !t.done).count()
    }

    /// Serialize to JSON.
    pub fn to_json(&self) -> Result<String, BoardError> {
        serde_json::to_string(self).map_err(|e| BoardError::Corrupt(e.to_string()))
    }

    /// Parse and validate untrusted JSON: titles must be valid and ids unique and below `next_id`.
    pub fn from_json(s: &str) -> Result<Self, BoardError> {
        serde_json::from_str(s).map_err(|e| BoardError::Corrupt(e.to_string()))
    }

    fn validated(board: Board) -> Result<Self, BoardError> {
        let mut seen = std::collections::HashSet::new();
        for t in &board.tasks {
            if validate_title(&t.title).map_or(true, |v| v != t.title) {
                return Err(BoardError::Corrupt(format!(
                    "task {} has an invalid title",
                    t.id
                )));
            }
            if t.id >= board.next_id || !seen.insert(t.id) {
                return Err(BoardError::Corrupt(format!(
                    "task id {} invalid or duplicated",
                    t.id
                )));
            }
        }
        Ok(board)
    }
}

#[derive(Deserialize)]
struct RawBoard {
    tasks: Vec<Task>,
    next_id: u64,
}

impl TryFrom<RawBoard> for Board {
    type Error = BoardError;
    fn try_from(r: RawBoard) -> Result<Self, BoardError> {
        Board::validated(Board {
            tasks: r.tasks,
            next_id: r.next_id,
        })
    }
}

fn validate_title(raw: &str) -> Result<String, BoardError> {
    let title = raw.trim();
    if title.is_empty() {
        return Err(BoardError::EmptyTitle);
    }
    if title.chars().any(char::is_control) {
        return Err(BoardError::InvalidTitle);
    }
    if title.chars().count() > MAX_TITLE_LEN {
        return Err(BoardError::TitleTooLong);
    }
    Ok(title.to_owned())
}

/// Persistence boundary. Implemented by the platform crate.
pub trait Store {
    type Error: std::error::Error + Send + Sync + 'static;
    /// Load the board; a missing board yields an empty one.
    fn load(&self) -> Result<Board, Self::Error>;
    fn save(&self, board: &Board) -> Result<(), Self::Error>;
}

#[cfg(test)]
mod tests {
    use super::*;

    type R = Result<(), BoardError>;

    #[test]
    fn add_trims_and_assigns_increasing_ids() -> R {
        let mut b = Board::new();
        assert_eq!(b.add("  write docs ")?, 0);
        assert_eq!(b.add("ship")?, 1);
        assert_eq!(b.tasks()[0].title, "write docs");
        assert_eq!(b.open_count(), 2);
        Ok(())
    }

    #[test]
    fn rejects_bad_titles() {
        let mut b = Board::new();
        assert_eq!(b.add("   "), Err(BoardError::EmptyTitle));
        assert_eq!(
            b.add(&"x".repeat(MAX_TITLE_LEN + 1)),
            Err(BoardError::TitleTooLong)
        );
        assert!(b.add(&"é".repeat(MAX_TITLE_LEN)).is_ok());
    }

    #[test]
    fn title_boundaries_and_control_chars() {
        let mut b = Board::new();
        assert!(b.add(&"x".repeat(MAX_TITLE_LEN)).is_ok());
        assert_eq!(
            b.add(&"x".repeat(MAX_TITLE_LEN + 1)),
            Err(BoardError::TitleTooLong)
        );
        assert_eq!(b.add("a\nb"), Err(BoardError::InvalidTitle));
    }

    #[test]
    fn id_exhaustion() {
        let mut b = Board {
            tasks: vec![],
            next_id: u64::MAX,
        };
        assert_eq!(b.add("a"), Err(BoardError::IdExhausted));
    }

    #[test]
    fn direct_serde_deserialize_is_validated() {
        let bad = r#"{"tasks":[{"id":5,"title":"a","done":false}],"next_id":1}"#;
        assert!(serde_json::from_str::<Board>(bad).is_err());
    }

    #[test]
    fn complete_and_remove() -> R {
        let mut b = Board::new();
        let id = b.add("a")?;
        b.complete(id)?;
        assert_eq!(b.complete(id), Err(BoardError::AlreadyDone(id)));
        assert_eq!(b.complete(99), Err(BoardError::NotFound(99)));
        assert_eq!(b.open_count(), 0);
        assert_eq!(b.remove(id)?.title, "a");
        assert_eq!(b.remove(id), Err(BoardError::NotFound(id)));
        Ok(())
    }

    #[test]
    fn ids_are_not_reused_after_remove() -> R {
        let mut b = Board::new();
        let first = b.add("a")?;
        b.remove(first)?;
        assert_eq!(b.add("b")?, 1);
        Ok(())
    }

    #[test]
    fn json_round_trip() -> R {
        let mut b = Board::new();
        b.add("a")?;
        b.add("b")?;
        b.complete(0)?;
        assert_eq!(Board::from_json(&b.to_json()?)?, b);
        Ok(())
    }

    #[test]
    fn from_json_rejects_untrusted_data() {
        for bad in [
            "not json",
            r#"{"tasks":[{"id":0,"title":"","done":false}],"next_id":1}"#,
            r#"{"tasks":[{"id":5,"title":"a","done":false}],"next_id":1}"#,
            r#"{"tasks":[{"id":0,"title":"a","done":false},{"id":0,"title":"b","done":false}],"next_id":1}"#,
            r#"{"tasks":[{"id":0,"title":" a ","done":false}],"next_id":1}"#,
            r#"{"tasks":[{"id":0,"title":"a\nb","done":false}],"next_id":1}"#,
        ] {
            assert!(
                matches!(
                    Board::from_json(bad),
                    Err(BoardError::Corrupt(_)) | Err(BoardError::EmptyTitle)
                ),
                "{bad}"
            );
        }
    }
}
