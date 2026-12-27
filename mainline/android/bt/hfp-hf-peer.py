#!/usr/bin/env python3
"""Host-side HFP hands-free (HF) peer that counts SCO bytes (backlog 705,
doha_android#233). It is the peer that btsnoop-sco-check.py needs: a host
BlueZ dongle plays the headset, the phone (AG) sets up SCO, and this script
reports how many SCO bytes went each way, independent of the snoop log.

Usage (python3 -I, stdlib only):
  hfp-hf-peer.py selftest
      Drive the state machine through a socketpair and a scripted AG. No
      Bluetooth needed. This is the only mode run on the desk.
  hfp-hf-peer.py run AG_BDADDR [--channel N] [--sco-seconds S] [--codec]
      Real sockets, on a host with a Bluetooth dongle and the phone paired:
      connect RFCOMM to the AG (default channel 7: look it up with
      `sdptool browse`), run the SLC handshake (AT+BRSF, [AT+BAC if --codec and AG
      supports it], AT+CIND=?, AT+CIND?, AT+CMER, [AT+CHLD=? if both have 3-way]), answer an AG codec selection (+BCS with
      AT+BCS), accept the AG's SCO connection on a listening SCO socket, then
      for S seconds (default 10) read SCO packets (count RX bytes) and write
      silence frames back (count TX bytes). Prints one line:
        sco rx_bytes=N rx_packets=N tx_bytes=N tx_packets=N
      Exit 0 only if both directions are non-zero. --codec offers mSBC (HF BRSF 0x80).
      mSBC needs BT_VOICE_TRANSPARENT. The kernel does not copy it from the listener to
      the accepted socket (sco_sock_init), so with --codec the listener uses
      BT_DEFER_SETUP and BT_VOICE is set on the accepted socket before its first recv.
      TX bytes are what send() accepted, unpaced.
      NEVER run from this repo's desk job: it opens real Bluetooth sockets.
"""
import collections
import signal
import socket
import struct
import sys
import time

# HFP 1.8 HF BRSF bits: 0x1 EC/NR, 0x2 3-way calling, 0x4 CLIP, 0x8 voice
# recognition, 0x10 remote volume, 0x20 enhanced call status, 0x40 enhanced
# call control, 0x80 codec negotiation (only advertised with --codec).
HF_FEATURES = 0x2 | 0x4 | 0x10  # 3-way, CLIP, remote volume
HF_CODEC = 0x80
AG_3WAY = 0x1    # AG BRSF bit 0
AG_CODEC = 0x200  # AG BRSF bit 9
BT_VOICE_TRANSPARENT = 0x0003
SOL_BLUETOOTH, BT_DEFER_SETUP, BT_VOICE = 274, 7, 11
MAX_LINE = 1024  # an AT line from the AG is far shorter; more means garbage
MAX_BCS = 8      # +BCS answers per session; a real AG sends one or two
SCO_FRAME = 60  # bytes per SCO packet at the 60-byte default MTU of most dongles


