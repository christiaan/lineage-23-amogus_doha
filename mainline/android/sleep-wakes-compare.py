#!/usr/bin/env python3
"""Compare wake counts of two saved sleep-check runs: Bluetooth on vs off (#334 item 5b).

usage: sleep-wakes-compare.py ON_RUN OFF_RUN      (a run dir, or its parent holding sleep256/)
       sleep-wakes-compare.py selftest

Reads the files sleep-check.sh pulls from the phone (stdlib only, no phone needed):
  start-/end-stats.txt   "boottime N monotonic N", "success N", "fail N"
  start-/end-wakeup.txt  "<name> active=A event=E wakeup=W total_ms=T" per source
  end-irq.txt            /proc/interrupts (IRQ names)
  dmesg.txt              "PM: Triggering wakeup from IRQ N" (one per wake)
Per run: suspends/hour, share of wall time asleep (boottime minus monotonic,
since the monotonic clock stops in s2idle), top 5 wake IRQs and wakeup sources.

Verdict thresholds (BT costs wakes), on suspends per hour of on vs off:
  yes      on >= 1.25 x off and at least 5 more suspends than off would have
           in the same time, or a Bluetooth-named wake IRQ/source (bt, blue, hci,
           qca, serial, uart) with wakes in the on run and none in the off run
  no       on <= 1.10 x off and no such Bluetooth-named wake
  unclear  anything else, or a run under 10 suspends or under 30 min, or the
           two wall times differ by more than 25 %
It counts wakes only: it says nothing about mAh (no fuel gauge on the image).
"""
import os
import re
import sys
import tempfile
from collections import Counter

BT_NAME = re.compile(r"bt|blue|hci|qca|serial|uart", re.I)
SRC = re.compile(r"^(.*?) active=(\d+) event=(\d+) wakeup=(\d+) total_ms=(\d+)\s*$")
IRQ = re.compile(r"^\s*(\d+):.*\s(\S+)\s*$")
WAKE = re.compile(r"PM: Triggering wakeup from IRQ (\d+)")


def rd(d, name):
    p = os.path.join(d, name)
    if not os.path.exists(p):
        return ""
    with open(p, errors="replace") as f:
        return f.read()


def rundir(d):
    s = os.path.join(d, "sleep256")
    return s if os.path.isdir(s) else d


def stats(text):
    v = {}
    for k in ("boottime", "monotonic", "success", "fail"):
        m = re.search(r"\b%s (\d+)" % k, text)
        v[k] = int(m.group(1)) if m else 0
    return v


def sources(text):
    c = Counter()
    for line in text.splitlines():
        m = SRC.match(line)
        if m:
            c[m.group(1) or "(unnamed)"] += int(m.group(4))
    return c


def load(d):
    if not os.path.isdir(d):
        sys.exit("sleep-wakes-compare: %s is not a directory" % d)
    d = rundir(d)
    t0, t1 = rd(d, "start-stats.txt"), rd(d, "end-stats.txt")
    if "boottime" not in t0 or "boottime" not in t1:
        # no clock readings: every count would be 0 and the verdict would read
        # as a measurement ("unclear" with exit 0) when there is none
        sys.exit("sleep-wakes-compare: no start-/end-stats.txt with boottime in %s" % d)
    s0, s1 = stats(t0), stats(t1)
    wall = s1["boottime"] - s0["boottime"]
    awake = s1["monotonic"] - s0["monotonic"]
    names = {}
    for line in rd(d, "end-irq.txt").splitlines():
        m = IRQ.match(line)
        if m:
            names[m.group(1)] = m.group(2)
    irqs = Counter()
    for m in WAKE.finditer(rd(d, "dmesg.txt")):
        irqs["%s %s" % (m.group(1), names.get(m.group(1), "?"))] += 1
    w0, w1 = sources(rd(d, "start-wakeup.txt")), sources(rd(d, "end-wakeup.txt"))
    srcs = Counter({k: v - w0.get(k, 0) for k, v in w1.items() if v - w0.get(k, 0) > 0})
    n = s1["success"] - s0["success"]
    hours = wall / 3600.0
    return {
        "dir": d, "wall": wall, "awake": awake, "suspends": n,
        "failed": s1["fail"] - s0["fail"],
        "per_hour": n / hours if hours > 0 else 0.0,
        "asleep": 100.0 * (wall - awake) / wall if wall > 0 else 0.0,
        "irqs": irqs, "srcs": srcs,
    }


def top(c, n=5):
    return ", ".join("%s x%d" % kv for kv in c.most_common(n)) or "none"


