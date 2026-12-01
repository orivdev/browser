use std::ffi::{CStr, c_void};
use std::ptr;

pub type Ref = *const c_void;
pub const UTF8: u32 = 0x0800_0100;
const SINT32: isize = 3;
pub const SINT64: isize = 4;
const FLOAT64: isize = 6;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(value: Ref);
    fn CFStringCreateWithCString(allocator: Ref, string: *const libc::c_char, encoding: u32)
    -> Ref;
    pub fn CFDictionaryCreate(
        allocator: Ref,
        keys: *const Ref,
        values: *const Ref,
        count: isize,
        key_callbacks: Ref,
        value_callbacks: Ref,
    ) -> Ref;
    pub fn CFDictionaryGetValue(dictionary: Ref, key: Ref) -> Ref;
    pub fn CFArrayGetCount(array: Ref) -> isize;
    pub fn CFArrayGetValueAtIndex(array: Ref, index: isize) -> Ref;
    pub fn CFGetTypeID(value: Ref) -> usize;
    pub fn CFNumberGetTypeID() -> usize;
    pub fn CFNumberGetValue(number: Ref, kind: isize, value: *mut c_void) -> u8;
    pub fn CFStringGetCString(
        value: Ref,
        buffer: *mut libc::c_char,
        size: isize,
        encoding: u32,
    ) -> u8;
    pub fn CFStringGetTypeID() -> usize;
    fn CFStringGetLength(string: Ref) -> isize;
    fn CFStringGetMaximumSizeForEncoding(length: isize, encoding: u32) -> isize;
    pub fn CFArrayGetTypeID() -> usize;
    pub fn CFDictionaryGetTypeID() -> usize;
    fn CFBooleanGetTypeID() -> usize;
    fn CFBooleanGetValue(boolean: Ref) -> u8;
    pub static kCFBooleanTrue: Ref;
    pub static kCFTypeDictionaryKeyCallBacks: u8;
}

pub struct Owned(Ref);

impl Owned {
    /// Takes ownership of a non-null Core Foundation Create/Copy result.
    pub unsafe fn new(value: Ref) -> Option<Self> {
        (!value.is_null()).then_some(()).map(|()| Self(value))
    }

    pub fn string(value: &CStr) -> Option<Self> {
        unsafe {
            Self::new(CFStringCreateWithCString(
                ptr::null(),
                value.as_ptr(),
                0x0800_0100,
            ))
        }
    }

    pub fn raw(&self) -> Ref {
        self.0
    }
}

impl Drop for Owned {
    fn drop(&mut self) {
        unsafe { CFRelease(self.0) };
    }
}

pub unsafe fn integer(value: Ref) -> Option<i32> {
    let mut result = 0i32;
    unsafe {
        (!value.is_null()
            && CFGetTypeID(value) == CFNumberGetTypeID()
            && CFNumberGetValue(value, SINT32, (&mut result as *mut i32).cast()) != 0)
            .then_some(result)
    }
}

pub unsafe fn boolean(value: Ref) -> Option<bool> {
    unsafe {
        (!value.is_null() && CFGetTypeID(value) == CFBooleanGetTypeID())
            .then(|| CFBooleanGetValue(value) != 0)
    }
}

pub unsafe fn float(value: Ref) -> Option<f64> {
    let mut result = 0.0f64;
    unsafe {
        (!value.is_null()
            && CFGetTypeID(value) == CFNumberGetTypeID()
            && CFNumberGetValue(value, FLOAT64, (&mut result as *mut f64).cast()) != 0)
            .then_some(result)
    }
}

pub unsafe fn text(value: Ref) -> Option<String> {
    unsafe {
        if value.is_null() || CFGetTypeID(value) != CFStringGetTypeID() {
            return None;
        }
        let size = CFStringGetMaximumSizeForEncoding(CFStringGetLength(value), UTF8);
        let mut bytes = vec![0; usize::try_from(size).ok()?.checked_add(1)?];
        if CFStringGetCString(value, bytes.as_mut_ptr().cast(), bytes.len() as isize, UTF8) == 0 {
            return None;
        }
        Some(
            CStr::from_bytes_until_nul(&bytes)
                .ok()?
                .to_string_lossy()
                .into_owned(),
        )
    }
}
