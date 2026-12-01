use crate::system::Timebase;
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io;
use std::ptr;

pub type Pid = libc::pid_t;

unsafe extern "C" {
    fn responsibility_get_pid_responsible_for_pid(pid: Pid) -> Pid;
}

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd, Serialize)]
pub struct Identity {
    pub pid: Pid,
    pub start_unix_us: u64,
}

// Darwin's 64-bit sysctl ABI exports kinfo_proc from <sys/sysctl.h>.
// Read only the stable timeval, PID, parent, status and command fields.
// This works across users, and avoids one libproc call per PID per sample.
const KINFO_SIZE: usize = 648;
const KINFO_STATUS: usize = 36;
const KINFO_PID: usize = 40;
const KINFO_COMMAND: std::ops::Range<usize> = 243..260;
const KINFO_PARENT_PID: usize = 560;
type KinfoProc = [u8; KINFO_SIZE];

pub struct Process {
    pub id: Identity,
    pub parent: Pid,
    pub zombie: bool,
    command: [u8; 17],
}

impl Process {
    fn from_kinfo(raw: &KinfoProc) -> Self {
        let i32_at = |offset| i32::from_ne_bytes(raw[offset..offset + 4].try_into().unwrap());
        let start_seconds = u64::from_ne_bytes(raw[..8].try_into().unwrap());
        let start_microseconds = i32_at(8) as u64;
        Self {
            id: Identity {
                pid: i32_at(KINFO_PID),
                start_unix_us: start_seconds * 1_000_000 + start_microseconds,
            },
            parent: i32_at(KINFO_PARENT_PID),
            zombie: raw[KINFO_STATUS] == 5, // SZOMB from sys/proc.h
            command: raw[KINFO_COMMAND].try_into().unwrap(),
        }
    }

    pub fn short_name(&self) -> &[u8] {
        self.command
            .split(|&byte| byte == 0)
            .next()
            .unwrap_or_default()
    }

    pub fn might_be_windowserver(&self) -> bool {
        self.short_name() == b"WindowServer"
    }

