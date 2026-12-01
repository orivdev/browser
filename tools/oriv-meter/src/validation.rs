use crate::external::{command, ps_time};
use crate::process::{self, Counters, Pid};
use crate::system::{self, Timebase};
use clap::Args;
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::hint::black_box;
use std::io::{self, BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

#[derive(Args)]
pub struct ValidateOptions {
    #[arg(long, value_parser = clap::value_parser!(i32).range(1..))]
    pid: Pid,
}

#[derive(Serialize)]
struct Comparison {
    target: f64,
    measured: f64,
    error_percent: Option<f64>,
    pass: bool,
}

impl Comparison {
    fn new(target: f64, measured: f64, tolerance: f64) -> Self {
        let error_percent = if target > 0.0 {
            Some((measured - target).abs() * 100.0 / target)
        } else if measured == 0.0 {
            Some(0.0)
        } else {
            None
        };
        Self {
            target,
            measured,
            error_percent,
            pass: error_percent.is_some_and(|error| error <= tolerance),
        }
    }
}

fn footprint_bytes(output: &str) -> Option<u64> {
    output.lines().find_map(|line| {
        let value = line.trim().strip_prefix("phys_footprint:")?.trim();
        value.strip_suffix(" B")?.replace(',', "").parse().ok()
    })
}

pub fn validate(options: ValidateOptions) -> io::Result<bool> {
    let pid = options.pid;
    let timebase = Timebase::read()?;
    let identity =
        process::current_identity(pid).ok_or_else(|| io::Error::other("PID does not exist"))?;
    let ps = ps_time(pid)?;
    let cpu = process::usage(pid, timebase)?.counters.cpu_ns;
    let footprint = command(
        "/usr/bin/footprint",
        &[
            "--noCategories",
            "--format",
            "bytes",
            "-p",
            &pid.to_string(),
        ],
    )?;
    let memory = process::usage(pid, timebase)?.counters.phys_footprint_bytes;
    let reference = footprint_bytes(&footprint)
        .ok_or_else(|| io::Error::other("footprint did not report a byte-valued phys_footprint"))?;
    if process::current_identity(pid) != Some(identity) {
        return Err(io::Error::other("PID changed during validation"));
    }
    let cpu = Comparison::new(ps as f64, cpu as f64, 1.0);
    let footprint = Comparison::new(reference as f64, memory as f64, 1.0);
    let pass = cpu.pass && footprint.pass;
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "pass": pass, "tolerance_percent": 1.0, "process": identity,
            "ps_cpu_ns": cpu, "phys_footprint_bytes": footprint,
        }))?
    );
    Ok(pass)
}

#[derive(Args)]
pub struct CalibrateOptions {
    /// Validate the default 25%/10 Hz and 50%/100 Hz loads, or the supplied profile.
    #[arg(long)]
    check: bool,
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=95))]
    cpu_percent: Option<u32>,
    #[arg(long, value_parser = clap::value_parser!(u32).range(10..=4096))]
    memory_mb: Option<u32>,
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=1000))]
    wake_hz: Option<u32>,
    #[arg(long, default_value_t = 10, value_parser = clap::value_parser!(u32).range(1..=600))]
    duration_s: u32,
}

#[derive(Args, Clone, Copy, Serialize)]
pub struct LoadOptions {
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=95))]
    cpu_percent: u32,
    #[arg(long, value_parser = clap::value_parser!(u32).range(10..=4096))]
    memory_mb: u32,
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=1000))]
    wake_hz: u32,
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=600))]
    duration_s: u32,
}

#[derive(Deserialize, Serialize)]
struct LoadResult {
    wall_ns: u64,
    completed_timer_wakes: u64,
    missed_periods: u64,
}

struct LoadProcess {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
    options: LoadOptions,
    before_memory: u64,
    before_load: Counters,
    before_ps_ns: Option<u64>,
}

impl LoadProcess {
    fn spawn(options: LoadOptions, timebase: Timebase) -> io::Result<Self> {
        let mut child = Command::new(std::env::current_exe()?)
            .arg("load-child")
            .args(["--cpu-percent", &options.cpu_percent.to_string()])
            .args(["--memory-mb", &options.memory_mb.to_string()])
            .args(["--wake-hz", &options.wake_hz.to_string()])
            .args(["--duration-s", &options.duration_s.to_string()])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let mut load = Self {
            input: child.stdin.take().unwrap(),
            output: BufReader::new(child.stdout.take().unwrap()),
            child,
            options,
            before_memory: 0,
            before_load: Counters::default(),
            before_ps_ns: None,
        };
        load.expect("ready")?;
        load.before_memory = load.counters(timebase)?.phys_footprint_bytes;
        load.input.write_all(b"allocate\n")?;
        load.expect("allocated")?;
        load.before_load = load.counters(timebase)?;
        Ok(load)
    }

