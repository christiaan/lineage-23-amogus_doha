#!/usr/bin/env python3
"""Join RIL errors in saved logcat with docs/mainline/RIL-WORKLIST.md (#360).

usage: ril-error-grep.py [--worklist FILE] LOGCAT...
       ril-error-grep.py --selftest

Reads RILJ, Radio*Proxy and *Response lines of the form
`[0003]< SET_TTY_MODE error 6` (Android 17 RILJ; a number or a RadioError
name), counts per request + error, and joins each request with its row in
the worklist (table rows: method, status N/S / stub / real, owner).
Also lists: requests seen but absent from the worklist, worklist rows
whose "called when" says boot that never appear in the log, and rows whose
status disagrees with what the log shows (N/S answered without an error,
stub/real answered with one). Python 3 stdlib only. Request lines never
carry IMEI/ICCID/numbers in the part we keep: only name and error.

Completeness check: if the log shows radio-hal-open going "operating mode
online" (or "radio state On") but has 0 RILJ lines, the phone process's
lines were lost from the capture (logd pruning, a late `logcat -d`), not
telephony broken (p1223b, #360). The report then starts with a
"LOG INCOMPLETE" warning and the exit code is 3 (0 = ok, 2 = usage, 1 = a
selftest failure), so a script can tell. Capture with `logcat -G 16M` first,
or stream `logcat -b all` from boot.
"""
import collections, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORKLIST = os.path.join(HERE, '..', '..', 'docs', 'mainline', 'RIL-WORKLIST.md')

# android.hardware.radio RadioError, AIDL values
ERRORS = {
    0: 'NONE', 1: 'RADIO_NOT_AVAILABLE', 2: 'GENERIC_FAILURE', 3: 'PASSWORD_INCORRECT',
    4: 'SIM_PIN2', 5: 'SIM_PUK2', 6: 'REQUEST_NOT_SUPPORTED', 7: 'CANCELLED',
    8: 'OP_NOT_ALLOWED_DURING_VOICE_CALL', 9: 'OP_NOT_ALLOWED_BEFORE_REG_TO_NW',
    10: 'SMS_SEND_FAIL_RETRY', 11: 'SIM_ABSENT', 12: 'SUBSCRIPTION_NOT_AVAILABLE',
    13: 'MODE_NOT_SUPPORTED', 14: 'FDN_CHECK_FAILURE', 15: 'ILLEGAL_SIM_OR_ME',
    16: 'MISSING_RESOURCE', 17: 'NO_SUCH_ELEMENT', 36: 'INVALID_SIM_STATE',
    38: 'INTERNAL_ERR', 39: 'MODEM_ERR', 40: 'INVALID_STATE', 41: 'NO_MEMORY',
    42: 'NO_RESOURCES', 43: 'SIM_ERR', 44: 'INVALID_ARGUMENTS', 45: 'INVALID_SIM_STATE',
    46: 'INVALID_MODEM_STATE', 47: 'INVALID_CALL_ID', 48: 'NO_SMS_TO_ACK',
    49: 'NETWORK_ERR', 50: 'REQUEST_RATE_LIMITED', 51: 'SIM_BUSY', 52: 'SIM_FULL',
    53: 'NETWORK_REJECT', 54: 'OPERATION_NOT_ALLOWED', 55: 'EMPTY_RECORD',
    56: 'INVALID_SMS_FORMAT', 57: 'ENCODING_ERR', 58: 'INVALID_SMSC_ADDRESS',
    59: 'NO_SUCH_ENTRY', 60: 'NETWORK_NOT_READY', 61: 'NOT_PROVISIONED',
    62: 'NO_SUBSCRIPTION', 63: 'NO_NETWORK_FOUND', 64: 'DEVICE_IN_USE',
    65: 'ABORTED', 66: 'INVALID_RESPONSE',
}
TAG = re.compile(r'^\d\d-\d\d\s+\S+\s+\d+\s+\d+\s+\w\s+(RILJ|Radio\w*Proxy|\w*Response\w*)\s*:\s*(.*)')
REQ = re.compile(r'\[\d+\](<|>)\s+([A-Z][A-Z0-9_]+)(?:\s+error[ =:]+(\w+))?')

