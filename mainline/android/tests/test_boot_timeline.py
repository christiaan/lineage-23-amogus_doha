"""Host tests for ../boot-timeline.py (doha_android#87). The fixtures in
fixtures/boot-timeline/ are cut from the p1223f-1 boot (logcat and dmesg);
the logcat one has a real RTC jump (ams_ready onward is dated 12-22, the rest
02-18), and the dmesg one starts after first stage, as a truncated ring does."""
import contextlib
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "boot-timeline.py")
FIX = os.path.join(HERE, "fixtures", "boot-timeline")
spec = importlib.util.spec_from_file_location("boot_timeline", SCRIPT)
bt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bt)

DMESG = os.path.join(FIX, "dmesg.txt")
LOGCAT = os.path.join(FIX, "logcat.txt")


def lines(path):
    with open(path) as f:
        return f.readlines()


def run(*args):
    return subprocess.run([sys.executable, "-I", SCRIPT] + list(args),
                          capture_output=True, text=True)


def lc(ts, tag, msg):
    return "01-01 %s   600   600 I %-7s: %s\n" % (ts, tag, msg)


class Fixture(unittest.TestCase):
    def setUp(self):
        self.ph, self.sv = bt.build(lines(DMESG), lines(LOGCAT))
        self.d = dict(self.ph)

    def test_phase_times(self):
        d = self.d
        # first/second stage: not in dmesg, mapped from logcat wall time to
        # uptime with the first boot_progress anchor (26.927 s at 21:49:30.743)
        self.assertAlmostEqual(d["init first stage"], 3.670, places=3)
        self.assertAlmostEqual(d["init second stage"], 6.045, places=3)
        self.assertAlmostEqual(d["zygote started"], 25.729234, places=6)  # dmesg
        self.assertEqual(d["boot_progress_start"], 26.927)
        self.assertEqual(d["preload end"], 30.060)
        self.assertEqual(d["pms_scan_end"], 34.697)
        self.assertEqual(d["enable_screen"], 44.963)
        self.assertAlmostEqual(d["boot_completed"], 51.780819, places=6)

    def test_phase_durations(self):
        out = bt.render(self.ph, self.sv, 3)
        self.assertIn("| init second stage | 6.04 | 2.38 |", out)
        self.assertIn("| zygote started | 25.73 | 19.68 |", out)
        self.assertIn("| ams_ready | 42.95 | 7.87 |", out)
        self.assertIn("| boot_completed | 51.78 | 6.82 |", out)
        self.assertEqual(bt.slowest_gap(self.ph)[:2],
                         ("init second stage", "zygote started"))
        self.assertAlmostEqual(bt.slowest_gap(self.ph)[2], 19.68, places=2)

    def test_rtc_jump_still_anchors(self):
        # ams_ready is dated 12-22, 10 months after the first anchors: it is
        # taken as an ms value, so the jump doesn't matter for boot_progress
        bp, _ = bt.parse_logcat(lines(LOGCAT))
        self.assertEqual(len(bp), 11)
        self.assertEqual(bp["ams_ready"], 42.955)

    def test_logcat_boot_completed_uses_nearest_anchor(self):
        # dmesg has it at 51.78; logcat (12-22 17:34:52.727) maps via the
        # ams_ready anchor (17:34:43.902 = 42.955 s) to 51.78 as well
        _, ev = bt.parse_logcat(lines(LOGCAT))
        self.assertAlmostEqual(bt.first_event(ev, bt.BOOT_COMPLETED), 51.78, places=2)
        ph, _ = bt.build([], lines(LOGCAT))
        self.assertAlmostEqual(dict(ph)["boot_completed"], 51.78, places=2)

    def test_services_ranking(self):
        names = [s[1] for s in self.sv]
        self.assertEqual(names[:2], ["vendor.doha_camera", "apexd"])
        self.assertAlmostEqual(self.sv[0][0], 66.628, places=2)
        self.assertEqual(self.sv[0][3], "exit")
        self.assertAlmostEqual(self.sv[1][0], 40.803, places=2)
        # daemons that never exit rank by fork latency only
        by = {s[1]: s for s in self.sv}
        self.assertEqual(by["wpa_supplicant"][3], "started")
        self.assertLess(by["wpa_supplicant"][0], 0.1)

    def test_compact(self):
        out = bt.compact([("b1", self.ph)])
        self.assertIn("| b1 | 3.67 | 6.04 | 25.73 | 26.93 |", out)
        self.assertTrue(out.rstrip().endswith("| 51.78 |"))


