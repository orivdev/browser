use crate::external;
use crate::gpu::{ClientTimes, GpuTotals, Registry};
use crate::process::{self, CounterDelta, Counters, Identity, Pid, Role, Usage};
use crate::system::{
    self, CpuSnapshot, CpuTicks, Host, State, ThermalPressure, Timebase, Timestamp,
};
use clap::Args;
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::{self, BufWriter, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::path::PathBuf;
use std::sync::atomic::{AtomicI32, Ordering};

#[derive(Args, Serialize)]
pub struct Options {
    #[arg(long = "root-name", required_unless_present = "root_pid")]
    root_name: Vec<String>,
    #[arg(long = "root-pid", value_parser = clap::value_parser!(i32).range(1..), required_unless_present = "root_name")]
    root_pid: Vec<Pid>,
    #[arg(long, default_value_t = 1000, value_parser = clap::value_parser!(u64).range(1..=3_600_000))]
    interval_ms: u64,
    #[arg(long, default_value_t = 5000, value_parser = clap::value_parser!(u64).range(1..=3_600_000))]
    gpu_every_ms: u64,
    #[arg(long = "service-name")]
    service_names: Vec<String>,
    #[arg(long)]
    out: PathBuf,
    #[arg(long)]
    include_windowserver: bool,
    #[arg(long, value_parser = clap::value_parser!(u64).range(1..=31_536_000))]
    duration_s: Option<u64>,
    /// Emit version 2 for consumers that require the original JSONL schema.
    #[arg(long, default_value_t = 3, value_parser = clap::value_parser!(u32).range(2..=3))]
    schema_version: u32,
}

struct JsonLines(BufWriter<Box<dyn Write>>);

impl JsonLines {
    fn row(&mut self, row: &impl Serialize) -> io::Result<()> {
        serde_json::to_writer(&mut self.0, row)?;
        self.0.write_all(b"\n")?;
        self.0.flush()
    }
}

#[derive(Serialize)]
struct Header<'a> {
    schema_version: u32,
    version: &'static str,
    host: Host,
    timebase: Timebase,
    host_cpu_tick_hz: Option<u32>,
    interval_ms: u64,
    gpu_every_ms: u64,
    service_names: &'a [String],
    root_names: &'a [String],
    root_pids: &'a [Pid],
    include_windowserver: bool,
}

#[derive(Serialize)]
struct ProcessReading<'a> {
    #[serde(flatten)]
    id: Identity,
    name: &'a str,
    role: Role,
    counters: Option<&'a Counters>,
    delta: Option<CounterDelta>,
    delta_elapsed_ns: Option<u64>,
    gpu_time_ns: Option<u64>,
    gpu_delta_ns: Option<u64>,
    usage_error: Option<String>,
}

struct Tracked {
    name: String,
    role: Role,
    last_seen: Timestamp,
    last_usage: Option<(u64, Usage)>,
    gpu: GpuTotals,
    last_gpu_ns: Option<u64>,
}

impl Tracked {
    fn new(name: String, role: Role, time: Timestamp) -> Self {
        Self {
            name,
            role,
            last_seen: time,
            last_usage: None,
            gpu: GpuTotals::default(),
            last_gpu_ns: None,
        }
    }

