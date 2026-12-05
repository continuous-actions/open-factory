//! Native CLI entry point. On wasm32 the binary is a no-op: use the library from a JS host instead.

#[cfg(not(target_arch = "wasm32"))]
fn main() -> std::process::ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let path = std::env::var_os("TASK_BOARD_FILE").unwrap_or_else(|| "task-board.json".into());
    let store = task_board_platform::FileStore::new(path);
    match task_board::run(&store, &args) {
        Ok(out) => {
            println!("{out}");
            std::process::ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: {e:#}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(target_arch = "wasm32")]
fn main() {}
