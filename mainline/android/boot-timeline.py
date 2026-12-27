#!/usr/bin/env python3
"""Boot-time breakdown from a dmesg file and a logcat file (Refs #87).

Usage:
  python3 -I boot-timeline.py --dmesg DMESG --logcat LOGCAT [--top N]
  python3 -I boot-timeline.py --compact LABEL:DMESG:LOGCAT [LABEL:DMESG:LOGCAT ...]
  python3 -I boot-timeline.py --selftest

All times are seconds of uptime (the kernel's printk clock, which is also the
clock of the boot_progress_* ms values; both count from kernel start).

Sources, in this order of preference per event:
  1. dmesg: `[   12.345678] init: ...` lines carry uptime directly. The ring
     buffer can be truncated (it then starts after first stage), so
  2. logcat: init and kernel lines carry wall-clock time only. They are
     mapped to uptime with the nearest `boot_progress_*: <ms>` line by wall
     time (uptime = wall - (anchor_wall - anchor_ms)). The RTC can jump during
     boot (seen: months), so an anchor further than 300 s away is not used and
     the event is then missing ("-").

Phases: first stage, second stage and zygote start come from init's log;
boot_progress_* come from logcat only; boot_completed is init's first
`processing action (sys.boot_completed=1)`.

Slow services: for each `starting service 'x'` the duration is the time to the
first later line of that service: `Service 'x' (pid N) exited/received/killed`
(the "end" column says `exit`), else `... started service 'x' has pid`
(`started`, normally ~0 ms). Daemons that never exit therefore show their
fork latency only and don't rank; one-shot and exec services rank by their run
time. Python stdlib only.
"""
import argparse
import datetime
import re
import sys
import unittest

DM = re.compile(r"^\[\s*(\d+\.\d+)\] (.*)$")
LC = re.compile(r"^(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)\.(\d{3})\s+\d+\s+\d+ \w (.*?)\s*: (.*)$")
BP = re.compile(r"^boot_progress_(\w+): (\d+)$")
START = re.compile(r"^init: starting service '(.+?)'\.\.\.")
STARTED = re.compile(r"^init: \.\.\. started service '(.+?)' has pid")
ENDED = re.compile(r"^init: Service '(.+?)' \(pid \d+\) (exited|received|killed)")
MAX_ANCHOR_DIST = 300.0

# (key, label, init-text prefix or None for boot_progress)
INIT_EVENTS = [
    ("first_stage", "init first stage", "init: init first stage started!"),
    ("second_stage", "init second stage", "init: init second stage started!"),
    ("zygote", "zygote started", "init: starting service 'zygote'..."),
]
BP_EVENTS = [
    ("start", "boot_progress_start"), ("preload_start", "preload start"),
    ("preload_end", "preload end"), ("system_run", "system_run"),
    ("pms_start", "pms_start"), ("pms_scan_end", "pms_scan_end"),
    ("pms_ready", "pms_ready"), ("ams_ready", "ams_ready"),
    ("enable_screen", "enable_screen"),
]
BOOT_COMPLETED = "init: processing action (sys.boot_completed=1)"
SHORT = {"first_stage": "stage1", "second_stage": "stage2", "zygote": "zygote",
         "start": "bp_start", "system_run": "sys_run", "pms_ready": "pms_ready",
         "ams_ready": "ams_ready", "enable_screen": "screen", "boot_completed": "done"}


def parse_dmesg(lines):
    """-> list of (uptime_s, text)."""
    out = []
    for ln in lines:
        m = DM.match(ln.rstrip("\n"))
        if m:
            out.append((float(m.group(1)), m.group(2)))
    return out


def _wall(m):
    mo, d, h, mi, s, ms = (int(m.group(i)) for i in range(1, 7))
    return datetime.datetime(2000, mo, d, h, mi, s, ms * 1000).timestamp()