    fn observe(
        &mut self,
        id: Identity,
        time: Timestamp,
        usage: io::Result<Usage>,
        gpu: GpuObservation<'_>,
    ) -> ProcessReading<'_> {
        self.last_seen = time;
        let (delta, delta_elapsed_ns, usage_error) = match usage {
            Ok(current) => {
                let (delta, elapsed) =
                    self.last_usage
                        .as_ref()
                        .map_or((None, None), |(previous_time, previous)| {
                            (
                                Some(current.counters.delta(&previous.counters)),
                                Some(time.monotonic_ns - previous_time),
                            )
                        });
                self.last_usage = Some((time.monotonic_ns, current));
                (delta, elapsed, None)
            }
            Err(error) => (None, None, Some(error.to_string())),
        };
        let counters = if usage_error.is_none() {
            self.last_usage.as_ref().map(|(_, usage)| &usage.counters)
        } else {
            None
        };
        let (gpu_time_ns, gpu_delta_ns) =
            gpu.map_or((None, None), |clients| self.gpu.update(clients));
        if gpu_time_ns.is_some() {
            self.last_gpu_ns = gpu_time_ns;
        }
        ProcessReading {
            id,
            name: &self.name,
            role: self.role,
            counters,
            delta,
            delta_elapsed_ns,
            gpu_time_ns,
            gpu_delta_ns,
            usage_error,
        }
    }
}

fn missing<K: Copy + Ord, V>(previous: &BTreeMap<K, V>, current: &BTreeSet<K>) -> Vec<K> {
    previous
        .keys()
        .filter(|id| !current.contains(id))
        .copied()
        .collect()
}

#[derive(Serialize)]
struct WindowServer {
    #[serde(flatten)]
    id: Identity,
    cpu_ns: Option<u64>,
    cpu_delta_ns: Option<u64>,
    gpu_time_ns: Option<u64>,
    gpu_delta_ns: Option<u64>,
    cpu_error: Option<String>,
}

struct WindowTracker {
    id: Identity,
    last_seen_ns: u64,
    previous_cpu_ns: Option<u64>,
    last_cpu_ns: Option<u64>,
    last_gpu_ns: Option<u64>,
    gpu: GpuTotals,
}

impl WindowTracker {
    fn observe(&mut self, time_ns: u64, gpu: GpuObservation<'_>, sample_cpu: bool) -> WindowServer {
        self.last_seen_ns = time_ns;
        let cpu = sample_cpu.then(|| {
            external::ps_time(self.id.pid).and_then(|ns| {
                if process::current_identity(self.id.pid) == Some(self.id) {
                    Ok(ns)
                } else {
                    Err(io::Error::other("WindowServer PID changed during read"))
                }
            })
        });
        let cpu_ns = cpu
            .as_ref()
            .and_then(|result| result.as_ref().ok())
            .copied();
        let cpu_delta_ns = cpu_ns
            .zip(self.previous_cpu_ns)
            .and_then(|(now, before)| now.checked_sub(before));
        if sample_cpu {
            self.previous_cpu_ns = cpu_ns;
        }
        self.last_cpu_ns = cpu_ns.or(self.last_cpu_ns);
        let (gpu_time_ns, gpu_delta_ns) =
            gpu.map_or((None, None), |clients| self.gpu.update(clients));
        self.last_gpu_ns = gpu_time_ns.or(self.last_gpu_ns);
        WindowServer {
            id: self.id,
            cpu_ns,
            cpu_delta_ns,
            gpu_time_ns,
            gpu_delta_ns,
            cpu_error: cpu.and_then(Result::err).map(|err| err.to_string()),
        }
    }
}

#[derive(Clone, Copy, Serialize)]
struct SelfCpu {
    process_cpu_ns: u64,
    child_cpu_ns: u64,
}

impl SelfCpu {
    fn read() -> Self {
        let mut raw: libc::rusage = unsafe { std::mem::zeroed() };
        let time_ns =
            |time: libc::timeval| time.tv_sec as u64 * 1_000_000_000 + time.tv_usec as u64 * 1000;
        let child_cpu_ns = if unsafe { libc::getrusage(libc::RUSAGE_CHILDREN, &mut raw) } == 0 {
            time_ns(raw.ru_utime) + time_ns(raw.ru_stime)
        } else {
            0
        };
        Self {
            process_cpu_ns: system::process_cpu_ns(),
            child_cpu_ns,
        }
    }

