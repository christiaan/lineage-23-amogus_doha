#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Host-side model of the pmi632-battery level for #302 (patches 0255-0258).

Replays the 2026-12-24 night run (night-1224-ds, test unit, SCUD cell)
through the coulomb counter math of qcom_pmi632_charger.c, old and new:

  old  : p1234k (Full forces 100 %, only awake time counted, ATL table)
  count: 0255 + 0256 + 0258 (no Full override, time in suspend counted with
         the S2 average of the poll after it, SCUD table), no re-anchor
  new  : the whole series, with the resume OCV re-anchor of 0257

What comes from the logs:
  - wake schedule: sleep256/log.txt "awake: suspends N boottime B monotonic
    M" lines (suspend counts, boottime and monotonic seconds), start and
    end from startgauge.txt / endgauge.txt
  - start level: the last S3 good OCV on the cable before unplug
    (logcat 19:07:23, 4232186 uV, status Full)
  - S2 average current: the night's own awake-only count, charge_counter
    3999530 -> 3977126 uAh over monotonic 3112 -> 5060 s = -41.4 mA (the
    mean S2 average the driver saw at its polls; QG's FIFO is mostly sleep)
  - end OCV: manual/end-now.txt VBAT 4033650 uV at -119018 uA, plus
    I x 150 mOhm = 4.052 V (gauge-302-analysis.md); LineageOS read 74 %
    after an idle hour (manual/lineage-level.txt)

What is assumed (no per-wake S2 voltage was logged that night): the cell's
OCV falls along the SCUD table in a straight line of charge between the
start and end OCV levels, and the S2 average voltage at a poll is that OCV
plus I x R_true. So "new" checks the re-anchor mechanics (how often it
fires, step sizes, where it ends, sensitivity to the R guess), not the
OCV data itself; "old" must reproduce the logged 99 % / 3977 mAh, which
checks the poll and clock model.

Usage: gauge-302-model.py [LOGDIR]   (default ~/doha/mainline/logs/night-1224-ds)
Exit 0 if old matches the log and new ends within 3 points of the end OCV.
"""
import os
import re
import sys

PCT = [100, 98, 96, 94, 92, 90, 88, 86, 84, 82, 80, 78, 76, 74, 72, 70,
       68, 66, 64, 62, 60, 58, 56, 54, 52, 50, 48, 46, 44, 42, 40, 38,
       36, 34, 32, 30, 28, 26, 24, 22, 20, 18, 16, 14, 12, 10,
       9, 8, 7, 6, 5, 4, 3, 2, 1, 0]
# 25 C column of pc-temp-v1-lut, 0.1 mV (as patch 0258)
SCUD = [43829, 43521, 43249, 42990, 42739, 42495, 42253, 42015,
        41782, 41555, 41330, 41122, 40947, 40774, 40528, 40231,
        40031, 39905, 39780, 39639, 39492, 39344, 39191, 38981,
        38693, 38527, 38467, 38419, 38358, 38295, 38237, 38182,
        38134, 38091, 38053, 38016, 37980, 37940, 37897, 37834,
        37738, 37625, 37493, 37345, 37186, 37086, 37054, 37036,
        37018, 36989, 36844, 36446, 35886, 35123, 33957, 30000]
ATL_OLD = [(4382000, 100), (4261000, 90), (4145000, 80), (4041000, 70),
           (3959000, 60), (3863000, 50), (3826000, 40), (3802000, 30),
           (3770000, 20), (3707000, 10), (3669000, 5), (3400000, 0)]

DESIGN_NAH = 4000000 * 1000
CC_PERIOD_MS = 10000
CC_SLEPT_MIN_MS = 2000
CC_KICK_MS = 5 * 60 * 1000
CC_RESUME_REST_UA = 60000
CC_RESUME_SLEEP_MS = 5 * 60 * 1000
CC_REST_DIV = 8


def div_round_closest(n, d):
    return (n + d // 2) // d if (n >= 0) == (d > 0) else -((-n + d // 2) // d)


def trunc_div(n, d):
    q = abs(n) // abs(d)
    return q if (n >= 0) == (d > 0) else -q


def cap_table(tbl):
    pts = [(v * 100, p) for v, p in zip(tbl, PCT)]
    return pts


def capacity(pts, uv):
    if uv >= pts[0][0]:
        return pts[0][1]
    for i in range(1, len(pts)):
        if uv >= pts[i][0]:
            du = pts[i - 1][0] - pts[i][0]
            dp = pts[i - 1][1] - pts[i][1]
            return pts[i][1] + div_round_closest((uv - pts[i][0]) * dp, du)
    return 0


def ocv_uv(pts, pct):
    """Inverse, as a float (the 'true' OCV for a fractional level)."""
    if pct >= pts[0][1]:
        return pts[0][0]
    for i in range(1, len(pts)):
        if pct >= pts[i][1]:
            du = pts[i - 1][0] - pts[i][0]
            dp = pts[i - 1][1] - pts[i][1]
            return pts[i][0] + (pct - pts[i][1]) * du / dp
    return pts[-1][0]


def cc_nah(pct):
    return trunc_div(DESIGN_NAH * max(0, min(100, pct)), 100)


def cc_pct(nah):
    return max(0, min(100, div_round_closest(max(nah, 0) * 100, DESIGN_NAH)))


def read_night(d):
    log = open(os.path.join(d, 'sleep256/log.txt')).read()
    sg = open(os.path.join(d, 'sleep256/startgauge.txt')).read()
    eg = open(os.path.join(d, 'sleep256/endgauge.txt')).read().splitlines()[0]
    end_now = open(os.path.join(d, 'manual/end-now.txt')).read()
    lin = open(os.path.join(d, 'manual/lineage-level.txt')).read()
    logcat = open(os.path.join(d, 'sleep256/logcat.txt'), errors='replace').read()

    def kv(s, k):
        return int(re.search(r'\b%s=(-?\d+)' % k, s).group(1))
    start = (kv(sg, 'boottime'), kv(sg, 'monotonic'), kv(sg, 'charge_counter'))
    end = (kv(eg, 'boottime'), kv(eg, 'monotonic'), kv(eg, 'charge_counter'),
           kv(eg, 'capacity'))
    wakes = [(int(a), int(b), int(c)) for a, b, c in re.findall(
        r'awake: suspends (\d+) boottime (\d+) monotonic (\d+)', log)]
    s3 = [int(x) for x in re.findall(r'S3 good OCV (\d+) uV', logcat)]
    v_end = kv(end_now, 'v')
    i_end = kv(end_now, 'i')
    lin_level = int(re.search(r'level: (\d+)', lin).group(1))
    return start, end, wakes, s3[-1], v_end, i_end, lin_level


def schedule(start, end, wakes):
    """Events (kind, bt_ms, mono_ms): 'resume' after each suspend, 'poll'
    every CC_PERIOD of awake time. Each logged interval holds dN suspends,
    spread evenly; awake time follows each resume."""
    ev = []
    pts = [(0, start[0], start[1])] + wakes + [(wakes[-1][0], end[0], end[1])]
    bt, mono = start[0] * 1000.0, start[1] * 1000.0
    next_poll = mono + CC_PERIOD_MS
    for (n0, b0, m0), (n1, b1, m1) in zip(pts, pts[1:]):
        k = max(n1 - n0, 1)
        sleep = ((b1 - b0) - (m1 - m0)) * 1000.0 / k
        awake = (m1 - m0) * 1000.0 / k
        for _ in range(k):
            bt += sleep
            ev.append(('resume', bt, mono))
            seg_end = mono + awake
            while next_poll <= seg_end:
                ev.append(('poll', bt + (next_poll - mono), next_poll))
                next_poll += CC_PERIOD_MS
            bt += awake
            mono = seg_end
    return ev


def run(mode, ev, start_level, s2_ua, true_pct, r_true_mohm, r_mohm=150,
        pts=None):
    """Returns (end pct, end nAh, number of re-anchors, largest step)."""
    nah = cc_nah(start_level)
    last_ua = s2_ua
    bt0, mono0 = ev[0][1], ev[0][2]
    last_bt, last_mono, last_poll_bt = bt0, mono0, bt0
    sleep_ms = 0
    rest_sleep = 0
    anchors, max_step = 0, 0
    for kind, bt, mono in ev:
        if kind == 'resume':
            if mode != 'old' and bt - last_poll_bt >= CC_KICK_MS:
                kind = 'poll'      # pmi632_chg_resume() kicks the poll
            else:
                continue
        last_poll_bt = bt
        ua = s2_ua
        dt_ms = int(mono - last_mono)
        if mode == 'old':
            nah += trunc_div((ua + last_ua) * dt_ms, 2 * 3600)
            nah = max(0, min(DESIGN_NAH, nah))
        else:
            slept = int((bt - last_bt) - (mono - last_mono))
            if slept >= CC_SLEPT_MIN_MS:
                sleep_ms += slept
            elif slept > 0:
                dt_ms += slept
            nah += trunc_div((ua + last_ua) * dt_ms, 2 * 3600)
            slept_now = 0
            if sleep_ms:
                nah += trunc_div(ua * sleep_ms, 3600)
                slept_now, sleep_ms = sleep_ms, 0
            if mode == 'new':
                if abs(ua) >= CC_RESUME_REST_UA:
                    rest_sleep = 0
                elif slept_now:
                    rest_sleep += slept_now
                    if rest_sleep >= CC_RESUME_SLEEP_MS:
                        t = true_pct(bt)
                        avg_uv = int(ocv_uv(pts, t) + ua * r_true_mohm / 1000)
                        ocv = avg_uv - trunc_div(ua * r_mohm, 1000)
                        target = cc_nah(capacity(pts, ocv))
                        step = trunc_div(target - nah, CC_REST_DIV)
                        nah += step
                        anchors += 1
                        max_step = max(max_step, abs(step))
                        rest_sleep = 0
            nah = max(0, min(DESIGN_NAH, nah))
        last_ua, last_bt, last_mono = ua, bt, mono
    return cc_pct(nah), nah, anchors, max_step


def main():
    d = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
        '~/doha/mainline/logs/night-1224-ds')
    start, end, wakes, s3_uv, v_end, i_end, lin_level = read_night(d)
    scud = cap_table(SCUD)
    ev = schedule(start, end, wakes)
    s2_ua = -round((start[2] - end[2]) * 3600 / (end[1] - start[1]))
    end_ocv = v_end - trunc_div(i_end * 150, 1000)
    start_pct = capacity(scud, s3_uv)
    end_pct = capacity(scud, end_ocv)
    bt_s, bt_e = ev[0][1], ev[-1][1]
    start_f = 88 + (s3_uv - SCUD[6] * 100) * 2 / ((SCUD[5] - SCUD[6]) * 100)

    def true_pct(bt):
        f = (bt - bt_s) / (bt_e - bt_s)
        return start_f + (end_pct - start_f) * f

    polls = sum(1 for e in ev if e[0] == 'poll')
    print('night-1224-ds: boottime %d -> %d s, monotonic %d -> %d s, %d wakes, %d polls'
          % (start[0], end[0], start[1], end[1], wakes[-1][0], polls))
    print('S2 average from the night\'s own count: %d uA' % s2_ua)
    print('start: S3 good OCV %d uV = %d %% (SCUD), old ATL table %d %%'
          % (s3_uv, start_pct, capacity(ATL_OLD, s3_uv)))
    print('end OCV estimate %d uV (VBAT %d at %d uA + I x 150 mOhm) = %d %% (SCUD); LineageOS %d %%'
          % (end_ocv, v_end, i_end, end_pct, lin_level))

    old = run('old', ev, 100, s2_ua, true_pct, 150, pts=scud)
    print('old (p1234k): 100 -> %d %%, charge_counter %d uAh (log: %d %%, %d uAh)'
          % (old[0], old[1] // 1000, end[3], end[2]))
    cnt = run('count', ev, start_pct, s2_ua, true_pct, 150, pts=scud)
    print('new, count only (0255+0256+0258): %d -> %d %%, %d uAh'
          % (start_pct, cnt[0], cnt[1] // 1000))
    ok = abs(old[0] - end[3]) <= 1 and abs(old[1] // 1000 - end[2]) <= 3000
    for r_true in (150, 100, 250, 400):
        new = run('new', ev, start_pct, s2_ua, true_pct, r_true, pts=scud)
        print('new, with resume re-anchor (0257), true R %d mOhm, driver R 150: %d -> %d %%, %d re-anchors, largest step %.2f points'
              % (r_true, start_pct, new[0], new[2], new[3] * 100 / DESIGN_NAH))
        if r_true == 150:
            ok = ok and abs(new[0] - end_pct) <= 3
    print('extra point 2026-12-25: Full at 4.20 V -> %d %% (SCUD), %d %% (old ATL); LineageOS 88 %%'
          % (capacity(scud, 4200000), capacity(ATL_OLD, 4200000)))
    print('PASS' if ok else 'FAIL')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
