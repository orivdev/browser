# oriv-meter

A rootless macOS sampler for Apple silicon. Build it with `cargo build --release`
and run `target/release/oriv-meter` from this directory.

```sh
oriv-meter sample --root-name Safari --interval-ms 1000 --include-windowserver --out safari.jsonl
oriv-meter sample --root-pid 1557 --interval-ms 250 --duration-s 5 --out finder.jsonl
oriv-meter preflight --json --window-s 10 --wait-s 30
oriv-meter preflight --json --require-mode 1512x982@60
oriv-meter display --list
oriv-meter display --set 1512x982@60 --state display-state.json
oriv-meter display --restore --state display-state.json
oriv-meter foreground --pid 1557
oriv-meter pointer --park 10,10
oriv-meter calibrate --cpu-percent 25 --memory-mb 128 --wake-hz 10 --duration-s 10
oriv-meter calibrate --check
oriv-meter validate --pid 1557
```

Pass `--root-name` and `--root-pid` more than once to measure multiple roots.
Root names are executable basenames and can match processes that start or
restart during the run. An explicit PID binds to its first observed process
identity, even when that process appears after the sampler starts. macOS
launch responsibility is cached by process identity. Responsibility and parentage
are checked against start times when attaching a process to a root.
Repeat `--service-name <executable-basename>` to record associated services
under the `service` role regardless of launch responsibility. For Safari, use
`SafeBrowsing.Service`, `Safari.History`, and `SafariBookmarksSyncAgent`.

Chromium helpers use their launch switches for role assignment. A renderer
is `webcontent`, `--type=gpu-process` is `gpu`, and a utility with
`--utility-sub-type=network.mojom.NetworkService` is `network`. Other
utilities and Crashpad are `other`. The sampler reads arguments through
`KERN_PROCARGS2` for same-user helpers and caches the result by PID and start
time. WebKit roles and the fallback for unreadable Chromium arguments use
the executable name.

Write `mark <label>` followed by a newline to stdin. The sampler takes a full
sample immediately and emits the mark with the same clock values. Subtract
cumulative counters at the two marked samples to obtain the window totals. Close stdin to stop an untimed
run. Timed runs continue after stdin closes. SIGINT and SIGTERM stop either run
and write a summary. Use `--out -` to write JSONL to stdout.

## JSONL schema version 3

Version 3 adds `system.thermal_pressure_level` to every sample. All version 2
fields and row types are retained. Use `sample --schema-version 2` for a
consumer that requires a version 2 header and the original field set.

Each row has a string `type` and integer `monotonic_ns` and `wall_unix_ns`.
The first timestamp uses `mach_continuous_time` from boot, including sleep.
The second is the Unix epoch time at observation. A consumer needing integers
larger than 53 bits should use a lossless JSON parser. Keys documented with
`?` are always present and can be JSON null. PID identities are
`{pid: int, start_unix_us: int}`, using the kernel's process start time. All
sampler CPU percentages use one logical core as 100%.

| Type | Fields besides the common clock and type |
| --- | --- |
| `header` | `schema_version` (int), `version` (string), `host` (object below), `timebase` (`{numer: int, denom: int}`, nanoseconds per Mach tick), `host_cpu_tick_hz?` (int), `interval_ms` and `gpu_every_ms` (ints), `service_names` (string array), `root_names` (string array), `root_pids` (int array), `include_windowserver` (bool) |
| `sample` | `sample_index` (int, zero-based), `sample_kind` (`start`, `periodic`, `mark`, or `stop`), `elapsed_ns?` (int since the preceding sample), `roots` (identity array), `processes` (process reading array), `windowserver?` (object below), `system` (object below), `host_cpu_ticks?` and `host_cpu_delta_ticks?` (tick objects), `gpu_sampled`, `gpu_registry_available`, `windowserver_cpu_sampled` (bools), `self_cpu` and `self_cpu_delta?` (CPU objects), `self_cpu_percent?` (number) |
| `mark` | `label` (string) |
| `exit` | `pid` and `start_unix_us` (identity), `name` (string), `role` (string), `reason` (`exited` or `no_longer_attributed`), `last_seen_monotonic_ns` (int), `counters_monotonic_ns?` (int), `final_counters` (bool), `counters?` (counter object), `gpu_time_ns?` (last observed int), `windowserver_cpu_ns?` (last observed int for WindowServer exits) |
| `summary` | `samples`, `exits`, `elapsed_ns` (ints), `stop_reason` (`duration`, `stdin_eof`, `sigint`, or `sigterm`), `self_cpu` (CPU object for the whole run), `self_cpu_percent?` (number) |

