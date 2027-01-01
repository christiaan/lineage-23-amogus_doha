#!/usr/bin/env python3
"""Init .rc lint for the mainline product (doha_android#87, backlog 511).

Desk only, Python stdlib:  python3 -I mainline/tests/rc-lint.py [--selftest]

Checks, for every .rc under mainline/android (ueventd*.rc is another grammar
and is skipped):
  binary    each `service` and `exec`/`exec_background` path (and a script
            path that follows /system/bin/sh) is installed by the product:
            a PRODUCT_COPY_FILES destination in device.mk/device-test.mk, a
            product Android.bp module that a PRODUCT_PACKAGES* line lists, or
            a PRODUCT_PACKAGES name equal to the file name (AOSP and
            external modules: /vendor/bin/tqftpserv, /vendor/bin/hw/<hal>).
            Paths under BIN_OK_PREFIXES come with AOSP and are not checked.
  seclabel  each `seclabel u:r:X:s0` (service option or exec argument) names
            a domain that a product .te declares (`type X`) or is in
            AOSP_DOMAINS.
  prop-ctx  each vendor.doha.* property that an rc or a script sets
            (`setprop`) has a property_contexts line (AOSP semantics: a line
            matches by prefix).
  trigger   each `on property:NAME=...` has a setter somewhere in
            mainline/android (setprop NAME, a "NAME" string in a source or
            script, NAME= in a .mk), unless NAME starts with a
            PLATFORM_PROP_PREFIXES entry (set by Android or by the kernel
            command line).
  no-user   each `service` without a `user` option runs as root; its
            seclabel must then be a domain that a product .te declares (a
            dedicated, reviewed domain), not AOSP_DOMAINS and not absent.
  restart-loop  a `service` that runs a shell script under /vendor/bin/*.sh
            (directly or after /system/bin/sh) without `oneshot` or
            `disabled` is restarted by init each time the script exits,
            for ever (a script that exits 0 included).
  rc-installed  each .rc is a PRODUCT_COPY_FILES source or an Android.bp
            init_rc.
Known findings on master live in rc-lint-allow.txt: `check|subject|reason`.
A finding not in the list fails; a list entry that no longer matches fails
too (delete it, the problem was fixed).
"""
import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "android"))

# Installed by AOSP, not by the product: no product module to look up.
BIN_OK_PREFIXES = (
    "/system/bin/",      # sh, svc, watchdogd, toybox: AOSP system image
    "/system/xbin/",
    "/apex/",            # APEX payloads (gatekeeper, drm_hwcomposer, ...)
)
# AOSP / LineageOS domains a product rc may name without declaring them.
AOSP_DOMAINS = {
    "su",        # userdebug policy only; test rc is installed in test builds only
    "init", "shell", "vendor_init", "toolbox", "vendor_toolbox",
}
# Properties set by Android or the bootloader, not by product code.
PLATFORM_PROP_PREFIXES = ("ro.", "sys.", "init.svc.", "debug.", "dev.", "persist.sys.", "gsm.")

SECTION = re.compile(r"^(service|on|import)\b")


def logical_lines(text):
    """Comment-stripped lines with backslash continuations joined."""
    out, cur = [], ""
    for raw in text.splitlines():
        line = raw.rstrip()
        if not cur and line.lstrip().startswith("#"):
            continue
        if line.endswith("\\"):
            cur += line[:-1] + " "
            continue
        cur += line
        if cur.strip():
            out.append(cur.strip())
        cur = ""
    if cur.strip():
        out.append(cur.strip())
    return out