    pub fn name(&self) -> String {
        let mut path = [0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
        let count =
            unsafe { libc::proc_pidpath(self.id.pid, path.as_mut_ptr().cast(), path.len() as u32) };
        if count <= 0 {
            return String::from_utf8_lossy(self.short_name()).into_owned();
        }
        let path = String::from_utf8_lossy(&path[..count as usize]);
        basename(path.trim_end_matches('\0')).to_owned()
    }

    fn matches_name(&self, roots: &[String]) -> bool {
        // Darwin's BSD process command is a potentially truncated executable basename.
        let prefix = self.short_name();
        if !roots.iter().any(|name| name.as_bytes().starts_with(prefix)) {
            return false;
        }
        let name = self.name();
        roots.contains(&name)
    }

    fn responsible(&self) -> Pid {
        unsafe { responsibility_get_pid_responsible_for_pid(self.id.pid) }
    }
}

pub fn basename(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

fn kern_proc(mib: &mut [i32], output: *mut libc::c_void, len: &mut usize) -> io::Result<()> {
    let result = unsafe {
        libc::sysctl(
            mib.as_mut_ptr(),
            mib.len() as u32,
            output,
            len,
            ptr::null_mut(),
            0,
        )
    };
    if result == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

pub fn current_identity(pid: Pid) -> Option<Identity> {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROC, libc::KERN_PROC_PID, pid];
    let mut raw = [0; KINFO_SIZE];
    let mut len = raw.len();
    kern_proc(&mut mib, raw.as_mut_ptr().cast(), &mut len).ok()?;
    (len == raw.len())
        .then(|| Process::from_kinfo(&raw).id)
        .filter(|id| id.pid == pid)
}

fn process_argv(raw: &[u8]) -> Option<Vec<&[u8]>> {
    let (argc, payload) = raw.split_at_checked(size_of::<i32>())?;
    let argc = usize::try_from(i32::from_ne_bytes(argc.try_into().ok()?)).ok()?;
    // KERN_PROCARGS2 returns the executable path, NUL padding, argc argument
    // strings, then the environment. Keep empty arguments after argv[0].
    let path_end = payload.iter().position(|&byte| byte == 0)?;
    let payload = &payload[path_end + 1..];
    let first = payload.iter().position(|&byte| byte != 0)?;
    let mut argv = Vec::new();
    let mut rest = &payload[first..];
    for _ in 0..argc {
        let end = rest.iter().position(|&byte| byte == 0)?;
        argv.push(&rest[..end]);
        rest = &rest[end + 1..];
    }
    (!argv.is_empty()).then_some(argv)
}

fn chromium_role_from_process(id: Identity) -> Option<Role> {
    let mut argmax = 0i32;
    let mut len = size_of::<i32>();
    kern_proc(
        &mut [libc::CTL_KERN, libc::KERN_ARGMAX],
        (&mut argmax as *mut i32).cast(),
        &mut len,
    )
    .ok()?;
    if len != size_of::<i32>() || argmax <= 0 {
        return None;
    }

    let mut raw = vec![0u8; argmax as usize];
    let mut len = raw.len();
    kern_proc(
        &mut [libc::CTL_KERN, libc::KERN_PROCARGS2, id.pid],
        raw.as_mut_ptr().cast(),
        &mut len,
    )
    .ok()?;
    // A process may exit and its PID be reused after the snapshot.
    if current_identity(id.pid) != Some(id) {
        return None;
    }
    chromium_role(&process_argv(raw.get(..len)?)?)
}

#[derive(Default)]
pub struct Snapshotter {
    raw: Vec<KinfoProc>,
}

impl Snapshotter {
    pub fn read(&mut self) -> io::Result<BTreeMap<Pid, Process>> {
        let mut mib = [libc::CTL_KERN, libc::KERN_PROC, libc::KERN_PROC_ALL];
        // Reuse the last buffer and make one syscall when the process list fits.
        if self.raw.capacity() == 0 {
            let mut len = 0;
            kern_proc(&mut mib, ptr::null_mut(), &mut len)?;
            self.raw.reserve_exact(len.div_ceil(KINFO_SIZE) + 32);
        }
        self.raw.clear();
        loop {
            let mut len = self.raw.capacity() * KINFO_SIZE;
            match kern_proc(&mut mib, self.raw.as_mut_ptr().cast(), &mut len) {
                Ok(()) if len.is_multiple_of(KINFO_SIZE) => {
                    // sysctl initialized len bytes in the allocation of byte arrays.
                    unsafe { self.raw.set_len(len / KINFO_SIZE) };
                    return Ok(self
                        .raw
                        .iter()
                        .map(Process::from_kinfo)
                        .filter(|process| process.id.pid > 0)
                        .map(|process| (process.id.pid, process))
                        .collect());
                }
                Ok(()) => return Err(io::Error::other("unexpected Darwin kinfo_proc layout")),
                Err(error) if error.raw_os_error() == Some(libc::ENOMEM) => {
                    self.raw.reserve_exact(self.raw.capacity() * 2);
                }
                Err(error) => return Err(error),
            }
        }
    }
}

pub fn snapshot() -> io::Result<BTreeMap<Pid, Process>> {
    Snapshotter::default().read()
}

#[derive(Default)]
pub struct Attribution {
    pinned_roots: BTreeSet<Identity>,
    responsibility: HashMap<Identity, Pid>,
    chromium_roles: HashMap<Identity, Role>,
}

impl Attribution {
    pub fn group<'a>(
        &mut self,
        processes: &'a BTreeMap<Pid, Process>,
        names: &[String],
        pids: &[Pid],
        services: &[String],
    ) -> (BTreeSet<Identity>, Vec<(&'a Process, String, Role)>) {
        let is_live = |id: &Identity| {
            processes
                .get(&id.pid)
                .is_some_and(|process| process.id == *id && !process.zombie)
        };
        self.responsibility.retain(|id, _| is_live(id));
        self.chromium_roles.retain(|id, _| is_live(id));
        let mut roots = BTreeSet::new();
        let mut service_ids = BTreeSet::new();
        for process in processes.values().filter(|process| !process.zombie) {
            let id = process.id;
            if pids.contains(&id.pid)
                && (self.pinned_roots.contains(&id)
                    || !self.pinned_roots.iter().any(|root| root.pid == id.pid))
            {
                self.pinned_roots.insert(id);
                roots.insert(id);
            }
            if process.matches_name(names) {
                roots.insert(id);
            }
            if process.matches_name(services) {
                service_ids.insert(id);
            }
        }

        let oldest = roots.iter().map(|root| root.start_unix_us).min();
        let mut group = Vec::new();
        for process in processes.values().filter(|process| !process.zombie) {
            let id = process.id;
            let (name, role) = if service_ids.contains(&id) {
                (process.name(), Role::Service)
            } else if roots.contains(&id) {
                (process.name(), Role::Browser)
            } else if let Some(oldest) = oldest.filter(|&oldest| id.start_unix_us >= oldest) {
                let responsible = *self
                    .responsibility
                    .entry(id)
                    .or_insert_with(|| process.responsible());
                // A root that reused a PID after this process started cannot be its launcher.
                let has_responsible_root = roots
                    .iter()
                    .any(|root| root.pid == responsible && root.start_unix_us <= id.start_unix_us);
                if !has_responsible_root && !descends_from_root(process, processes, &roots, oldest)
                {
                    continue;
                }
                let name = process.name();
                let role = if is_chromium_helper(&name) {
                    *self.chromium_roles.entry(id).or_insert_with(|| {
                        chromium_role_from_process(id).unwrap_or_else(|| role(&name, false))
                    })
                } else {
                    role(&name, false)
                };
                (name, role)
            } else {
                continue;
            };
            group.push((process, name, role));
        }
        (roots, group)
    }
}

fn descends_from_root<'a>(
    mut process: &'a Process,
    processes: &'a BTreeMap<Pid, Process>,
    roots: &BTreeSet<Identity>,
    oldest_root_start: u64,
) -> bool {
    for _ in 0..processes.len() {
        let Some(parent) = processes.get(&process.parent) else {
            break;
        };
        if parent.id == process.id
            || parent.id.start_unix_us > process.id.start_unix_us
            || parent.id.start_unix_us < oldest_root_start
        {
            break;
        }
        if roots.contains(&parent.id) {
            return true;
        }
        process = parent;
    }
    false
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    Browser,
    Webcontent,
    Gpu,
    Network,
    Media,
    Other,
    Service,
}

fn is_chromium_helper(name: &str) -> bool {
    // Include the common short BSD names when proc_pidpath is unavailable.
    name.contains(" Helper (")
        || name.ends_with(" Helper")
        || name.starts_with("Google Chrome He")
        || name.starts_with("Chromium Helpe")
        || name.starts_with("chrome_crashpad")
}

fn chromium_role(argv: &[&[u8]]) -> Option<Role> {
    let mut process_type = None;
    let mut utility_subtype = None;
    for arg in argv.iter().skip(1).take_while(|&&arg| arg != b"--") {
        if let Some(value) = arg.strip_prefix(b"--type=") {
            process_type = Some(value);
        } else if let Some(value) = arg.strip_prefix(b"--utility-sub-type=") {
            utility_subtype = Some(value);
        }
    }
    match process_type? {
        b"renderer" => Some(Role::Webcontent),
        b"gpu-process" => Some(Role::Gpu),
        b"utility" if utility_subtype == Some(b"network.mojom.NetworkService") => {
            Some(Role::Network)
        }
        b"utility" | b"crashpad-handler" => Some(Role::Other),
        _ => None,
    }
}

pub fn role(name: &str, root: bool) -> Role {
    if root {
        return Role::Browser;
    }
    let name = name.to_ascii_lowercase();
    let chromium_role = name
        .split_once(" helper (")
        .map(|(_, role)| role.strip_prefix("aperitif ").unwrap_or(role));
    let webkit_role = name.strip_prefix("com.apple.webkit.").unwrap_or("");
    if webkit_role.starts_with("webcontent")
        || chromium_role.is_some_and(|role| role.starts_with("renderer"))
    {
        Role::Webcontent
    } else if webkit_role.starts_with("gpu")
        || chromium_role.is_some_and(|role| role.starts_with("gpu"))
    {
        Role::Gpu
    } else if webkit_role.starts_with("network")
        || chromium_role.is_some_and(|role| role.starts_with("network"))
    {
        Role::Network
    } else if webkit_role.starts_with("media")
        || webkit_role.starts_with("audio")
        || name.contains("videotoolbox")
        || name.contains("vtencoder")
        || name.contains("vtdecoder")
        || name == "coreaudiod"
        || name.starts_with("com.apple.audio.")
        || name.starts_with("audio")
        || chromium_role.is_some_and(|role| {
            ["plugin", "audio", "video", "media"]
                .iter()
                .any(|prefix| role.starts_with(prefix))
        })
    {
        Role::Media
    } else {
        // Chromium utility, crash-handler and unqualified helpers.
        Role::Other
    }
}

// sys/resource.h rusage_info_v6. The SDK has used reserved slots to extend V6;
// keep space for the full kernel payload even though we use only the prefix.
#[repr(C)]
struct RawUsage {
    uuid: [u8; 16],
    user: u64,
    system: u64,
    pkg_idle_wakeups: u64,
    interrupt_wakeups: u64,
    pageins: u64,
    wired_size: u64,
    resident_size: u64,
    phys_footprint: u64,
    start_abstime: u64,
    exit_abstime: u64,
    child_counters: [u64; 6],
    disk_read: u64,
    disk_write: u64,
    qos: [u64; 7],
    billed_system_time: u64,
    serviced_system_time: u64,
    logical_writes: u64,
    lifetime_peak: u64,
    instructions: u64,
    cycles: u64,
    billed_energy: u64,
    serviced_energy: u64,
    interval_peak: u64,
    runnable: u64,
    flags: u64,
    p_user: u64,
    p_system: u64,
    p_instructions: u64,
    p_cycles: u64,
    energy: u64,
    p_energy: u64,
    tail: [u64; 16],
}

macro_rules! counters {
    ($($name:ident),+ $(,)?) => {
        #[derive(Clone, Debug, Default, Serialize)]
        pub struct Counters {
            $(pub $name: u64,)+
        }

        #[derive(Debug, Serialize)]
        pub struct CounterDelta {
            $($name: i64,)+
        }

        impl Counters {
            pub fn delta(&self, previous: &Self) -> CounterDelta {
                CounterDelta {
                    $($name: (self.$name as i128 - previous.$name as i128)
                        .clamp(i64::MIN as i128, i64::MAX as i128) as i64,)+
                }
            }
        }
    };
}

counters!(
    user_cpu_ns,
    system_cpu_ns,
    cpu_ns,
    p_user_cpu_ns,
    p_system_cpu_ns,
    p_cpu_ns,
    instructions,
    cycles,
    p_instructions,
    p_cycles,
    cpu_energy_nj,
    energy_nj,
    p_energy_nj,
    wakeups_total,
    pkg_idle_wakeups,
    interrupt_wakeups,
    phys_footprint_bytes,
    lifetime_peak_footprint_bytes,
    interval_peak_footprint_bytes,
    disk_read_bytes,
    disk_write_bytes,
    logical_write_bytes,
    runnable_ns,
    qos_default_ns,
    qos_maintenance_ns,
    qos_background_ns,
    qos_utility_ns,
    qos_legacy_ns,
    qos_user_initiated_ns,
    qos_user_interactive_ns,
);

pub struct Usage {
    pub start_abstime: u64,
    pub exited: bool,
    pub counters: Counters,
}

pub fn usage(pid: Pid, timebase: Timebase) -> io::Result<Usage> {
    // The unused suffix may not be written on older kernels.
    let mut raw: RawUsage = unsafe { std::mem::zeroed() };
    if unsafe { libc::proc_pid_rusage(pid, 6, (&mut raw as *mut RawUsage).cast()) } != 0 {
        return Err(io::Error::last_os_error());
    }
    let ns = |ticks| timebase.ns(ticks);
    Ok(Usage {
        start_abstime: raw.start_abstime,
        exited: raw.exit_abstime != 0,
        counters: Counters {
            user_cpu_ns: ns(raw.user),
            system_cpu_ns: ns(raw.system),
            cpu_ns: ns(raw.user + raw.system),
            p_user_cpu_ns: ns(raw.p_user),
            p_system_cpu_ns: ns(raw.p_system),
            p_cpu_ns: ns(raw.p_user + raw.p_system),
            instructions: raw.instructions,
            cycles: raw.cycles,
            p_instructions: raw.p_instructions,
            p_cycles: raw.p_cycles,
            cpu_energy_nj: raw.energy,
            energy_nj: raw.energy,
            p_energy_nj: raw.p_energy,
            pkg_idle_wakeups: raw.pkg_idle_wakeups,
            // Package-idle wakeups are a subset of interrupt wakeups.
            wakeups_total: raw.interrupt_wakeups,
            interrupt_wakeups: raw.interrupt_wakeups,
            phys_footprint_bytes: raw.phys_footprint,
            lifetime_peak_footprint_bytes: raw.lifetime_peak,
            interval_peak_footprint_bytes: raw.interval_peak,
            disk_read_bytes: raw.disk_read,
            disk_write_bytes: raw.disk_write,
            logical_write_bytes: raw.logical_writes,
            runnable_ns: ns(raw.runnable),
            qos_default_ns: ns(raw.qos[0]),
            qos_maintenance_ns: ns(raw.qos[1]),
            qos_background_ns: ns(raw.qos[2]),
            qos_utility_ns: ns(raw.qos[3]),
            qos_legacy_ns: ns(raw.qos[4]),
            qos_user_initiated_ns: ns(raw.qos[5]),
            qos_user_interactive_ns: ns(raw.qos[6]),
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kernel_snapshot_uses_the_same_start_time_as_pid_lookup() {
        let pid = std::process::id() as Pid;
        let own_process = snapshot().unwrap().remove(&pid).unwrap();
        assert_eq!(current_identity(pid), Some(own_process.id));
        assert!(own_process.id.start_unix_us > 1_000_000);
        assert_eq!(own_process.parent, unsafe { libc::getppid() });
    }

    #[test]
    fn classifies_executable_names() {
        for (name, expected) in [
            ("com.apple.WebKit.WebContent.Development", Role::Webcontent),
            ("com.apple.WebKit.GPU", Role::Gpu),
            ("com.apple.WebKit.Networking", Role::Network),
            ("Google Chrome Helper (Renderer)", Role::Webcontent),
            ("Ardia Helper (GPU)", Role::Gpu),
            ("Ardia Helper (Plugin)", Role::Media),
            ("Ardia Helper (Aperitif Worker)", Role::Other),
            ("Ardia Helper (Aperitif Renderer)", Role::Webcontent),
            ("Ardia Helper (Aperitif GPU)", Role::Gpu),
            ("VTEncoderXPCService", Role::Media),
            ("chrome_crashpad_handler", Role::Other),
        ] {
            assert_eq!(role(name, false), expected, "{name}");
        }
        assert_eq!(role("Oriv", true), Role::Browser);
    }

    #[test]
    fn classifies_chromium_switches_from_argument_vectors() {
        // Fixtures use Chromium's documented switch formats.
        let renderer = b"/Applications/Google Chrome.app/Google Chrome Helper (Aperitif Renderer)";
        let helper = b"/Applications/Chromium.app/Chromium Helper (Aperitif)";
        let cases: &[(&[&[u8]], Role)] = &[
            (
                &[renderer, b"--type=renderer", b"--lang=en-US"],
                Role::Webcontent,
            ),
            (&[helper, b"--type=gpu-process"], Role::Gpu),
            (
                &[
                    helper,
                    b"--type=utility",
                    b"--utility-sub-type=network.mojom.NetworkService",
                ],
                Role::Network,
            ),
            (
                &[
                    helper,
                    b"--type=utility",
                    b"--utility-sub-type=audio.mojom.AudioService",
                ],
                Role::Other,
            ),
            (
                &[b"chrome_crashpad_handler", b"--type=crashpad-handler"],
                Role::Other,
            ),
        ];
        for (argv, expected) in cases {
            let name = basename(std::str::from_utf8(argv[0]).unwrap());
            assert!(is_chromium_helper(name));
            assert_eq!(chromium_role(argv), Some(*expected));
        }
        assert!(is_chromium_helper("Chromium Helper (Aperitif Rende"));
        assert!(is_chromium_helper("Google Chrome He"));
        assert!(!is_chromium_helper("com.apple.WebKit.GPU"));
        assert_eq!(chromium_role(&[helper, b"--", b"--type=renderer"]), None);
    }

    #[test]
    fn procargs_parser_skips_path_padding_and_environment() {
        let mut raw = 3i32.to_ne_bytes().to_vec();
        raw.extend_from_slice(b"/path to/helper\0\0\0helper\0\0--type=utility\0--utility-sub-type=network.mojom.NetworkService\0");
        let argv = process_argv(&raw).unwrap();
        assert_eq!(argv, [b"helper".as_slice(), b"", b"--type=utility"]);
        assert_eq!(chromium_role(&argv), Some(Role::Other));
        assert!(process_argv(&raw[..20]).is_none());
    }

    #[test]
    fn reads_same_user_arguments_with_sysctl() {
        use std::process::{Command, Stdio};

        let mut child = Command::new("/bin/sh")
            .args(["-c", "read line", "helper", "--type=gpu-process"])
            .stdin(Stdio::piped())
            .spawn()
            .unwrap();
        let actual = current_identity(child.id() as Pid).and_then(chromium_role_from_process);
        child.wait().unwrap();
        assert_eq!(actual, Some(Role::Gpu));
    }

    #[test]
    fn footprint_deltas_are_signed() {
        let previous = Counters {
            cpu_ns: 20,
            phys_footprint_bytes: 100,
            ..Counters::default()
        };
        let current = Counters {
            cpu_ns: 40,
            phys_footprint_bytes: 75,
            ..Counters::default()
        };
        let delta = current.delta(&previous);
        assert_eq!(delta.cpu_ns, 20);
        assert_eq!(delta.phys_footprint_bytes, -25);
    }
}
