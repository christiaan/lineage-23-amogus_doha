#!/usr/bin/env python3
"""Compare a saved KeyMint VTS (gtest) log with a list of expected failures.

Usage: python3 -I km-vts-expect.py [--expected FILE] LOG
       python3 -I km-vts-expect.py --selftest

Prints NEW FAIL / FIXED (expected, but passed) / EXPECTED per test and a
summary. Exit 0 if there is no NEW FAIL, 1 otherwise (2 on usage errors).

Test names are normalised so runs compare: the "PerInstance/" prefix, the
" (N ms)" timing and ", where GetParam() = ..." tail are dropped, and the
instance suffix "/0_android_hardware_security_keymint_IKeyMintDevice_default"
is cut. The expected file lists one normalised name per line, # comments.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(HERE, "tests", "fixtures", "km-vts-expect")
DEFAULT_EXPECTED = os.path.join(FIX, "expected-p1220c.txt")

LINE = re.compile(r"^\[ +(FAILED|OK) +\] (\S+)")


def normalise(name):
    name = re.sub(r"/\d+(_\S+)?$", "", name)  # instance suffix
    return re.sub(r"^PerInstance/", "", name)


def parse_log(path):
    failed, passed = set(), set()
    with open(path, errors="replace") as f:
        for line in f:
            m = LINE.match(line)
            if not m or "." not in m.group(2):
                continue
            (failed if m.group(1) == "FAILED" else passed).add(normalise(m.group(2)))
    return failed, passed


def read_expected(path):
    out = set()
    with open(path) as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if line:
                out.add(normalise(line))
    return out


def compare(log, expected_path, out=print):
    failed, passed = parse_log(log)
    if not failed and not passed:
        raise ValueError("no '[ OK ]' or '[ FAILED ]' test lines in " + log)
    expected = read_expected(expected_path)
    new = sorted(failed - expected)
    exp = sorted(failed & expected)
    fixed = sorted(expected & passed)
    for n in new:
        out("NEW FAIL  " + n)
    for n in fixed:
        out("FIXED     " + n)
    for n in exp:
        out("EXPECTED  " + n)
    unseen = len(expected - failed - passed)
    out("summary: %d expected, %d new fail, %d fixed%s" % (
        len(exp), len(new), len(fixed),
        ", %d expected not run (skipped/absent)" % unseen if unseen else ""))
    return new, exp, fixed


def selftest():
    new, exp, fixed = compare(os.path.join(FIX, "km-vts-p1220c.txt"),
                              DEFAULT_EXPECTED, out=lambda s: None)
    ok = (len(exp) == 26 and new == ["InstanceTest.AidlVersionInFeature"]
          and not fixed)
    print("selftest %s: %d expected, new fails %s, fixed %s" % (
        "OK" if ok else "FAILED", len(exp), new, fixed))
    return 0 if ok else 1


def main(argv):
    if argv == ["--selftest"]:
        return selftest()
    expected = DEFAULT_EXPECTED
    if len(argv) == 3 and argv[0] == "--expected":
        expected, argv = argv[1], argv[2:]
    if len(argv) != 1 or argv[0].startswith("-"):
        sys.stderr.write(__doc__)
        return 2
    try:
        new, _, _ = compare(argv[0], expected)
    except (OSError, ValueError) as e:
        # exit 2 like a usage error, so a missing log is not read as NEW FAIL
        print(f"km-vts-expect: {e}", file=sys.stderr)
        return 2
    return 1 if new else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
