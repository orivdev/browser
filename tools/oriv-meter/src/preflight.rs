use crate::display::{self, RequestedMode, Session};
use crate::external::{command, parse_ps_time};
use crate::process::{self, Identity, Pid, basename};
use crate::system::{self, CpuSnapshot, Host, State, Timebase};
use clap::Args;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, VecDeque};
use std::io;
use std::time::{Duration, Instant};

#[derive(Args)]
pub struct Options {
    /// Emit the full report as JSON.
    #[arg(long)]
    json: bool,
    #[arg(long, visible_alias = "window-s", default_value_t = 10, value_parser = clap::value_parser!(u64).range(1..=600))]
    duration_s: u64,
    /// Additional seconds to wait for system CPU to fall below the limit.
    #[arg(long, default_value_t = 0, value_parser = clap::value_parser!(u64).range(0..=3600))]
    wait_s: u64,
    /// Exact executable basename to exempt from the per-process CPU limit.
    #[arg(long = "allow-process")]
    allow_process: Vec<String>,
    /// Exact executable basename to reject. Repeating this replaces the default list.
    #[arg(long = "browser-name", visible_alias = "forbid-process", default_values = ["Oriv", "Oriv-Bench", "Safari", "Google Chrome", "Ardia"])]
    browser_names: Vec<String>,
    /// Require the main display's current logical dimensions and refresh rate.
    #[arg(long, value_name = "WIDTHxHEIGHT@HZ", value_parser = display::parse_mode)]
    require_mode: Option<RequestedMode>,
    /// Accept a "fair" thermal state (NSProcessInfo 1) and moderate pressure (level 1) at the
    /// start of a run; "serious" or heavy pressure (throttling) still fails.
    #[arg(long)]
    allow_thermal_fair: bool,
}

#[derive(Serialize)]
struct Check {
    pass: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    warning: bool,
    value: Value,
    reason: String,
}

impl Check {
    fn new(pass: bool, value: Value, reason: &str) -> Self {
        Self {
            pass,
            warning: false,
            value,
            reason: reason.into(),
        }
    }
}

#[derive(Deserialize)]
struct FocusAssertions {
    data: Vec<FocusAssertionStore>,
}

#[derive(Deserialize)]
struct FocusAssertionStore {
    #[serde(rename = "storeAssertionRecords")]
    assertions: Option<Vec<serde_json::Map<String, Value>>>,
    #[serde(flatten)]
    other_fields: serde_json::Map<String, Value>,
}

fn parse_focus_assertions(bytes: &[u8]) -> io::Result<bool> {
    let database: FocusAssertions = serde_json::from_slice(bytes)?;
    let unrecognized = || io::Error::other("Focus assertions store is unrecognized");
    if database.data.is_empty() {
        return Err(unrecognized());
    }
    let mut active = false;
    for store in &database.data {
        if let Some(assertions) = &store.assertions {
            active |= !assertions.is_empty();
        } else if ![
            "storeInvalidationRecords",
            "storeInvalidationRequestRecords",
        ]
        .iter()
        .any(|&key| store.other_fields.get(key).is_some_and(Value::is_array))
        {
            return Err(unrecognized());
        }
    }
    Ok(active)
}

fn focus() -> Check {
    let result = (|| {
        let home = std::env::home_dir()
            .ok_or_else(|| io::Error::other("home directory is unavailable"))?;
        let contents = std::fs::read(home.join("Library/DoNotDisturb/DB/Assertions.json"))?;
        parse_focus_assertions(&contents)
    })();
    let (state, reason) = match result {
        Ok(true) => ("active", "A Focus mode is active."),
        Ok(false) => ("off", "Requires an active Focus mode."),
        Err(_) => (
            "unknown",
            "Focus state unavailable. The assertions database may require Full Disk Access.",
        ),
    };
    Check {
        warning: result.is_err(),
        ..Check::new(
            !matches!(result, Ok(false)),
            json!({"state": state, "source": "Assertions.json", "error": result.err().map(|error| error.to_string())}),
            reason,
        )
    }
}