    fn pid(&self) -> Pid {
        self.child.id() as Pid
    }

    fn expect(&mut self, expected: &str) -> io::Result<()> {
        let mut line = String::new();
        self.output.read_line(&mut line)?;
        if line.trim_end() == expected {
            Ok(())
        } else {
            Err(io::Error::other(format!(
                "expected {expected:?} from load child, received {line:?}"
            )))
        }
    }

    fn counters(&self, timebase: Timebase) -> io::Result<Counters> {
        Ok(process::usage(self.pid(), timebase)?.counters)
    }

    fn start(&mut self, check: bool) -> io::Result<()> {
        self.before_ps_ns = check.then(|| ps_time(self.pid())).transpose()?;
        self.input.write_all(b"start\n")
    }

    fn finish(&mut self, timebase: Timebase) -> io::Result<(LoadResult, Counters, Option<u64>)> {
        let mut line = String::new();
        self.output.read_line(&mut line)?;
        let result = serde_json::from_str(&line)?;
        let counters = self.counters(timebase)?;
        let ps_delta_ns = self
            .before_ps_ns
            .map(|before| {
                ps_time(self.pid())?
                    .checked_sub(before)
                    .ok_or_else(|| io::Error::other("calibration ps CPU time decreased"))
            })
            .transpose()?;
        self.input.write_all(b"exit\n")?;
        if !self.child.wait()?.success() {
            return Err(io::Error::other("calibration load child failed"));
        }
        Ok((result, counters, ps_delta_ns))
    }
}

