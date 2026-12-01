use crate::cf::{
    CFArrayGetCount, CFArrayGetTypeID, CFArrayGetValueAtIndex, CFDictionaryGetTypeID,
    CFDictionaryGetValue, CFGetTypeID, CFNumberGetTypeID, CFNumberGetValue, CFStringGetCString,
    CFStringGetTypeID, Owned, Ref, SINT64, UTF8,
};
use crate::process::Pid;
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::{CStr, c_char};
use std::ptr;

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOServiceMatching(name: *const c_char) -> Ref;
    fn IOServiceGetMatchingServices(main_port: u32, matching: Ref, iterator: *mut u32) -> i32;
    fn IOIteratorNext(iterator: u32) -> u32;
    fn IOObjectRelease(object: u32) -> i32;
    fn IORegistryEntryGetChildIterator(entry: u32, plane: *const c_char, iterator: *mut u32)
    -> i32;
    fn IORegistryEntryCreateCFProperty(entry: u32, key: Ref, allocator: Ref, options: u32) -> Ref;
    fn IORegistryEntryGetRegistryEntryID(entry: u32, id: *mut u64) -> i32;
}

struct IoObject(u32);

impl IoObject {
    fn from_owned(raw: u32) -> Option<Self> {
        if raw == 0 { None } else { Some(Self(raw)) }
    }

    fn property(&self, key: &Owned) -> Option<Owned> {
        unsafe {
            Owned::new(IORegistryEntryCreateCFProperty(
                self.0,
                key.raw(),
                ptr::null(),
                0,
            ))
        }
    }

    fn registry_id(&self) -> Option<u64> {
        let mut id = 0;
        (unsafe { IORegistryEntryGetRegistryEntryID(self.0, &mut id) } == 0).then_some(id)
    }

    fn children(&self) -> Option<IoIterator> {
        let mut iterator = 0;
        (unsafe { IORegistryEntryGetChildIterator(self.0, c"IOService".as_ptr(), &mut iterator) }
            == 0)
            .then(|| Self::from_owned(iterator).map(IoIterator))
            .flatten()
    }
}

impl Drop for IoObject {
    fn drop(&mut self) {
        unsafe { IOObjectRelease(self.0) };
    }
}

struct IoIterator(IoObject);

impl Iterator for IoIterator {
    type Item = IoObject;

    fn next(&mut self) -> Option<Self::Item> {
        IoObject::from_owned(unsafe { IOIteratorNext(self.0.0) })
    }
}

pub type ClientTimes = BTreeMap<u64, u64>;

pub struct Registry {
    creator_key: Owned,
    usage_key: Owned,
    time_key: Owned,
    creators: BTreeMap<u64, Pid>,
}

fn creator_pid(value: &str) -> Option<Pid> {
    let pid = value
        .strip_prefix("pid ")?
        .split_once(',')?
        .0
        .trim()
        .parse()
        .ok()?;
    (pid > 0).then_some(pid)
}

impl Registry {
    pub fn new() -> Self {
        Self {
            creator_key: Owned::string(c"IOUserClientCreator").expect("CFString allocation failed"),
            usage_key: Owned::string(c"AppUsage").expect("CFString allocation failed"),
            time_key: Owned::string(c"accumulatedGPUTime").expect("CFString allocation failed"),
            creators: BTreeMap::new(),
        }
    }

    fn creator(&self, entry: &IoObject) -> Option<Pid> {
        let value = entry.property(&self.creator_key)?;
        let mut storage = [0; 256];
        unsafe {
            if CFGetTypeID(value.raw()) != CFStringGetTypeID()
                || CFStringGetCString(
                    value.raw(),
                    storage.as_mut_ptr(),
                    storage.len() as isize,
                    UTF8,
                ) == 0
            {
                return None;
            }
            creator_pid(CStr::from_ptr(storage.as_ptr()).to_str().ok()?)
        }
    }

