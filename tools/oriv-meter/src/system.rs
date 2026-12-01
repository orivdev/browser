use serde::Serialize;
use std::ffi::{CStr, c_void};
use std::io;
use std::mem::{MaybeUninit, size_of, size_of_val};
use std::ptr;
use std::time::{SystemTime, UNIX_EPOCH};

unsafe extern "C" {
    fn mach_continuous_time() -> u64;
    fn mach_port_deallocate(task: libc::mach_port_t, port: libc::mach_port_t) -> i32;
    fn clock_gettime_nsec_np(clock: libc::clockid_t) -> u64;
}

#[derive(Clone, Copy, Serialize)]
pub struct Timebase {
    pub numer: u32,
    pub denom: u32,
}

impl Timebase {
    #[allow(deprecated)] // Darwin SDK API, exposed via libc without another crate.
    pub fn read() -> io::Result<Self> {
        let mut raw = libc::mach_timebase_info { numer: 0, denom: 0 };
        if unsafe { libc::mach_timebase_info(&mut raw) } != 0 || raw.denom == 0 {
            return Err(io::Error::other("mach_timebase_info failed"));
        }
        Ok(Self {
            numer: raw.numer,
            denom: raw.denom,
        })
    }

    pub fn ns(self, ticks: u64) -> u64 {
        (u128::from(ticks) * u128::from(self.numer) / u128::from(self.denom)) as u64
    }

    pub fn now_ns(self) -> u64 {
        self.ns(unsafe { mach_continuous_time() })
    }

    pub fn now(self) -> Timestamp {
        let monotonic_ns = self.now_ns();
        let wall_unix_ns = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos() as u64;
        Timestamp {
            monotonic_ns,
            wall_unix_ns,
        }
    }
}

#[derive(Clone, Copy, Serialize)]
pub struct Timestamp {
    pub monotonic_ns: u64,
    pub wall_unix_ns: u64,
}

fn sysctl_read(name: &CStr, into: &mut [MaybeUninit<u8>]) -> io::Result<usize> {
    let mut len = into.len();
    if unsafe {
        libc::sysctlbyname(
            name.as_ptr(),
            into.as_mut_ptr().cast(),
            &mut len,
            ptr::null_mut(),
            0,
        )
    } == 0
    {
        Ok(len)
    } else {
        Err(io::Error::last_os_error())
    }
}

fn sysctl_value<T: Copy>(name: &CStr) -> Option<T> {
    let mut value = MaybeUninit::<T>::uninit();
    // Callers use only fixed-size integers and the all-integer xsw_usage ABI.
    let buffer =
        unsafe { std::slice::from_raw_parts_mut(value.as_mut_ptr().cast(), size_of::<T>()) };
    (sysctl_read(name, buffer).ok()? == buffer.len()).then(|| unsafe { value.assume_init() })
}

fn sysctl_string(name: &CStr) -> Option<String> {
    let mut buffer = [MaybeUninit::new(0); 256];
    let len = sysctl_read(name, &mut buffer).ok()?;
    // The sysctl supplied len initialized bytes.
    let buffer = unsafe { std::slice::from_raw_parts(buffer.as_ptr().cast(), len) };
    Some(
        String::from_utf8_lossy(buffer)
            .trim_end_matches('\0')
            .to_owned(),
    )
}

#[derive(Serialize)]
pub struct Host {
    model: Option<String>,
    chip: Option<String>,
    logical_cores: Option<u32>,
    physical_cores: Option<u32>,
    performance_cores: Option<u32>,
    efficiency_cores: Option<u32>,
    ram_bytes: Option<u64>,
    macos_build: Option<String>,
}