- **Host** contains nullable strings `model`, `chip`, `macos_build`, and
  nullable integers `logical_cores`, `physical_cores`, `performance_cores`,
  `efficiency_cores`, `ram_bytes`.
- **Process reading** contains `pid`, `start_unix_us`, `name` (the raw
  executable basename), `role` (`browser`, `webcontent`, `gpu`, `network`,
  `media`, `service`, or `other`), `counters?` and `delta?` (counter objects),
  `delta_elapsed_ns?` (int), `gpu_time_ns?`, `gpu_delta_ns?` (ints), and
  `usage_error?` (string). A delta spans the previous successful counter reading
  of the same tracked identity. New identities have null deltas. Footprint
  gauges can produce negative deltas. `interval_peak_footprint_bytes` is the
  kernel's interval peak, whose reset interval is managed by the OS.
- **WindowServer** contains `pid`, `start_unix_us`, `cpu_ns?`,
  `cpu_delta_ns?`, `gpu_time_ns?`, `gpu_delta_ns?` (ints), and `cpu_error?`
  (string). CPU fields are populated on the start, mark, and stop samples
  when `--include-windowserver` is enabled. The CPU source is
  `/bin/ps -o time=`, with 10 ms precision. CPU deltas span consecutive CPU reads.
- **System** contains `load_average?` (numbers for 1, 5, and 15 minutes),
  `thermal_state?` (`nominal`, `fair`, `serious`, or `critical`),
  `thermal_pressure_level?` (raw integer state of the
  `com.apple.system.thermalpressurelevel` notification, where zero is nominal),
  `memory_pressure?` (`normal`, `warning`, or `critical`), and `swap?`
  (`{total_bytes: int, available_bytes: int, used_bytes: int,
  page_size_bytes: int, encrypted: bool}`).
- **Tick objects** contain `user`, `system`, `idle`, and `nice` (ints).
  They sum the per-core host counters. Interval deltas account for per-core
  32-bit rollover. Multiply by `1e9 / host_cpu_tick_hz` to obtain nanoseconds.
- **CPU objects** contain `process_cpu_ns` for the sampler and `child_cpu_ns`
  for its reaped subprocesses (ints). The percentage includes both.

Every counter and delta object has the following integer keys.

| Units | Keys |
| --- | --- |
| Nanoseconds | `user_cpu_ns`, `system_cpu_ns`, `cpu_ns`, `p_user_cpu_ns`, `p_system_cpu_ns`, `p_cpu_ns`, `runnable_ns`, `qos_default_ns`, `qos_maintenance_ns`, `qos_background_ns`, `qos_utility_ns`, `qos_legacy_ns`, `qos_user_initiated_ns`, `qos_user_interactive_ns` |
| Counts | `instructions`, `cycles`, `p_instructions`, `p_cycles`, `wakeups_total`, `pkg_idle_wakeups`, `interrupt_wakeups` |
| Nanojoules | `cpu_energy_nj`, `energy_nj` (alias for `cpu_energy_nj`), `p_energy_nj` |
| Bytes | `phys_footprint_bytes`, `lifetime_peak_footprint_bytes`, `interval_peak_footprint_bytes`, `disk_read_bytes`, `disk_write_bytes`, `logical_write_bytes` |

CPU energy is `ri_energy_nj` and covers CPU activity. The performance-core
subset comes from `ri_penergy_nj`. QoS CPU times and runnable time are converted
from Mach ticks to nanoseconds. `wakeups_total` is the primary wake-up metric.
It equals `interrupt_wakeups`, which includes `pkg_idle_wakeups`. Keep both
raw kernel counts for breakdowns and use their difference for interrupt
wake-ups outside package idle.

IOKit GPU time is in nanoseconds, summed across a PID's accelerator user
clients. Totals retain observed time from closed clients. A falling client
counter starts a new baseline. The registry is read at start, at marks,
and on the configured `--gpu-every-ms` cadence (default 5000 ms). A mark
restarts that cadence. When `gpu_sampled` is false, GPU fields are null and
the previous baseline stays valid. `gpu_registry_available` is true only on
successful reads. GPU deltas span consecutive successful reads and are null
on first observation or immediately after a failed read. IOKit can only
expose readable driver properties and clients that survive to a snapshot.

Exit rows preserve the last successful observation. The sampler attempts a
terminal read while macOS can still provide a zombie's usage for the same
process start time. `final_counters` indicates success. If a process has already
been reaped, work since its last successful reading is unobservable. A process
born and reaped entirely between snapshots may be missed. GPU counters have
the same timing limitation when a client vanishes.