struct PsProcess {
    pid: Pid,
    executable: String,
    cpu_ns: u64,
}

fn parse_ps_row(line: &str) -> Option<PsProcess> {
    let (pid, rest) = line.trim_start().split_once(char::is_whitespace)?;
    let (time, executable) = rest.trim_start().split_once(char::is_whitespace)?;
    Some(PsProcess {
        pid: pid.parse().ok()?,
        executable: executable.trim().into(),
        cpu_ns: parse_ps_time(time)?,
    })
}

struct CpuReading {
    time_ns: u64,
    wall_unix_us: u64,
    processes: BTreeMap<Identity, PsProcess>,
}

impl CpuReading {
    fn read(timebase: Timebase) -> io::Result<Self> {
        let before = process::snapshot()?;
        let time = timebase.now();
        let ps = command("/bin/ps", &["-Aww", "-o", "pid=,time=,comm="])?;
        let after = process::snapshot()?;
        let processes = ps
            .lines()
            .filter_map(parse_ps_row)
            .filter_map(|process| {
                let id = before.get(&process.pid)?.id;
                after.get(&process.pid).filter(|after| after.id == id)?;
                Some((id, process))
            })
            .collect();
        Ok(Self {
            time_ns: time.monotonic_ns,
            wall_unix_us: time.wall_unix_ns / 1_000,
            processes,
        })
    }
}

struct Activity {
    process: PsProcess,
    delta_ns: u64,
}

fn accumulate(
    started_unix_us: u64,
    reading: CpuReading,
    totals: &mut BTreeMap<Identity, Activity>,
) {
    for (id, process) in reading.processes {
        let cpu_ns = process.cpu_ns;
        let previous = totals.entry(id).or_insert_with(|| Activity {
            delta_ns: if id.start_unix_us >= started_unix_us {
                cpu_ns
            } else {
                0
            },
            process,
        });
        previous.delta_ns += cpu_ns.saturating_sub(previous.process.cpu_ns);
        previous.process.cpu_ns = cpu_ns;
    }
}

fn power() -> Check {
    let results = (|| -> io::Result<_> {
        let settings = command("/usr/bin/pmset", &["-g"])?;
        let power = command("/usr/bin/pmset", &["-g", "batt"])?;
        let adapter = command("/usr/bin/pmset", &["-g", "ac"])?;
        Ok((settings, power, adapter))
    })();
    match results {
        Ok((settings, power, adapter)) => {
            let ac = power.lines().next().map(|line| line.contains("'AC Power'"));
            let lpm = settings.lines().find_map(|line| {
                let (key, value) = line.trim().split_once(char::is_whitespace)?;
                if key == "lowpowermode" {
                    match value.trim() {
                        "0" => Some(false),
                        "1" => Some(true),
                        _ => None,
                    }
                } else {
                    None
                }
            });
            let watts = parse_watts(&adapter);
            let battery = power.lines().nth(1).map(str::trim);
            let (charge, charging) = battery.map_or((None, None), battery_state);
            let charge_limit = match (charge, charging, ac) {
                (Some(charge), Some(false), Some(true)) => Some(charge < 100),
                (_, Some(true), _) | (_, _, Some(false)) => Some(false),
                _ => None,
            };
            let pass = ac == Some(true)
                && lpm == Some(false)
                && charging == Some(false)
                && watts.is_some_and(|w| w >= 60);
            Check::new(
                pass,
                json!({"on_ac": ac, "adapter_watts": watts, "low_power_mode": lpm, "battery_status": battery, "battery_charge_percent": charge, "battery_charging": charging, "charge_limit_seems_active": charge_limit}),
                "Requires AC, an adapter rated at least 60 W, Low Power Mode off, and a battery that is not charging.",
            )
        }
        Err(error) => Check::new(
            false,
            json!(error.to_string()),
            "Could not read power state.",
        ),
    }
}

