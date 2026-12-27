#!/usr/bin/env python3
"""Compare two wakeup-source snapshots (doha_android #256/#232).

Usage: python3 -I wakeup-diff.py before after [-n N]

Each file is auto-detected as either
 (a) the debugfs table /sys/kernel/debug/wakeup_sources (tab-separated,
     header "name active_count event_count ... prevent_suspend_time", times
     in ms), or
 (b) the sysfs summary sleep-check.sh writes (<name>-wakeup.txt), one line
     "name active=N event=N wakeup=N total_ms=N" per source.
Sources sharing a name (several input devices are called "event0") are
summed. Output: per-source deltas sorted by total time, top N (default 15).
A source that is not in `before` is marked NEW; one that is active at the
moment of the `after` snapshot (debugfs active_since != 0) is marked ACTIVE.
Format (b) has no prevent_suspend_time or active_since, so those show "-".
"""
import argparse
import re
import sys

SYSFS_RE = re.compile(
    r"^(?P<name>.*?) active=(?P<a>\d+) event=(?P<e>\d+) "
    r"wakeup=(?P<w>\d+) total_ms=(?P<t>\d+)\s*$")


def _new():
    return {"active": 0, "event": 0, "wakeup": 0, "total": 0,
            "prevent": None, "active_now": None}


def _add(d, name, **kw):
    s = d.setdefault(name, _new())
    for k in ("active", "event", "wakeup", "total"):
        s[k] += kw[k]
    for k in ("prevent", "active_now"):
        if kw[k] is not None:
            s[k] = (s[k] or 0) + kw[k]


def parse(text):
    """Return (format, {name: stats}); format is 'debugfs' or 'sysfs'."""
    lines = [l for l in text.splitlines() if l.strip()]
    if not lines:
        raise ValueError("empty file")
    out = {}
    # a snapshot may start with stray lines (a count) before the header
    for i, l in enumerate(lines[:5]):
        if l.split()[:2] == ["name", "active_count"]:
            lines = lines[i:]
            break
    if lines[0].split()[:2] == ["name", "active_count"]:
        cols = lines[0].split()
        idx = {c: i for i, c in enumerate(cols)}
        need = ("active_count", "event_count", "wakeup_count",
                "total_time", "active_since")
        for n in need:
            if n not in idx:
                raise ValueError("debugfs header lacks " + n)
        for l in lines[1:]:
            # Fields are tab separated, the name is padded with spaces and
            # may itself contain spaces; fall back to the last N fields.
            if "\t" in l:
                parts = l.split("\t")
                name = parts[0].strip() or "(unnamed)"
                nums = [p.strip() for p in parts[1:] if p.strip() != ""]
            else:
                p = l.split()
                name, nums = " ".join(p[:len(p) - len(cols) + 1]), \
                    p[len(p) - len(cols) + 1:]
            if len(nums) != len(cols) - 1:
                raise ValueError("bad debugfs line: " + l)
            v = {c: int(nums[i - 1]) for c, i in idx.items() if i}
            _add(out, name, active=v["active_count"], event=v["event_count"],
                 wakeup=v["wakeup_count"], total=v["total_time"],
                 prevent=v.get("prevent_suspend_time"),
                 active_now=1 if v["active_since"] else 0)
        return "debugfs", out
    for l in lines:
        m = SYSFS_RE.match(l)
        if not m:
            raise ValueError("unknown format, line: " + l)
        _add(out, m["name"], active=int(m["a"]), event=int(m["e"]),
             wakeup=int(m["w"]), total=int(m["t"]), prevent=None,
             active_now=None)
    return "sysfs", out


def diff(before, after):
    rows = []
    for name, a in after.items():
        b = before.get(name)
        new = b is None
        b = b or _new()
        d = {"name": name, "new": new,
             "active": a["active"] - b["active"],
             "event": a["event"] - b["event"],
             "wakeup": a["wakeup"] - b["wakeup"],
             "total": a["total"] - b["total"],
             "prevent": None, "active_now": bool(a["active_now"])}
        if a["prevent"] is not None:
            d["prevent"] = a["prevent"] - (b["prevent"] or 0)
        rows.append(d)
    rows.sort(key=lambda r: (-r["total"], r["name"]))
    return rows


def render(rows, n):
    fmt = lambda v: "-" if v is None else str(v)
    out = ["%-28s %9s %9s %9s %12s %12s  %s" % (
        "source", "d_active", "d_event", "d_wakeup", "d_total_ms",
        "d_prevent_ms", "")]
    for r in rows[:n]:
        flags = " ".join(f for f, on in (("NEW", r["new"]),
                                         ("ACTIVE", r["active_now"])) if on)
        out.append("%-28s %9d %9d %9d %12d %12s  %s" % (
            r["name"], r["active"], r["event"], r["wakeup"], r["total"],
            fmt(r["prevent"]), flags))
    if rows and rows[0]["total"] > 0:
        out.append("kept awake longest: %s (%d ms)" % (
            rows[0]["name"], rows[0]["total"]))
    else:
        out.append("kept awake longest: none (0 ms)")
    return "\n".join(out)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("before")
    ap.add_argument("after")
    ap.add_argument("-n", type=int, default=15)
    a = ap.parse_args(argv)
    try:
        parsed = []
        for p in (a.before, a.after):
            with open(p, errors="replace") as f:
                parsed.append(parse(f.read()))
    except (OSError, ValueError) as e:
        print("wakeup-diff: %s" % e, file=sys.stderr)
        return 2
    if parsed[0][0] != parsed[1][0]:
        print("wakeup-diff: note: formats differ (%s vs %s); only the "
              "common columns are meaningful" % (parsed[0][0], parsed[1][0]),
              file=sys.stderr)
    print(render(diff(parsed[0][1], parsed[1][1]), a.n))
    return 0


if __name__ == "__main__":
    sys.exit(main())
