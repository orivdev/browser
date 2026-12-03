"""Pinned inputs and defaults. Change these only together with docs/benchmarking.md."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PACKAGE = Path(__file__).resolve().parent
BUILD = ROOT / "build/browserbench"
SUITES_DIR = BUILD / "suites"
RUNS_DIR = BUILD / "runs"
METER = ROOT / "tools/oriv-meter/target/release/oriv-meter"
ORIV_BENCH_APP = ROOT / "build/bench/derived/Build/Products/Release/Oriv-Bench.app"
ORIV_RELEASE_APP = ROOT / "build/bench/release-derived/Build/Products/Release/Oriv-Release.app"
WKHOST_APP = ROOT / "build/bench/WKHost.app"

# Exact commits and archive digests. The suites are served from loopback only.
SUITES = {
    "speedometer": {
        "repo": "Speedometer", "commit": "1386415be8fef2f6b6bbdbe1828872471c5d802a", "label": "Speedometer 3.1",
        "sha256": "cfefa818d7789ed2f2b9f3f1bf608cc35e4e8241489eef47049296ce92791313",
        "index": "index.html", "timeout": 900,
    },
    "jetstream": {
        "repo": "JetStream", "commit": "06785cf861ac44855f168cbbe829278c2802e6de", "label": "JetStream 3.0",
        "sha256": "0361851eb2ddeb003e06be74239c3f7ce437c64e774a29ba446faaed9ab16fa9",
        "index": "index.html", "timeout": 1500,
    },
    "motionmark": {
        "repo": "MotionMark", "commit": "0e740d50f2321d255f6176e2f57493574c735996", "label": "MotionMark 1.3.2",
        "sha256": "14b746f05b388a382d315186efd6e19017f7f67b3846d20759ab30fe83c2f985",
        "index": "MotionMark/index.html", "timeout": 1200,
    },
}

# Live sites for the resource scenarios, always opened in this order.
SITES = [
    "https://en.wikipedia.org/wiki/Web_browser",
    "https://www.youtube.com/",
    "https://github.com/WebKit/WebKit",
    "https://www.nytimes.com/",
    "https://www.theverge.com/",
    "https://www.reddit.com/r/apple/",
    "https://www.amazon.com/",
    "https://www.bbc.com/news",
    "https://stackoverflow.com/questions",
    "https://www.apple.com/macbook-pro/",
]

# Local deterministic fixtures (scripts/bench/browserbench/fixtures).
FIXTURES = ["article", "news", "timer", "animation", "video", "iframes"]

# Window frame in points, top-left origin, identical for every browser.
# Windows start below the top-right notification banner area (a persistent "App Background
# Activity" banner covers y < 161 pt there and can't be dismissed without Accessibility).
WINDOW = {"x": 0, "y": 170, "width": 1200, "height": 700}  # starting frame; calibration fits the viewport
VIEWPORT = (1200, 700)  # CSS px; fits Oriv's sidebar and Safari's tab bar on the native 1512x982 mode
BROWSER_AREA = (0, 165, 1512, 982)  # points (x0, y0, x1, y1) that no banner or prompt may cover
DISPLAY_MODE = "1512x982@120"  # native default, ProMotion
MOTIONMARK_DISPLAY_MODE = "1512x982@60"

# Seconds. Shared by every browser so windows line up.
TIMING = {
    "launch_settle": 8,
    "idle_warmup": 45, "idle_window": 120,
    "tab_interval": 2, "load_window": 120, "settled_window": 60,
    "single_load": 30, "single_settled": 60,
    "long_minute": 60,  # long settle runs 15 of these
    "profile_settle": 60,  # after the first page loads, following a profile reset (was 300; shortened Nov 2026)
    "baseline": 60,
    "side_check_gap": 20,  # Nov bursts came 1 s and 11-12 s after a side check; keep both outside
    "hidden_settle": 150,  # settled windows start this long after the last tab was hidden
}
SAMPLE_INTERVAL_MS = 1000
# Every run starts at nominal thermal state. Allowing "fair" starts (tried 29 Nov 2026 to save
# time) let heat build across JetStream runs: scores fell 30-50% by round 2. Never relax this.
THERMAL_ALLOW_FAIR = False

# Oriv variant arms for controlled ablations, run as browsers named "Oriv+<arm>" beside plain "Oriv".
# They share Oriv-Bench's container (reset once per session) and differ only in launch environment.
ORIV_SWITCHES = ["content-blocker", "cookie-consent", "cosmetics", "display-capture", "edit-tracker", "history",
                 "link-menu", "page-colour", "password-fields", "pulse-sharing", "site-icons", "snapshot",
                 "tab-audio", "tab-kvo", "tab-paint", "youtube"]
ORIV_ARMS = {
    "noblock": {"disable": ["content-blocker"]},
    "nocosmetics": {"disable": ["cosmetics"]},
    "alloff": {"disable": ORIV_SWITCHES},
    # Network block-list size (198,462 rules in the shipping lists): does the cost scale with rules?
    "rules0": {"env": {"ORIV_BENCH_NETWORK_RULES": "0"}},
    "rules50k": {"env": {"ORIV_BENCH_NETWORK_RULES": "50000"}},
    "rules100k": {"env": {"ORIV_BENCH_NETWORK_RULES": "100000"}},
    "noexceptions": {"env": {"ORIV_BENCH_NETWORK_EXCEPTIONS": "off"}},
    # Live sites like-for-like: the shipping budget of 8 unloads 3-4 of the 10 sites.
    "live12": {"env": {"ORIV_BENCH_LIVE_TABS": "12"}},
    # Earlier discard of idle background tabs (shipping: 10 minutes), inside WebKit's 8-minute grace.
    "discard3m": {"env": {"ORIV_BENCH_IDLE_DISCARD": "180"}},
    # The privacy lists bundled before the 3 December converter change (198,462 network rules in
    # two lists, against 104,766 in one), copied into the container at launch.
    "oldrules": {"privacy_rules": "build/bench/privacy-2026-11-21"},
}