# RILJ request name -> method, where the names differ (normalised: lower case, no _).
# Where the RILJ name is only the AIDL method in UPPER_SNAKE (SET_TTY_MODE ->
# setTtyMode) no entry is needed: norm() drops case and underscores, and
# lookup() tries the get/set prefixes. Entries are for real renames only.
ALIAS = {
    'setcellularidentifierdisclosedenabled': 'setcellularidentifiertransparencyenabled',
    'getcellularidentifierdisclosedenabled': 'iscellularidentifiertransparencyenabled',
    'setsecurityalgorithmsupdatedenabled': 'setsecurityalgorithmsupdatedenabled',
    'issecurityalgorithmsupdatedenabled': 'issecurityalgorithmsupdatedenabled',
    'getsimstatus': 'geticccardstatus', 'querynetworkselectionmode': 'getnetworkselectionmode',
    'operator': 'getoperator', 'signalstrength': 'getsignalstrength',
    'voiceradiotech': 'getvoiceradiotechnology', 'deviceimei': 'getimei',
    'basebandversion': 'getbasebandversion', 'getmodemstatus': 'getmodemstackstatus',
    'setunsolicitedresponsefilter': 'setindicationfilter',
    'getuiccapplicationsenablement': 'areuiccapplicationsenabled',
    'voiceregistrationstate': 'getvoiceregistrationstate',
    'dataregistrationstate': 'getdataregistrationstate', 'radiopower': 'setradiopower',
    'deviceidentity': 'getdeviceidentity', 'datacalllist': 'getdatacalllist',
    'simio': 'iccioforapp', 'getimsi': 'getimsiforapp', 'entersimpin': 'supplyiccpinforapp',
    'entersimpuk': 'supplyiccpukforapp', 'entersimpin2': 'supplyiccpin2forapp',
    'entersimpuk2': 'supplyiccpuk2forapp', 'changesimpin': 'changeiccpinforapp',
    'changesimpin2': 'changeiccpin2forapp', 'setfacilitylock': 'setfacilitylockforapp',
    'queryfacilitylock': 'getfacilitylockforapp', 'getcurrentcalls': 'getcurrentcalls',
    'lastcallfailcause': 'getlastcallfailcause', 'getgsmbroadcastconfig': 'getgsmbroadcastconfig',
    'setnetworkselectionmodeautomatic': 'setnetworkselectionmodeautomatic',
    'queryavailablenetworks': 'getavailablenetworks', 'getmute': 'getmute',
    'setpreferrednetworktype': 'setallowednetworktypesbitmap',
    'setallowednetworktypesbitmap': 'setallowednetworktypesbitmap',
    'gsmsetbroadcastconfig': 'setgsmbroadcastconfig', 'gsmbroadcastactivation': 'setgsmbroadcastactivation',
    'simopenchannel': 'iccopenlogicalchannel', 'enablevonr': 'setvonrenabled',
    'getactivityinfo': 'getmodemactivityinfo',
    # Renames found by checking every RILUtils.requestToString name (Android 17)
    # against the worklist (#360): old RIL request names differ from the AIDL methods.
    'iscellularidentifierdisclosedenabled': 'iscellularidentifiertransparencyenabled',
    'enternetworkdepersonalization': 'supplynetworkdepersonalization',
    'entersimdepersonalization': 'supplysimdepersonalization',
    'requestswitchwaitingorholdingandactive': 'switchwaitingorholdingandactive',
    'smsacknowledge': 'acknowledgelastincominggsmsms',
    'cdmasmsacknowledge': 'acknowledgelastincomingcdmasms',
    'cancelussd': 'cancelpendingussd', 'querycallforwardstatus': 'getcallforward',
    'querycallwaiting': 'getcallwaiting', 'queryclip': 'getclip',
    'changebarringpassword': 'setbarringpassword',
    'setnetworkselectionautomatic': 'setnetworkselectionmodeautomatic',
    'setnetworkselectionmanual': 'setnetworkselectionmodemanual',
    'screenstate': 'senddevicestate', 'setsuppsvcnotification': 'setsuppservicenotifications',
    'queryavailablebandmode': 'getavailablebandmodes', 'stksendenvelopecommand': 'sendenvelope',
    'stksendterminalresponse': 'sendterminalresponsetosim',
    'stksendenvelopewithstatus': 'sendenvelopewithstatus',
    'getpreferrednetworktype': 'getallowednetworktypesbitmap', 'queryttymode': 'getttymode',
    'cdmasetsubscriptionsource': 'setcdmasubscriptionsource',
    'cdmagetsubscriptionsource': 'getcdmasubscriptionsource',
    'cdmasetroamingpreference': 'setcdmaroamingpreference',
    'cdmaqueryroamingpreference': 'getcdmaroamingpreference',
    'cdmasetpreferredvoiceprivacymode': 'setpreferredvoiceprivacy',
    'cdmaquerypreferredvoiceprivacymode': 'getpreferredvoiceprivacy',
    'gsmgetbroadcastconfig': 'getgsmbroadcastconfig',
    'cdmagetbroadcastconfig': 'getcdmabroadcastconfig',
    'cdmasetbroadcastconfig': 'setcdmabroadcastconfig',
    'cdmawritesmstoruim': 'writesmstoruim', 'cdmadeletesmsonruim': 'deletesmsonruim',
    'cdmasendsms': 'sendcdmasms', 'cdmasendsmsexpectmore': 'sendcdmasmsexpectmore',
    'exitemergencycallbackmode': 'exitemergencymode', 'imssendsms': 'sendimssms',
    'simclosechannel': 'icccloselogicalchannel', 'allowdata': 'setdataallowed',
    'simauthentication': 'requesticcsimauthentication',
    'isimauthentication': 'requesticcsimauthentication', 'shutdown': 'requestshutdown',
    'setcarrierinfoimsiencryption': 'setcarrierinfoforimsiencryption',
    'updatesimphonebookrecord': 'updatesimphonebookrecords',
    'setlogicaltophysicalslotmapping': 'setsimslotsmapping',
    'enablenrdualconnectivity': 'setnrdualconnectivitystate',
    'getslotstatus': 'getsimslotsstatus', 'cdmasubscription': 'getcdmasubscription', 'getsimtypeinfo': 'getsimtypeinfo',
}