    fn delta(self, before: Self) -> Self {
        Self {
            process_cpu_ns: self.process_cpu_ns.saturating_sub(before.process_cpu_ns),
            child_cpu_ns: self.child_cpu_ns.saturating_sub(before.child_cpu_ns),
        }
    }

    fn total(self) -> u64 {
        self.process_cpu_ns + self.child_cpu_ns
    }
}

#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "snake_case")]
enum SampleKind {
    Start,
    Periodic,
    Mark,
    Stop,
}

/// A skipped GPU observation preserves the baseline. An attempted observation
/// that fails invalidates the baseline.
type GpuObservation<'a> = Option<Option<&'a ClientTimes>>;

#[derive(Serialize)]
struct SampleSystem {
    #[serde(flatten)]
    state: State,
    // The outer option controls schema membership. A v3 reading can be null.
    #[serde(skip_serializing_if = "Option::is_none")]
    thermal_pressure_level: Option<Option<u64>>,
}

#[derive(Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Row<'a> {
    Header {
        #[serde(flatten)]
        time: Timestamp,
        #[serde(flatten)]
        header: Header<'a>,
    },
    Sample {
        #[serde(flatten)]
        time: Timestamp,
        sample_index: u64,
        sample_kind: SampleKind,
        elapsed_ns: Option<u64>,
        roots: &'a BTreeSet<Identity>,
        processes: Vec<ProcessReading<'a>>,
        windowserver: Option<WindowServer>,
        system: &'a SampleSystem,
        host_cpu_ticks: Option<CpuTicks>,
        host_cpu_delta_ticks: Option<CpuTicks>,
        gpu_sampled: bool,
        gpu_registry_available: bool,
        windowserver_cpu_sampled: bool,
        self_cpu: SelfCpu,
        self_cpu_delta: Option<SelfCpu>,
        self_cpu_percent: Option<f64>,
    },
    Exit {
        #[serde(flatten)]
        time: Timestamp,
        #[serde(flatten)]
        id: Identity,
        name: &'a str,
        role: Role,
        reason: &'static str,
        last_seen_monotonic_ns: u64,
        counters_monotonic_ns: Option<u64>,
        final_counters: bool,
        counters: Option<&'a Counters>,
        gpu_time_ns: Option<u64>,
        windowserver_cpu_ns: Option<u64>,
    },
    Mark {
        #[serde(flatten)]
        time: Timestamp,
        label: &'a str,
    },
    Summary {
        #[serde(flatten)]
        time: Timestamp,
        samples: u64,
        exits: u64,
        elapsed_ns: u64,
        stop_reason: &'static str,
        self_cpu: SelfCpu,
        self_cpu_percent: Option<f64>,
    },
}

struct Meter {
    tracked: BTreeMap<Identity, Tracked>,
    attribution: process::Attribution,
    snapshotter: process::Snapshotter,
    window: Option<WindowTracker>,
    registry: Registry,
    thermal_pressure: ThermalPressure,
    empty_gpu: ClientTimes,
    next_gpu_ns: u64,
    previous: Option<(Timestamp, SelfCpu)>,
    previous_host: Option<CpuSnapshot>,
    samples: u64,
    exits: u64,
}

impl Meter {
    fn new() -> Self {
        Self {
            tracked: BTreeMap::new(),
            attribution: process::Attribution::default(),
            snapshotter: process::Snapshotter::default(),
            window: None,
            registry: Registry::new(),
            thermal_pressure: ThermalPressure::register(),
            empty_gpu: ClientTimes::new(),
            next_gpu_ns: 0,
            previous: None,
            previous_host: None,
            samples: 0,
            exits: 0,
        }
    }

