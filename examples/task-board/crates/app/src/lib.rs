//! Wiring only: parses commands and drives the core through a `Store`. No business logic here.

use anyhow::{bail, Context, Result};
use task_board_core::{Board, Store};

/// Run one command against the store and return the text to show the user.
/// Commands: `add <title>`, `done <id>`, `rm <id>`, `list`.
pub fn run<S: Store>(store: &S, args: &[String]) -> Result<String> {
    let (cmd, rest) = match args.split_first() {
        Some((c, r)) => (c.as_str(), r),
        None => bail!("usage: task-board <add <title> | done <id> | rm <id> | list>"),
    };
    if !matches!(cmd, "add" | "done" | "rm" | "list") {
        bail!("unknown command: {cmd}");
    }
    if cmd == "list" && !rest.is_empty() {
        bail!("list takes no arguments");
    }
    let mut board = store.load().context("loading board")?;
    let out = match cmd {
        "add" => {
            let id = board.add(&rest.join(" "))?;
            format!("added {id}")
        }
        "done" => {
            board.complete(parse_id(rest)?)?;
            "done".to_owned()
        }
        "rm" => {
            let t = board.remove(parse_id(rest)?)?;
            format!("removed {}", t.title)
        }
        "list" => return Ok(render(&board)),
        other => bail!("unknown command: {other}"),
    };
    store.save(&board).context("saving board")?;
    Ok(out)
}

fn parse_id(rest: &[String]) -> Result<u64> {
    let [raw] = rest else {
        bail!("expected exactly one task id")
    };
    raw.parse()
        .with_context(|| format!("invalid task id: {raw}"))
}

fn render(board: &Board) -> String {
    if board.tasks().is_empty() {
        return "no tasks".to_owned();
    }
    board
        .tasks()
        .iter()
        .map(|t| format!("[{}] {} {}", if t.done { 'x' } else { ' ' }, t.id, t.title))
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use task_board_platform::MemoryStore;

    fn args(s: &[&str]) -> Vec<String> {
        s.iter().map(|x| (*x).to_owned()).collect()
    }

    #[test]
    fn add_done_list_rm_flow() -> Result<()> {
        let s = MemoryStore::new();
        assert_eq!(run(&s, &args(&["add", "buy", "milk"]))?, "added 0");
        assert_eq!(run(&s, &args(&["done", "0"]))?, "done");
        assert_eq!(run(&s, &args(&["list"]))?, "[x] 0 buy milk");
        assert_eq!(run(&s, &args(&["rm", "0"]))?, "removed buy milk");
        assert_eq!(run(&s, &args(&["list"]))?, "no tasks");
        Ok(())
    }

    #[test]
    fn errors_are_reported_not_panicked() {
        let s = MemoryStore::new();
        assert!(run(&s, &args(&[])).is_err());
        assert!(run(&s, &args(&["bogus"])).is_err());
        assert!(run(&s, &args(&["done"])).is_err());
        assert!(run(&s, &args(&["done", "x"])).is_err());
        assert!(run(&s, &args(&["done", "7"])).is_err());
        assert!(run(&s, &args(&["done", "1", "2"])).is_err());
        assert!(run(&s, &args(&["list", "extra"])).is_err());
        assert!(run(&s, &args(&["add", " "])).is_err());
    }
}