def report(label, r):
    print("%s  (%s)" % (label, r["dir"]))
    print("  wall %d s (%.0f min), awake %d s, suspends %d (%d failed)"
          % (r["wall"], r["wall"] / 60.0, r["awake"], r["suspends"], r["failed"]))
    print("  suspends/hour %.1f, asleep %.1f %% of wall time" % (r["per_hour"], r["asleep"]))
    print("  top wake IRQs: " + top(r["irqs"]))
    print("  top wakeup sources: " + top(r["srcs"]))


def btnames(r):
    return {k for k in list(r["irqs"]) + list(r["srcs"]) if BT_NAME.search(k.split(" ", 1)[-1] if k[0].isdigit() else k)}


def verdict(on, off):
    if min(on["suspends"], off["suspends"]) < 10 or min(on["wall"], off["wall"]) < 1800:
        return "unclear", "a run has under 10 suspends or under 30 min"
    if abs(on["wall"] - off["wall"]) > 0.25 * max(on["wall"], off["wall"]):
        return "unclear", "wall times differ by more than 25 %"
    ratio = on["per_hour"] / off["per_hour"] if off["per_hour"] else float("inf")
    extra = on["suspends"] - off["per_hour"] * on["wall"] / 3600.0
    only_on = [k for k in btnames(on) if k not in btnames(off)]
    if only_on:
        return "yes", "BT-named wake only with BT on: " + ", ".join(sorted(only_on))
    if ratio >= 1.25 and extra >= 5:
        return "yes", "on has %.2fx the suspends/hour, %.0f more than off would have" % (ratio, extra)
    if ratio <= 1.10:
        return "no", "on has %.2fx the suspends/hour of off (<= 1.10), no BT-named wake" % ratio
    return "unclear", "on has %.2fx the suspends/hour of off (between 1.10 and 1.25)" % ratio


def compare(on_dir, off_dir):
    on, off = load(on_dir), load(off_dir)
    report("BT on ", on)
    report("BT off", off)
    print("delta (on - off): suspends/hour %+.1f (x%.2f), asleep %+.1f points"
          % (on["per_hour"] - off["per_hour"],
             on["per_hour"] / off["per_hour"] if off["per_hour"] else 0, on["asleep"] - off["asleep"]))
    v, why = verdict(on, off)
    print("VERDICT: BT costs wakes: %s (%s; thresholds yes >= 1.25x and >= 5 extra, no <= 1.10x)" % (v, why))
    return v


def selftest():
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tests", "fixtures", "sleep-wakes")
    on, off = load(os.path.join(here, "bt-on")), load(os.path.join(here, "bt-off"))
    assert (on["wall"], on["awake"], on["suspends"]) == (6370, 94, 26), on
    assert (off["wall"], off["awake"], off["suspends"]) == (6348, 114, 34), off
    assert abs(on["per_hour"] - 14.69) < 0.01 and abs(off["per_hour"] - 19.28) < 0.01
    assert abs(on["asleep"] - 98.52) < 0.01, on["asleep"]
    assert abs(off["asleep"] - 98.20) < 0.01, off["asleep"]
    assert on["irqs"] == Counter({"104 pm8xxx_rtc_alarm": 26}), on["irqs"]
    assert off["irqs"] == Counter({"104 pm8xxx_rtc_alarm": 23, "86 WLAN_CE_2": 11}), off["irqs"]
    assert on["srcs"].most_common(1) == [("[timerfd]", 40)], on["srcs"]
    assert verdict(on, off)[0] == "no"
    assert verdict(off, on)[0] == "yes"  # swapped roles: 1.31x and 8 extra
    # synthetic cases
    base = dict(wall=7200, awake=100, suspends=20, failed=0, per_hour=10.0, asleep=98.0,
                irqs=Counter(), srcs=Counter(), dir="x")
    hi = dict(base, suspends=30, per_hour=15.0)
    assert verdict(hi, base)[0] == "yes"
    assert verdict(base, base)[0] == "no"
    assert verdict(dict(base, suspends=23, per_hour=11.5), base)[0] == "unclear"
    assert verdict(dict(base, suspends=5, per_hour=2.5), base)[0] == "unclear"
    assert verdict(dict(base, srcs=Counter({"hci_uart wake": 2})), base)[0] == "yes"
    assert verdict(dict(base, wall=3000), base)[0] == "unclear"
    print("selftest ok")


def main(argv):
    if len(argv) == 2 and argv[1] == "selftest":
        selftest()
        return 0
    if len(argv) != 3:
        print(__doc__)
        return 2
    compare(argv[1], argv[2])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