impl Host {
    pub fn read() -> Self {
        let level0 = sysctl_string(c"hw.perflevel0.name");
        let level1 = sysctl_string(c"hw.perflevel1.name");
        let core_count = |name| {
            if level0.as_deref() == Some(name) {
                sysctl_value(c"hw.perflevel0.physicalcpu")
            } else if level1.as_deref() == Some(name) {
                sysctl_value(c"hw.perflevel1.physicalcpu")
            } else {
                None
            }
        };
        Self {
            model: sysctl_string(c"hw.model"),
            chip: sysctl_string(c"machdep.cpu.brand_string"),
            logical_cores: sysctl_value(c"hw.logicalcpu"),
            physical_cores: sysctl_value(c"hw.physicalcpu"),
            performance_cores: core_count("Performance"),
            efficiency_cores: core_count("Efficiency"),
            ram_bytes: sysctl_value(c"hw.memsize"),
            macos_build: sysctl_string(c"kern.osversion"),
        }
    }
}

#[derive(Clone, Copy, Serialize)]
pub struct CpuTicks {
    pub user: u64,
    pub system: u64,
    pub idle: u64,
    pub nice: u64,
}

pub struct CpuSnapshot(Vec<[u32; 4]>);

impl CpuSnapshot {
    #[allow(deprecated)] // mach_host_self is a Darwin SDK API.
    pub fn read() -> Option<Self> {
        let mut cpus = 0;
        let mut data = ptr::null_mut();
        let mut count = 0;
        // host_processor_info transfers a VM allocation to the caller.
        unsafe {
            let host = libc::mach_host_self();
            let task = libc::mach_task_self();
            let status = libc::host_processor_info(
                host,
                libc::PROCESSOR_CPU_LOAD_INFO,
                &mut cpus,
                &mut data,
                &mut count,
            );
            mach_port_deallocate(task, host);
            if status != 0 || data.is_null() {
                return None;
            }
            let words = std::slice::from_raw_parts(data, count as usize);
            let snapshot = (count == cpus * 4 && cpus != 0).then(|| {
                Self(
                    words
                        .as_chunks::<4>()
                        .0
                        .iter()
                        .map(|cpu| cpu.map(|ticks| ticks as u32))
                        .collect(),
                )
            });
            libc::vm_deallocate(task, data as _, size_of_val(words) as _);
            snapshot
        }
    }

    fn aggregate(&self, tick: impl Fn(usize, usize) -> u32) -> CpuTicks {
        let sum = |state| {
            (0..self.0.len())
                .map(|cpu| u64::from(tick(cpu, state)))
                .sum()
        };
        CpuTicks {
            user: sum(0),
            system: sum(1),
            idle: sum(2),
            nice: sum(3),
        }
    }

    pub fn total(&self) -> CpuTicks {
        self.aggregate(|cpu, state| self.0[cpu][state])
    }

    pub fn delta(&self, previous: &Self) -> Option<CpuTicks> {
        (self.0.len() == previous.0.len()).then(|| {
            self.aggregate(|cpu, state| self.0[cpu][state].wrapping_sub(previous.0[cpu][state]))
        })
    }
}

pub fn tick_hz() -> Option<u32> {
    let clock: [u32; 5] = sysctl_value(c"kern.clockrate")?;
    (clock[0] > 0).then_some(clock[0])
}

#[link(name = "Foundation", kind = "framework")]
#[link(name = "objc")]
unsafe extern "C" {
    fn objc_getClass(name: *const libc::c_char) -> *mut c_void;
    fn sel_registerName(name: *const libc::c_char) -> *mut c_void;
    fn objc_autoreleasePoolPush() -> *mut c_void;
    fn objc_autoreleasePoolPop(pool: *mut c_void);
    fn objc_msgSend();
}

fn thermal_state_value() -> Option<isize> {
    // Send the two NSProcessInfo messages with their respective return ABIs.
    unsafe {
        let pool = objc_autoreleasePoolPush();
        let object: unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void =
            std::mem::transmute(objc_msgSend as unsafe extern "C" fn());
        let integer: unsafe extern "C" fn(*mut c_void, *mut c_void) -> isize =
            std::mem::transmute(objc_msgSend as unsafe extern "C" fn());
        let class = objc_getClass(c"NSProcessInfo".as_ptr());
        let info = object(class, sel_registerName(c"processInfo".as_ptr()));
        let result =
            (!info.is_null()).then(|| integer(info, sel_registerName(c"thermalState".as_ptr())));
        objc_autoreleasePoolPop(pool);
        result
    }
}