    fn take_sample(
        &mut self,
        options: &Options,
        output: &mut JsonLines,
        timebase: Timebase,
        time: Timestamp,
        kind: SampleKind,
    ) -> io::Result<()> {
        let snapshot = self.snapshotter.read()?;
        let (roots, group) = self.attribution.group(
            &snapshot,
            &options.root_name,
            &options.root_pid,
            &options.service_names,
        );
        let window_id = if options.include_windowserver {
            // The bsd name is sufficient to prefilter the root-owned compositor.
            snapshot
                .values()
                .filter(|process| !process.zombie && process.might_be_windowserver())
                .find(|process| process.name() == "WindowServer")
                .map(|process| process.id)
        } else {
            None
        };
        let gpu_sampled = matches!(kind, SampleKind::Mark) || time.monotonic_ns >= self.next_gpu_ns;
        let gpu_snapshot = if gpu_sampled {
            let interval = options.gpu_every_ms * 1_000_000;
            self.next_gpu_ns = if matches!(kind, SampleKind::Mark) {
                time.monotonic_ns + interval
            } else {
                let elapsed = time.monotonic_ns - self.next_gpu_ns;
                self.next_gpu_ns + (elapsed / interval + 1) * interval
            };
            let wanted = group
                .iter()
                .map(|(process, _, _)| process.id.pid)
                .chain(window_id.map(|id| id.pid))
                .collect();
            self.registry.read(&wanted)
        } else {
            None
        };
        let client_times = |id: Identity| -> GpuObservation<'_> {
            gpu_sampled.then(|| {
                gpu_snapshot
                    .as_ref()
                    .map(|rows| rows.get(&id.pid).unwrap_or(&self.empty_gpu))
            })
        };
        let mut observations = BTreeMap::new();
        for (target, name, role) in group {
            let id = target.id;
            let usage = process::usage(id.pid, timebase);
            // Do not associate a PID lookup with a process that replaced it mid-sample.
            if process::current_identity(id.pid) == Some(id)
                && !usage.as_ref().is_ok_and(|usage| usage.exited)
            {
                observations.insert(id, (name, role, usage));
            }
        }

        let current = observations.keys().copied().collect();
        for id in missing(&self.tracked, &current) {
            let record = self.tracked.remove(&id).unwrap();
            let mut last_usage = record.last_usage;
            let mut final_counters = false;
            let alive = snapshot
                .get(&id.pid)
                .is_some_and(|process| process.id == id && !process.zombie);
            if let Some((_, previously)) = &last_usage
                && let Ok(after) = process::usage(id.pid, timebase)
                && after.exited
                && after.start_abstime == previously.start_abstime
            {
                last_usage = Some((time.monotonic_ns, after));
                final_counters = true;
            }
            output.row(&Row::Exit {
                time,
                id,
                name: &record.name,
                role: record.role,
                reason: if alive && !final_counters && process::current_identity(id.pid) == Some(id)
                {
                    "no_longer_attributed"
                } else {
                    "exited"
                },
                last_seen_monotonic_ns: record.last_seen.monotonic_ns,
                counters_monotonic_ns: last_usage.as_ref().map(|(time, _)| *time),
                final_counters,
                counters: last_usage.as_ref().map(|(_, usage)| &usage.counters),
                gpu_time_ns: record.last_gpu_ns,
                windowserver_cpu_ns: None,
            })?;
            self.exits += 1;
        }

