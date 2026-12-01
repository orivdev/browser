use crate::cf::{self, Owned, Ref};
use clap::{ArgGroup, Args};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::PathBuf;
use std::ptr;

#[derive(Args)]
#[command(group(ArgGroup::new("action").required(true).args(["list", "set", "restore"])))]
pub struct Options {
    #[arg(long)]
    list: bool,
    #[arg(long, value_name = "WIDTHxHEIGHT@HZ", requires = "state", value_parser = parse_mode)]
    set: Option<RequestedMode>,
    #[arg(long, requires = "state")]
    restore: bool,
    #[arg(long, requires = "action", conflicts_with = "list")]
    state: Option<PathBuf>,
}

#[derive(Clone, Serialize)]
pub struct RequestedMode {
    width: usize,
    height: usize,
    hz: f64,
}

pub fn parse_mode(value: &str) -> Result<RequestedMode, String> {
    let parse = || -> Option<RequestedMode> {
        let (size, hz) = value.split_once('@')?;
        let (width, height) = size.split_once('x')?;
        let mode = RequestedMode {
            width: width.parse().ok()?,
            height: height.parse().ok()?,
            hz: hz.parse().ok()?,
        };
        (mode.width > 0 && mode.height > 0 && mode.hz.is_finite() && mode.hz > 0.0).then_some(mode)
    };
    parse().ok_or_else(|| {
        "expected positive point dimensions and refresh rate (WIDTHxHEIGHT@HZ)".into()
    })
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGGetOnlineDisplayList(max: u32, displays: *mut u32, count: *mut u32) -> i32;
    fn CGMainDisplayID() -> u32;
    fn CGDisplayCopyDisplayMode(display: u32) -> Ref;
    fn CGDisplayCopyAllDisplayModes(display: u32, options: Ref) -> Ref;
    fn CGDisplaySetDisplayMode(display: u32, mode: Ref, options: Ref) -> i32;
    fn CGBeginDisplayConfiguration(config: *mut Ref) -> i32;
    fn CGConfigureDisplayWithDisplayMode(config: Ref, display: u32, mode: Ref, options: Ref)
    -> i32;
    fn CGCancelDisplayConfiguration(config: Ref) -> i32;
    fn CGCompleteDisplayConfiguration(config: Ref, scope: u32) -> i32;
    fn CGDisplayModeGetWidth(mode: Ref) -> usize;
    fn CGDisplayModeGetHeight(mode: Ref) -> usize;
    fn CGDisplayModeGetPixelWidth(mode: Ref) -> usize;
    fn CGDisplayModeGetPixelHeight(mode: Ref) -> usize;
    fn CGDisplayModeGetRefreshRate(mode: Ref) -> f64;
    fn CGDisplayModeGetIODisplayModeID(mode: Ref) -> i32;
    fn CGDisplayModeGetIOFlags(mode: Ref) -> u32;
    fn CGDisplayModeIsUsableForDesktopGUI(mode: Ref) -> bool;
    fn CGDisplayIsBuiltin(display: u32) -> u32;
    fn CGDisplayIsAsleep(display: u32) -> u32;
    fn CGSessionCopyCurrentDictionary() -> Ref;
    static kCGDisplayShowDuplicateLowResolutionModes: Ref;
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct Mode {
    mode_id: i32,
    width_points: usize,
    height_points: usize,
    width_pixels: usize,
    height_pixels: usize,
    scale: f64,
    refresh_hz: Option<f64>,
    variable_refresh: Option<bool>,
    is_default: bool,
    is_native: bool,
    usable_for_desktop: bool,
    io_flags: u32,
}

impl Mode {
    unsafe fn read(raw: Ref, builtin: bool) -> Self {
        unsafe {
            let width_points = CGDisplayModeGetWidth(raw);
            let width_pixels = CGDisplayModeGetPixelWidth(raw);
            let refresh = CGDisplayModeGetRefreshRate(raw);
            let io_flags = CGDisplayModeGetIOFlags(raw);
            Self {
                mode_id: CGDisplayModeGetIODisplayModeID(raw),
                width_points,
                height_points: CGDisplayModeGetHeight(raw),
                width_pixels,
                height_pixels: CGDisplayModeGetPixelHeight(raw),
                scale: width_pixels as f64 / width_points as f64,
                refresh_hz: (refresh > 0.0).then_some(refresh),
                // On built-in ProMotion displays Quartz can expose the 120 Hz ceiling.
                variable_refresh: (refresh > 0.0).then_some(builtin && refresh >= 120.0),
                is_default: io_flags & 0x0000_0004 != 0,
                is_native: io_flags & 0x0200_0000 != 0,
                usable_for_desktop: CGDisplayModeIsUsableForDesktopGUI(raw),
                io_flags,
            }
        }
    }

    fn same_mode(&self, other: &Self) -> bool {
        self.mode_id == other.mode_id
            && self.width_points == other.width_points
            && self.height_points == other.height_points
            && self.width_pixels == other.width_pixels
            && self.height_pixels == other.height_pixels
            && self.refresh_hz == other.refresh_hz
    }

    fn matches_request(&self, requested: &RequestedMode) -> bool {
        self.width_points == requested.width
            && self.height_points == requested.height
            // Above 100 Hz selects the built-in ProMotion (variable) mode.
            && self.variable_refresh == Some(requested.hz > 100.0)
            && self.refresh_hz.is_some_and(|hz| (hz - requested.hz).abs() < 0.01)
    }
}

#[derive(Serialize)]
pub struct Display {
    id: u32,
    builtin: bool,
    main: bool,
    #[serde(flatten)]
    mode: Mode,
}

impl Display {
    fn read(id: u32) -> io::Result<Self> {
        let raw = unsafe { Owned::new(CGDisplayCopyDisplayMode(id)) }
            .ok_or_else(|| io::Error::other(format!("no current mode for display {id}")))?;
        let builtin = unsafe { CGDisplayIsBuiltin(id) != 0 };
        Ok(Self {
            id,
            builtin,
            main: id == unsafe { CGMainDisplayID() },
            mode: unsafe { Mode::read(raw.raw(), builtin) },
        })
    }

    pub fn matches_main_mode(&self, requested: &RequestedMode) -> bool {
        self.main && self.mode.matches_request(requested)
    }
}

pub fn online_display_ids() -> io::Result<Vec<u32>> {
    let mut count = 0;
    cg_result(unsafe { CGGetOnlineDisplayList(0, ptr::null_mut(), &mut count) })?;
    let mut ids = vec![0; count as usize];
    cg_result(unsafe { CGGetOnlineDisplayList(count, ids.as_mut_ptr(), &mut count) })?;
    if count == 0 {
        return Err(io::Error::other("no online displays"));
    }
    ids.truncate(count as usize);
    Ok(ids)
}

pub fn online_displays() -> io::Result<Vec<Display>> {
    online_display_ids()?
        .into_iter()
        .map(Display::read)
        .collect()
}

#[derive(Serialize)]
pub struct Session {
    on_console: Option<bool>,
    screen_locked: Option<bool>,
    main_display_asleep: Option<bool>,
}

impl Session {
    pub fn read() -> Self {
        let dictionary = unsafe { Owned::new(CGSessionCopyCurrentDictionary()) };
        let flag = |key, absent| {
            let key = Owned::string(key)?;
            let value = unsafe { cf::CFDictionaryGetValue(dictionary.as_ref()?.raw(), key.raw()) };
            if value.is_null() {
                absent
            } else {
                unsafe { cf::boolean(value) }
            }
        };
        let main = unsafe { CGMainDisplayID() };
        Self {
            on_console: flag(c"kCGSSessionOnConsoleKey", None),
            screen_locked: flag(c"CGSSessionScreenIsLocked", Some(false)),
            main_display_asleep: (main != 0).then(|| unsafe { CGDisplayIsAsleep(main) != 0 }),
        }
    }

    pub fn passes(&self) -> bool {
        self.on_console == Some(true)
            && self.screen_locked == Some(false)
            && self.main_display_asleep == Some(false)
    }
}

fn all_modes(display: u32) -> io::Result<Owned> {
    unsafe {
        // The constant key and boolean outlive the temporary options dictionary.
        let options = Owned::new(cf::CFDictionaryCreate(
            ptr::null(),
            &kCGDisplayShowDuplicateLowResolutionModes,
            &cf::kCFBooleanTrue,
            1,
            (&raw const cf::kCFTypeDictionaryKeyCallBacks).cast(),
            ptr::null(),
        ))
        .ok_or_else(|| io::Error::other("could not create display options"))?;
        Owned::new(CGDisplayCopyAllDisplayModes(display, options.raw())).ok_or_else(|| {
            io::Error::other(format!("could not enumerate modes for display {display}"))
        })
    }
}

pub fn cg_result(status: i32) -> io::Result<()> {
    if status == 0 {
        Ok(())
    } else {
        Err(io::Error::other(format!("Core Graphics error {status}")))
    }
}

fn apply_mode(display: u32, mode: Ref) -> io::Result<()> {
    // The direct set is scoped to this process. Commit the same mode for the
    // login session so the harness can use it after the command exits.
    const CONFIGURE_FOR_SESSION: u32 = 1;
    let mut config = ptr::null();
    unsafe {
        cg_result(CGDisplaySetDisplayMode(display, mode, ptr::null()))?;
        cg_result(CGBeginDisplayConfiguration(&mut config))?;
        let status = CGConfigureDisplayWithDisplayMode(config, display, mode, ptr::null());
        if status != 0 {
            CGCancelDisplayConfiguration(config);
            return cg_result(status);
        }
        cg_result(CGCompleteDisplayConfiguration(
            config,
            CONFIGURE_FOR_SESSION,
        ))
    }
}

#[derive(Deserialize, Serialize)]
struct SavedMode {
    display_id: u32,
    mode: Mode,
}

pub fn run(options: Options) -> io::Result<()> {
    let id = unsafe { CGMainDisplayID() };
    let current = Display::read(id)?;
    let modes = all_modes(id)?;
    let modes_with_refs = (0..unsafe { cf::CFArrayGetCount(modes.raw()) }).map(|index| unsafe {
        let raw = cf::CFArrayGetValueAtIndex(modes.raw(), index);
        (Mode::read(raw, current.builtin), raw)
    });
    if options.list {
        let list: Vec<_> = modes_with_refs.map(|(mode, _)| mode).collect();
        println!(
            "{}",
            serde_json::to_string_pretty(&json!({
                "display_id": id, "builtin": current.builtin, "current_mode": current.mode, "modes": list,
            }))?
        );
        return Ok(());
    }
    let state = options.state.unwrap(); // clap requires it for both actions.
    let (target, raw) = if let Some(requested) = options.set {
        let selected = modes_with_refs
            .filter(|(mode, _)| mode.usable_for_desktop && mode.matches_request(&requested))
            .max_by_key(|(mode, _)| {
                (
                    mode.width_pixels,
                    mode.height_pixels,
                    current.mode.same_mode(mode),
                )
            })
            .ok_or_else(|| io::Error::other("no matching display mode"))?;
        let previous = serde_json::to_vec_pretty(&SavedMode {
            display_id: id,
            mode: current.mode.clone(),
        })?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&state)?;
        file.write_all(&previous)?;
        file.sync_all()?;
        selected
    } else {
        let saved: SavedMode = serde_json::from_slice(&fs::read(state)?)?;
        if saved.display_id != id {
            return Err(io::Error::other(
                "saved display is no longer the main display",
            ));
        }
        modes_with_refs
            .into_iter()
            .find(|(mode, _)| mode.same_mode(&saved.mode))
            .ok_or_else(|| io::Error::other("saved mode is no longer available"))?
    };
    apply_mode(id, raw)?;
    let actual = Display::read(id)?.mode;
    if !actual.same_mode(&target) {
        return Err(io::Error::other(format!(
            "display verification failed: expected {target:?}, read {actual:?}"
        )));
    }
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "display_id": id, "previous_mode": current.mode, "current_mode": actual, "verified": true,
        }))?
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_fixed_and_promotion_modes_on_the_main_display() {
        let mut display = Display {
            id: 1,
            builtin: true,
            main: true,
            mode: Mode {
                mode_id: 1,
                width_points: 1512,
                height_points: 982,
                width_pixels: 3024,
                height_pixels: 1964,
                scale: 2.0,
                refresh_hz: Some(59.999),
                variable_refresh: Some(false),
                is_default: false,
                is_native: false,
                usable_for_desktop: true,
                io_flags: 0,
            },
        };
        let fixed = parse_mode("1512x982@60").unwrap();
        let promotion = parse_mode("1512x982@120").unwrap();
        assert!(display.matches_main_mode(&fixed));
        assert!(!display.matches_main_mode(&parse_mode("1800x1169@60").unwrap()));
        assert!(!display.matches_main_mode(&promotion));
        display.mode.refresh_hz = Some(120.0);
        assert!(!display.matches_main_mode(&promotion));
        display.mode.variable_refresh = Some(true);
        assert!(display.matches_main_mode(&promotion));
        display.main = false;
        assert!(!display.matches_main_mode(&promotion));
    }
}