class HfPeer:
    """HF side of the AT handshake as a state machine over an abstract stream.

    `stream` has send(bytes) and recv(n)->bytes (b"" = closed). Only the
    handshake and the codec reply live here; SCO is counted by count_sco()."""

    def __init__(self, stream, codec=False):
        self.s = stream
        self.codec = codec
        self.hf_features = HF_FEATURES | (HF_CODEC if codec else 0)
        self.steps = ["AT+BRSF=%d"]  # rest is chosen once the AG's +BRSF is known
        self.ag_features = 0
        self.i = 0
        self.outstanding = collections.deque()  # "step" / "bcs", one per command awaiting OK
        self.buf = b""
        self.log = []  # lines received from the AG
        self.codec_selected = None
        self.bcs_count = 0
        self.slc = False
        self.err = None

    def _send(self, cmd):
        if cmd.startswith("AT+BRSF"):
            cmd = cmd % self.hf_features
        self.outstanding.append("step")
        self.s.send(cmd.encode() + b"\r")

    def _plan(self):
        """Per HFP 1.8 SLC: BAC only if both sides do codec negotiation, CHLD=?
        only if both do 3-way calling."""
        if self.codec and self.ag_features & AG_CODEC:
            self.steps.append("AT+BAC=1,2")
        self.steps += ["AT+CIND=?", "AT+CIND?", "AT+CMER=3,0,0,1"]
        if self.hf_features & 0x2 and self.ag_features & AG_3WAY:
            self.steps.append("AT+CHLD=?")

    def start(self):
        self._send(self.steps[0])

    def feed(self, data):
        """Consume AG bytes; advance the handshake. Returns True once the SLC is up."""
        self.buf += data
        if len(self.buf) > MAX_LINE and b"\r\n" not in self.buf[:MAX_LINE + 2]:
            self.err = "AG line longer than %d bytes" % MAX_LINE
            self.buf = b""
            return self.slc
        while b"\r\n" in self.buf:
            line, self.buf = self.buf.split(b"\r\n", 1)
            line = line.decode("ascii", "replace").strip()
            if not line:
                continue
            self.log.append(line)
            self._line(line)
        return self.slc

    def _line(self, line):
        if line.startswith("+BRSF:"):
            try:
                self.ag_features = int(line.split(":")[1])
            except ValueError:
                pass
        elif line.startswith("+BCS:"):
            try:
                codec = int(line.split(":")[1])
            except ValueError:
                self.err = "bad +BCS line: %r" % line[:40]
                return
            if not 0 <= codec <= 255 or self.bcs_count >= MAX_BCS:
                self.err = "implausible +BCS: %r" % line[:40]
                return
            self.bcs_count += 1
            self.codec_selected = codec
            self.outstanding.append("bcs")
            self.s.send(b"AT+BCS=%d\r" % self.codec_selected)
        elif line == "OK":
            if not self.outstanding or self.outstanding.popleft() != "step" or self.slc:
                return  # OK for AT+BCS (or stray): not an SLC step
            if self.i == 0:
                self._plan()
            self.i += 1
            if self.i < len(self.steps):
                self._send(self.steps[self.i])
            else:
                self.slc = True
        elif line in ("ERROR",) or line.startswith("+CME ERROR"):
            self.err = line
            if self.outstanding:
                self.outstanding.popleft()


def count_sco(sco, seconds, clock=time.monotonic, frame=SCO_FRAME):
    """Read SCO packets (RX) and write silence frames (TX) for `seconds`.

    Returns (rx_bytes, rx_packets, tx_bytes, tx_packets). TX counts bytes
    accepted by send(), unpaced (a send is tried every loop pass); it is not
    proof the frames went over the air. A send that fails
    (peer closed) ends the loop; the counts so far stand."""
    rx = rxp = tx = txp = 0
    sco.settimeout(0.02)
    silence = b"\x00" * frame
    end = clock() + seconds
    while clock() < end:
        try:
            d = sco.recv(512)
            if not d:
                break
            rx += len(d)
            rxp += 1
        except socket.timeout:
            pass
        except OSError:
            break
        try:
            tx += sco.send(silence)
            txp += 1
        except (socket.timeout, BlockingIOError):
            pass
        except OSError:
            break
    return rx, rxp, tx, txp


def report(c):
    return "sco rx_bytes=%d rx_packets=%d tx_bytes=%d tx_packets=%d" % (c[0], c[1], c[2], c[3])


def run_handshake(sock, codec, timeout=10.0, total=30.0, clock=time.monotonic):
    """SLC handshake. `timeout` bounds each recv, `total` the whole handshake
    (an AG that trickles a byte every few seconds must not hold us for ever).
    Raises socket.timeout / TimeoutError when the phone is silent."""
    sock.settimeout(timeout)
    p = HfPeer(sock, codec)
    p.start()
    end = clock() + total
    while not p.slc and p.err is None:
        if clock() > end:
            raise TimeoutError("SLC not up after %gs: %r" % (total, p.log))
        d = sock.recv(256)
        if not d:
            raise ConnectionError("AG closed during handshake: %r" % p.log)
        p.feed(d)
    if p.err:
        raise RuntimeError("AG refused: %s (log %r)" % (p.err, p.log))
    return p