        // Keep mutable records separately from readings that borrow the latest counters.
        for (id, (name, role, _)) in &observations {
            if let Some(record) = self.tracked.get_mut(id) {
                record.name.clone_from(name);
                record.role = *role;
            } else {
                self.tracked
                    .insert(*id, Tracked::new(name.clone(), *role, time));
            }
        }
        let processes = self
            .tracked
            .iter_mut()
            .zip(observations)
            .map(|((id, record), (observed, (_, _, usage)))| {
                debug_assert_eq!(*id, observed);
                record.observe(*id, time, usage, client_times(*id))
            })
            .collect();
        if let Some(window) = &self.window
            && Some(window.id) != window_id
        {
            output.row(&Row::Exit {
                time,
                id: window.id,
                name: "WindowServer",
                role: Role::Other,
                reason: if process::current_identity(window.id.pid) == Some(window.id) {
                    "no_longer_attributed"
                } else {
                    "exited"
                },
                last_seen_monotonic_ns: window.last_seen_ns,
                counters_monotonic_ns: None,
                final_counters: false,
                counters: None,
                gpu_time_ns: window.last_gpu_ns,
                windowserver_cpu_ns: window.last_cpu_ns,
            })?;
            self.exits += 1;
            self.window = None;
        }
        let windowserver_cpu_sampled = window_id.is_some() && !matches!(kind, SampleKind::Periodic);
        let windowserver = window_id.map(|id| {
            let window = self.window.get_or_insert_with(|| WindowTracker {
                id,
                last_seen_ns: time.monotonic_ns,
                previous_cpu_ns: None,
                last_cpu_ns: None,
                last_gpu_ns: None,
                gpu: GpuTotals::default(),
            });
            window.observe(
                time.monotonic_ns,
                client_times(id),
                windowserver_cpu_sampled,
            )
        });

        let system = SampleSystem {
            state: State::read(),
            thermal_pressure_level: (options.schema_version == 3)
                .then_some(self.thermal_pressure.level()),
        };
        let host = CpuSnapshot::read();
        let host_cpu_ticks = host.as_ref().map(CpuSnapshot::total);
        let host_cpu_delta_ticks = host
            .as_ref()
            .zip(self.previous_host.as_ref())
            .and_then(|(now, before)| now.delta(before));
        self.previous_host = host;
        let self_cpu = SelfCpu::read();
        let previous = self.previous.replace((time, self_cpu));
        let elapsed_ns = previous.map(|(before, _)| time.monotonic_ns - before.monotonic_ns);
        let self_cpu_delta = previous.map(|(_, before)| self_cpu.delta(before));
        let self_cpu_percent = self_cpu_delta
            .zip(elapsed_ns)
            .and_then(|(cpu, elapsed)| system::percent(cpu.total(), elapsed));
        output.row(&Row::Sample {
            time,
            sample_index: self.samples,
            sample_kind: kind,
            elapsed_ns,
            roots: &roots,
            processes,
            windowserver,
            system: &system,
            host_cpu_ticks,
            host_cpu_delta_ticks,
            gpu_sampled,
            gpu_registry_available: gpu_snapshot.is_some(),
            windowserver_cpu_sampled,
            self_cpu,
            self_cpu_delta,
            self_cpu_percent,
        })?;
        self.samples += 1;
        Ok(())
    }
}

static SIGNAL_WRITE_FD: AtomicI32 = AtomicI32::new(-1);
static SIGNAL: AtomicI32 = AtomicI32::new(0);

extern "C" fn on_signal(signal: libc::c_int) {
    SIGNAL.store(signal, Ordering::Relaxed);
    let fd = SIGNAL_WRITE_FD.load(Ordering::Relaxed);
    if fd >= 0 {
        // An async-signal-safe, nonblocking write interrupts poll even if the
        // signal arrived just before poll started. Preserve the caller's errno.
        unsafe {
            let errno = libc::__error();
            let saved_errno = *errno;
            libc::write(fd, c"x".as_ptr().cast(), 1);
            *errno = saved_errno;
        }
    }
}

struct Input {
    signal_read: OwnedFd,
    _signal_write: OwnedFd,
    line: Vec<u8>,
    stdin_open: bool,
}

