"""Unit tests: python3 -m unittest scripts.bench.browserbench.test_browserbench"""
import json
import tempfile
import unittest
from itertools import permutations
from pathlib import Path

from . import analysis, report, runner, schedule

S = 1_000_000_000  # ns


def counters(cpu_s, wakeups=0, footprint_mb=100, energy_j=0.0):
    return {"cpu_ns": int(cpu_s * S), "p_cpu_ns": 0, "energy_nj": int(energy_j * S), "pkg_idle_wakeups": 0,
            "interrupt_wakeups": wakeups, "instructions": 0, "disk_write_bytes": 0,
            "phys_footprint_bytes": footprint_mb * 2**20}


def counters_v2(cpu_s, wakeups=0, footprint_mb=100, energy_j=0.0):
    """Schema v2 names: wakeups_total already includes package-idle wake-ups."""
    return {"cpu_ns": int(cpu_s * S), "p_cpu_ns": 0, "cpu_energy_nj": int(energy_j * S), "energy_nj": int(energy_j * S),
            "wakeups_total": wakeups, "interrupt_wakeups": wakeups, "pkg_idle_wakeups": wakeups // 2,
            "instructions": 0, "disk_write_bytes": 0, "phys_footprint_bytes": footprint_mb * 2**20}


def proc(pid, role, c, gpu=None):
    return {"pid": pid, "start_unix_us": pid * 10, "name": f"p{pid}", "role": role, "counters": c,
            "gpu_time_ns": gpu}


def sample(t, procs, busy_ticks=0, thermal="nominal"):
    return {"type": "sample", "monotonic_ns": int(t * S), "processes": procs,
            "host_cpu_delta_ticks": {"user": busy_ticks, "system": 0, "nice": 0, "idle": 0},
            "self_cpu_delta": {"process_cpu_ns": 0, "child_cpu_ns": 0},
            "system": {"thermal_state": thermal, "memory_pressure": "normal", "swap": {"used_bytes": 0}}}