def parse_logcat(lines):
    """-> (boot_progress {name: uptime_s}, init/kernel events [(uptime_s, text)]).

    Events whose wall time can't be mapped to an anchor are dropped."""
    rows = []
    anchors = []  # (wall, offset) with offset = wall - uptime
    bp = {}
    for ln in lines:
        m = LC.match(ln.rstrip("\n"))
        if not m:
            continue
        wall, tag, msg = _wall(m), m.group(7), m.group(8)
        b = BP.match(tag + ": " + msg.strip()) if tag.startswith("boot_progress") else None
        if b and b.group(1) not in bp:
            bp[b.group(1)] = int(b.group(2)) / 1000.0
            anchors.append((wall, wall - int(b.group(2)) / 1000.0))
        elif tag == "init":
            rows.append((wall, "init: " + msg))
    events = []
    for wall, text in rows:
        best = min(anchors, key=lambda a: abs(a[0] - wall), default=None)
        if best is not None and abs(best[0] - wall) <= MAX_ANCHOR_DIST:
            events.append((wall - best[1], text))
    return bp, events


def first_event(events, prefix):
    for t, text in events:
        if text.startswith(prefix):
            return t
    return None


def build(dmesg_lines, logcat_lines):
    """-> (phases [(label, uptime|None)], services)."""
    dm = parse_dmesg(dmesg_lines)
    bp, lc = parse_logcat(logcat_lines)
    ph = [("kernel start", 0.0)]
    for key, label, prefix in INIT_EVENTS:
        t = first_event(dm, prefix)
        if t is None:
            t = first_event(lc, prefix)
        ph.append((label, t))
    for key, label in BP_EVENTS:
        ph.append((label, bp.get(key)))
    t = first_event(dm, BOOT_COMPLETED)
    if t is None:
        t = first_event(lc, BOOT_COMPLETED)
    ph.append(("boot_completed", t))
    # services: dmesg if it has any, else logcat; per service the first of each
    ev = dm if any(START.match(x) for _, x in dm) else lc
    return ph, services(ev)


def services(events):
    start, end = {}, {}
    for t, text in events:
        m = START.match(text)
        if m:
            start.setdefault(m.group(1), t)
            continue
        m = ENDED.match(text)
        if m and m.group(1) in start and m.group(1) not in end:
            end[m.group(1)] = (t, "exit")
            continue
        m = STARTED.match(text)
        if m and m.group(1) in start and m.group(1) not in end:
            end.setdefault(m.group(1) + "\0started", (t, "started"))
    res = []
    for name, t0 in start.items():
        if name in end and end[name][0] >= t0:
            res.append((end[name][0] - t0, name, t0, "exit"))
        elif name + "\0started" in end:
            res.append((end[name + "\0started"][0] - t0, name, t0, "started"))
    res.sort(key=lambda r: (-r[0], r[2]))
    return res


def fmt(t):
    return "-" if t is None else "%.2f" % t


def render(ph, svcs, top):
    out = ["| phase | uptime s | +s since previous |", "|---|---:|---:|"]
    prev = None
    for label, t in ph:
        d = "" if t is None or prev is None else "%.2f" % (t - prev)
        out.append("| %s | %s | %s |" % (label, fmt(t), d))
        if t is not None:
            prev = t
    out += ["", "Slowest %d init services (start of `starting service` to first exit, else started line):" % top, "",
            "| service | started at s | took s | end |", "|---|---:|---:|---|"]
    for dur, name, t0, how in svcs[:top]:
        out.append("| %s | %.2f | %.2f | %s |" % (name, t0, dur, how))
    return "\n".join(out)


def compact(rows):
    """rows: [(label, phases)] -> one markdown row per boot (main phases)."""
    keys = ["init first stage", "init second stage", "zygote started", "boot_progress_start",
            "system_run", "pms_ready", "ams_ready", "enable_screen", "boot_completed"]
    heads = ["boot", "stage1", "stage2", "zygote", "bp_start", "system_run", "pms_ready",
             "ams_ready", "screen", "boot_completed"]
    out = ["| " + " | ".join(heads) + " |", "|---|" + "---:|" * (len(heads) - 1)]
    for label, ph in rows:
        d = dict(ph)
        out.append("| " + " | ".join([label] + [fmt(d.get(k)) for k in keys]) + " |")
    return "\n".join(out)


def slowest_gap(ph):
    prev = None
    best = None
    for label, t in ph:
        if t is None:
            continue
        if prev is not None and (best is None or t - prev[1] > best[2]):
            best = (prev[0], label, t - prev[1])
        prev = (label, t)
    return best


def readlines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.readlines()