impl Input {
    fn new() -> io::Result<Self> {
        let mut pipe = [-1; 2];
        if unsafe { libc::pipe(pipe.as_mut_ptr()) } < 0 {
            return Err(io::Error::last_os_error());
        }
        // Both descriptors are now owned here, including on early returns.
        let [read, write] = pipe.map(|fd| unsafe { OwnedFd::from_raw_fd(fd) });
        for fd in [&read, &write] {
            if unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
                return Err(io::Error::last_os_error());
            }
        }
        if unsafe { libc::fcntl(write.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) } < 0 {
            return Err(io::Error::last_os_error());
        }
        SIGNAL_WRITE_FD.store(write.as_raw_fd(), Ordering::Relaxed);
        for signal in [libc::SIGINT, libc::SIGTERM] {
            if unsafe { libc::signal(signal, on_signal as *const () as libc::sighandler_t) }
                == libc::SIG_ERR
            {
                SIGNAL_WRITE_FD.store(-1, Ordering::Relaxed);
                return Err(io::Error::last_os_error());
            }
        }
        Ok(Self {
            signal_read: read,
            _signal_write: write,
            line: Vec::new(),
            stdin_open: true,
        })
    }

    fn stop_reason(&self, until_eof: bool) -> Option<&'static str> {
        match SIGNAL.load(Ordering::Relaxed) {
            libc::SIGINT => Some("sigint"),
            libc::SIGTERM => Some("sigterm"),
            _ if until_eof && !self.stdin_open => Some("stdin_eof"),
            _ => None,
        }
    }

    fn emit_line(&mut self, mark: &mut impl FnMut(&str) -> io::Result<()>) -> io::Result<()> {
        let line = String::from_utf8_lossy(&self.line);
        if let Some(label) = line.strip_prefix("mark ") {
            mark(label.trim_end_matches('\r'))?;
        }
        self.line.clear();
        Ok(())
    }

    fn wait(
        &mut self,
        wait_ns: u64,
        mut mark: impl FnMut(&str) -> io::Result<()>,
    ) -> io::Result<()> {
        let mut fds = [
            libc::pollfd {
                fd: self.signal_read.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: if self.stdin_open {
                    libc::STDIN_FILENO
                } else {
                    -1
                },
                events: libc::POLLIN,
                revents: 0,
            },
        ];
        let wait_ms = wait_ns.div_ceil(1_000_000).min(i32::MAX as u64) as i32;
        if unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, wait_ms) } < 0 {
            let error = io::Error::last_os_error();
            if error.kind() != io::ErrorKind::Interrupted {
                return Err(error);
            }
        }
        if fds[0].revents != 0 || fds[1].revents == 0 {
            return Ok(());
        }
        if fds[1].revents & libc::POLLNVAL != 0 {
            self.stdin_open = false;
            return Ok(());
        }
        let mut buffer = [0; 4096];
        let count =
            unsafe { libc::read(libc::STDIN_FILENO, buffer.as_mut_ptr().cast(), buffer.len()) };
        if count < 0 {
            let error = io::Error::last_os_error();
            if !matches!(
                error.kind(),
                io::ErrorKind::Interrupted | io::ErrorKind::WouldBlock
            ) {
                return Err(error);
            }
        } else if count == 0 {
            self.stdin_open = false;
            if !self.line.is_empty() {
                self.emit_line(&mut mark)?;
            }
        } else {
            for byte in &buffer[..count as usize] {
                if *byte == b'\n' {
                    self.emit_line(&mut mark)?;
                } else {
                    self.line.push(*byte);
                }
            }
        }
        Ok(())
    }
}

impl Drop for Input {
    fn drop(&mut self) {
        SIGNAL_WRITE_FD.store(-1, Ordering::Relaxed);
    }
}

