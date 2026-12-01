use crate::cf::{self, Owned, Ref};
use crate::display;
use crate::process::Pid;
use clap::Args;
use serde::Serialize;
use serde_json::json;
use std::ffi::c_void;
use std::io;
use std::time::{Duration, Instant};

#[derive(Args)]
pub struct Options {
    #[arg(long, value_parser = clap::value_parser!(i32).range(1..))]
    pid: Pid,
    /// Fail if an overlapping Notification Center container can't be checked.
    #[arg(long)]
    strict_notifications: bool,
}

#[link(name = "AppKit", kind = "framework")]
#[link(name = "objc")]
unsafe extern "C" {
    fn objc_getClass(name: *const libc::c_char) -> *mut c_void;
    fn sel_registerName(name: *const libc::c_char) -> *mut c_void;
    fn objc_autoreleasePoolPush() -> *mut c_void;
    fn objc_autoreleasePoolPop(pool: *mut c_void);
    fn objc_msgSend();
}

fn frontmost_pid() -> Option<Pid> {
    unsafe {
        let pool = objc_autoreleasePoolPush();
        let object: unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void =
            std::mem::transmute(objc_msgSend as unsafe extern "C" fn());
        let pid: unsafe extern "C" fn(*mut c_void, *mut c_void) -> Pid =
            std::mem::transmute(objc_msgSend as unsafe extern "C" fn());
        let class = objc_getClass(c"NSWorkspace".as_ptr());
        let workspace = object(class, sel_registerName(c"sharedWorkspace".as_ptr()));
        let app = object(
            workspace,
            sel_registerName(c"frontmostApplication".as_ptr()),
        );
        let result = pid(app, sel_registerName(c"processIdentifier".as_ptr()));
        objc_autoreleasePoolPop(pool);
        (result > 0).then_some(result)
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
struct Bounds {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl Bounds {
    fn intersects(&self, other: &Self) -> bool {
        self.x < other.x + other.width
            && other.x < self.x + self.width
            && self.y < other.y + other.height
            && other.y < self.y + self.height
    }

    fn matches_display(&self, display: &Self) -> bool {
        // Allow one point of rounding between window and display geometry.
        (self.x - display.x).abs() <= 1.0
            && (self.y - display.y).abs() <= 1.0
            && (self.width - display.width).abs() <= 1.0
            && (self.height - display.height).abs() <= 1.0
    }
}

const CURSOR_WINDOW_LEVEL: i32 = 2_147_483_630;
const NOTIFICATION_CENTER: &str = "Notification Center";

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGDisplayBounds(display: u32) -> Bounds;
    fn CGWindowListCopyWindowInfo(options: u32, relative_to: u32) -> Ref;
    fn CGWindowListCreateImage(
        bounds: Bounds,
        options: u32,
        window: u32,
        image_options: u32,
    ) -> Ref;
    fn CGImageGetWidth(image: Ref) -> usize;
    fn CGImageGetHeight(image: Ref) -> usize;
    fn CGImageGetBitsPerComponent(image: Ref) -> usize;
    fn CGImageGetBitsPerPixel(image: Ref) -> usize;
    fn CGImageGetBytesPerRow(image: Ref) -> usize;
    fn CGImageGetBitmapInfo(image: Ref) -> u32;
    fn CGImageGetDataProvider(image: Ref) -> Ref;
    fn CGDataProviderCopyData(provider: Ref) -> Ref;
    fn CGRectMakeWithDictionaryRepresentation(dictionary: Ref, rect: *mut Bounds) -> bool;
    static CGRectNull: Bounds;
    static kCGWindowNumber: Ref;
    static kCGWindowOwnerName: Ref;
    static kCGWindowOwnerPID: Ref;
    static kCGWindowLayer: Ref;
    static kCGWindowAlpha: Ref;
    static kCGWindowBounds: Ref;
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFDataGetLength(data: Ref) -> isize;
    fn CFDataGetBytePtr(data: Ref) -> *const u8;
}

#[derive(Serialize)]
struct Window {
    #[serde(skip)]
    id: u32,
    owner_name: Option<String>,
    pid: Pid,
    layer: i32,
    alpha: f64,
    #[serde(skip)]
    bounds: Bounds,
}

impl Window {
    unsafe fn read(dictionary: Ref) -> Option<Self> {
        unsafe {
            let get = |key| cf::CFDictionaryGetValue(dictionary, key);
            let pid = cf::integer(get(kCGWindowOwnerPID))?;
            let layer = cf::integer(get(kCGWindowLayer))?;
            let alpha = cf::float(get(kCGWindowAlpha))?;
            let raw_bounds = get(kCGWindowBounds);
            let mut bounds = Bounds::default();
            if raw_bounds.is_null()
                || !CGRectMakeWithDictionaryRepresentation(raw_bounds, &mut bounds)
                || bounds.width <= 0.0
                || bounds.height <= 0.0
            {
                return None;
            }
            Some(Self {
                id: cf::integer(get(kCGWindowNumber))? as u32,
                owner_name: cf::text(get(kCGWindowOwnerName)),
                pid,
                layer,
                alpha,
                bounds,
            })
        }
    }
}

#[derive(Debug, PartialEq)]
enum NotificationImage {
    Unavailable,
    Clear,
    Visible(Bounds),
}

fn capture_notification(window: &Window) -> NotificationImage {
    const INCLUDING_WINDOW: u32 = 1 << 3;
    const IGNORE_FRAMING: u32 = 1;
    const NOMINAL_RESOLUTION: u32 = 1 << 4;
    let image = unsafe {
        Owned::new(CGWindowListCreateImage(
            CGRectNull,
            INCLUDING_WINDOW,
            window.id,
            IGNORE_FRAMING | NOMINAL_RESOLUTION,
        ))
    };
    image
        .and_then(|image| notification_pixels(&image, window.bounds))
        .unwrap_or(NotificationImage::Unavailable)
}

fn notification_pixels(image: &Owned, bounds: Bounds) -> Option<NotificationImage> {
    let image = image.raw();
    unsafe {
        if CGImageGetBitsPerPixel(image) != 32 || CGImageGetBitsPerComponent(image) != 8 {
            return None;
        }
        let info = CGImageGetBitmapInfo(image);
        let alpha_offset = match info & 0x1f {
            1 | 3 => 3, // Premultiplied or straight alpha last.
            2 | 4 => 0, // Premultiplied or straight alpha first.
            _ => return None,
        };
        let alpha_offset = match info & 0x7000 {
            0 | 0x4000 => alpha_offset, // Default or 32-bit big-endian.
            0x2000 => 3 - alpha_offset, // 32-bit little-endian reverses byte order.
            _ => return None,
        };
        let provider = CGImageGetDataProvider(image);
        if provider.is_null() {
            return None;
        }
        let data = Owned::new(CGDataProviderCopyData(provider))?;
        let bytes = CFDataGetBytePtr(data.raw());
        let len = usize::try_from(CFDataGetLength(data.raw())).ok()?;
        if bytes.is_null() {
            return None;
        }
        alpha_bounds(
            std::slice::from_raw_parts(bytes, len),
            (CGImageGetWidth(image), CGImageGetHeight(image)),
            CGImageGetBytesPerRow(image),
            alpha_offset,
            bounds,
        )
    }
}

fn alpha_bounds(
    pixels: &[u8],
    (width, height): (usize, usize),
    stride: usize,
    alpha_offset: usize,
    window: Bounds,
) -> Option<NotificationImage> {
    let row_bytes = width.checked_mul(4)?;
    if width == 0 || height == 0 || row_bytes > stride || alpha_offset >= 4 {
        return None;
    }
    let last_row = (height - 1).checked_mul(stride)?;
    let rows = pixels.get(..last_row.checked_add(row_bytes)?)?;
    let (mut left, mut top, mut right, mut bottom) = (width, height, 0, 0);
    let mut has_alpha = false;
    for (y, row) in rows.chunks(stride).enumerate() {
        let (row_pixels, _) = row[..row_bytes].as_chunks::<4>();
        for (x, pixel) in row_pixels.iter().enumerate() {
            let alpha = pixel[alpha_offset];
            has_alpha |= alpha != 0;
            if alpha > 16 {
                left = left.min(x);
                top = top.min(y);
                right = right.max(x + 1);
                bottom = y + 1;
            }
        }
    }
    if !has_alpha {
        // Quartz can return transparent black when a window can't be read.
        return Some(NotificationImage::Unavailable);
    }
    if right == 0 {
        return Some(NotificationImage::Clear);
    }
    let point_width = window.width / width as f64;
    let point_height = window.height / height as f64;
    Some(NotificationImage::Visible(Bounds {
        x: window.x + left as f64 * point_width,
        y: window.y + top as f64 * point_height,
        width: (right - left) as f64 * point_width,
        height: (bottom - top) as f64 * point_height,
    }))
}

#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Kind {
    Notification,
    Menu,
    Window,
}

#[derive(Serialize)]
struct Occluder<'a> {
    #[serde(flatten)]
    window: &'a Window,
    bounds: Bounds,
    kind: Kind,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum NotificationCheck {
    #[default]
    NotNeeded,
    Checked,
    Unavailable,
}

#[derive(Default)]
struct Occlusion<'a> {
    windows: Vec<Occluder<'a>>,
    notification_check: NotificationCheck,
    notification_check_time: Duration,
}

