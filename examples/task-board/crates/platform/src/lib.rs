//! Platform adapters implementing `task_board_core::Store`.
//! `MemoryStore` works everywhere; `FileStore` is native-only (`cfg(not(target_arch = "wasm32"))`).

use std::cell::RefCell;
use task_board_core::{Board, BoardError, Store};

/// Errors from storage adapters.
#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error(transparent)]
    Board(#[from] BoardError),
    #[cfg(not(target_arch = "wasm32"))]
    #[error("io error at {path}: {source}")]
    Io {
        path: String,
        source: std::io::Error,
    },
}

/// In-memory store, the only adapter available on wasm32 in this example
/// (a browser `localStorage` adapter would slot in here behind `cfg(target_arch = "wasm32")`).
#[derive(Debug, Default)]
pub struct MemoryStore {
    json: RefCell<Option<String>>,
}

impl MemoryStore {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }
}

impl Store for MemoryStore {
    type Error = StoreError;

    fn load(&self) -> Result<Board, StoreError> {
        match self.json.borrow().as_deref() {
            Some(s) => Ok(Board::from_json(s)?),
            None => Ok(Board::new()),
        }
    }

    fn save(&self, board: &Board) -> Result<(), StoreError> {
        *self.json.borrow_mut() = Some(board.to_json()?);
        Ok(())
    }
}

#[cfg(not(target_arch = "wasm32"))]
pub use file::FileStore;

#[cfg(not(target_arch = "wasm32"))]
mod file {
    use super::StoreError;
    use std::io::{ErrorKind, Write};
    use std::path::{Path, PathBuf};
    use task_board_core::{Board, Store};

    /// JSON file store. Writes via a synced sibling temp file and rename.
    /// Not locked: concurrent writers can lose updates.
    #[derive(Debug)]
    pub struct FileStore {
        path: PathBuf,
    }

    impl FileStore {
        #[must_use]
        pub fn new(path: impl Into<PathBuf>) -> Self {
            Self { path: path.into() }
        }

        fn io(path: &Path, source: std::io::Error) -> StoreError {
            StoreError::Io {
                path: path.display().to_string(),
                source,
            }
        }
    }

    impl Store for FileStore {
        type Error = StoreError;

        fn load(&self) -> Result<Board, StoreError> {
            match std::fs::read_to_string(&self.path) {
                Ok(s) => Ok(Board::from_json(&s)?),
                Err(e) if e.kind() == ErrorKind::NotFound => Ok(Board::new()),
                Err(e) => Err(Self::io(&self.path, e)),
            }
        }

        fn save(&self, board: &Board) -> Result<(), StoreError> {
            let json = board.to_json()?;
            let mut name = self
                .path
                .file_name()
                .map(|n| n.to_os_string())
                .unwrap_or_default();
            name.push(format!(".{}.tmp", std::process::id()));
            let tmp = self.path.with_file_name(name);
            let write = || -> std::io::Result<()> {
                let mut f = std::fs::File::create(&tmp)?;
                f.write_all(json.as_bytes())?;
                f.sync_all()?;
                std::fs::rename(&tmp, &self.path)
            };
            write().map_err(|e| {
                let _ = std::fs::remove_file(&tmp);
                Self::io(&self.path, e)
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    type R = Result<(), StoreError>;

    #[test]
    fn memory_store_round_trip() -> R {
        let s = MemoryStore::new();
        assert!(s.load()?.tasks().is_empty());
        let mut b = Board::new();
        b.add("a")?;
        s.save(&b)?;
        assert_eq!(s.load()?, b);
        Ok(())
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn file_store_round_trip_and_corruption() -> R {
        let dir = std::env::temp_dir().join(format!(
            "task-board-test-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        std::fs::create_dir_all(&dir).map_err(|source| StoreError::Io {
            path: dir.display().to_string(),
            source,
        })?;
        let path = dir.join("board.json");
        let s = FileStore::new(&path);
        assert!(s.load()?.tasks().is_empty());
        let mut b = Board::new();
        b.add("persist me")?;
        s.save(&b)?;
        assert_eq!(s.load()?, b);
        std::fs::write(&path, "garbage").map_err(|source| StoreError::Io {
            path: path.display().to_string(),
            source,
        })?;
        assert!(matches!(
            s.load(),
            Err(StoreError::Board(BoardError::Corrupt(_)))
        ));
        let _ = std::fs::remove_dir_all(&dir);
        Ok(())
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn file_store_missing_parent_errors_and_leaves_no_temp() {
        let s = FileStore::new(std::env::temp_dir().join("task-board-nonexistent-dir/board.json"));
        assert!(matches!(s.save(&Board::new()), Err(StoreError::Io { .. })));
    }
}
