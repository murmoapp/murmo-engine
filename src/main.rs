mod catalog;
mod recognition;
mod worker;

fn main() -> std::process::ExitCode {
    match worker::run_worker() {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error}");
            std::process::ExitCode::FAILURE
        }
    }
}