fn filter_occluders<'a>(
    stack_above: &'a [Window],
    target: &Window,
    displays: &[Bounds],
    mut capture: impl FnMut(&Window) -> NotificationImage,
) -> Occlusion<'a> {
    let mut result = Occlusion::default();
    for window in stack_above {
        let owner = window.owner_name.as_deref();
        let mut bounds = window.bounds;
        if window.pid == target.pid
            || !(0..CURSOR_WINDOW_LEVEL).contains(&window.layer)
            || window.alpha <= 0.0
            || matches!(owner, Some("Window Server" | "WindowServer"))
            || !bounds.intersects(&target.bounds)
        {
            continue;
        }
        let kind = if owner == Some(NOTIFICATION_CENTER) {
            if displays
                .iter()
                .any(|display| bounds.matches_display(display))
            {
                let start = Instant::now();
                let image = capture(window);
                result.notification_check_time += start.elapsed();
                if result.notification_check == NotificationCheck::NotNeeded {
                    result.notification_check = NotificationCheck::Checked;
                }
                match image {
                    NotificationImage::Unavailable => {
                        result.notification_check = NotificationCheck::Unavailable;
                        continue;
                    }
                    NotificationImage::Visible(visible) if visible.intersects(&target.bounds) => {
                        bounds = visible;
                    }
                    _ => continue,
                }
            }
            Kind::Notification
        } else if matches!(window.layer, 24 | 25 | 101) {
            // Main menu, status menu, and popup menu levels.
            Kind::Menu
        } else {
            Kind::Window
        };
        result.windows.push(Occluder {
            window,
            kind,
            bounds,
        });
    }
    result
}