def make_sco_listener(codec, factory=None):
    """Listening SCO socket. With codec, BT_DEFER_SETUP so the accepted socket
    waits in BT_CONNECT2 and the SCO link is only accepted (with the voice
    setting) by its first recv()."""
    lsn = (factory or (lambda: socket.socket(socket.AF_BLUETOOTH, socket.SOCK_SEQPACKET, socket.BTPROTO_SCO)))()
    if codec:
        lsn.setsockopt(SOL_BLUETOOTH, BT_DEFER_SETUP, 1)
    lsn.bind(("00:00:00:00:00:00",))
    lsn.listen(1)
    return lsn


def accept_sco(lsn, codec):
    """Accept the AG's SCO link. sco_sock_init copies only type, flags and
    security from the listener, not the voice setting, so with codec BT_VOICE
    goes on the accepted socket. Its first recv() then makes the kernel accept
    the link (sco_conn_defer_accept) and returns 0 bytes: do it here, so
    count_sco does not take that empty read for a closed peer."""
    sco, _peer = lsn.accept()
    if codec:
        sco.settimeout(10)  # accepted sockets are blocking: a stalled AG must not hang this recv
        sco.setsockopt(SOL_BLUETOOTH, BT_VOICE, struct.pack("<H", BT_VOICE_TRANSPARENT))
        sco.recv(1)
    return sco