impl Drop for LoadProcess {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

const MIN_ACCURACY_CPU_NS: u64 = 2_000_000_000;

pub fn calibrate(options: CalibrateOptions) -> io::Result<bool> {
    let timebase = Timebase::read()?;
    let custom =
        options.cpu_percent.is_some() || options.memory_mb.is_some() || options.wake_hz.is_some();
    let first = LoadOptions {
        cpu_percent: options.cpu_percent.unwrap_or(25),
        memory_mb: options.memory_mb.unwrap_or(128),
        wake_hz: options.wake_hz.unwrap_or(10),
        duration_s: options.duration_s,
    };
    let mut loads = vec![LoadProcess::spawn(first, timebase)?];
    if options.check && !custom {
        loads.push(LoadProcess::spawn(
            LoadOptions {
                cpu_percent: 50,
                wake_hz: 100,
                ..first
            },
            timebase,
        )?);
    }
    if !options.check {
        println!(
            "{}",
            json!({"type": "load", "pid": loads[0].pid(), "targets": first})
        );
        io::stdout().flush()?;
    }
    for load in &mut loads {
        load.start(options.check)?;
    }
    let mut runs = Vec::new();
    let mut pass = true;
    for mut load in loads {
        let (result, counters, ps_delta_ns) = load.finish(timebase)?;
        let cpu_ns = counters.cpu_ns.saturating_sub(load.before_load.cpu_ns);
        let cpu_percent = system::percent(cpu_ns, result.wall_ns).unwrap_or(0.0);
        let memory = counters
            .phys_footprint_bytes
            .saturating_sub(load.before_memory);
        let interrupt = counters
            .interrupt_wakeups
            .saturating_sub(load.before_load.interrupt_wakeups);
        let package = counters
            .pkg_idle_wakeups
            .saturating_sub(load.before_load.pkg_idle_wakeups);
        let total = counters
            .wakeups_total
            .saturating_sub(load.before_load.wakeups_total);
        let observed_hz = |count| count as f64 * 1e9 / result.wall_ns as f64;
        let cpu = Comparison::new(f64::from(load.options.cpu_percent), cpu_percent, 3.0);
        let footprint = Comparison::new(
            f64::from(load.options.memory_mb) * 1_048_576.0,
            memory as f64,
            3.0,
        );
        let rate = f64::from(load.options.wake_hz);
        let timer_hz = Comparison::new(rate, observed_hz(result.completed_timer_wakes), 3.0);
        let wakes = Comparison::new(result.completed_timer_wakes as f64, total as f64, 2.0);
        let ps_cpu = ps_delta_ns.map(|ps_ns| Comparison::new(ps_ns as f64, cpu_ns as f64, 1.0));
        let ps_pass = ps_delta_ns.is_some_and(|ns| ns >= MIN_ACCURACY_CPU_NS)
            && cpu_ns >= MIN_ACCURACY_CPU_NS
            && ps_cpu.as_ref().is_some_and(|cpu| cpu.pass);
        let run_pass = cpu.pass && footprint.pass && wakes.pass && (!options.check || ps_pass);
        pass &= run_pass;
        runs.push(json!({
            "pass": run_pass, "pid": load.pid(), "targets": load.options, "load": result,
            "cpu_percent": cpu, "phys_footprint_bytes": footprint, "timer_wake_hz": timer_hz,
            "wakeups_total": wakes, "interrupt_wakeups": interrupt, "pkg_idle_wakeups": package,
            "interrupt_wake_hz": observed_hz(interrupt), "pkg_idle_wake_hz": observed_hz(package),
            "ps_cpu_ns": ps_cpu, "ps_accuracy_pass": options.check.then_some(ps_pass),
            "ps_minimum_cpu_ns": MIN_ACCURACY_CPU_NS,
        }));
    }
    println!(
        "{}",
        serde_json::to_string_pretty(
            &json!({"pass": pass, "tolerance_percent": 3.0, "wakeups_tolerance_percent": 2.0, "ps_tolerance_percent": 1.0, "runs": runs})
        )?
    );
    Ok(!options.check || pass)
}

unsafe extern "C" {
    fn mach_wait_until(deadline: u64) -> i32;
}

fn expect_input(input: &mut impl BufRead, expected: &str) -> io::Result<()> {
    let mut line = String::new();
    input.read_line(&mut line)?;
    if line.trim_end() != expected {
        return Err(io::Error::other(format!(
            "expected {expected:?} from load controller"
        )));
    }
    Ok(())
}

#[allow(deprecated)] // mach_wait_until takes the SDK's absolute time clock, not continuous time.
pub fn load_child(options: LoadOptions) -> io::Result<()> {
    let timebase = Timebase::read()?;
    // Give the synthetic timer normal foreground latency without requesting
    // real-time scheduling or changing the controller's scheduling policy.
    let status = unsafe {
        libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_USER_INITIATED, 0)
    };
    if status != 0 {
        return Err(io::Error::from_raw_os_error(status));
    }
    let mut input = io::stdin().lock();
    println!("ready");
    expect_input(&mut input, "allocate")?;
    let page_size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
    if page_size <= 0 {
        return Err(io::Error::last_os_error());
    }
    let mut memory = vec![0u8; options.memory_mb as usize * 1_048_576];
    for page in memory.chunks_mut(page_size as usize) {
        // Write each page so it contributes to physical footprint.
        unsafe { page.as_mut_ptr().write_volatile(1) };
    }
    black_box(&memory);
    println!("allocated");
    expect_input(&mut input, "start")?;
    let periods = u64::from(options.duration_s) * u64::from(options.wake_hz);
    let to_ticks =
        |ns: u64| (u128::from(ns) * u128::from(timebase.denom) / u128::from(timebase.numer)) as u64;
    let cpu_slice_ns = 10_000_000 * u64::from(options.cpu_percent) / u64::from(options.wake_hz);
    let start = unsafe { libc::mach_absolute_time() };
    let ns_in_periods = |period| period * 1_000_000_000 / u64::from(options.wake_hz);
    let mut wakes = 0;
    let mut missed = 0;
    for period in 0..periods {
        let deadline = start + to_ticks(ns_in_periods(period + 1));
        let started_cpu = system::thread_cpu_ns();
        while system::thread_cpu_ns().saturating_sub(started_cpu) < cpu_slice_ns
            && unsafe { libc::mach_absolute_time() } < deadline
        {
            for _ in 0..32 {
                std::hint::spin_loop();
            }
        }
        if unsafe { libc::mach_absolute_time() } < deadline {
            if unsafe { mach_wait_until(deadline) } != 0 {
                return Err(io::Error::other("mach_wait_until failed"));
            }
            wakes += 1;
        } else {
            missed += 1;
        }
    }
    let wall_ns = timebase.ns(unsafe { libc::mach_absolute_time() } - start);
    black_box(&memory);
    println!(
        "{}",
        serde_json::to_string(&LoadResult {
            wall_ns,
            completed_timer_wakes: wakes,
            missed_periods: missed
        })?
    );
    expect_input(&mut input, "exit")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uses_footprint_auxiliary_counter_instead_of_vm_map_total() {
        assert_eq!(
            footprint_bytes(
                "Panel: Footprint: 999 B\n    phys_footprint: 16,384 B\n    phys_footprint_peak: 32768 B"
            ),
            Some(16384)
        );
    }
}