FIXTURE_DMESG = """[    0.500000] init: Parsing file /system/etc/init/a.rc...
[    2.000000] init: init first stage started!
[    3.000000] init: init second stage started!
[    3.100000] init: starting service 'ueventd'...
[    3.150000] init: ... started service 'ueventd' has pid 10
[    3.200000] init: starting service 'slowboi'...
[    5.700000] init: Service 'slowboi' (pid 12) exited with status 0 waiting took 2.5 seconds
[   10.000000] init: starting service 'zygote'...
[   30.000000] init: processing action (sys.boot_completed=1) from (/x.rc:1)
[   31.000000] init: starting service 'late'...
"""
FIXTURE_LOGCAT = """01-01 10:00:15.000   500   500 I init    : init first stage started!
01-01 10:00:20.000   600   600 I boot_progress_start: 12000
01-01 10:00:21.000   600   600 I boot_progress_preload_start: 13000
01-01 10:00:22.500   600   600 I boot_progress_preload_end: 14500
01-01 10:00:24.000   700   700 I boot_progress_system_run: 16000
01-01 10:00:29.000   700   700 I boot_progress_ams_ready: 21000
06-15 10:00:00.000   500   500 I init    : processing action (sys.boot_completed=1) from (/x.rc:1)
"""


class SelfTest(unittest.TestCase):
    def test_build(self):
        ph, sv = build(FIXTURE_DMESG.splitlines(True), FIXTURE_LOGCAT.splitlines(True))
        d = dict(ph)
        self.assertEqual(d["init first stage"], 2.0)       # dmesg wins over logcat
        self.assertEqual(d["init second stage"], 3.0)
        self.assertEqual(d["zygote started"], 10.0)
        self.assertEqual(d["boot_progress_start"], 12.0)   # logcat ms value
        self.assertEqual(d["preload end"], 14.5)
        self.assertIsNone(d["pms_start"])
        self.assertEqual(d["boot_completed"], 30.0)        # dmesg; logcat line is 5 months away
        self.assertEqual(sv[0][1], "slowboi")
        self.assertAlmostEqual(sv[0][0], 2.5)
        self.assertEqual(sv[0][3], "exit")
        self.assertIn("ueventd", [s[1] for s in sv])
        self.assertNotIn("late", [s[1] for s in sv])       # never got a started/exit line

    def test_logcat_mapping_and_jump(self):
        dm = ["[    1.000000] init: Parsing file x\n"]
        bp, ev = parse_logcat(FIXTURE_LOGCAT.splitlines(True))
        self.assertEqual(bp["start"], 12.0)
        # first stage: wall 15.0 - (20.0 - 12.0) = 7.0
        self.assertAlmostEqual(first_event(ev, "init: init first stage"), 7.0)
        self.assertIsNone(first_event(ev, BOOT_COMPLETED))  # RTC jump, no anchor in range
        ph, _ = build(dm, FIXTURE_LOGCAT.splitlines(True))
        self.assertEqual(dict(ph)["init first stage"], 7.0)

    def test_render(self):
        ph, sv = build(FIXTURE_DMESG.splitlines(True), FIXTURE_LOGCAT.splitlines(True))
        txt = render(ph, sv, 2)
        self.assertIn("| zygote started | 10.00 | 7.00 |", txt)
        self.assertIn("| slowboi | 3.20 | 2.50 | exit |", txt)
        self.assertIn("boot_completed", compact([("x", ph)]))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dmesg")
    ap.add_argument("--logcat")
    ap.add_argument("--top", type=int, default=10)
    ap.add_argument("--compact", nargs="+", metavar="LABEL:DMESG:LOGCAT",
                    help="one table row per boot, main phases only")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        res = unittest.TextTestRunner(verbosity=1).run(unittest.defaultTestLoader.loadTestsFromTestCase(SelfTest))
        return 0 if res.wasSuccessful() else 1
    if a.compact:
        rows = []
        for spec in a.compact:
            label, dmf, lcf = spec.split(":", 2)
            rows.append((label, build(readlines(dmf), readlines(lcf))[0]))
        print(compact(rows))
        return 0
    if not (a.dmesg and a.logcat):
        ap.error("--dmesg and --logcat are required (or --compact / --selftest)")
    ph, sv = build(readlines(a.dmesg), readlines(a.logcat))
    print(render(ph, sv, a.top))
    g = slowest_gap(ph)
    if g:
        print("\nSlowest phase: %s -> %s, %.2f s" % g)
    return 0


if __name__ == "__main__":
    sys.exit(main())