pub fn run(options: Options) -> io::Result<bool> {
    let focused_pid = frontmost_pid();
    // Quartz returns the on-screen list in front-to-back order.
    const ON_SCREEN_ONLY: u32 = 1;
    let windows = unsafe { Owned::new(CGWindowListCopyWindowInfo(ON_SCREEN_ONLY, 0)) };
    let mut stack = Vec::new();
    if let Some(windows) = &windows {
        for index in 0..unsafe { cf::CFArrayGetCount(windows.raw()) } {
            let window = unsafe { Window::read(cf::CFArrayGetValueAtIndex(windows.raw(), index)) };
            if let Some(window) = window {
                stack.push(window);
            }
        }
    }
    let browser = stack
        .iter()
        .position(|window| window.pid == options.pid && window.layer == 0 && window.alpha > 0.0);
    let bounds = browser.map(|index| stack[index].bounds);
    let occlusion = browser.map(|index| {
        let displays: Vec<_> = display::online_display_ids()
            .unwrap_or_default()
            .into_iter()
            .map(|id| unsafe { CGDisplayBounds(id) })
            .collect();
        filter_occluders(
            &stack[..index],
            &stack[index],
            &displays,
            capture_notification,
        )
    });
    let occluders = occlusion.as_ref().map(|result| &result.windows);
    let notification_check = occlusion
        .as_ref()
        .map_or(NotificationCheck::NotNeeded, |result| {
            result.notification_check
        });
    let notification_check_ms = occlusion.as_ref().map_or(0.0, |result| {
        result.notification_check_time.as_secs_f64() * 1000.0
    });
    let frontmost = focused_pid == Some(options.pid);
    let occluded = occluders.map(|windows| !windows.is_empty());
    let pass = frontmost
        && occluded == Some(false)
        && (!options.strict_notifications || notification_check != NotificationCheck::Unavailable);
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "ok": pass, "pass": pass, "pid": options.pid, "frontmost_pid": focused_pid,
            "frontmost": frontmost, "occluded": occluded, "bounds": bounds, "occluders": occluders,
            "notification_check": notification_check, "notification_check_ms": notification_check_ms,
        }))?
    );
    Ok(pass)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn window(owner: &str, pid: Pid, layer: i32, alpha: f64, bounds: Bounds) -> Window {
        Window {
            id: pid as u32,
            owner_name: Some(owner.into()),
            pid,
            layer,
            alpha,
            bounds,
        }
    }

    #[test]
    fn filters_only_visible_overlapping_windows_from_other_processes() {
        let bounds = Bounds {
            x: 10.0,
            y: 10.0,
            width: 1000.0,
            height: 800.0,
        };
        let away = Bounds {
            x: 1010.0,
            ..bounds
        };
        let target = window("Browser", 1, 0, 1.0, bounds);
        let stack = [
            window("Cursor", 2, CURSOR_WINDOW_LEVEL, 1.0, bounds),
            window("Overlay", 3, CURSOR_WINDOW_LEVEL + 1, 1.0, bounds),
            window("Window Server", 4, 24, 1.0, bounds),
            window("WindowServer", 4, 0, 1.0, bounds),
            window("Transparent", 5, 0, 0.0, bounds),
            window("Control Center", 6, 25, 1.0, bounds),
            window("Browser", 1, 0, 1.0, bounds),
            window("Other", 7, 0, 1.0, away),
            window("Desktop", 8, -1, 1.0, bounds),
            window("Palette", 9, 3, 0.5, bounds),
        ];
        let result = filter_occluders(&stack, &target, &[], |_| panic!("unexpected capture"));
        assert_eq!(result.notification_check, NotificationCheck::NotNeeded);
        let occluders = result.windows;
        assert_eq!(occluders.len(), 2);
        assert_eq!(occluders[0].window.pid, 6);
        assert_eq!(occluders[0].kind, Kind::Menu);
        assert_eq!(occluders[1].window.pid, 9);
        let json = serde_json::to_value(&occluders[1]).unwrap();
        assert_eq!(
            json,
            json!({
                "owner_name": "Palette", "pid": 9, "layer": 3, "alpha": 0.5,
                "bounds": {"x": 10.0, "y": 10.0, "width": 1000.0, "height": 800.0},
                "kind": "window"
            })
        );
    }

    #[test]
    fn uses_captured_bounds_for_a_notification_container_on_a_secondary_display() {
        let main = Bounds {
            x: 0.0,
            y: 0.0,
            width: 1800.0,
            height: 1169.0,
        };
        let secondary = Bounds { x: -1800.0, ..main };
        let banner = Bounds {
            x: -360.0,
            y: 42.0,
            width: 350.0,
            height: 80.0,
        };
        let target = window("Browser", 1, 0, 1.0, secondary);
        let stack = [
            window("Notification Center", 2, 21, 1.0, secondary),
            window("Notification Center", 2, 21, 0.0, banner),
            window("Notification Center", 2, 21, 0.75, banner),
            window("Other", 3, 21, 1.0, secondary),
        ];
        let result = filter_occluders(&stack, &target, &[main, secondary], |window| {
            assert_eq!(window.bounds, secondary);
            NotificationImage::Visible(banner)
        });
        assert_eq!(result.notification_check, NotificationCheck::Checked);
        assert_eq!(result.windows.len(), 3);
        assert_eq!(result.windows[0].kind, Kind::Notification);
        assert_eq!(result.windows[0].bounds, banner);
        assert_eq!(result.windows[1].kind, Kind::Notification);
        assert_eq!(result.windows[1].window.alpha, 0.75);
        assert_eq!(result.windows[2].kind, Kind::Window);

        let target = window(
            "Browser",
            1,
            0,
            1.0,
            Bounds {
                width: 500.0,
                ..secondary
            },
        );
        let result = filter_occluders(&stack[..1], &target, &[main, secondary], |_| {
            NotificationImage::Visible(banner)
        });
        assert_eq!(result.notification_check, NotificationCheck::Checked);
        assert!(result.windows.is_empty());

        let result = filter_occluders(&stack[..1], &target, &[main, secondary], |_| {
            NotificationImage::Unavailable
        });
        assert_eq!(result.notification_check, NotificationCheck::Unavailable);
        assert!(result.windows.is_empty());
    }

    #[test]
    fn finds_alpha_bounds_and_intersection_in_global_points() {
        const STRIDE: usize = 24;
        let mut pixels = [0; STRIDE * 3];
        let window = Bounds {
            x: -100.0,
            y: 42.0,
            width: 2.0,
            height: 1.5,
        };
        let scan = |pixels: &[u8]| alpha_bounds(pixels, (4, 3), STRIDE, 3, window).unwrap();
        assert_eq!(scan(&pixels), NotificationImage::Unavailable);

        pixels[3] = 16; // Threshold is exclusive.
        pixels[19] = 255; // Row padding.
        assert_eq!(scan(&pixels), NotificationImage::Clear);

        pixels[STRIDE + 7] = 17;
        pixels[2 * STRIDE + 15] = 255;
        let NotificationImage::Visible(banner) = scan(&pixels) else {
            panic!("expected visible alpha");
        };
        assert_eq!(
            banner,
            Bounds {
                x: -99.5,
                y: 42.5,
                width: 1.5,
                height: 1.0
            },
        );
        assert!(banner.intersects(&window));
        assert!(!banner.intersects(&Bounds { x: -98.0, ..window }));
        assert!(!banner.intersects(&Bounds { y: 41.0, ..window }));
    }
}
