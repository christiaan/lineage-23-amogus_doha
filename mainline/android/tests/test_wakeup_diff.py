"""Host tests for ../wakeup-diff.py (doha_android#256, #232). Fixtures for
both input formats are generated here."""
import contextlib
import importlib.util
import io
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "wakeup_diff", os.path.join(HERE, "..", "wakeup-diff.py"))
wd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wd)

HDR = ("name\t\tactive_count\tevent_count\twakeup_count\texpire_count\t"
       "active_since\ttotal_time\tmax_time\tlast_change\tprevent_suspend_time\n")


def dbg(rows):
    out = HDR
    for r in rows:
        out += "%-12s\t%s\n" % (r[0], "\t\t".join(str(x) for x in r[1:]))
    return out


# name, active, event, wakeup, expire, active_since, total, max, last, prevent
DBG_B = dbg([("c800000.wifi", 5, 5, 0, 5, 0, 10050, 2020, 200032, 0),
             ("adbwifi", 2, 2, 0, 0, 0, 1000, 500, 100, 10),
             ("alarm timer", 1, 1, 1, 0, 0, 5, 5, 5, 0),
             ("event0", 0, 0, 0, 0, 0, 0, 0, 0, 0),
             ("event0", 1, 1, 0, 0, 0, 7, 7, 7, 0)])
DBG_A = dbg([("c800000.wifi", 8, 9, 1, 8, 0, 12050, 2020, 300000, 50),
             ("adbwifi", 3, 3, 0, 0, 4242, 5000, 4000, 400, 900),
             ("alarm timer", 1, 1, 1, 0, 0, 5, 5, 5, 0),
             ("event0", 0, 0, 0, 0, 0, 0, 0, 0, 0),
             ("event0", 1, 1, 0, 0, 0, 7, 7, 7, 0),
             ("sleep256", 1, 1, 0, 0, 0, 36633, 36633, 3, 0)])
SYS_B = ("c800000.wifi active=5 event=5 wakeup=0 total_ms=10050\n"
         "alarm timer active=1 event=1 wakeup=1 total_ms=5\n")
SYS_A = ("c800000.wifi active=8 event=9 wakeup=1 total_ms=12050\n"
         "alarm timer active=1 event=1 wakeup=1 total_ms=5\n"
         "sleep256 active=1 event=1 wakeup=0 total_ms=300\n")


class T(unittest.TestCase):
    def test_debugfs_parse(self):
        fmt, d = wd.parse(DBG_B)
        self.assertEqual(fmt, "debugfs")
        self.assertIn("alarm timer", d)           # name with a space
        self.assertEqual(d["event0"]["active"], 1)  # duplicates are summed
        self.assertEqual(d["adbwifi"]["prevent"], 10)

    def test_sysfs_parse(self):
        fmt, d = wd.parse(SYS_B)
        self.assertEqual(fmt, "sysfs")
        self.assertEqual(d["alarm timer"]["wakeup"], 1)
        self.assertIsNone(d["alarm timer"]["prevent"])

    def test_debugfs_diff(self):
        rows = wd.diff(wd.parse(DBG_B)[1], wd.parse(DBG_A)[1])
        self.assertEqual(rows[0]["name"], "sleep256")
        self.assertTrue(rows[0]["new"])
        self.assertEqual(rows[0]["total"], 36633)
        by = {r["name"]: r for r in rows}
        self.assertEqual(by["c800000.wifi"]["event"], 4)
        self.assertEqual(by["c800000.wifi"]["prevent"], 50)
        self.assertEqual(by["adbwifi"]["total"], 4000)
        self.assertTrue(by["adbwifi"]["active_now"])
        self.assertFalse(by["c800000.wifi"]["active_now"])

    def test_sysfs_diff(self):
        rows = wd.diff(wd.parse(SYS_B)[1], wd.parse(SYS_A)[1])
        self.assertEqual([r["name"] for r in rows][0], "c800000.wifi")
        self.assertEqual(rows[0]["total"], 2000)
        self.assertIsNone(rows[0]["prevent"])
        self.assertTrue([r for r in rows if r["name"] == "sleep256"][0]["new"])

    def test_cli(self):
        with tempfile.TemporaryDirectory() as t:
            paths = []
            for n, txt in (("b", DBG_B), ("a", DBG_A)):
                p = os.path.join(t, n)
                with open(p, "w") as f:
                    f.write(txt)
                paths.append(p)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                self.assertEqual(wd.main(paths + ["-n", "2"]), 0)
            lines = buf.getvalue().splitlines()
            self.assertEqual(len(lines), 4)  # header, 2 rows, last line
            self.assertIn("NEW", lines[1])
            self.assertEqual(lines[-1], "kept awake longest: sleep256 (36633 ms)")
            self.assertIn("ACTIVE", buf.getvalue())

    def test_bad_input(self):
        with self.assertRaises(ValueError):
            wd.parse("garbage\n")
        with self.assertRaises(ValueError):
            wd.parse("")


if __name__ == "__main__":
    unittest.main()