class Edge(unittest.TestCase):
    def test_no_boot_progress(self):
        # no anchor: logcat-only init events are dropped, boot_progress phases
        # are "-"; dmesg events still work
        lcat = [lc("10:00:00.000", "init", "init first stage started!")]
        ph, _ = bt.build(lines(DMESG), lcat)
        d = dict(ph)
        self.assertIsNone(d["boot_progress_start"])
        self.assertIsNone(d["init first stage"])
        self.assertAlmostEqual(d["zygote started"], 25.729234, places=6)
        self.assertIn("| boot_progress_start | - |", bt.render(ph, [], 1))

    def test_cli_log_without_boot_progress(self):
        # CLI: documents current behaviour. Exits 0 and prints "-" rows;
        # no message and no nonzero exit (the item asked for both).
        with tempfile.TemporaryDirectory() as t:
            p = os.path.join(t, "lc.txt")
            with open(p, "w") as f:
                f.write("--------- beginning of main\n")
            r = run("--dmesg", DMESG, "--logcat", p)
        self.assertEqual(r.returncode, 0)
        self.assertIn("| boot_progress_start | - |", r.stdout)

    def test_cli_missing_args_and_file(self):
        r = run("--dmesg", DMESG)
        self.assertEqual(r.returncode, 2)
        self.assertIn("--dmesg and --logcat are required", r.stderr)
        r = run("--dmesg", DMESG, "--logcat", "/nonexistent/lc.txt")
        self.assertNotEqual(r.returncode, 0)

    def test_cli_fixture_output(self):
        r = run("--dmesg", DMESG, "--logcat", LOGCAT, "--top", "2")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("| vendor.doha_camera | 52.47 | 66.63 | exit |", r.stdout)
        self.assertIn("Slowest phase: init second stage -> zygote started, 19.68 s", r.stdout)
        self.assertNotIn("| servicemanager |", r.stdout)  # --top 2 cuts the list
        r = run("--selftest")
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_duplicate_boot_progress_first_wins(self):
        lcat = [lc("10:00:20.000", "boot_progress_start", "12000"),
                lc("10:00:30.000", "boot_progress_start", "99000")]
        bp, _ = bt.parse_logcat(lcat)
        self.assertEqual(bp["start"], 12.0)

    def test_reversed_boot_progress(self):
        # events out of order in the file: values are ms, so uptimes are
        # right, but "+s since previous" goes negative (documented, not fixed)
        lcat = [lc("10:00:30.000", "boot_progress_pms_ready", "35000"),
                lc("10:00:20.000", "boot_progress_start", "25000")]
        ph, _ = bt.build([], lcat)
        d = dict(ph)
        self.assertEqual(d["boot_progress_start"], 25.0)
        self.assertEqual(d["pms_ready"], 35.0)
        ph2 = [("a", 10.0), ("b", 4.0)]
        self.assertIn("| b | 4.00 | -6.00 |", bt.render(ph2, [], 1))
        self.assertEqual(bt.slowest_gap(ph2)[2], -6.0)

    def test_duplicate_service_start_first_wins(self):
        dm = ["[    1.000000] init: starting service 'x'...\n",
              "[    2.000000] init: Service 'x' (pid 5) exited with status 0\n",
              "[    3.000000] init: starting service 'x'...\n",
              "[    9.000000] init: Service 'x' (pid 6) exited with status 0\n"]
        sv = bt.services(bt.parse_dmesg(dm))
        self.assertEqual(len(sv), 1)
        self.assertEqual((sv[0][1], sv[0][2], sv[0][0]), ("x", 1.0, 1.0))

    def test_exit_before_start_is_ignored(self):
        dm = ["[    1.000000] init: Service 'x' (pid 5) exited with status 0\n",
              "[    2.000000] init: starting service 'x'...\n"]
        self.assertEqual(bt.services(bt.parse_dmesg(dm)), [])

    def test_killed_daemon_counts_full_runtime(self):
        # KNOWN GAP (PR 559): a daemon killed long after it started is ranked
        # by its whole run time ("exit"), though start-up took ~0 ms. In the
        # p1223f-1 boot wpa_supplicant shows 172 s this way. Fix is not small
        # (oneshots also print "started", so the two cases can't be told
        # apart from these lines alone); this pins today's behaviour.
        dm = ["[   10.000000] init: starting service 'wpa_supplicant'...\n",
              "[   10.060000] init: ... started service 'wpa_supplicant' has pid 9\n",
              "[  182.000000] init: Service 'wpa_supplicant' (pid 9) received signal 9\n"]
        sv = bt.services(bt.parse_dmesg(dm))
        self.assertEqual(sv[0][1], "wpa_supplicant")
        self.assertAlmostEqual(sv[0][0], 172.0)
        self.assertEqual(sv[0][3], "exit")


if __name__ == "__main__":
    unittest.main()