def norm(s):
    return re.sub(r'[^a-z0-9]', '', s.lower())


def expand(tok):
    """Method names from one backticked cell token."""
    tok = tok.strip().split('.')[-1] if re.match(r'^I[A-Z]\w+\.', tok.strip()) else tok.strip()
    if '...' in tok or not re.match(r'^[A-Za-z0-9_/\[\]]+$', tok):
        return []
    variants = [tok]
    m = re.search(r'\[(\w+)\]', tok)
    if m:
        variants = [tok.replace(m.group(0), ''), tok.replace(m.group(0), m.group(1))]
    out = []
    for v in variants:
        parts = v.split('/')
        for i, p in enumerate(parts):
            nxt = parts[i + 1] if i + 1 < len(parts) else ''
            if re.fullmatch(r'[a-z]{2,4}', p) and re.match(r'[a-z]+[A-Z]', nxt):
                # verb prefix shared with the next part: get/setClir
                out.append(p + re.sub(r'^[a-z]+', '', nxt))
            else:
                out.append(p)
    return out


def status_word(text):
    t = text.lower()
    na = 'n/s' in t or 'not_supported' in t or 'not supported' in t
    if na and ('stub' in t or 'real' in t):
        return 'mixed'   # e.g. "stub OK / N/S", "real for reads, the rest N/S": no verdict
    if na:
        return 'N/S'
    if 'stub' in t:
        return 'stub'
    if 'real' in t or 'implemented' in t:
        return 'real'
    return '?'