## Preflight

A failure returns a nonzero exit status. `--window-s` (alias `--duration-s`)
defaults to 10 s. System CPU must average below 3% of all cores as measured
by host CPU ticks. `--wait-s` gives the system CPU check extra time and
rechecks it with a sliding window of the same length. Load averages are
reported for context.

Per-process CPU uses two `ps` observations one window apart and reports the
ten busiest processes outside the allowlist. A process above 5% of one core
fails the check. The default allowlist is the meter's PID and its parent's
PID. Repeated `--allow-process` values replace those defaults with exact
executable basenames. `--browser-name` (alias `--forbid-process`) replaces
the default forbidden browser list and accepts repeated values.

Thermal preflight requires both the NSProcessInfo thermal state and the
thermal-pressure notification state to be zero. Memory pressure must be
normal. Swap usage is reported. Power preflight requires AC, an adapter of
at least 60 W, Low Power Mode off, and a battery that is not charging. An
attached battery below 100% that is not charging suggests a charge limit
or a charging pause. The session must be on-console and unlocked with the
main display awake. Preflight reports each online display's mode.
`--require-mode WIDTHxHEIGHT@HZ` also requires the main display to match the
requested logical dimensions and refresh mode after the harness sets it.

The Focus check reads `~/Library/DoNotDisturb/DB/Assertions.json` as the
current user. An empty active assertion list fails the check. An inaccessible
or unrecognized store reports `unknown` as a warning. macOS may require
Full Disk Access to read it. The Control Center Focus preference controls
the menu bar item's visibility.

The running-process checks look for `launchd_sim`, VM and container
processes, forbidden browsers, and `screensharingd`. Screen Sharing also
fails if a TCP connection to local port 5900 is established.

## Display and foreground checks

`display --list` returns all modes exposed by Core Graphics for the main
display, including low-resolution duplicates. Modes report logical points,
backing pixels, refresh, variable refresh when identifiable, and the
IOKit default and native flags. On built-in ProMotion panels Quartz can
report the 120 Hz ceiling. An unknown refresh is null.

`display --set WIDTHxHEIGHT@HZ --state FILE` picks a fixed-refresh mode at
100 Hz or below and the variable ProMotion mode above 100 Hz. It prefers
the highest backing resolution when point sizes and rates match.
It saves the current mode to a new state file before changing the display,
then verifies the applied mode. `display --restore --state FILE` reads that
mode back for the same main display and verifies restoration. Use a fresh
state path for each independent change.

`foreground --pid PID` checks the current frontmost application and reports
the bounds of the PID's frontmost on-screen normal window in global points.
It also reports intersecting windows from other processes at layer zero or
higher that appear above that window in Quartz's stack. Occluders include
`owner_name`, `pid`, `layer`, `alpha`, `bounds`, and a `kind` of
`notification`, `menu`, or `window`. The filter skips WindowServer,
windows with zero alpha, and windows at or above the cursor level.
For an overlapping Notification Center window whose bounds match a display
within one point, the filter captures that window at nominal resolution.
It reports a notification if the bounding box of pixels with alpha above 16,
converted to global points, intersects the target window. Smaller overlapping
Notification Center windows with nonzero alpha still count.

`notification_check` is `checked` after successful captures, `not_needed`
when no container needed capture, or `unavailable` if any capture was
inaccessible or entirely transparent. Screen Recording permission may be
required. `notification_check_ms` measures the total capture and pixel
inspection time for the command. The exit status agrees with JSON `ok`
(`pass` is a compatibility alias), which requires focus, a normal window,
and no occluders. Add `--strict-notifications` to also fail when a
notification check is unavailable.

`pointer --park X,Y` warps the pointer to global display coordinates in
points without clicking. Choose a point outside the benchmark window.

## Calibration

`calibrate --check` defaults to two 128 MiB loads at 25% CPU and 10 Hz and at
50% CPU and 100 Hz. It checks the footprint increase and CPU percentage
within 3%. The wake-up gate compares the kernel's total wake-ups with the
load child's completed timer wakes within 2%. Nominal and achieved timer
rates are reported. The CPU accuracy gate compares CPU time for the same
load child against `ps` within 1%, using a window with at least 2 s of
accumulated CPU time. Longer runs may be needed for custom low CPU targets.

`validate` compares a process's lifetime CPU time and the auxiliary
`phys_footprint` value from `footprint` within 1%. Use a long-running
process to reduce the effect of `ps` rounding and concurrent activity.