fn thermal_state(value: Option<isize>) -> Option<&'static str> {
    match value? {
        0 => Some("nominal"),
        1 => Some("fair"),
        2 => Some("serious"),
        3 => Some("critical"),
        _ => None,
    }
}

unsafe extern "C" {
    fn notify_register_check(name: *const libc::c_char, token: *mut i32) -> u32;
    fn notify_get_state(token: i32, state: *mut u64) -> u32;
    fn notify_cancel(token: i32) -> u32;
}

pub struct ThermalPressure(Option<i32>);

impl ThermalPressure {
    pub fn register() -> Self {
        let mut token = 0;
        let status = unsafe {
            notify_register_check(
                c"com.apple.system.thermalpressurelevel".as_ptr(),
                &mut token,
            )
        };
        Self((status == 0).then_some(token))
    }

    pub fn level(&self) -> Option<u64> {
        let mut state = 0;
        let status = unsafe { notify_get_state(self.0?, &mut state) };
        (status == 0).then_some(state)
    }
}

impl Drop for ThermalPressure {
    fn drop(&mut self) {
        if let Some(token) = self.0 {
            unsafe { notify_cancel(token) };
        }
    }
}

#[derive(Clone, Copy, Serialize)]
pub struct SwapUsage {
    total_bytes: u64,
    available_bytes: u64,
    pub used_bytes: u64,
    page_size_bytes: u32,
    encrypted: bool,
}

#[derive(Serialize)]
pub struct State {
    pub load_average: Option<[f64; 3]>,
    pub thermal_state: Option<&'static str>,
    #[serde(skip)]
    pub thermal_state_value: Option<isize>,
    pub memory_pressure: Option<&'static str>,
    pub swap: Option<SwapUsage>,
}

impl State {
    pub fn read() -> Self {
        let mut load = [0.0; 3];
        let load_average = (unsafe { libc::getloadavg(load.as_mut_ptr(), 3) } == 3).then_some(load);
        let memory_pressure = match sysctl_value::<u32>(c"kern.memorystatus_vm_pressure_level") {
            Some(1) => Some("normal"),
            Some(2) => Some("warning"),
            Some(4) => Some("critical"),
            _ => None,
        };
        let swap = sysctl_value::<libc::xsw_usage>(c"vm.swapusage").map(|swap| SwapUsage {
            total_bytes: swap.xsu_total,
            available_bytes: swap.xsu_avail,
            used_bytes: swap.xsu_used,
            page_size_bytes: swap.xsu_pagesize,
            encrypted: swap.xsu_encrypted != 0,
        });
        let thermal_state_value = thermal_state_value();
        Self {
            load_average,
            thermal_state: thermal_state(thermal_state_value),
            thermal_state_value,
            memory_pressure,
            swap,
        }
    }
}

pub fn percent(cpu_ns: u64, elapsed_ns: u64) -> Option<f64> {
    (elapsed_ns != 0).then(|| cpu_ns as f64 * 100.0 / elapsed_ns as f64)
}

pub fn process_cpu_ns() -> u64 {
    unsafe { clock_gettime_nsec_np(libc::CLOCK_PROCESS_CPUTIME_ID) }
}

pub fn thread_cpu_ns() -> u64 {
    unsafe { clock_gettime_nsec_np(libc::CLOCK_THREAD_CPUTIME_ID) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn host_ticks_wrap_per_core() {
        let previous = CpuSnapshot(vec![[u32::MAX, 10, 10, 10], [0, 10, 10, 10]]);
        let current = CpuSnapshot(vec![[0, 11, 14, 10], [1, 11, 14, 10]]);
        let delta = current.delta(&previous).unwrap();
        assert_eq!(
            (delta.user, delta.system, delta.idle, delta.nice),
            (2, 2, 8, 0)
        );
    }
}