def parse_rc(text):
    """-> dict(services=[(name, [argv], [seclabel])], execs=[(argv, seclabel|None)],
    setprops=[name], triggers=[name])."""
    r = dict(services=[], execs=[], setprops=[], triggers=[], svcopts=[])
    sec = None
    for ln in logical_lines(text):
        tok = ln.split()
        if tok[0] == "on":
            sec = "on"
            for m in re.finditer(r"property:([^=\s&]+)", ln):
                r["triggers"].append(m.group(1))
            continue
        if tok[0] == "service":
            sec = "service"
            if len(tok) >= 3:
                r["services"].append((tok[1], tok[2:], []))
                r["svcopts"].append({})
            continue
        if tok[0] == "import":
            sec = None
            continue
        if sec == "service" and r["services"] and len(r["svcopts"]) == len(r["services"]):
            r["svcopts"][-1].setdefault(tok[0], tok[1:])
        if sec == "service" and tok[0] == "seclabel" and len(tok) > 1 and r["services"]:
            r["services"][-1][2].append(tok[1])
        elif tok[0] in ("exec", "exec_background"):
            if "--" in tok:
                i = tok.index("--")
                pre, argv = tok[1:i], tok[i + 1:]
                sl = pre[0] if pre and pre[0].startswith("u:r:") else None
                r["execs"].append((argv, sl))
        elif tok[0] == "setprop" and len(tok) > 1:
            r["setprops"].append(tok[1])
    return r


def exe_paths(argv):
    """Binary path plus a script path after /system/bin/sh (or bash)."""
    out = []
    if not argv or not argv[0].startswith("/"):
        return out
    out.append(argv[0])
    if argv[0] in ("/system/bin/sh", "/system/bin/bash"):
        for a in argv[1:]:
            if a.startswith("-"):
                continue
            if a.startswith("/"):
                out.append(a)
            break
    return out


# ---- product side -------------------------------------------------------

def mk_text(text):
    """Join backslash continuations, drop comments."""
    t = re.sub(r"\\\n", " ", text)
    return "\n".join(l.split("#")[0] for l in t.splitlines())


def parse_mk(text):
    """-> (copy_pairs [(src, dst)], packages set, assigned property names)."""
    t = mk_text(text)
    pairs, pk, props = [], set(), set()
    for line in t.splitlines():
        m = re.match(r"\s*PRODUCT_COPY_FILES\s*\+?:?=\s*(.*)", line)
        if m:
            for w in m.group(1).split():
                if ":" in w and "$(foreach" not in w:
                    s, d = w.split(":", 1)
                    pairs.append((s, d))
            continue
        m = re.match(r"\s*PRODUCT_PACKAGES\w*\s*\+?:?=\s*(.*)", line)
        if m:
            pk.update(w for w in m.group(1).split() if re.match(r"^[\w.+-]+$", w))
            continue
        for m in re.finditer(r"([A-Za-z][\w.]*\.[\w.]+)=", line):
            props.add(m.group(1))
    return pairs, pk, props


