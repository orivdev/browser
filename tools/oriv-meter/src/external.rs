use std::io;
use std::process::Command;

pub fn command(path: &str, args: &[&str]) -> io::Result<String> {
    let output = Command::new(path).args(args).env("LC_ALL", "C").output()?;
    if !output.status.success() {
        return Err(io::Error::other(format!(
            "{path} {}: {} {}",
            args.join(" "),
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        )));
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

pub fn ps_time(pid: i32) -> io::Result<u64> {
    let ps = command("/bin/ps", &["-o", "time=", "-p", &pid.to_string()])?;
    parse_ps_time(&ps).ok_or_else(|| io::Error::other(format!("invalid ps CPU time: {ps:?}")))
}

pub fn parse_ps_time(text: &str) -> Option<u64> {
    let (days, time) = match text.trim().split_once('-') {
        Some((days, time)) => (days.parse::<u64>().ok()?, time),
        None => (0, text.trim()),
    };
    let mut fields = time.rsplit(':');
    let seconds = fields.next()?;
    let minutes = fields.next()?.parse::<u64>().ok()?;
    let hours = fields
        .next()
        .map(str::parse::<u64>)
        .transpose()
        .ok()?
        .unwrap_or(0);
    if fields.next().is_some() {
        return None;
    }
    let (seconds, fraction) = seconds.split_once('.').unwrap_or((seconds, ""));
    if fraction.len() > 9 || !fraction.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let ns = if fraction.is_empty() {
        0
    } else {
        fraction.parse::<u64>().ok()? * 10u64.pow(9 - fraction.len() as u32)
    };
    let seconds = days
        .checked_mul(24)?
        .checked_add(hours)?
        .checked_mul(60)?
        .checked_add(minutes)?
        .checked_mul(60)?
        .checked_add(seconds.parse().ok()?)?;
    seconds.checked_mul(1_000_000_000)?.checked_add(ns)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_ps_cpu_time() {
        assert_eq!(parse_ps_time(" 572:25.59\n"), Some(34_345_590_000_000));
        assert_eq!(parse_ps_time("1-01:02:03.04"), Some(90_123_040_000_000));
        assert_eq!(parse_ps_time("0:01"), Some(1_000_000_000));
        assert_eq!(parse_ps_time("bad"), None);
    }
}
