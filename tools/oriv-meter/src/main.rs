#[cfg(not(all(target_os = "macos", target_arch = "aarch64")))]
compile_error!("oriv-meter requires macOS on Apple silicon");

mod cf;
mod display;
mod external;
mod foreground;
mod gpu;
mod pointer;
mod preflight;
mod process;
mod sample;
mod system;
mod validation;

use clap::{Parser, Subcommand};
use std::process::ExitCode;

#[derive(Parser)]
#[command(version, about = "Measure browser processes on macOS")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Record browser process metrics to JSON Lines.
    Sample(sample::Options),
    /// Check whether the host is ready for benchmarking.
    Preflight(preflight::Options),
    /// List, set, or restore the main display mode.
    Display(display::Options),
    /// Check the application focus and browser window occlusion.
    Foreground(foreground::Options),
    /// Move the mouse pointer without clicking.
    Pointer(pointer::Options),
    /// Generate controlled CPU, footprint and timer loads.
    Calibrate(validation::CalibrateOptions),
    /// Compare a process's CPU time and physical footprint with macOS tools.
    Validate(validation::ValidateOptions),
    #[command(hide = true)]
    LoadChild(validation::LoadOptions),
}

fn main() -> ExitCode {
    let result = match Cli::parse().command {
        Command::Sample(options) => sample::run(options).map(|()| true),
        Command::Preflight(options) => preflight::run(options),
        Command::Display(options) => display::run(options).map(|()| true),
        Command::Foreground(options) => foreground::run(options),
        Command::Pointer(options) => pointer::run(options).map(|()| true),
        Command::Calibrate(options) => validation::calibrate(options),
        Command::Validate(options) => validation::validate(options),
        Command::LoadChild(options) => validation::load_child(options).map(|()| true),
    };
    match result {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) => ExitCode::FAILURE,
        Err(error) => {
            eprintln!("oriv-meter: {error}");
            ExitCode::from(2)
        }
    }
}