class AnalysisTests(unittest.TestCase):
    def write(self, rows, workload="idle"):
        d = Path(tempfile.mkdtemp())
        (d / "meter.jsonl").write_text("\n".join(json.dumps(r) for r in rows))
        (d / "run.json").write_text(json.dumps({"browser": "Oriv", "workload": workload, "round": 1, "ok": True}))
        return d

    def test_window_deltas_births_and_exits(self):
        header = {"type": "header", "host_cpu_tick_hz": 100}
        rows = [header,
                sample(0, [proc(1, "browser", counters(10)), proc(2, "webcontent", counters(5, 100))]),
                {"type": "mark", "label": "idle_start", "monotonic_ns": 1 * S},
                sample(1, [proc(1, "browser", counters(11)), proc(2, "webcontent", counters(5, 100))]),
                # pid 3 is born in the window; pid 2 exits in it with 1 s more CPU and 50 wake-ups.
                {"type": "exit", "pid": 2, "start_unix_us": 20, "name": "p2", "role": "webcontent",
                 "last_seen_monotonic_ns": 2 * S, "counters_monotonic_ns": 2 * S, "counters": counters(6, 150)},
                sample(3, [proc(1, "browser", counters(12)), proc(3, "webcontent", counters(0.5))]),
                {"type": "mark", "label": "idle_end", "monotonic_ns": 3 * S},
                sample(3, [proc(1, "browser", counters(12)), proc(3, "webcontent", counters(0.5))])]
        out = analysis.analyze_run(self.write(rows))
        w = out["windows"]["idle"]
        self.assertAlmostEqual(w["cpu_s"], 1 + 1 + 0.5)  # browser 1 s, exited 1 s, newborn 0.5 s
        self.assertAlmostEqual(w["wakeups_per_s"], 50 / 2)
        self.assertAlmostEqual(w["roles"]["browser"]["cpu_s"], 1)

    def test_contamination(self):
        header = {"type": "header", "host_cpu_tick_hz": 100}
        # Host busy 100 ticks/s for 2 s = 2 s CPU; the browser used 0.1 s -> 95% of a core elsewhere.
        rows = [header, sample(0, [proc(1, "browser", counters(0))]),
                {"type": "mark", "label": "idle_start", "monotonic_ns": 0},
                sample(1, [proc(1, "browser", counters(0.05))], busy_ticks=100),
                sample(2, [proc(1, "browser", counters(0.1))], busy_ticks=100, thermal="serious"),
                {"type": "mark", "label": "idle_end", "monotonic_ns": 2 * S}]
        out = analysis.analyze_run(self.write(rows))
        self.assertTrue(out["contaminated"])
        reasons = " ".join(out["windows"]["idle"]["system"]["reasons"])
        self.assertIn("other CPU", reasons)
        self.assertIn("thermal", reasons)


    def test_idle_process_counts_in_memory_and_tabs(self):
        """A suspended tab (no CPU in the window) still holds memory and appears per tab."""
        header = {"type": "header", "host_cpu_tick_hz": 100}
        procs = lambda t: [proc(1, "browser", counters_v2(t, footprint_mb=100)),  # noqa: E731
                           proc(2, "webcontent", counters_v2(5, 40, footprint_mb=500)),  # idle
                           proc(3, "webcontent", counters_v2(t, footprint_mb=200)),
                           proc(4, "service", counters_v2(t * 3, footprint_mb=900))]
        rows = [header, sample(0, procs(0)), {"type": "mark", "label": "idle_start", "monotonic_ns": 0},
                sample(1, procs(1)), sample(2, procs(2)), {"type": "mark", "label": "idle_end", "monotonic_ns": 2 * S}]
        d = self.write(rows)
        rec = json.loads((d / "run.json").read_text())
        tabmap = {"tabs": [{"id": "a", "host": "127.0.0.1", "webPid": 2, "selected": False},
                           {"id": "b", "host": "127.0.0.1", "webPid": 3, "selected": True}]}
        rec["tabmaps"] = {"idle_end": tabmap}
        (d / "run.json").write_text(json.dumps(rec))
        w = analysis.analyze_run(d)["windows"]["idle"]
        self.assertAlmostEqual(w["mem_mb"], 800)  # 100 + 500 + 200; the service is excluded
        self.assertEqual(w["processes"], 3)
        self.assertAlmostEqual(w["cpu_s"], 4)  # browser 2 s + tab 2 s; idle tab 0; service excluded
        self.assertAlmostEqual(w["services"]["cpu_s"], 6)
        self.assertEqual(len(w["tabs"]), 2)  # two tabs on one host stay separate
        idle_tab = next(v for k, v in w["tabs"].items() if "selected" not in k)
        self.assertEqual(idle_tab["cpu_s"], 0)
        self.assertAlmostEqual(idle_tab["mem_mb"], 500)

    def test_v2_wakeups_not_double_counted(self):
        header = {"type": "header", "host_cpu_tick_hz": 100}
        rows = [header, sample(0, [proc(1, "browser", counters_v2(0, 0))]),
                {"type": "mark", "label": "idle_start", "monotonic_ns": 0},
                sample(2, [proc(1, "browser", counters_v2(0, 100))]),
                {"type": "mark", "label": "idle_end", "monotonic_ns": 2 * S}]
        w = analysis.analyze_run(self.write(rows))["windows"]["idle"]
        self.assertAlmostEqual(w["wakeups_per_s"], 50)

    def test_windowserver_and_harness_are_not_contamination(self):
        header = {"type": "header", "host_cpu_tick_hz": 100}
        s1 = sample(1, [proc(1, "browser", counters(0.1))], busy_ticks=60)
        s1["windowserver"] = {"cpu_delta_ns": int(0.4 * S)}
        rows = [header, sample(0, [proc(1, "browser", counters(0))]),
                {"type": "mark", "label": "idle_start", "monotonic_ns": 0}, s1,
                {"type": "mark", "label": "idle_end", "monotonic_ns": 1 * S}]
        d = self.write(rows)
        rec = json.loads((d / "run.json").read_text())
        rec["harness_cpu_s"] = {"idle_start": 10.0, "idle_end": 10.1}
        (d / "run.json").write_text(json.dumps(rec))
        out = analysis.analyze_run(d)  # 0.6 s busy = browser 0.1 + WindowServer 0.4 + harness 0.1
        self.assertFalse(out["contaminated"], out["windows"]["idle"]["system"])


    def test_per_process_contamination(self):
        """Services rising a little under load pass; one busy unrelated process fails."""
        ps0 = {"10": [0.0, "logd"], "11": [0.0, "swift-frontend"], "1": [0.0, "p1"]}
        calm = analysis.top_outside(ps0, {"10": [0.2, "logd"], "11": [0.0, "swift-frontend"], "1": [5.0, "p1"]},
                                    1.0, browser_pids={1})
        self.assertEqual(calm, [(20.0, "logd", 10)])
        w = analysis.system_window([], 0, S, {}, 0, outside=calm)
        self.assertFalse(w["contaminated"], w)
        busy = analysis.top_outside(ps0, {"10": [0.2, "logd"], "11": [0.9, "swift-frontend"]}, 1.0, browser_pids=set())
        w = analysis.system_window([], 0, S, {}, 0, outside=busy)
        self.assertTrue(w["contaminated"])
        self.assertIn("swift-frontend", w["reasons"][0])


