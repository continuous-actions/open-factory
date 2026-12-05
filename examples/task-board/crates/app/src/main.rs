//! Native CLI entry point. On wasm32 the binary is a no-op: use the library from a JS host instead.

#[cfg(not(target_arch = "wasm32"))]
fn main() -> std::process::ExitCode {
    use std::io::Write;
    let args: Result<Vec<String>, _> = std::env::args_os()
        .skip(1)
        .map(std::ffi::OsString::into_string)
        .collect();
    let Ok(args) = args else {
        let _ = writeln!(std::io::stderr(), "error: arguments must be valid UTF-8");
        return std::process::ExitCode::FAILURE;
    };
    let path = std::env::var_os("TASK_BOARD_FILE").unwrap_or_else(|| "task-board.json".into());
    let store = task_board_platform::FileStore::new(path);
    match task_board::run(&store, &args) {
        Ok(out) => {
            // Ignore a closed stdout (e.g. piped to `head`) rather than panicking like `println!`.
            let _ = writeln!(std::io::stdout(), "{out}");
            std::process::ExitCode::SUCCESS
        }
        Err(e) => {
            let _ = writeln!(std::io::stderr(), "error: {e:#}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(target_arch = "wasm32")]
fn main() {}