def cmd_run(argv):
    try:
        ag = argv[0]
        channel = 7
        secs = 10.0
        codec = "--codec" in argv
        if "--channel" in argv:
            channel = int(argv[argv.index("--channel") + 1])
        if "--sco-seconds" in argv:
            secs = float(argv[argv.index("--sco-seconds") + 1])
    except (IndexError, ValueError) as e:
        print("bad arguments: %s\n%s" % (e, __doc__.split("Usage")[1][:200]), file=sys.stderr)
        return 2
    socks = []
    old = signal.signal(signal.SIGINT, signal.default_int_handler)  # KeyboardInterrupt, so finally runs
    try:
        lsn = make_sco_listener(codec)
        socks.append(lsn)
        rf = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_STREAM, socket.BTPROTO_RFCOMM)
        socks.append(rf)
        rf.settimeout(15)  # connect() to an absent phone must not block for the kernel default
        rf.connect((ag, channel))
        p = run_handshake(rf, codec)
        print("slc up; log:", p.log, "codec:", p.codec_selected)
        lsn.settimeout(30)
        sco = accept_sco(lsn, codec)  # the AG sets SCO up once audio starts on the phone
        socks.append(sco)
        c = count_sco(sco, secs)
        print(report(c))
        return 0 if c[0] > 0 and c[2] > 0 else 1
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
        return 130
    except (OSError, RuntimeError, TimeoutError) as e:  # socket.timeout is an OSError
        print("hfp-hf-peer: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 1
    finally:
        for s_ in socks:
            try:
                s_.close()
            except OSError:
                pass
        signal.signal(signal.SIGINT, old)


def selftest():
    import threading
    fails = []
    n = 0

    def check(name, cond):
        nonlocal n
        n += 1
        if not cond:
            fails.append(name)
            print("FAIL:", name)

    def scripted_ag(sock, brsf=3744, bad=False, early_bcs=False):
        """Minimal AG: replies to each AT command; with codec, sends +BCS after BAC."""
        sock.settimeout(5)
        buf = b""
        seen = []
        while True:
            try:
                d = sock.recv(256)
            except OSError:
                return seen
            if not d:
                return seen
            buf += d
            while b"\r" in buf:
                cmd, buf = buf.split(b"\r", 1)
                cmd = cmd.decode()
                seen.append(cmd)
                if cmd.startswith("AT+BRSF"):
                    sock.send(b"\r\n+BRSF: %d\r\n\r\nOK\r\n" % brsf)
                elif cmd == "AT+CIND=?":
                    sock.send(b'\r\n+CIND: ("service",(0,1)),("call",(0,1))\r\n\r\nOK\r\n')
                elif cmd == "AT+CIND?":
                    sock.send(b"\r\n+CIND: 1,0\r\n\r\nOK\r\n")
                elif cmd.startswith("AT+CHLD") and bad:
                    sock.send(b"\r\nERROR\r\n")
                elif cmd.startswith("AT+BAC"):
                    sock.send(b"\r\nOK\r\n\r\n+BCS: 2\r\n")
                elif cmd.startswith("AT+BCS"):
                    sock.send(b"\r\nOK\r\n")
                elif cmd == "AT+CMER=3,0,0,1" and early_bcs:
                    sock.send(b"\r\n+BCS: 2\r\n\r\nOK\r\n")
                elif cmd.startswith("AT+CHLD"):
                    sock.send(b"\r\n+CHLD: (0,1,2,3)\r\n\r\nOK\r\n")
                else:
                    sock.send(b"\r\nOK\r\n")

    def slc_run(brsf, codec, **kw):
        a, b = socket.socketpair()
        res = []
        th = threading.Thread(target=lambda: res.append(scripted_ag(b, brsf, **kw)))
        th.start()
        p = run_handshake(a, codec)
        a.close()
        th.join()
        return p, res[0]

    base = ["AT+CIND=?", "AT+CIND?", "AT+CMER=3,0,0,1"]
    # 1: AG without 3-way (3744): no CHLD=?, no BAC without --codec, HF lacks 0x80
    p, seen = slc_run(3744, False)
    check("slc up plain", p.slc)
    check("brsf sent first", seen[0].startswith("AT+BRSF="))
    check("hf brsf lacks codec bit", not int(seen[0].split("=")[1]) & 0x80)
    check("plain order, no chld", [c for c in seen if c.startswith("AT+")][1:] == base)
    # 2: AG with codec negotiation, --codec: BAC before CIND, BCS answered, OK to BCS not a step
    p, seen = slc_run(3744, True)
    check("slc up codec", p.slc)
    check("hf brsf has codec bit", int(seen[0].split("=")[1]) & 0x80)
    check("bac before cind", seen.index("AT+BAC=1,2") < seen.index("AT+CIND=?"))
    check("bcs answered", "AT+BCS=2" in seen and p.codec_selected == 2)
    check("codec order, no chld", [c for c in seen if c.startswith("AT+") and not c.startswith("AT+BCS")][1:] == ["AT+BAC=1,2"] + base)
    # 3: AG with 3-way: CHLD=? sent last
    p, seen = slc_run(3744 | 1, False)
    check("chld with 3-way", seen[-1] == "AT+CHLD=?" and p.slc)
    # 4: --codec but AG lacks codec negotiation: no BAC
    p, seen = slc_run(0x1, True)
    check("no bac when AG lacks codec", not any(c.startswith("AT+BAC") for c in seen) and p.slc)
    # 5: +BCS arriving mid-SLC (before CMER's OK) must not skip CHLD=?
    p, seen = slc_run(3744 | 1, True, early_bcs=True)
    check("early bcs keeps all steps", p.slc and seen[-1] == "AT+CHLD=?" and "AT+BCS=2" in seen)
    check("early bcs cmer before chld", seen.index("AT+CMER=3,0,0,1") < seen.index("AT+CHLD=?"))
    # byte-at-a-time feed
    class Sink:
        def __init__(s): s.out = b""
        def send(s, d): s.out += d
    k = Sink()
    p = HfPeer(k)
    p.start()
    for ch in b"\r\n+BRSF: 1\r\n\r\nOK\r\n":
        p.feed(bytes([ch]))
    check("byte-wise feed advances", k.out.endswith(b"AT+CIND=?\r") and not p.slc)
    # ERROR is surfaced
    a, b = socket.socketpair()
    th = threading.Thread(target=lambda: scripted_ag(b, 3744 | 1, bad=True))
    th.start()
    try:
        run_handshake(a, False)
        check("error raised", False)
    except RuntimeError:
        check("error raised", True)
    a.close(); th.join()
    # 2: SCO counting over a seqpacket socketpair, AG sends 40 x 48 bytes
    a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    got = []
    def ag_sco():
        b.settimeout(0.05)
        for _ in range(40):
            b.send(b"\x55" * 48)
            try:
                got.append(len(b.recv(512)))
            except socket.timeout:
                pass
            time.sleep(0.005)
    th = threading.Thread(target=ag_sco)
    th.start()
    c = count_sco(a, 0.6)
    th.join()
    check("rx bytes", c[0] == 40 * 48 and c[1] == 40)
    check("tx counted and nonzero", c[2] > 0 and c[2] == c[3] * SCO_FRAME)
    check("tx matches what AG got", sum(got) <= c[2] and len(got) > 0)
    check("report format", report(c).startswith("sco rx_bytes=1920 rx_packets=40 tx_bytes="))
    # silent AG: rx zero (run would exit 1)
    a2, b2 = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    c2 = count_sco(a2, 0.1)
    check("silent AG rx zero", c2[0] == 0)
    # closed peer ends the loop early
    a3, b3 = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    b3.close()
    t0 = time.monotonic()
    count_sco(a3, 5)
    check("closed peer ends early", time.monotonic() - t0 < 2)
    # SCO socket setup order, with fake sockets
    for codec in (False, True):
        calls = []

        class Fake:
            def __init__(self, name):
                self.name = name

            def __getattr__(self, m):
                def f(*a):
                    calls.append((self.name, m) + a)
                    return Fake("child") if m == "accept" else None
                return f
        # accept returns (sock, peer)
        class Lsn(Fake):
            def accept(self):
                calls.append(("lsn", "accept"))
                return Fake("child"), "peer"
        lsn = make_sco_listener(codec, lambda: Lsn("lsn"))
        accept_sco(lsn, codec)
        want = [("lsn", "bind", ("00:00:00:00:00:00",)), ("lsn", "listen", 1), ("lsn", "accept")]
        if codec:
            want = [("lsn", "setsockopt", 274, 7, 1)] + want + [
                ("child", "settimeout", 10), ("child", "setsockopt", 274, 11, b"\x03\x00"), ("child", "recv", 1)]
        check("sco setup calls codec=%s" % codec, calls == want)
    # hostile AG lines: named error, no exception, bounded memory
    for name, junk in (("bcs no number", b"+BCS:\r\n"), ("bcs text", b"+BCS: x\r\n"),
                       ("bcs huge", b"+BCS: " + b"9" * 5000 + b"\r\n"), ("bcs negative", b"+BCS: -1\r\n"),
                       ("bcs flood", b"+BCS: 2\r\n" * 100), ("no line end", b"A" * 5000)):
        k = Sink()
        p = HfPeer(k)
        try:
            p.feed(junk)
            check("junk %s sets err" % name, p.err is not None)
        except Exception as e:
            check("junk %s raised %r" % (name, e), False)
        check("junk %s bounded" % name, len(p.buf) <= MAX_LINE + 2 and len(k.out) < 200)
    # silent AG: handshake raises instead of hanging
    a, b = socket.socketpair()
    t0 = time.monotonic()
    try:
        run_handshake(a, False, timeout=0.2)
        check("silent AG times out", False)
    except socket.timeout:
        check("silent AG times out", time.monotonic() - t0 < 2)
    # trickling AG: total deadline
    ticks = iter(range(0, 1000))
    a, b = socket.socketpair()
    b.send(b"\r\n")
    try:
        run_handshake(a, False, timeout=0.2, total=3, clock=lambda: next(ticks))
        check("trickle deadline", False)
    except (TimeoutError, socket.timeout):
        check("trickle deadline", True)
    a.close(); b.close()
    print("selftest: %d checks, %d failed" % (n, len(fails)))
    return 1 if fails else 0


def main(argv):
    if len(argv) >= 2 and argv[1] == "selftest":
        return selftest()
    if len(argv) >= 3 and argv[1] == "run":
        return cmd_run(argv[2:])
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
