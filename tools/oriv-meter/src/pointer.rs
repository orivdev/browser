use crate::display::cg_result;
use clap::Args;
use std::io;

#[derive(Args)]
pub struct Options {
    /// Move the pointer to global display coordinates, in points.
    #[arg(long, value_name = "X,Y", value_parser = parse_point, allow_hyphen_values = true)]
    park: Point,
}

#[repr(C)]
#[derive(Clone)]
struct Point {
    x: f64,
    y: f64,
}

fn parse_point(value: &str) -> Result<Point, String> {
    let parse = || -> Option<Point> {
        let (x, y) = value.split_once(',')?;
        let point = Point {
            x: x.trim().parse().ok()?,
            y: y.trim().parse().ok()?,
        };
        (point.x.is_finite() && point.y.is_finite()).then_some(point)
    };
    parse().ok_or_else(|| "expected two finite coordinates (X,Y)".into())
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGWarpMouseCursorPosition(point: Point) -> i32;
}

pub fn run(options: Options) -> io::Result<()> {
    cg_result(unsafe { CGWarpMouseCursorPosition(options.park) })
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::Parser;

    #[derive(Parser)]
    struct TestCli {
        #[command(flatten)]
        options: Options,
    }

    #[test]
    fn accepts_negative_and_fractional_global_coordinates() {
        let options = TestCli::try_parse_from(["pointer", "--park", "-100,2.5"])
            .unwrap()
            .options;
        assert_eq!(options.park.x, -100.0);
        assert_eq!(options.park.y, 2.5);
        assert!(parse_point("42").is_err());
        assert!(parse_point("NaN,2").is_err());
        assert!(parse_point("1,2,3").is_err());
    }
}