fn battery_state(status: &str) -> (Option<u8>, Option<bool>) {
    let charge = status
        .split_once('%')
        .and_then(|(left, _)| left.split_whitespace().last()?.parse().ok());
    let charging = status.split(';').skip(1).find_map(|field| {
        let text = field.trim();
        let is = |state: &str| {
            text.strip_prefix(state)
                .is_some_and(|suffix| suffix.is_empty() || suffix.starts_with(' '))
        };
        if is("not charging") || is("discharging") || is("charged") {
            Some(false)
        } else if is("charging") || is("finishing charge") {
            Some(true)
        } else {
            None
        }
    });
    (charge, charging)
}

fn parse_watts(adapter: &str) -> Option<u32> {
    adapter.lines().find_map(|line| {
        let (key, value) = line.split_once('=')?;
        (key.trim() == "Wattage").then_some(())?;
        value.trim().strip_suffix('W')?.trim().parse().ok()
    })
}

fn vm_process(executable: &str) -> bool {
    let path = executable.to_ascii_lowercase();
    let name = basename(&path);
    [
        "/orbstack.app/",
        "/docker.app/",
        "/utm.app/",
        "/vmware fusion.app/",
        "/parallels desktop.app/",
    ]
    .iter()
    .any(|part| path.contains(part))
        || [
            "orbstack",
            "com.docker.",
            "virtualization",
            "com.apple.virtualization",
            "qemu-system",
            "virtualbox",
            "vboxheadless",
            "vmware-vmx",
            "prl_vm_app",
            "podman machine",
            "vfkit",
            "lima",
            "colima",
        ]
        .iter()
        .any(|prefix| name.starts_with(prefix))
}

fn screen_sharing(daemons: &[Pid]) -> Check {
    let connections = command("/usr/sbin/netstat", &["-an", "-p", "tcp"]).map(|output| {
        output
            .lines()
            .filter(|line| {
                let fields: Vec<_> = line.split_whitespace().collect();
                fields
                    .get(3)
                    .is_some_and(|address| address.ends_with(".5900"))
                    && fields.contains(&"ESTABLISHED")
            })
            .count()
    });
    Check::new(
        daemons.is_empty() && connections.as_ref().is_ok_and(|&count| count == 0),
        json!({
            "established_local_vnc_connections": connections.as_ref().ok(),
            "connection_error": connections.as_ref().err().map(ToString::to_string),
            "screensharingd": daemons,
        }),
        "Requires no screensharingd process and no established connection on local TCP port 5900.",
    )
}

fn host_cpu_percent(after: &Option<CpuSnapshot>, before: &Option<CpuSnapshot>) -> Option<f64> {
    let ticks = after.as_ref()?.delta(before.as_ref()?)?;
    let busy = ticks.user + ticks.system + ticks.nice;
    system::percent(busy, busy + ticks.idle)
}

fn cpu_window(options: &Options, timebase: Timebase) -> io::Result<(Check, [CpuReading; 2])> {
    let first = CpuReading::read(timebase)?;
    let start = Instant::now();
    let sample_at = |second| {
        let deadline = start + Duration::from_secs(second);
        std::thread::sleep(deadline.saturating_duration_since(Instant::now()));
        CpuSnapshot::read()
    };
    let mut history = VecDeque::from([CpuSnapshot::read()]);
    if options.wait_s > 0 {
        history.extend((1..options.duration_s).map(sample_at));
    }
    let mut current = sample_at(options.duration_s);
    let second = CpuReading::read(timebase)?;
    let mut attempts = 0;
    let reading = loop {
        let reading = host_cpu_percent(&current, history.front().unwrap());
        if reading.is_some_and(|value| value < 3.0) || attempts == options.wait_s {
            break reading;
        }
        attempts += 1;
        history.pop_front();
        history.push_back(current);
        current = sample_at(options.duration_s + attempts);
    };
    Ok((
        Check::new(
            reading.is_some_and(|value| value < 3.0),
            json!({"percent_all_cores": reading, "window_s": options.duration_s,
                "waited_s": attempts}),
            "Requires total host CPU below 3% across all cores.",
        ),
        [first, second],
    ))
}