class ScheduleTests(unittest.TestCase):
    def test_williams_balance(self):
        rows = schedule.williams(["O", "S", "C", "A"])
        for pos in range(4):
            self.assertEqual(sorted(r[pos] for r in rows), ["A", "C", "O", "S"])
        follows = [(r[i], r[i + 1]) for r in rows for i in range(3)]
        self.assertEqual(sorted(follows), sorted(permutations("OSCA", 2)))


    def test_three_browsers_whole_squares(self):
        orders, note = schedule.balanced_rounds(["O", "C", "A"], 8)
        self.assertEqual(len(orders), 6)  # one full odd-n Williams design, not 8
        for pos in range(3):
            self.assertEqual(sorted(o[pos] for o in orders), ["A", "A", "C", "C", "O", "O"])
        follows = [(o[i], o[i + 1]) for o in orders for i in range(2)]
        for pair in permutations("OCA", 2):
            self.assertEqual(follows.count(pair), 2)


class ForegroundTests(unittest.TestCase):
    def test_pointer_ignored_and_banner_named(self):
        ok, reasons = runner.foreground_verdict(
            {"frontmost": True, "occluded": False, "occluders": [{"layer": runner.CURSOR_LAYER, "pid": 460}]}, 0)
        self.assertTrue(ok, reasons)
        # The meter's own failure is never overridden, e.g. when the window was not found.
        ok, reasons = runner.foreground_verdict({"frontmost": True, "occluded": None}, 1)
        self.assertFalse(ok)
        ok, _ = runner.foreground_verdict({"frontmost": True, "occluded": False, "occluders": [], "ok": False}, 1)
        self.assertFalse(ok)
        ok, reasons = runner.foreground_verdict(
            {"frontmost": True, "occluders": [{"layer": 21, "owner_name": "Notification Center"}]}, 1)
        self.assertFalse(ok)
        self.assertIn("notification", reasons[0])


class ReportTests(unittest.TestCase):
    def test_paired_ratio_exact_and_reruns_replace_rounds(self):
        def run(browser, rnd, score, ok=True):
            return {"browser": browser, "workload": "speedometer", "round": rnd, "ok": ok, "warmup": False,
                    "contaminated": False, "windows": {}, "result": {"score": score}}
        runs = [run("A", 1, 10), run("B", 1, 5), run("A", 2, 12), run("B", 2, 6, ok=False),
                run("A", 3, 8), run("B", 3, 4), run("A", 9, 14), run("B", 9, 7)]  # round 9 re-runs round 2
        rounds, discards = report.valid_rounds(runs, "speedometer", ["A", "B"])
        self.assertEqual(sorted(rounds), [1, 3, 9])
        self.assertEqual(len(discards), 1)
        p = report.paired(rounds, "A", "B", "suite", "score")
        self.assertAlmostEqual(p["ratio"], 2.0)
        self.assertAlmostEqual(p["ci"][0], 2.0)


    def test_bootstrap_contains_median(self):
        lo, hi = report.bootstrap_ci([0.1, 0.12, 0.09, 0.11, 0.1, 0.13, 0.08, 0.1])
        self.assertLessEqual(lo, 0.1)
        self.assertGreaterEqual(hi, 0.1)