def load_worklist(path):
    """-> {normalised method: {'method','status','owner','boot'}}"""
    rows = {}
    gid = [0]
    with open(path, encoding='utf-8') as f:
        lines = f.read().split('\n')
    header = None
    for line in lines:
        if not line.startswith('|'):
            header = None
            continue
        cells = [c.strip() for c in line.strip().strip('|').split('|')]
        if cells and cells[0] == 'Method':
            header = [c.lower() for c in cells]
            continue
        if header is None or set(''.join(cells)) <= set('-: '):
            continue
        cell = dict(zip(header, cells))
        called = cell.get('called when', '')
        status = cell.get('status')
        if status is None:
            status = cell.get('choice', '')
        gid[0] += 1
        info = {'group': gid[0], 'status': status_word(status), 'owner': cell.get('owner', '-') or '-',
                'boot': bool(re.search(r'\bboot\b', called, re.I)) or 'choice' in header}
        for tok in re.findall(r'`([^`]+)`', cells[0]):
            for name in expand(tok):
                rows.setdefault(norm(name), dict(info, method=name))
    # section 1 bullets (`- real: ...`, `- stub OK: ...`, `- N/S: ...`): status only,
    # rows from the tables above win
    kind, buf, in1 = None, [], False
    blocks = []
    for line in lines + ['## end']:
        if line.startswith('## '):
            in1 = line.startswith('## 1.')
        if not in1:
            continue
        m = re.match(r'^- (real|stub OK|N/S):(.*)', line)
        if m or not line.startswith('  '):
            if kind:
                blocks.append((kind, ' '.join(buf)))
            kind, buf = (m.group(1), [m.group(2)]) if m else (None, [])
        elif kind:
            buf.append(line.strip())
    for kind, text in blocks:
        gid[0] += 1
        info = {'group': gid[0], 'status': status_word(kind), 'owner': '-', 'boot': False}
        for tok in re.findall(r'`([^`]+)`', text):
            for name in expand(tok):
                rows.setdefault(norm(name), dict(info, method=name))
    return rows


def lookup(req, rows):
    n = norm(req)
    cands = [ALIAS.get(n, n), n]
    for c in list(cands):
        cands += ['get' + c, 'set' + c, c + 'forapp', 'get' + c + 'forapp']
    for c in cands:
        if c in rows:
            return rows[c]
    return None


def scan(paths):
    errs = collections.Counter()   # (request, error)
    ok = collections.Counter()
    sent = collections.Counter()
    for p in paths:
        with open(p, encoding='utf-8', errors='replace') as f:
            for line in f:
                m = TAG.match(line)
                if not m:
                    continue
                r = REQ.search(m.group(2))
                if not r:
                    continue
                name, err = r.group(2), r.group(3)
                if r.group(1) == '>':
                    sent[name] += 1
                    continue
                if err is None:
                    ok[name] += 1
                    continue
                err = ERRORS.get(int(err), 'ERROR_' + err) if err.isdigit() else err
                if err == 'NONE':
                    ok[name] += 1
                else:
                    errs[(name, err)] += 1
    return errs, ok, sent


HAL_UP = re.compile(r'radio-hal-open.*(operating mode online|radio state On)')
RILJ = re.compile(r'\sRILJ\s*:')


def incomplete(paths):
    """True when the HAL got its radio-on but the log has no RILJ line at all."""
    hal = rilj = 0
    for p in paths:
        with open(p, encoding='utf-8', errors='replace') as f:
            for line in f:
                if RILJ.search(line):
                    rilj += 1
                elif HAL_UP.search(line):
                    hal += 1
    return hal > 0 and rilj == 0