    fn accumulated_ns(&self, entry: &IoObject) -> Option<u64> {
        let value = entry.property(&self.usage_key)?;
        // AppUsage is an array of dictionaries; a client can publish multiple APIs.
        unsafe {
            if CFGetTypeID(value.raw()) != CFArrayGetTypeID() {
                return None;
            }
            let mut sum = 0u64;
            for index in 0..CFArrayGetCount(value.raw()) {
                let row = CFArrayGetValueAtIndex(value.raw(), index);
                if CFGetTypeID(row) != CFDictionaryGetTypeID() {
                    return None;
                }
                let number = CFDictionaryGetValue(row, self.time_key.raw());
                let mut time = 0i64;
                if number.is_null()
                    || CFGetTypeID(number) != CFNumberGetTypeID()
                    || CFNumberGetValue(number, SINT64, (&mut time as *mut i64).cast()) == 0
                    || time < 0
                {
                    return None;
                }
                sum = sum.saturating_add(time as u64);
            }
            Some(sum)
        }
    }

    pub fn read(&mut self, wanted: &BTreeSet<Pid>) -> Option<BTreeMap<Pid, ClientTimes>> {
        if wanted.is_empty() {
            return Some(BTreeMap::new());
        }
        let mut iterator = 0;
        unsafe {
            let matching = IOServiceMatching(c"IOAccelerator".as_ptr());
            if matching.is_null() || IOServiceGetMatchingServices(0, matching, &mut iterator) != 0 {
                return None;
            }
        }
        let accelerators = IoIterator(IoObject::from_owned(iterator)?);
        let mut found = false;
        let mut rows = BTreeMap::new();
        let mut creators = BTreeMap::new();
        for accelerator in accelerators {
            found = true;
            self.read_children(&accelerator, wanted, &mut rows, &mut creators, 2)?;
        }
        self.creators = creators;
        found.then_some(rows)
    }

    fn read_children(
        &self,
        parent: &IoObject,
        wanted: &BTreeSet<Pid>,
        rows: &mut BTreeMap<Pid, ClientTimes>,
        creators: &mut BTreeMap<u64, Pid>,
        depth: u8,
    ) -> Option<()> {
        for entry in parent.children()? {
            let entry_id = entry.registry_id();
            let owner = entry_id
                .and_then(|id| self.creators.get(&id).copied())
                .or_else(|| self.creator(&entry));
            if let (Some(id), Some(pid)) = (entry_id, owner) {
                // The creator is fixed for the lifetime of a registry entry ID.
                creators.insert(id, pid);
                if wanted.contains(&pid)
                    && let Some(time) = self.accumulated_ns(&entry)
                {
                    rows.entry(pid).or_default().insert(id, time);
                }
            } else if depth > 1 {
                self.read_children(&entry, wanted, rows, creators, depth - 1)?;
            }
        }
        Some(())
    }
}

#[derive(Default)]
pub struct GpuTotals {
    seen: ClientTimes,
    total: u64,
    available: bool,
}

impl GpuTotals {
    pub fn update(&mut self, clients: Option<&ClientTimes>) -> (Option<u64>, Option<u64>) {
        let Some(clients) = clients else {
            self.available = false;
            return (None, None);
        };
        let before = self.total;
        for (&id, &current) in clients {
            let previous = self.seen.insert(id, current).unwrap_or(0);
            self.total = self.total.saturating_add(current.saturating_sub(previous));
        }
        let delta = self.available.then_some(self.total - before);
        self.available = true;
        (Some(self.total), delta)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_io_user_client_creator() {
        assert_eq!(creator_pid("pid 460, WindowServer"), Some(460));
        assert_eq!(creator_pid("pid 1, name, with commas"), Some(1));
        assert_eq!(creator_pid("pid 0, invalid"), None);
        assert_eq!(creator_pid("pid 5"), None);
    }

    #[test]
    fn adds_clients_and_retains_closed_clients() {
        let mut totals = GpuTotals::default();
        assert_eq!(
            totals.update(Some(&[(1, 50), (2, 20)].into())),
            (Some(70), None)
        );
        assert_eq!(totals.update(Some(&[(2, 25)].into())), (Some(75), Some(5)));
        assert_eq!(totals.update(None), (None, None));
        assert_eq!(
            totals.update(Some(&[(2, 30), (3, 9)].into())),
            (Some(89), None)
        );
    }
}