pub fn run(options: Options) -> io::Result<bool> {
    let timebase = Timebase::read()?;
    let mut checks = BTreeMap::new();
    let (host, [baseline, final_reading]) = cpu_window(&options, timebase)?;
    checks.insert("system_cpu", host);
    let started_unix_us = baseline.wall_unix_us;
    let elapsed_ns = final_reading.time_ns - baseline.time_ns;
    let duration = elapsed_ns as f64 / 1e9;
    let mut activity = BTreeMap::new();
    accumulate(u64::MAX, baseline, &mut activity);
    accumulate(started_unix_us, final_reading, &mut activity);

    let status = State::read();
    checks.insert(
        "load_average",
        Check::new(true, json!(status.load_average), "Recorded for context."),
    );
    let pressure = system::ThermalPressure::register().level();
    let thermal = status.thermal_state_value;
    checks.insert("thermal", Check::new(
        if options.allow_thermal_fair {
            matches!(thermal, Some(0 | 1)) && matches!(pressure, Some(0 | 1))
        } else {
            thermal == Some(0) && pressure == Some(0)
        },
        json!({"process_info_state": thermal, "state": status.thermal_state, "thermal_pressure_level": pressure}),
        "Requires NSProcessInfo thermal state and notify thermal pressure both equal to zero.",
    ));
    checks.insert("memory", Check::new(
        status.memory_pressure == Some("normal"),
        json!({"pressure": status.memory_pressure, "swap_used_bytes": status.swap.map(|swap| swap.used_bytes)}),
        "Requires normal memory pressure.",
    ));
    checks.insert("power", power());
    checks.insert("focus", focus());
    let session = Session::read();
    checks.insert(
        "session",
        Check::new(
            session.passes(),
            json!(session),
            "Requires an unlocked console session with the main display awake.",
        ),
    );
    let displays = display::online_displays();
    if let Some(required) = &options.require_mode {
        checks.insert(
            "required_mode",
            Check::new(
                displays.as_ref().is_ok_and(|displays| {
                    displays
                        .iter()
                        .any(|display| display.matches_main_mode(required))
                }),
                json!(required),
                "Requires the main display to match the requested mode.",
            ),
        );
    }
    let displays = match displays {
        Ok(displays) => Check::new(true, json!(displays), "Records current display modes."),
        Err(error) => Check::new(
            false,
            json!(error.to_string()),
            "Could not read the online display modes.",
        ),
    };
    checks.insert("displays", displays);

    let browser = |path: &str| {
        let name = basename(path);
        options.browser_names.iter().any(|root| {
            name.eq_ignore_ascii_case(root)
                || name
                    .get(..root.len())
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case(root))
                    && name
                        .get(root.len()..)
                        .is_some_and(|suffix| suffix.starts_with(" Helper"))
        })
    };
    let self_pid = std::process::id() as Pid;
    let parent_pid = unsafe { libc::getppid() };
    let allowed = |process: &PsProcess| {
        if options.allow_process.is_empty() {
            process.pid == self_pid || process.pid == parent_pid
        } else {
            options
                .allow_process
                .iter()
                .any(|name| name == basename(&process.executable))
        }
    };
    let mut ranked: Vec<_> = activity
        .values()
        .filter(|activity| !allowed(&activity.process))
        .collect();
    ranked.sort_by_key(|process| (std::cmp::Reverse(process.delta_ns), process.process.pid));
    let percent = |ns| system::percent(ns, elapsed_ns).unwrap_or(0.0);
    let entry = |activity: &Activity| {
        json!({
            "pid": activity.process.pid,
            "name": basename(&activity.process.executable),
            "cpu_percent": percent(activity.delta_ns),
        })
    };
    let individual = ranked
        .first()
        .map_or(0.0, |process| percent(process.delta_ns));
    checks.insert("other_cpu", Check::new(individual <= 5.0, json!({
        "window_s": duration, "peak_cpu_percent": individual, "allow_process": options.allow_process,
        "allowed_pids": options.allow_process.is_empty().then_some([self_pid, parent_pid]),
        "top": ranked.iter().take(10).map(|process| entry(process)).collect::<Vec<_>>(),
    }), "Requires every process outside the allowlist to stay at or below 5% of one core."));
    let active = |filter: &dyn Fn(&Activity) -> bool| {
        activity
            .values()
            .filter(|activity| filter(activity))
            .map(entry)
            .collect::<Vec<_>>()
    };
    let browsers = active(&|activity| browser(&activity.process.executable));
    checks.insert(
        "browsers",
        Check::new(
            browsers.is_empty(),
            json!({"names": options.browser_names, "running": browsers}),
            "Requires all configured browsers to be closed.",
        ),
    );
    let vms = active(&|activity| vm_process(&activity.process.executable));
    checks.insert(
        "virtual_machines",
        Check::new(
            vms.is_empty(),
            json!(vms),
            "Requires all detected VMs and container runtimes to be stopped.",
        ),
    );
    let running = process::snapshot()?;
    let running_named = |name: &str| {
        running
            .values()
            .filter(|process| !process.zombie && process.short_name() == name.as_bytes())
            .map(|process| process.id.pid)
            .collect::<Vec<_>>()
    };
    let simulators = running_named("launchd_sim");
    checks.insert(
        "simulators",
        Check::new(
            simulators.is_empty(),
            json!({"launchd_sim_pids": simulators}),
            "Requires no running launchd_sim process.",
        ),
    );
    let sharing = running_named("screensharingd");
    checks.insert("screen_sharing", screen_sharing(&sharing));

    let pass = checks.values().all(|check| check.pass);
    if options.json {
        println!(
            "{}",
            serde_json::to_string_pretty(&json!({
                "pass": pass, "version": env!("CARGO_PKG_VERSION"), "host": Host::read(), "checks": checks,
            }))?
        );
    } else {
        println!("preflight {}", if pass { "PASS" } else { "FAIL" });
        for (name, check) in checks {
            println!(
                "{} {name}  {}  {}",
                if check.warning {
                    "WARN"
                } else if check.pass {
                    "PASS"
                } else {
                    "FAIL"
                },
                check.reason,
                check.value
            );
        }
    }
    Ok(pass)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn determines_focus_state_from_assertion_store() {
        for off in [
            br#"{"data":[{"storeInvalidationRecords":[]}]}"#.as_slice(),
            br#"{"data":[{"storeAssertionRecords":[]}]}"#,
        ] {
            assert!(!parse_focus_assertions(off).unwrap());
        }
        let active = br#"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"com.apple.focus.work"}}]}]}"#;
        assert!(parse_focus_assertions(active).unwrap());
        for unknown in [
            b"invalid".as_slice(),
            br#"{"data":[]}"#,
            br#"{"data":[{"unexpectedStore":[]}]}"#,
            br#"{"data":[{"storeAssertionRecords":"unexpected"}]}"#,
        ] {
            assert!(parse_focus_assertions(unknown).is_err());
        }
    }

    #[test]
    fn parses_ps_paths_with_spaces() {
        let process = parse_ps_row(
            " 500  10:05.04 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        )
        .unwrap();
        assert_eq!(process.pid, 500);
        assert_eq!(basename(&process.executable), "Google Chrome");
        assert_eq!(process.cpu_ns, 605_040_000_000);
    }

    #[test]
    fn distinguishes_charging_from_a_charge_hold() {
        assert_eq!(
            battery_state("Battery 80%; AC attached; not charging present: true"),
            (Some(80), Some(false))
        );
        assert_eq!(
            battery_state("Battery 79%; charging; 0:45 remaining"),
            (Some(79), Some(true))
        );
        assert_eq!(
            battery_state("Battery 100%; charged; 0:00 remaining"),
            (Some(100), Some(false))
        );
    }

    #[test]
    fn parses_power_adapter() {
        assert_eq!(parse_watts(" Current = 3200mA\n Wattage = 65W\n"), Some(65));
        assert_eq!(parse_watts(" No adapter attached"), None);
    }
}