def report(paths, worklist, out):
    rows = load_worklist(worklist)
    errs, ok, sent = scan(paths)
    w = out.write
    if incomplete(paths):
        w('LOG INCOMPLETE: radio-hal-open went online but the log has 0 RILJ lines.\n'
          'The phone process lines were lost from the capture (logd pruning or a late\n'
          'logcat -d); this is not a telephony failure and "0 errors" below means nothing.\n'
          'Recapture with `logcat -G 16M` first, or stream `logcat -b all` from boot.\n\n')
    seen = set(r for r, _ in errs) | set(ok) | set(sent)
    w('RIL errors: %d lines, %d requests (%d answered without error)\n' %
      (sum(errs.values()), len(set(r for r, _ in errs)), len(ok)))
    w('%5s  %-46s %-24s %-6s %-5s %s\n' % ('count', 'request', 'error', 'status', 'owner', 'worklist method'))
    absent = set()
    mismatch = []
    for (req, err), n in sorted(errs.items(), key=lambda kv: (-kv[1], kv[0])):
        row = lookup(req, rows)
        if row is None:
            absent.add(req)
            w('%5d  %-46s %-24s %-6s %-5s %s\n' % (n, req, err, '-', '-', '(not in worklist)'))
        else:
            w('%5d  %-46s %-24s %-6s %-5s %s\n' % (n, req, err, row['status'], row['owner'], row['method']))
            if row['status'] in ('stub', 'real') and err != 'NONE':  # other errors are real answers (SIM_ERR, NO_SUCH_ELEMENT)
                mismatch.append('%s is %s in the worklist but answered %s (%d)' % (row['method'], row['status'], err, n))
    for req in sorted(ok):
        row = lookup(req, rows)
        if row is None:
            absent.add(req)
        elif row['status'] == 'N/S' and req not in set(r for r, _ in errs):
            mismatch.append('%s is N/S in the worklist but answered without error (%d)' % (row['method'], ok[req]))
    w('\nSeen in logcat, absent from the worklist (%d):\n' % len(absent))
    for r in sorted(absent):
        w('  %s\n' % r)
    # a worklist row can name several methods (set/is...): one seen method
    # of the row covers the row, since "called when" belongs to the row
    seen_groups = set()
    for r in seen:
        row = lookup(r, rows)
        if row:
            seen_groups.add(row['group'])
    never = sorted(set(r['method'] for r in rows.values() if r['boot'] and r['group'] not in seen_groups))
    w('\nWorklist rows called at boot, never in this logcat (%d):\n' % len(never))
    for m in never:
        w('  %s\n' % m)
    w('\nStatus disagrees with the log (%d):\n' % len(mismatch))
    for m in mismatch:
        w('  %s\n' % m)


def selftest():
    import io
    fx = os.path.join(HERE, 'tests', 'fixtures', 'ril-error-grep')
    buf = io.StringIO()
    report([os.path.join(fx, 'logcat.txt')], os.path.join(fx, 'worklist.md'), buf)
    with open(os.path.join(fx, 'expected.txt'), encoding='utf-8') as f:
        want = f.read()
    if buf.getvalue() != want:
        sys.stdout.write(buf.getvalue())
        print('selftest FAILED: output differs from tests/fixtures/ril-error-grep/expected.txt')
        return 1
    inc = os.path.join(fx, 'logcat-incomplete.txt')
    buf = io.StringIO()
    report([inc], os.path.join(fx, 'worklist.md'), buf)
    with open(os.path.join(fx, 'expected-incomplete.txt'), encoding='utf-8') as f:
        want = f.read()
    if buf.getvalue() != want or not incomplete([inc]) or incomplete([os.path.join(fx, 'logcat.txt')]):
        sys.stdout.write(buf.getvalue())
        print('selftest FAILED: incomplete-log case differs from tests/fixtures/ril-error-grep/expected-incomplete.txt')
        return 1
    print('selftest ok')
    return 0


def main(argv):
    worklist = WORKLIST
    files = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == '--selftest':
            return selftest()
        if a == '--worklist' and i + 1 < len(argv):
            worklist = argv[i + 1]
            i += 1
        elif a in ('-h', '--help'):
            print(__doc__)
            return 0
        else:
            files.append(a)
        i += 1
    if not files:
        sys.stderr.write(__doc__)
        return 2
    try:
        report(files, worklist, sys.stdout)
        if incomplete(files):
            return 3
        if not any(scan(files)):
            # "0 errors" from a log with no RIL request line is no result
            sys.stderr.write('ril-error-grep: no RIL request lines in the log(s)\n')
            return 3
    except OSError as e:
        sys.stderr.write('ril-error-grep: %s\n' % e)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