pub fn run(options: Options) -> io::Result<()> {
    let timebase = Timebase::read()?;
    let start = timebase.now();
    let start_cpu = SelfCpu::read();
    let mut input = Input::new()?;
    let destination: Box<dyn Write> = if options.out.as_os_str() == "-" {
        Box::new(io::stdout().lock())
    } else {
        Box::new(File::create(&options.out)?)
    };
    let mut output = JsonLines(BufWriter::new(destination));
    output.row(&Row::Header {
        time: start,
        header: Header {
            schema_version: options.schema_version,
            version: env!("CARGO_PKG_VERSION"),
            host: Host::read(),
            timebase,
            host_cpu_tick_hz: system::tick_hz(),
            interval_ms: options.interval_ms,
            gpu_every_ms: options.gpu_every_ms,
            service_names: &options.service_names,
            root_names: &options.root_name,
            root_pids: &options.root_pid,
            include_windowserver: options.include_windowserver,
        },
    })?;
    let interval_ns = options.interval_ms * 1_000_000;
    let start_ns = start.monotonic_ns;
    let end = options
        .duration_s
        .map(|duration| start_ns + duration * 1_000_000_000);
    let mut meter = Meter::new();
    meter.next_gpu_ns = start_ns;
    meter.take_sample(
        &options,
        &mut output,
        timebase,
        timebase.now(),
        SampleKind::Start,
    )?;
    let mut deadline = start_ns + interval_ns;
    let stop_reason = loop {
        if let Some(reason) = input.stop_reason(end.is_none()) {
            break reason;
        }
        let now = timebase.now_ns();
        if end.is_some_and(|end| now >= end) {
            break "duration";
        }
        if now >= deadline {
            meter.take_sample(
                &options,
                &mut output,
                timebase,
                timebase.now(),
                SampleKind::Periodic,
            )?;
            // Skip deadlines that passed while a collection was running.
            let after = timebase.now_ns();
            deadline = start_ns + ((after - start_ns) / interval_ns + 1) * interval_ns;
            continue;
        }
        input.wait(
            end.map_or(deadline, |end| end.min(deadline)) - now,
            |label| {
                let time = timebase.now();
                meter.take_sample(&options, &mut output, timebase, time, SampleKind::Mark)?;
                output.row(&Row::Mark { time, label })
            },
        )?;
    };

    meter.take_sample(
        &options,
        &mut output,
        timebase,
        timebase.now(),
        SampleKind::Stop,
    )?;
    let time = timebase.now();
    let elapsed_ns = time.monotonic_ns - start_ns;
    let self_cpu = SelfCpu::read().delta(start_cpu);
    output.row(&Row::Summary {
        time,
        samples: meter.samples,
        exits: meter.exits,
        elapsed_ns,
        stop_reason,
        self_cpu,
        self_cpu_percent: system::percent(self_cpu.total(), elapsed_ns),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reuse_emits_exit_for_the_old_identity() {
        let id = |pid, start_unix_us| Identity { pid, start_unix_us };
        let first = id(42, 100);
        let second = id(42, 200);
        let unchanged = id(43, 100);
        let before = BTreeMap::from([(first, 111), (unchanged, 555)]);
        let now = BTreeSet::from([second, unchanged]);
        let exits = missing(&before, &now);
        assert_eq!(exits, vec![first]);
        assert_eq!(before[&exits[0]], 111);
        assert!(!before.contains_key(&second));
    }

    #[test]
    fn a_failed_read_keeps_the_last_good_counters() {
        let id = Identity {
            pid: 42,
            start_unix_us: 1,
        };
        let time = |monotonic_ns| Timestamp {
            monotonic_ns,
            wall_unix_ns: 0,
        };
        let mut record = Tracked::new("Finder".into(), Role::Browser, time(10));
        let usage = |cpu_ns| {
            Ok(Usage {
                start_abstime: 1,
                exited: false,
                counters: Counters {
                    cpu_ns,
                    ..Counters::default()
                },
            })
        };
        assert!(record.observe(id, time(10), usage(1), None).delta.is_none());
        assert!(
            record
                .observe(id, time(20), Err(io::Error::other("disappeared")), None)
                .counters
                .is_none()
        );
        assert_eq!(record.last_usage.as_ref().unwrap().1.counters.cpu_ns, 1);
        let next = record.observe(id, time(30), usage(8), None);
        assert_eq!(next.delta_elapsed_ns, Some(20));
        assert_eq!(serde_json::to_value(next.delta).unwrap()["cpu_ns"], 7);
    }
}