class HarnessChangesTest(unittest.TestCase):
    """December 2026: side checks outside windows, Oriv arms, engine builds, quiet apps."""

    class FakeSampler:
        def __init__(self, log):
            self.log = log

        def mark(self, label):
            self.log.append(("mark", label))

    class FakeBrowser:
        name, tabmap_signal = "Safari", False

        def __init__(self, log):
            self.log = log

        def main_pid(self):
            self.log.append(("side", None))
            return None  # no pid: side checks stop after asking

    def marks(self):
        log = []
        record = {}
        m = runner.Marks(self.FakeSampler(log), self.FakeBrowser(log), record)
        original = runner.TIMING
        self.addCleanup(setattr, runner, "TIMING", original)
        runner.TIMING = dict(original, side_check_gap=0)
        return m, log

    def test_side_checks_come_before_start_marks_and_after_end_marks(self):
        m, log = self.marks()
        m("settled_start")
        m("settled_end")
        self.assertEqual(log, [("side", None), ("mark", "settled_start"), ("mark", "settled_end"), ("side", None)])

    def test_no_side_checks_around_a_running_suite(self):
        m, log = self.marks()
        m("suite_start")
        self.assertEqual(log, [("mark", "suite_start")])

    def test_oriv_arms_share_the_bench_app_with_their_own_environment(self):
        from . import browsers, config
        arm = browsers.make("Oriv+rules50k", ["history"])
        self.assertEqual(arm.name, "Oriv+rules50k")
        self.assertEqual(arm.process, "Oriv-Bench")
        self.assertEqual(arm.env, {"ORIV_BENCH_NETWORK_RULES": "50000"})
        self.assertEqual(arm.disable, ("history",))
        self.assertEqual(arm.container, browsers.make("Oriv").container)
        self.assertTrue(arm.tabmap_signal)
        self.assertFalse(browsers.make("OrivRelease").tabmap_signal)
        self.assertEqual(set(browsers.make("Oriv+alloff").disable), set(config.ORIV_SWITCHES))
        self.assertIn("Oriv+noblock", browsers.CHOICES)

    def test_engine_of_a_wkwebview_app_is_the_system_webkit(self):
        from . import browsers
        with tempfile.TemporaryDirectory() as d:
            app = type("App", (), {"name": "Oriv", "app": Path(d) / "X.app"})()
            info = browsers.engine_info(app)
        if browsers.SYSTEM_WEBKIT.exists():
            self.assertEqual(info["engine"], "WebKit (system)")

    def test_chromium_engine_comes_from_the_bundled_framework(self):
        import plistlib
        from . import browsers
        with tempfile.TemporaryDirectory() as d:
            res = Path(d) / "C.app/Contents/Frameworks/Chromium Framework.framework/Resources"
            res.mkdir(parents=True)
            (res / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "158.0.1.2"}))
            app = type("App", (), {"name": "Ardia", "app": Path(d) / "C.app"})()
            self.assertEqual(browsers.engine_info(app)["version"], "158.0.1.2")

    def test_quiet_apps_reopen_with_their_arguments(self):
        from . import campaign
        calls = []
        original = campaign.sh
        campaign.sh = lambda *cmd, timeout=600: (calls.append(cmd), (0, ""))[1]
        try:
            campaign._reopen({"name": "Oriv Pulse",
                              "command": "/Applications/Oriv Pulse.app/Contents/MacOS/Oriv Pulse --background"})
        finally:
            campaign.sh = original
        self.assertEqual(calls, [("open", "-g", "-a", "/Applications/Oriv Pulse.app", "--args", "--background")])


    def test_privacy_rules_arm_copies_lists_into_the_container(self):
        from unittest import mock
        from . import browsers
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            source = tmp / "lists-old"
            source.mkdir()
            (source / "manifest.json").write_text("{}")
            (source / "network-0.orivrules").write_text("x")
            b = browsers.make("Oriv+oldrules")
            b.privacy_rules = str(source)  # absolute: ROOT / absolute is the absolute path
            calls = []
            with mock.patch.object(browsers.Oriv, "container", new_callable=mock.PropertyMock, return_value=tmp / "c"), \
                    mock.patch.object(browsers.subprocess, "run", side_effect=lambda cmd, **_: calls.append(cmd)):
                b.launch("http://127.0.0.1/", tmp)
            target = tmp / "c/Library/Application Support/OrivBench/lists-old"
            self.assertTrue((target / "network-0.orivrules").exists())
            self.assertIn(f"ORIV_BENCH_PRIVACY_RULES={target}", calls[0])
            self.assertEqual(browsers.make("Oriv+discard3m").env, {"ORIV_BENCH_IDLE_DISCARD": "180"})

    def test_stale_uses_the_executable_and_rule_lists(self):
        import os
        from . import __main__ as cli
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            app = tmp / "App.app"
            (app / "Contents/MacOS").mkdir(parents=True)
            (app / "Contents/Info.plist").write_text("")
            (app / "Contents/MacOS/App").write_text("")
            src = tmp / "src"
            src.mkdir()
            (src / "a.swift").write_text("")
            os.utime(app / "Contents/Info.plist", (100, 100))
            os.utime(src / "a.swift", (200, 200))
            os.utime(app / "Contents/MacOS/App", (300, 300))
            self.assertFalse(cli.stale(app, src))  # relinked after the source changed
            (src / "network-0.orivrules").write_text("")
            self.assertTrue(cli.stale(app, src))  # a newer rule list needs a rebuild

if __name__ == "__main__":
    unittest.main()