def parse_bp(text):
    """-> [(type, name, stem, rel, vendor, init_rc[])] of binary-like modules."""
    mods = []
    for m in re.finditer(r"^(\w+)\s*\{", text, re.M):
        typ = m.group(1)
        if typ not in ("cc_binary", "sh_binary", "rust_binary", "python_binary_host"):
            continue
        depth, i = 0, m.end() - 1
        j = i
        while j < len(text):
            if text[j] == "{":
                depth += 1
            elif text[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        body = text[i:j]

        def s(key):
            mm = re.search(r"^\s*%s:\s*\"([^\"]*)\"" % key, body, re.M)
            return mm.group(1) if mm else None
        rcs = re.findall(r"\"([^\"]+\.rc)\"", (re.search(r"init_rc:\s*\[(.*?)\]", body, re.S) or [None, ""])[1])
        vend = bool(re.search(r"^\s*(vendor|proprietary):\s*true", body, re.M))
        mods.append((typ, s("name"), s("stem"), s("relative_install_path") or "", vend, rcs))
    return mods


def read(p):
    with open(p, errors="replace") as f:
        return f.read()


class Product:
    def __init__(self):
        self.installed = set()      # absolute device paths
        self.copy_srcs = set()      # normalized repo-relative sources
        self.pkgs = set()
        self.set_props = set()
        self.init_rcs = set()       # rc basenames from init_rc:
        self.domains = set()
        self.prop_ctx = []
        self.corpus = ""            # all non-rc text, for trigger setters

    def load(self, root):
        mks, bps = [], []
        for d, _, fs in os.walk(root):
            for f in fs:
                p = os.path.join(d, f)
                if f.endswith(".mk"):
                    mks.append(p)
                elif f == "Android.bp":
                    bps.append(p)
        for p in mks:
            pairs, pk, props = parse_mk(read(p))
            self.pkgs |= pk
            self.set_props |= props
            for s, d in pairs:
                d = d.replace("$(TARGET_COPY_OUT_VENDOR)", "/vendor") \
                     .replace("$(TARGET_COPY_OUT_SYSTEM)", "/system") \
                     .replace("$(TARGET_COPY_OUT_PRODUCT)", "/product") \
                     .replace("$(TARGET_COPY_OUT_SYSTEM_EXT)", "/system_ext")
                self.installed.add(d)
                self.copy_srcs.add(os.path.basename(s))
        for p in bps:
            for typ, name, stem, rel, vend, rcs in parse_bp(read(p)):
                if not name:
                    continue
                self.init_rcs.update(os.path.basename(r) for r in rcs)
                if name not in self.pkgs and not any(name == n for n in self.pkgs):
                    continue
                base = "/vendor" if vend else "/system"
                self.installed.add("%s/bin/%s%s" % (base, rel + "/" if rel else "", stem or name))
        for d, _, fs in os.walk(root):
            for f in fs:
                p = os.path.join(d, f)
                if f.endswith(".te"):
                    for m in re.finditer(r"^\s*type\s+(\w+)\s*[,;]", read(p), re.M):
                        self.domains.add(m.group(1))
                elif f == "property_contexts":
                    for ln in read(p).splitlines():
                        ln = ln.strip()
                        if ln and not ln.startswith("#"):
                            self.prop_ctx.append(ln.split()[0])
                if not f.endswith(".rc") and not f.endswith((".bin", ".png", ".so", ".ko")):
                    try:
                        self.corpus += read(p) + "\n"
                    except OSError:
                        pass
        return self

    def has_binary(self, path):
        if path in self.installed:
            return True
        b = os.path.basename(path)
        # AOSP / external module named like the file (module name == file name)
        if path.startswith("/vendor/bin/") and b in self.pkgs:
            return True
        return False

    def has_prop_ctx(self, prop):
        return any(prop.startswith(c) for c in self.prop_ctx)

    def has_setter(self, prop, rc_setprops):
        if prop in rc_setprops or prop in self.set_props:
            return True
        for m in re.finditer(r"setprop\s+[\"']?([\w.]+)\$", self.corpus):
            if prop.startswith(m.group(1)):   # setprop "vendor.doha.ro.$p" ...
                return True
        q = re.escape(prop)
        return bool(re.search(r"setprop\s+%s\b|[\"']%s[\"']|resetprop\s+%s\b" % (q, q, q), self.corpus))


def lint(product, rc_files):
    """rc_files: {name: text}. -> sorted list of (check, subject, detail)."""
    f = set()
    parsed = {n: parse_rc(t) for n, t in rc_files.items()}
    all_setprops = set()
    for p in parsed.values():
        all_setprops.update(p["setprops"])
    for n, p in parsed.items():
        argvs = [(name, argv, sl) for name, argv, sl in p["services"]]
        argvs += [("exec", argv, [sl] if sl else []) for argv, sl in p["execs"]]
        for name, argv, sls in argvs:
            for path in exe_paths(argv):
                if path.startswith(BIN_OK_PREFIXES) or "${" in path:
                    continue
                if not product.has_binary(path):
                    f.add(("binary", "%s:%s" % (n, path), "%s: %s is not installed by the product" % (name, path)))
            for sl in sls:
                m = re.match(r"u:r:(\w+):s0", sl)
                if not m:
                    f.add(("seclabel", "%s:%s" % (n, sl), "%s: malformed seclabel" % name))
                elif m.group(1) not in product.domains and m.group(1) not in AOSP_DOMAINS:
                    f.add(("seclabel", "%s:%s" % (n, m.group(1)), "%s: no `type %s` in a product .te" % (name, m.group(1))))
        for (name, argv, sls), opts in zip(p["services"], p["svcopts"]):
            if "user" not in opts:
                doms = [m.group(1) for m in (re.match(r"u:r:(\w+):s0", x) for x in sls) if m]
                if not any(d in product.domains and d not in AOSP_DOMAINS for d in doms):
                    f.add(("no-user", "%s:%s" % (n, name), "%s: no `user` (runs as root) and seclabel %s is not a product domain" % (name, sls or "absent")))
            if not ({"oneshot", "disabled"} & set(opts)) and any(
                    x.startswith("/vendor/bin/") and x.endswith(".sh") for x in exe_paths(argv)):
                f.add(("restart-loop", "%s:%s" % (n, name), "%s: shell script service without oneshot or disabled is restarted when it exits" % name))
        for prop in p["setprops"]:
            if prop.startswith("vendor.doha.") and not product.has_prop_ctx(prop):
                f.add(("prop-ctx", prop, "%s sets %s, no property_contexts line" % (n, prop)))
        for prop in p["triggers"]:
            if prop.startswith(PLATFORM_PROP_PREFIXES):
                continue
            if not product.has_setter(prop, all_setprops):
                f.add(("trigger", prop, "%s: on property:%s, nothing sets it" % (n, prop)))
    for m in re.finditer(r"setprop\s+(vendor\.doha\.[\w.]+)", product.corpus):
        if not product.has_prop_ctx(m.group(1)):
            f.add(("prop-ctx", m.group(1), "a script sets %s, no property_contexts line" % m.group(1)))
    return sorted(f)


def real_rc_files(root):
    out = {}
    for d, _, fs in os.walk(root):
        for fn in fs:
            if fn.endswith(".rc") and not fn.startswith("ueventd"):
                p = os.path.join(d, fn)
                out[os.path.relpath(p, root)] = read(p)
    return out


def rc_installed_findings(product, rc_files):
    f = []
    for n in rc_files:
        b = os.path.basename(n)
        if b not in product.copy_srcs and b not in product.init_rcs:
            f.append(("rc-installed", n, "%s is neither copied by a .mk nor an init_rc" % n))
    return f


def load_allow(path):
    out = {}
    for ln in read(path).splitlines():
        if ln.strip() and not ln.startswith("#"):
            c, s, why = (x.strip() for x in ln.split("|", 2))
            if not why:
                raise SystemExit("rc-lint-allow.txt: entry without a reason: " + ln)
            out[(c, s)] = why
    return out


def run_real():
    product = Product().load(ROOT)
    rcs = real_rc_files(ROOT)
    found = lint(product, rcs) + rc_installed_findings(product, rcs)
    allow = load_allow(os.path.join(HERE, "rc-lint-allow.txt"))
    bad = 0
    keys = set()
    for c, s, d in found:
        keys.add((c, s))
        if (c, s) in allow:
            print("allowed  %-12s %s (%s)" % (c, s, allow[(c, s)]))
        else:
            print("FINDING  %-12s %s: %s" % (c, s, d))
            bad += 1
    for k in sorted(set(allow) - keys):
        print("STALE    %-12s %s (allow-list entry matches nothing)" % k)
        bad += 1
    print("rc-lint: %d rc files, %d findings (%d allowed), %d failing" % (len(rcs), len(found), len(found) - (bad - len(set(allow) - keys)), bad))
    return 1 if bad else 0


# ---- self-tests ---------------------------------------------------------

def tiny_product():
    p = Product()
    p.installed = {"/vendor/bin/ok.sh", "/vendor/bin/hw/hal-x"}
    p.pkgs = {"external_daemon"}
    p.domains = {"my_dom"}
    p.prop_ctx = ["vendor.doha.known.", "vendor.doha.from."]
    p.set_props = {"vendor.doha.made.in.mk"}
    p.corpus = 'x = "vendor.doha.from.source"\nsetprop vendor.doha.from.script 1\n'
    p.copy_srcs = {"a.rc"}
    return p


def kinds(rc, product=None, all_checks=False):
    """Findings of `rc`; the older cases ignore no-user/restart-loop (their
    fixtures name no user), the new cases and test_clean ask for all."""
    return {(c, s) for c, s, _ in lint(product or tiny_product(), {"t.rc": rc})
            if all_checks or c not in ("no-user", "restart-loop")}


class Selftest(unittest.TestCase):
    def test_clean(self):
        rc = ("service good /vendor/bin/ok.sh a\n    seclabel u:r:my_dom:s0\n    oneshot\n"
              "on boot\n    exec - root root -- /vendor/bin/hw/hal-x\n"
              "service ext /vendor/bin/external_daemon\n    class core\n")
        self.assertEqual(kinds(rc, all_checks=True) - {("no-user", "t.rc:ext")}, set())

    def test_missing_binary_service(self):
        self.assertEqual(kinds("service a /vendor/bin/nope\n    class main\n"),
                         {("binary", "t.rc:/vendor/bin/nope")})

    def test_missing_binary_exec_and_script_after_sh(self):
        rc = ("on boot\n    exec - root root -- /vendor/bin/gone.sh x\n"
              "service b /system/bin/sh /vendor/bin/missing.sh\n    oneshot\n")
        self.assertEqual(kinds(rc), {("binary", "t.rc:/vendor/bin/gone.sh"),
                                     ("binary", "t.rc:/vendor/bin/missing.sh")})

    def test_aosp_prefix_not_flagged(self):
        self.assertEqual(kinds("service w /system/bin/watchdogd\n    class core\n"), set())

    def test_unknown_seclabel_service_and_exec(self):
        rc = ("service a /vendor/bin/ok.sh\n    seclabel u:r:ghost:s0\n"
              "on boot\n    exec u:r:spook:s0 root root -- /vendor/bin/ok.sh\n")
        self.assertEqual(kinds(rc), {("seclabel", "t.rc:ghost"), ("seclabel", "t.rc:spook")})

    def test_no_user(self):
        rc = ("service a /vendor/bin/ok.sh\n    seclabel u:r:su:s0\n    oneshot\n"
              "service b /vendor/bin/ok.sh\n    oneshot\n"
              "service c /vendor/bin/ok.sh\n    seclabel u:r:my_dom:s0\n    oneshot\n"
              "service d /vendor/bin/ok.sh\n    user system\n    oneshot\n"
              "service e /vendor/bin/ok.sh\n    user root\n    seclabel u:r:su:s0\n    oneshot\n")
        self.assertEqual({k for k in kinds(rc, all_checks=True) if k[0] == "no-user"},
                         {("no-user", "t.rc:a"), ("no-user", "t.rc:b")})

    def test_restart_loop(self):
        rc = ("service a /vendor/bin/ok.sh\n    user system\n"
              "service b /system/bin/sh /vendor/bin/ok.sh\n    user system\n"
              "service c /vendor/bin/ok.sh\n    user system\n    oneshot\n"
              "service d /vendor/bin/ok.sh\n    user system\n    disabled\n"
              "service e /vendor/bin/hw/hal-x\n    user system\n")
        self.assertEqual({k for k in kinds(rc, all_checks=True) if k[0] == "restart-loop"},
                         {("restart-loop", "t.rc:a"), ("restart-loop", "t.rc:b")})

    def test_aosp_domain_ok(self):
        self.assertEqual(kinds("service a /vendor/bin/ok.sh\n    seclabel u:r:su:s0\n"), set())

    def test_prop_context_missing(self):
        self.assertEqual(kinds("on boot\n    setprop vendor.doha.unlabeled 1\n    setprop vendor.doha.known.x 1\n"),
                         {("prop-ctx", "vendor.doha.unlabeled")})

    def test_script_setprop_needs_context(self):
        p = tiny_product()
        p.corpus += "setprop vendor.doha.script.only 1\n"
        got = {(c, s) for c, s, _ in lint(p, {})}
        self.assertEqual(got, {("prop-ctx", "vendor.doha.script.only")})

    def test_trigger_without_setter(self):
        rc = ("on property:vendor.doha.never=1\n    start x\n"
              "on property:vendor.doha.from.source=1\n    start x\n"
              "on property:vendor.doha.from.script=1 && property:vendor.doha.made.in.mk=1\n    start x\n"
              "on property:vendor.doha.set.in.rc=1\n    start x\n"
              "on boot\n    setprop vendor.doha.known.set.in.rc 1\n"
              "on property:ro.boot.whatever=*\n    start x\n")
        self.assertEqual(kinds(rc), {("trigger", "vendor.doha.never"), ("trigger", "vendor.doha.set.in.rc")})

    def test_dynamic_setprop_counts_as_setter(self):
        p = tiny_product()
        p.corpus += 'setprop "vendor.doha.dyn.$name" 1\n'
        got = {(c, s) for c, s, _ in lint(p, {"t.rc": "on property:vendor.doha.dyn.a=1\n    start x\n"})}
        self.assertEqual(got, set())

    def test_continuation_and_comments(self):
        rc = "# service c /vendor/bin/commented\nservice a /vendor/bin/ok.sh \\\n   arg\n    seclabel \\\n u:r:ghost:s0\n"
        self.assertEqual(kinds(rc), {("seclabel", "t.rc:ghost")})

    def test_rc_installed(self):
        p = tiny_product()
        got = rc_installed_findings(p, {"d/a.rc": "", "d/b.rc": ""})
        self.assertEqual([s for _, s, _ in got], ["d/b.rc"])

    def test_parse_mk_and_bp(self):
        pairs, pk, props = parse_mk("PRODUCT_COPY_FILES += \\\n  a/x.sh:$(TARGET_COPY_OUT_VENDOR)/bin/x.sh \\\n  b:c\nPRODUCT_PACKAGES_DEBUG += foo bar # c\nPRODUCT_PROPERTY_OVERRIDES += a.b.c=1\n")
        self.assertEqual(pairs[0], ("a/x.sh", "$(TARGET_COPY_OUT_VENDOR)/bin/x.sh"))
        self.assertEqual(pk, {"foo", "bar"})
        self.assertEqual(props, {"a.b.c"})
        mods = parse_bp('cc_binary {\n name: "m",\n vendor: true,\n relative_install_path: "hw",\n init_rc: ["m.rc"],\n}\n')
        self.assertEqual(mods, [("cc_binary", "m", None, "hw", True, ["m.rc"])])

    def test_bp_module_only_if_packaged(self):
        p = Product()
        p.pkgs = {"m"}
        p.installed = {"/vendor/bin/hw/m"}
        self.assertTrue(p.has_binary("/vendor/bin/hw/m"))
        self.assertFalse(p.has_binary("/vendor/bin/hw/unlisted"))


def main():
    if "--selftest" in sys.argv:
        r = unittest.TextTestRunner(verbosity=1).run(unittest.defaultTestLoader.loadTestsFromTestCase(Selftest))
        return 0 if r.wasSuccessful() else 1
    return run_real()


if __name__ == "__main__":
    sys.exit(main())
